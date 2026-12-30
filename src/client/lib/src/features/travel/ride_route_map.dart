import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart' hide Size;
import 'package:provider/provider.dart';

import '../../core/palette.dart';
import '../../data/models/checkpoint.dart';
import '../../data/models/ride_plan.dart';
import '../../data/network/mapbox_token_gate.dart';
import '../../data/network/mapbox_token_service.dart';
import '../tracking/map_settings.dart';
import '../tracking/map_variant.dart';
import '../tracking/widgets/mapbox_map.dart';
import '../tracking/widgets/marker_icons.dart';
import '../tracking/widgets/tracking_map_layer.dart';

/// Where the camera starts before a place or a plan is known: Italy.
const _fallbackCenter = LatLng(42.5, 12.5);
const _stripeWidth = 4.0;

/// At most this many points of a long road line go into the camera fit; the
/// result is the same box and the native call stays cheap.
const _maxFitPointsPerCar = 120;

typedef RideMapPerson = ({
  String id,
  String name,
  LatLng position,
  Color color,
});

/// One dot on the map: a stop of a car's route.
typedef RideStopDot = ({
  String id,
  LatLng position,
  int car,
  RideStopType type,
});

/// The route lines: a dark casing under each car's coloured road, as the
/// replay screen draws them. [opacity] dims them while a new plan loads.
List<MapPolyline> rideLines(
  RidePlan? plan,
  List<Color> colors, {
  double opacity = 1,
  Set<String>? visibleDriverIds,
}) {
  if (plan == null || colors.isEmpty) return const [];
  final lines = <MapPolyline>[];
  final cars = plan.cars
      .asMap()
      .entries
      .where(
        (e) =>
            visibleDriverIds == null ||
            visibleDriverIds.contains(e.value.driverId),
      )
      .toList();
  final routes = [
    for (final e in cars)
      e.value.line.length >= 2
          ? e.value.line
          : [for (final stop in e.value.stops) stop.position],
  ];
  String pointKey(LatLng p) =>
      '${p.latitude.toStringAsFixed(6)},${p.longitude.toStringAsFixed(6)}';
  String segmentKey(LatLng a, LatLng b) =>
      ([pointKey(a), pointKey(b)]..sort()).join('|');
  final users = <String, List<int>>{};
  for (var index = 0; index < routes.length; index++) {
    final points = routes[index];
    for (var i = 1; i < points.length; i++) {
      final owners = users.putIfAbsent(
        segmentKey(points[i - 1], points[i]),
        () => [],
      );
      if (!owners.contains(index)) owners.add(index);
    }
  }
  for (var index = 0; index < routes.length; index++) {
    final points = routes[index];
    final segments = <({double offset, List<LatLng> points})>[];
    for (var i = 1; i < points.length; i++) {
      final owners = users[segmentKey(points[i - 1], points[i])]!;
      final spacing = owners.length > 3
          ? 8.0 / (owners.length - 1)
          : _stripeWidth;
      final direction =
          pointKey(points[i - 1]).compareTo(pointKey(points[i])) < 0 ? 1 : -1;
      final offset =
          (owners.indexOf(index) - (owners.length - 1) / 2) *
          spacing *
          direction;
      if (segments.isNotEmpty && segments.last.offset == offset) {
        segments.last.points.add(points[i]);
      } else {
        segments.add((offset: offset, points: [points[i - 1], points[i]]));
      }
    }
    final car = cars[index].value;
    for (var segment = 0; segment < segments.length; segment++) {
      final part = segments[segment];
      final suffix = segments.length == 1
          ? car.driverId
          : '${car.driverId}-$segment';
      lines.add(
        MapPolyline(
          id: 'casing-$suffix',
          points: part.points,
          color: AppPalette.black,
          opacity: 0.35 * opacity,
          width: _stripeWidth + 4,
          offset: part.offset,
          layer: MapPolylineLayer.casing,
        ),
      );
      lines.add(
        MapPolyline(
          id: 'route-$suffix',
          points: part.points,
          color: colors[cars[index].key % colors.length],
          opacity: opacity,
          width: _stripeWidth,
          offset: part.offset,
          layer: MapPolylineLayer.route,
        ),
      );
    }
  }
  return lines;
}

/// Every stop of every car, in order, to be drawn as a dot.
List<RideStopDot> rideStops(RidePlan? plan) => [
  if (plan != null)
    for (var c = 0; c < plan.cars.length; c++)
      for (var s = 0; s < plan.cars[c].stops.length; s++)
        (
          id: '${plan.cars[c].driverId}:$s',
          position: plan.cars[c].stops[s].position,
          car: c,
          type: plan.cars[c].stops[s].type,
        ),
];

/// The points the camera has to show: the place, every stop and a thinned
/// version of each road.
List<LatLng> rideFitPoints(
  RidePlan? plan,
  Checkpoint? place, {
  Set<String>? visibleDriverIds,
}) {
  final points = <LatLng>[?place?.center];
  if (plan == null) return points;
  for (final car in plan.cars) {
    if (visibleDriverIds != null && !visibleDriverIds.contains(car.driverId)) {
      continue;
    }
    points.addAll([for (final stop in car.stops) stop.position]);
    final step = (car.line.length / _maxFitPointsPerCar).ceil();
    for (var i = 0; i < car.line.length; i += step < 1 ? 1 : step) {
      points.add(car.line[i]);
    }
  }
  return points;
}

/// Changes when the routes move, not when they merely dim or reload with the
/// same shape: the camera refits only then, so a pinch-zoom survives a
/// re-plan that changed nothing.
int rideGeometryKey(RidePlan? plan, Checkpoint? place) => Object.hashAll([
  place?.id,
  place?.latitude,
  place?.longitude,
  if (plan != null)
    for (final car in plan.cars) ...[
      car.driverId,
      car.line.length,
      car.line.isEmpty ? null : car.line.first,
      car.line.isEmpty ? null : car.line.last,
      for (final stop in car.stops) stop.position,
    ],
]);

/// The planned routes on the app's Mapbox map: each car's road, its stops and
/// the place as a circle. Without a way to get a token (a bare test tree) it
/// shows a quiet placeholder instead of a map.
class RideRouteMap extends StatefulWidget {
  const RideRouteMap({
    super.key,
    required this.plan,
    required this.place,
    required this.colors,
    required this.dimmed,
    this.tokenService,
    this.devToken = '',
    this.fitPadding = const EdgeInsets.all(40),
    this.fitRequest = 0,
    this.home,
    this.people = const [],
    this.visibleDriverIds,
  });

  final RidePlan? plan;
  final Checkpoint? place;
  final List<RideMapPerson> people;
  final Set<String>? visibleDriverIds;

  /// One colour per car, matching the route cards.
  final List<Color> colors;

  /// A new plan is on its way: draw the old one faded.
  final bool dimmed;

  /// The app's token source. [devToken] stands in for it in a local run.
  final MapboxTokenService? tokenService;
  final String devToken;

  /// Room the camera keeps around the routes: whatever covers the map (a
  /// sheet, a top bar) plus a margin.
  final EdgeInsets fitPadding;

  /// Changing it fits the camera again even though the routes did not move
  /// (the sheet over the map changed size).
  final int fitRequest;

  /// Where to look before there is a place: the user's own position.
  final LatLng? home;

  @override
  State<RideRouteMap> createState() => _RideRouteMapState();
}

class _RideRouteMapState extends State<RideRouteMap> {
  final MapScene _scene = MapScene();
  final MarkerIconFactory _icons = MarkerIconFactory();
  final MarkerImageCache _images = MarkerImageCache();
  MapboxMap? _map;

  /// The camera is only fitted once the style is up: before that the map has
  /// no size yet and the fit lands on the starting view.
  bool _styleReady = false;
  int _iconEpoch = 0;
  int? _fittedKey;

  int get _geometryKey => Object.hash(
    rideGeometryKey(widget.plan, widget.place),
    widget.visibleDriverIds == null
        ? null
        : Object.hashAllUnordered(widget.visibleDriverIds!),
  );

  @override
  void initState() {
    super.initState();
    _icons.addListener(_iconsChanged);
    _syncScene();
  }

  @override
  void didUpdateWidget(covariant RideRouteMap old) {
    super.didUpdateWidget(old);
    _syncScene();
    if (_geometryKey != _fittedKey || widget.fitRequest != old.fitRequest) {
      unawaited(_fit());
    }
  }

  @override
  void dispose() {
    _icons
      ..removeListener(_iconsChanged)
      ..dispose();
    _scene.dispose();
    super.dispose();
  }

  void _iconsChanged() {
    // The icon set was rebuilt: bitmaps rendered before it are stale.
    _iconEpoch++;
    _syncScene();
  }

  MarkerImage? _imageFor(String key, Future<MarkerImage> Function() build) {
    final cached = _images.get(key);
    if (cached != null) return cached;
    if (_images.begin(key)) {
      final epoch = _iconEpoch;
      unawaited(
        build()
            .then((image) {
              _images.end(key);
              if (!mounted || epoch != _iconEpoch) return;
              _images.put(key, image);
              _syncScene();
            })
            .catchError((_) {
              _images.end(key);
            }),
      );
    }
    return null;
  }

  void _syncScene() {
    final plan = widget.plan;
    final place = widget.place;
    final colors = widget.colors;
    final fade = widget.dimmed ? 0.45 : 1.0;
    final visible = widget.visibleDriverIds;
    final markers = <MapMarker>[];
    // The place gets its own pin, so it stands out before there is a plan.
    if (place != null) {
      final image = _imageFor(
        'stop:${AppPalette.arrival.toARGB32()}',
        () => _icons.endpointMarker(AppPalette.arrival),
      );
      if (image != null) {
        markers.add(
          MapMarker(
            id: 'place:${place.id}',
            position: place.center,
            image: image,
            layer: MapMarkerLayer.base,
            iconSize: 1.25,
          ),
        );
      }
    }
    if (plan != null && colors.isNotEmpty) {
      for (final dot in rideStops(plan)) {
        if (visible != null && !visible.contains(plan.cars[dot.car].driverId)) {
          continue;
        }
        final color = dot.type == RideStopType.destination
            ? AppPalette.arrival
            : colors[dot.car % colors.length];
        final image = _imageFor(
          'stop:${color.toARGB32()}',
          () => _icons.endpointMarker(color),
        );
        if (image == null) continue;
        markers.add(
          MapMarker(
            id: dot.id,
            position: dot.position,
            image: image,
            layer: MapMarkerLayer.base,
            iconSize: widget.dimmed ? 0.8 : 1,
          ),
        );
      }
    }
    final groups = <(String, String), List<RideMapPerson>>{};
    for (final person in widget.people) {
      final point = person.position;
      groups
          .putIfAbsent((
            point.latitude.toStringAsFixed(5),
            point.longitude.toStringAsFixed(5),
          ), () => [])
          .add(person);
    }
    for (final group in groups.values) {
      for (var index = 0; index < group.length; index++) {
        final person = group[index];
        final marker = MarkerPerson(id: person.id, name: person.name);
        final image = _imageFor(
          'avatar:$_iconEpoch:${person.id}:${person.name}:${person.color.toARGB32()}',
          () => _icons.rideAvatar(marker, person.color),
        );
        if (image == null) continue;
        markers.add(
          MapMarker(
            id: 'avatar:${person.id}',
            position: person.position,
            image: image,
            layer: MapMarkerLayer.person,
            iconOffset: Offset((index - (group.length - 1) / 2) * 28, 0),
          ),
        );
      }
    }
    _scene
      ..polylines = rideLines(
        plan,
        colors,
        opacity: fade,
        visibleDriverIds: visible,
      )
      ..checkpoints = [
        if (place != null)
          MapCheckpointOverlay(
            id: place.id,
            center: place.center,
            radiusMeters: place.radiusM.toDouble(),
            color: AppPalette.arrival,
          ),
      ]
      ..markers = markers
      ..markChanged();
  }

  Future<void> _fit() async {
    final map = _map;
    if (map == null || !_styleReady) return;
    final key = _geometryKey;
    final fitRequest = widget.fitRequest;
    final points = rideFitPoints(
      widget.plan,
      widget.place,
      visibleDriverIds: widget.visibleDriverIds,
    );
    if (points.isEmpty) return;
    _fittedKey = key;
    if (widget.plan != null) {
      points.addAll(widget.people.map((person) => person.position));
    }
    final pad = widget.fitPadding;
    final insets = MbxEdgeInsets(
      top: pad.top,
      left: pad.left,
      bottom: pad.bottom,
      right: pad.right,
    );
    if (points.length == 1) {
      // One point: centre it in the uncovered part at a street-level zoom.
      map.setCamera(
        CameraOptions(
          center: Point(
            coordinates: Position(
              points.first.longitude,
              points.first.latitude,
            ),
          ),
          padding: insets,
          zoom: 13,
        ),
      );
      return;
    }
    final camera = await map.cameraForCoordinatesPadding(
      [
        for (final point in points)
          Point(coordinates: Position(point.longitude, point.latitude)),
      ],
      CameraOptions(),
      insets,
      null,
      null,
    );
    if (!mounted ||
        _map != map ||
        _geometryKey != key ||
        widget.fitRequest != fitRequest) {
      return;
    }
    map.easeTo(camera, MapAnimationOptions(duration: 450));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (widget.tokenService == null && widget.devToken.isEmpty) {
      return ColoredBox(
        color: scheme.surfaceContainerHigh,
        child: Center(
          child: Text(
            'The map needs a connection to the server',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    final settings = context.watch<MapSettings?>();
    final center = rideFitPoints(
      widget.plan,
      widget.place,
      visibleDriverIds: widget.visibleDriverIds,
    ).firstOrNull;
    return MapboxTokenGate(
      service: widget.tokenService,
      devToken: widget.devToken,
      builder: (context, session) => MapboxMapWidget(
        key: ValueKey('ride-map-${session.generation}'),
        accessToken: session.token,
        initialCenter: center ?? widget.home ?? _fallbackCenter,
        initialZoom: center != null
            ? 11
            : widget.home != null
            ? 9
            : 5,
        style: settings?.defaultLayer ?? MapLayer.standard,
        lightPreset: resolveMapPreset(
          settings?.mapVariant ?? MapVariant.auto,
          DateTime.now(),
        ),
        scene: _scene,
        onLoadError: (_) => session.recover(),
        onMapCreated: (map) {
          _map = map;
          _styleReady = false;
        },
        onStyleLoaded: () {
          _styleReady = true;
          _fittedKey = null;
          unawaited(_fit());
        },
      ),
    );
  }
}
