import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart' hide Size;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/theme.dart';
import '../../core/navigation.dart';
import '../../core/segmented_control.dart';
import '../../core/palette.dart';
import '../../core/tokens.dart';
import '../../data/models/checkpoint.dart';
import '../../data/models/ride_plan.dart';
import '../../data/models/user_model.dart';
import '../../data/network/mapbox_token_service.dart';
import '../../data/network/mapbox_token_gate.dart';
import '../tracking/map_settings.dart';
import '../tracking/map_variant.dart';
import '../tracking/widgets/mapbox_map.dart';
import '../tracking/widgets/marker_icons.dart';
import '../tracking/widgets/tracking_map_layer.dart';
import '../../data/network/place_search_service.dart';
import '../../data/network/nominatim.dart';
import '../tracking/tracking_controller.dart';
import '../tracking/widgets/user_avatar.dart';
import 'ride_planner_controller.dart';
import 'ride_route_map.dart';
import 'travel_skeleton.dart';

/// Plans a group ride on the server: who drives, who rides with whom, in which
/// order everyone is picked up and dropped, going to a place or coming back
/// from it. The map fills the screen; a sheet over it holds the trip, the plan
/// and the people. The screen only shows [controller]'s state and sends the
/// user's choices to it.
class RidePlannerScreen extends StatefulWidget {
  const RidePlannerScreen({
    super.key,
    required this.controller,
    this.onClosed,
    this.tokenService,
    this.devToken = '',
    this.tracking,
    @visibleForTesting this.openUrl,
  });

  /// Owned by the screen: it is disposed with it.
  final RidePlannerController controller;

  /// Called once when the screen goes away (to close what the controller
  /// used).
  final VoidCallback? onClosed;

  /// Where the map gets its token; without it (and without [devToken]) the
  /// map area is a placeholder.
  final MapboxTokenService? tokenService;
  final String devToken;
  final TrackingController? tracking;
  final Future<bool> Function(Uri url)? openUrl;

  @override
  State<RidePlannerScreen> createState() => _RidePlannerScreenState();
}

/// The sheet's resting height, as a share of the screen.
const _sheetRest = 0.6;

class _RidePlannerScreenState extends State<RidePlannerScreen> {
  RidePlannerController get _c => widget.controller;

  final DraggableScrollableController _sheet = DraggableScrollableController();

  /// The sheet's height while it moves; read once it settles.
  double _sheetSize = _sheetRest;

  /// The height the map last fitted the routes above.
  double _fittedSheetSize = _sheetRest;
  int _fitRequest = 0;
  Timer? _settle;
  VoidCallback? _closeRideMap;

  @override
  void initState() {
    super.initState();
    _closeRideMap = widget.tracking?.openRideMap();
  }

  @override
  void didUpdateWidget(covariant RidePlannerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tracking != oldWidget.tracking) {
      _closeRideMap?.call();
      _closeRideMap = widget.tracking?.openRideMap();
    }
  }

  @override
  void dispose() {
    _settle?.cancel();
    _closeRideMap?.call();
    _sheet.dispose();
    _c.dispose();
    widget.onClosed?.call();
    super.dispose();
  }

  bool _sheetMoved(DraggableScrollableNotification notification) {
    _sheetSize = notification.extent;
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      // Past three quarters the map is mostly hidden: leave it be.
      if (_sheetSize > 0.75) return;
      if ((_sheetSize - _fittedSheetSize).abs() < 0.04) return;
      setState(() {
        _fittedSheetSize = _sheetSize;
        _fitRequest++;
      });
    });
    return false;
  }

  void _say(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  bool get _going => _c.direction == RideDirection.toPlace;

  String get _placeName => _c.place?.name ?? 'the place';

  String _checkpointLabel(Checkpoint checkpoint) => checkpoint.emoji.isEmpty
      ? checkpoint.name
      : '${checkpoint.emoji} ${checkpoint.name}';

  /// What a person's start or end reads as: their own choice, or what the
  /// planner does without one.
  String _locationLabel(RideMember member, {required bool origin}) {
    final choice = origin ? _c.effectiveOrigin(member) : member.destination;
    if (choice != null) {
      switch (choice.kind) {
        case RideLocationKind.live:
          return 'Live location';
        case RideLocationKind.home:
          final home = _c.homeOf(member.id);
          return home == null ? 'Home' : 'Home · ${home.name}';
        case RideLocationKind.place:
          return _placeName;
        case RideLocationKind.checkpoint:
          return _c.checkpointById(choice.checkpointId)?.name ?? 'A checkpoint';
        case RideLocationKind.custom:
          return choice.label ?? 'A pin';
      }
    }
    if ((_c.calendarRide || member.manualName != null) && origin == _going) {
      return member.manualName == null ? 'Home' : 'Choose a location';
    }
    if (origin) return _going ? 'Live location' : _placeName;
    return _going ? _placeName : 'Home';
  }

  // --- Sheets. ---

  Future<void> _pickPlace() async {
    final self = _c.self.lastLocation;
    final here = self == null ? null : LatLng(self.latitude, self.longitude);
    final homeId = _c.homeOf(_c.self.id)?.id;
    final picked = await showModalBottomSheet<Checkpoint>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => _SearchSheet<Checkpoint>(
        title: _going
            ? 'Where is everyone going?'
            : 'Where does the ride start?',
        items: _c.checkpoints,
        searchPlaces: true,
        initialQuery: _c.venueQuery ?? '',
        searchText: (checkpoint) => checkpoint.name,
        empty: 'Search for a place or address.',
        itemBuilder: (context, checkpoint) {
          final scheme = Theme.of(context).colorScheme;
          final selected = checkpoint.id == _c.place?.id;
          final distance = here == null
              ? null
              : const Distance().as(LengthUnit.Meter, here, checkpoint.center);
          return ListTile(
            key: Key('place-option-${checkpoint.id}'),
            selected: selected,
            leading: _IconDisc(
              icon: checkpoint.id == homeId
                  ? Icons.home_rounded
                  : Icons.place_rounded,
              color: selected ? AppPalette.black : scheme.onSurfaceVariant,
              background: selected
                  ? scheme.primaryAction
                  : scheme.surfaceContainerHighest,
              child: checkpoint.emoji.isEmpty || checkpoint.id == homeId
                  ? null
                  : Text(
                      checkpoint.emoji,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
            ),
            title: Text(checkpoint.name),
            subtitle: checkpoint.id == homeId ? const Text('Your home') : null,
            trailing: selected
                ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                : distance == null
                ? null
                : Text(
                    _distance(distance.round()),
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
            onTap: () => Navigator.of(context).pop(checkpoint),
          );
        },
      ),
    );
    if (picked != null) _c.setPlace(picked);
  }

  /// Lets the user choose where [member] starts or ends.
  Future<void> _pickLocation(RideMember member, {required bool origin}) async {
    const noChoice = Object();
    final current = origin ? member.origin : member.destination;
    final home = _c.homeOf(member.id);
    final picked = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final scheme = theme.colorScheme;

        Widget option({
          required String key,
          required IconData icon,
          required String title,
          String? subtitle,
          String? emoji,
          required bool selected,
          required Object? value,
          bool enabled = true,
        }) => ListTile(
          key: Key(key),
          enabled: enabled,
          selected: selected,
          leading: _IconDisc(
            icon: icon,
            color: selected ? AppPalette.black : scheme.onSurfaceVariant,
            background: selected
                ? scheme.primaryAction
                : scheme.surfaceContainerHighest,
            child: emoji == null || emoji.isEmpty
                ? null
                : Text(emoji, style: theme.textTheme.titleMedium),
          ),
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
          trailing: selected
              ? Icon(Icons.check_circle_rounded, color: scheme.primary)
              : null,
          onTap: () => Navigator.of(sheetContext).pop(value),
        );

        return _SearchSheet<Checkpoint>(
          title: origin
              ? 'Pick up ${_c.objectOf(member.id)} from'
              : 'Drop ${_c.objectOf(member.id)} at',
          searchPlaces: true,
          searchResult: (result) => RideLocation.custom(
            latitude: result.point.latitude,
            longitude: result.point.longitude,
            label: result.label.substring(0, result.label.length.clamp(0, 80)),
          ),
          header: [
            if (member.manualName == null)
              option(
                key: 'location-option-default',
                icon: Icons.auto_awesome_rounded,
                title: 'Automatic',
                subtitle: origin
                    ? (_going
                          ? (_c.calendarRide
                                ? 'Their home'
                                : 'Their live location')
                          : 'Where the ride starts')
                    : (_going ? 'Where the ride ends' : 'Their home'),
                selected: current == null,
                value: noChoice,
              ),
            if (member.manualName == null &&
                origin &&
                _going &&
                !_c.calendarRide)
              option(
                key: 'location-option-live',
                icon: Icons.my_location_rounded,
                title: 'Live location',
                subtitle: member.user.sharesWithMe ? null : 'Hidden from you',
                enabled: member.user.sharesWithMe,
                selected: current?.kind == RideLocationKind.live,
                value: const RideLocation.live(),
              ),
            if (member.manualName == null)
              option(
                key: 'location-option-home',
                icon: Icons.home_rounded,
                title: 'Home',
                subtitle: home == null
                    ? 'No home checkpoint chosen'
                    : home.name,
                enabled: home != null,
                selected: current?.kind == RideLocationKind.home,
                value: const RideLocation.home(),
              ),
            if (!_c.calendarRide)
              option(
                key: 'location-option-place',
                icon: Icons.flag_rounded,
                title: _placeName,
                subtitle: "The trip's place",
                selected: current?.kind == RideLocationKind.place,
                value: const RideLocation.place(),
              ),
          ],
          sectionTitle: 'Checkpoints',
          items: _c.checkpoints,
          searchText: (checkpoint) => checkpoint.name,
          itemBuilder: (context, checkpoint) => option(
            key: 'location-option-${checkpoint.id}',
            icon: Icons.pin_drop_outlined,
            title: checkpoint.name,
            emoji: checkpoint.emoji,
            selected:
                current?.kind == RideLocationKind.checkpoint &&
                current?.checkpointId == checkpoint.id,
            value: RideLocation.checkpoint(checkpoint.id),
          ),
        );
      },
    );
    if (picked == null) return;
    final location = identical(picked, noChoice)
        ? null
        : picked as RideLocation;
    if (origin) {
      _c.setOrigin(member.id, location);
    } else {
      _c.setDestination(member.id, location);
    }
  }

  Future<void> _showAddSheet() async {
    final picked = await showModalBottomSheet<List<(UserProfile, bool)>>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _AddPeopleSheet(
        candidates: _c.candidates,
        controller: _c,
        tokenService: widget.tokenService,
        devToken: widget.devToken,
      ),
    );
    if (picked != null && picked.isNotEmpty) _c.addMembers(picked);
  }

  Future<void> _showPerson(RideMember member) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => ListenableBuilder(
        listenable: _c,
        builder: (context, _) {
          final current = _c.members.where((m) => m.id == member.id);
          if (current.isEmpty) return const SizedBox.shrink();
          return _PersonSheet(
            member: current.first,
            pinnedDriverId: _c.effectiveDriverId(current.first),
            name: _c.nameOf(member.id),
            status: _statusOf(current.first),
            drivers: [
              for (final driver in _c.drivers)
                if (driver.id != member.id) driver,
            ],
            carOf: _carOf,
            from: _locationLabel(current.first, origin: true),
            to: _locationLabel(current.first, origin: false),
            onRole: (driver) => _c.setDriver(member.id, driver),
            onSeats: (seats) => _c.setSeats(member.id, seats),
            onCar: (driverId) => _c.pinCar(member.id, driverId),
            onPickFrom: !_c.calendarRide || _going
                ? () => _pickLocation(current.first, origin: true)
                : null,
            onPickTo: !_c.calendarRide || !_going
                ? () => _pickLocation(current.first, origin: false)
                : null,
            onDriverRequired: current.first.isDriver && !_c.allCarsAlwaysNeeded
                ? (required) => _c.setDriverRequired(member.id, required)
                : null,
            driverRequired: current.first.driverRequired ?? !_going,
            onRemove: () {
              Navigator.of(sheetContext).pop();
              _c.removeMember(member.id);
            },
          );
        },
      ),
    );
  }

  Future<void> _pickTime() async {
    final now = DateTime.now();
    final current = _c.departAt?.toLocal() ?? now;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
      helpText: 'Leave at',
    );
    if (picked == null) return;
    var time = DateTime(
      now.year,
      now.month,
      now.day,
      picked.hour,
      picked.minute,
    );
    // A time that has already passed today means tomorrow.
    if (time.isBefore(now.subtract(const Duration(minutes: 1)))) {
      time = time.add(const Duration(days: 1));
    }
    _c.setDepartAt(time);
  }

  Future<void> _openMaps(RideCar car) async {
    final url = Uri.parse(car.googleMapsUrl);
    var opened = false;
    try {
      opened = await (widget.openUrl ?? _launch)(url);
    } catch (_) {}
    if (!opened && mounted) _say('Could not open the maps app.');
  }

  static Future<bool> _launch(Uri url) =>
      launchUrl(url, mode: LaunchMode.externalApplication);

  Future<void> _copyLink(RideCar car) async {
    await Clipboard.setData(ClipboardData(text: car.googleMapsUrl));
    if (mounted) _say('Link copied.');
  }

  void _fixIssue(RideMember member, RideIssue issue) {
    if (issue.refresh) {
      if (!_c.loading) unawaited(_c.refreshPositions());
      return;
    }
    final origin = issue.fixOrigin;
    if (origin == null) return;
    unawaited(_pickLocation(member, origin: origin));
  }

  /// One line on what [member] does in the plan (or will do).
  String _statusOf(RideMember member) {
    final plan = _c.plan;
    final car = _c.carIndexOf(member.id);
    if (member.isDriver) {
      if (plan != null && car != null) {
        final ride = plan.cars[car];
        if (ride.driverId == member.id) {
          final riders = ride.seatsUsed;
          return riders == 0
              ? 'Drives alone'
              : 'Drives ${_plural(riders, 'rider', 'riders')}';
        }
        return 'Rides with ${_c.objectOf(ride.driverId)}: car not needed';
      }
      return 'Driver';
    }
    final pinned = _c.effectiveDriverId(member);
    if (plan != null && car != null) {
      return '${pinned == null ? 'In' : 'Always in'} '
          '${_carOf(plan.cars[car].driverId)}';
    }
    if (pinned != null) return 'Always in ${_carOf(pinned)}';
    return 'Passenger';
  }

  /// "your car" or "Bob's car".
  String _carOf(String driverId) =>
      driverId == _c.self.id ? 'your car' : "${_c.nameOf(driverId)}'s car";

  /// Where [member] starts or ends when it is not the direction's default,
  /// as a short line; null when everything is automatic.
  String? _routeNote(RideMember member) {
    final parts = <String>[];
    final origin = _c.effectiveOrigin(member);
    if (origin != null) {
      parts.add('From ${_locationLabel(member, origin: true)}');
    }
    if (member.destination != null) {
      parts.add('To ${_locationLabel(member, origin: false)}');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  final _hiddenRoutes = <String>{};
  String? _soloRoute;

  Set<String>? _visibleRoutes(RidePlan? plan) {
    if (plan == null) return null;
    final drivers = plan.cars.map((car) => car.driverId).toSet();
    final solo = _soloRoute;
    if (solo != null && drivers.contains(solo)) return {solo};
    final shown = drivers.difference(_hiddenRoutes);
    return shown.length == drivers.length ? null : shown;
  }

  void _toggleRoute(RidePlan plan, String id) {
    final visible = _visibleRoutes(plan);
    setState(() {
      _soloRoute = null;
      _hiddenRoutes
        ..clear()
        ..addAll([
          for (final car in plan.cars)
            if (visible != null && !visible.contains(car.driverId))
              car.driverId,
        ]);
      if (!_hiddenRoutes.remove(id)) _hiddenRoutes.add(id);
    });
  }

  List<RideMapPerson> _mapPeople(
    List<Color> colors,
    Color unassignedColor,
    Set<String>? visible,
  ) {
    final tracking = widget.tracking;
    final roster = {
      if (tracking != null) tracking.selfProfile.id: tracking.selfProfile,
      for (final peer in tracking?.peers ?? const <UserProfile>[])
        peer.id: peer,
    };
    final cars = _c.plan?.cars;
    final people = <RideMapPerson>[];
    for (final member in _c.members) {
      final profile = tracking == null ? member.user : roster[member.id];
      final fix = profile?.sharesWithMe == true ? profile?.lastLocation : null;
      final live = fix == null ? null : LatLng(fix.latitude, fix.longitude);
      final home = _c.homeOf(member.id);
      final car = _c.carIndexOf(member.id);
      if (visible != null &&
          (car == null || !visible.contains(cars?[car].driverId))) {
        continue;
      }
      final start = car == null
          ? null
          : cars?[car].stops
                .where(
                  (stop) =>
                      stop.userId == member.id &&
                      (stop.type == RideStopType.start ||
                          stop.type == RideStopType.pickup) &&
                      (stop.source != RideSource.live ||
                          profile?.sharesWithMe != false),
                )
                .firstOrNull;
      final position =
          live != null &&
              home != null &&
              const Distance().as(LengthUnit.Meter, live, home.center) <=
                  home.radiusM
          ? home.center
          : live ?? start?.position;
      if (position == null) continue;
      people.add((
        id: member.id,
        name: member.name,
        position: position,
        color: car == null ? unassignedColor : colors[car % colors.length],
      ));
    }
    return people;
  }

  // --- Layout. ---

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final topInset = MediaQuery.paddingOf(context).top;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: ListenableBuilder(
        listenable: Listenable.merge([_c, widget.tracking]),
        builder: (context, _) => LayoutBuilder(
          builder: (context, constraints) {
            final height = constraints.maxHeight;
            const topBar = 64.0;
            final maxSize = ((height - topInset - topBar) / height).clamp(
              _sheetRest,
              1.0,
            );
            final minSize = (190 / height).clamp(0.1, _sheetRest - 0.05);
            final colors = rideCarColors(scheme);
            final visible = _visibleRoutes(_c.plan);
            return Stack(
              children: [
                Positioned.fill(
                  child: RideRouteMap(
                    plan: _c.plan,
                    place: _c.place,
                    colors: colors,
                    people: _mapPeople(colors, scheme.outline, visible),
                    visibleDriverIds: visible,
                    dimmed: _c.loading,
                    tokenService: widget.tokenService,
                    devToken: widget.devToken,
                    fitRequest: _fitRequest,
                    home: switch (_c.self.lastLocation) {
                      final point? => LatLng(point.latitude, point.longitude),
                      null => null,
                    },
                    fitPadding: EdgeInsets.fromLTRB(
                      48,
                      topInset + topBar + 16,
                      48,
                      (height * _fittedSheetSize).clamp(0, height * 0.7) + 24,
                    ),
                  ),
                ),
                Positioned(
                  top: topInset + 8,
                  left: 12,
                  right: 12,
                  child: _TopBar(
                    onBack: () => Navigator.of(context).maybePop(),
                    title: _c.eventTitle ?? 'Group Ride Planner',
                  ),
                ),
                NotificationListener<DraggableScrollableNotification>(
                  onNotification: _sheetMoved,
                  child: DraggableScrollableSheet(
                    controller: _sheet,
                    initialChildSize: _sheetRest,
                    minChildSize: minSize,
                    maxChildSize: maxSize,
                    snap: true,
                    snapSizes: [if (maxSize > _sheetRest) _sheetRest],
                    builder: (context, scroll) => Material(
                      color: scheme.surfaceContainerLow,
                      elevation: 2,
                      shadowColor: AppPalette.black,
                      shape: const RoundedRectangleBorder(
                        borderRadius: AppShape.sheetTop,
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: ListView(
                        controller: scroll,
                        padding: EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          24 + MediaQuery.paddingOf(context).bottom,
                        ),
                        children: [
                          const _Grabber(),
                          _buildTrip(context),
                          const SizedBox(height: 20),
                          ..._buildResult(context, colors),
                          const SizedBox(height: 24),
                          _buildPeople(context, colors),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildTrip(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final place = _c.place;
    final depart = _c.departAt?.toLocal();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_c.calendarRide) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Ignore previous plan'),
            value: _c.ignorePreviousPlan,
            onChanged: _c.setIgnorePreviousPlan,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('All cars always needed'),
            value: _c.allCarsAlwaysNeeded,
            onChanged: _c.setAllCarsAlwaysNeeded,
          ),
        ] else
          AppSegmentedControl(
            options: const [
              SegmentOption(
                key: Key('direction-to'),
                value: RideDirection.toPlace,
                icon: Icons.near_me_rounded,
                label: 'Going there',
              ),
              SegmentOption(
                key: Key('direction-from'),
                value: RideDirection.fromPlace,
                icon: Icons.home_rounded,
                label: 'Heading home',
              ),
            ],
            selected: _c.direction,
            onSelected: _c.setDirection,
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Avoid highways'),
          value: _c.avoidHighways,
          onChanged: _c.setAvoidHighways,
        ),
        const SizedBox(height: 12),
        Material(
          color: scheme.surfaceContainerHigh,
          borderRadius: AppShape.lg,
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              InkWell(
                key: const Key('place-card'),
                onTap: _pickPlace,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                  child: Row(
                    children: [
                      _IconDisc(
                        icon: Icons.flag_rounded,
                        color: AppPalette.white,
                        background: place == null
                            ? scheme.outline
                            : AppPalette.arrival,
                        size: 40,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _going ? 'Going to' : 'Leaving from',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              place == null
                                  ? 'Choose a place'
                                  : _checkpointLabel(place),
                              key: const Key('place-name'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: place == null ? scheme.primary : null,
                              ),
                            ),
                            Text(
                              _going
                                  ? (_c.calendarRide
                                        ? 'Pickup defaults to home'
                                        : 'Everyone is picked up where they are')
                                  : 'Everyone is dropped at their own home',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, indent: 66, color: scheme.outlineVariant),
              InkWell(
                key: const Key('depart-pill'),
                onTap: _pickTime,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 40,
                        child: Icon(
                          Icons.schedule_rounded,
                          size: 22,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          depart == null
                              ? 'Leave now'
                              : 'Leave ${_dayClock(depart)}',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (depart != null)
                        IconButton(
                          key: const Key('depart-clear'),
                          tooltip: 'Leave now',
                          icon: const Icon(Icons.close_rounded, size: 20),
                          onPressed: () => _c.setDepartAt(null),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          child: Text(
                            'Change',
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: scheme.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _buildResult(BuildContext context, List<Color> colors) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (_c.aboveLimits) {
      return [_Banner(icon: Icons.group_outlined, text: _c.missing!)];
    }
    if (_c.missing != null) {
      final nobodyDrives = _c.members.length >= 2 && _c.drivers.isEmpty;
      return [
        _Checklist(
          key: const Key('plan-missing'),
          steps: [
            _Step(
              key: const Key('step-place'),
              label: _going
                  ? 'Choose where you are going'
                  : 'Choose where you start',
              done: _c.place != null,
              onTap: _pickPlace,
            ),
            _Step(
              key: const Key('step-people'),
              label: "Add who's coming",
              done: _c.members.length >= 2,
              onTap: _showAddSheet,
            ),
            _Step(
              key: const Key('step-driver'),
              label: 'Someone has to drive',
              done: _c.drivers.isNotEmpty,
              onTap: nobodyDrives ? () => _showPerson(_c.members.first) : null,
            ),
          ],
        ),
      ];
    }

    final out = <Widget>[];
    // People whose start or end has to be chosen before there is a plan:
    // the plan waits for them, and their rows say why.
    final stuck = [
      for (final member in _c.members)
        if (_c.issueFor(member.id) case final issue? when issue.blocking)
          (member, issue),
    ];
    if (stuck.isNotEmpty) {
      final (first, issue) = stuck.first;
      final pickups = stuck.every((entry) => entry.$2.fixOrigin == true);
      final drops = stuck.every((entry) => entry.$2.fixOrigin == false);
      final names = _names(stuck.map((entry) => _c.objectOf(entry.$1.id)));
      out.add(
        _Banner(
          key: const Key('plan-blocked'),
          icon: Icons.person_pin_circle_outlined,
          tone: _BannerTone.error,
          text: pickups
              ? 'Choose where to pick up $names to see the plan.'
              : drops
              ? 'Choose where to drop $names to see the plan.'
              : 'Choose where $names start and end to see the plan.',
          actionKey: Key('blocker-fix-${first.id}'),
          action: 'Choose',
          onAction: () => _fixIssue(first, issue),
        ),
      );
      return out;
    }

    final plan = _c.plan;
    final error = _c.error;
    if (error != null) {
      out.add(
        _Banner(
          key: const Key('plan-error'),
          icon: Icons.error_outline_rounded,
          tone: _BannerTone.error,
          text: _c.describeError(error),
          actionKey: const Key('retry-plan'),
          action: 'Try again',
          onAction: _c.loading ? null : _c.retry,
        ),
      );
    }
    if (plan == null) {
      if (_c.loading) {
        out.add(const _PlanLoading(key: Key('plan-loading')));
      }
      return out;
    }

    final finish = _c.finishAt;
    final summary = StringBuffer(_plural(plan.cars.length, 'car', 'cars'))
      ..write(' · ${_duration(plan.totalDurationS)} of driving');
    out.add(
      AnimatedOpacity(
        duration: AppMotion.of(context, AppMotion.medium),
        opacity: _c.loading ? 0.55 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _going ? 'Everyone arrives by' : 'Everyone is home by',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        finish == null ? '–' : _clock(finish),
                        key: const Key('plan-finish'),
                        style: theme.textTheme.displaySmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          height: 1.1,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 6, left: 12),
                    child: Text(
                      summary.toString(),
                      key: const Key('plan-summary'),
                      textAlign: TextAlign.end,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            SizedBox(
              height: 14,
              child: _c.loading
                  ? const Align(
                      alignment: Alignment.center,
                      child: LinearProgressIndicator(
                        key: Key('plan-refreshing'),
                        minHeight: 3,
                      ),
                    )
                  : null,
            ),
            if (_c.drivers.length >= 2) ...[
              AppSegmentedControl(
                dense: true,
                options: const [
                  SegmentOption(
                    key: Key('mode-fastest'),
                    value: RideMode.fastestTotal,
                    icon: Icons.bolt_rounded,
                    label: 'Least driving',
                  ),
                  SegmentOption(
                    key: Key('mode-balanced'),
                    value: RideMode.balancedDetours,
                    icon: Icons.balance_rounded,
                    label: 'Fair detours',
                  ),
                ],
                selected: _c.mode,
                onSelected: _c.setMode,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 14),
                child: Text(
                  _c.mode == RideMode.fastestTotal
                      ? 'The shortest total time behind the wheel.'
                      : 'No driver gets stuck with a much longer ride. '
                            'Longest: ${_duration(plan.longestDurationS)}.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            if (_c.assignmentChanges case final changes?) ...[
              Text('Changes from Calendar', style: theme.textTheme.titleSmall),
              if (changes.isEmpty) const Text('No assignment changes'),
              for (final change in changes)
                Semantics(
                  label: "${change.added ? 'Added' : 'Removed'} ${change.text}",
                  excludeSemantics: true,
                  child: Text(
                    "${change.added ? '+' : '−'} ${change.text}",
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: change.added
                          ? (theme.brightness == Brightness.dark
                                ? AppPalette.rideAdditionOnDark
                                : AppPalette.rideAdditionOnLight)
                          : scheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
            ],
            if (plan.cars.isNotEmpty) ...[
              _RouteVisibility(
                cars: plan.cars,
                colors: colors,
                visible: _visibleRoutes(plan),
                solo: _soloRoute,
                nameOf: _c.nameOf,
                onToggle: (id) => _toggleRoute(plan, id),
                onSolo: (id) =>
                    setState(() => _soloRoute = _soloRoute == id ? null : id),
                onShowAll: () => setState(() {
                  _soloRoute = null;
                  _hiddenRoutes.clear();
                }),
              ),
              const SizedBox(height: 12),
            ],
            for (var i = 0; i < plan.cars.length; i++) ...[
              _CarCard(
                car: plan.cars[i],
                color: colors[i % colors.length],
                title: '${_c.possessiveOf(plan.cars[i].driverId)} car',
                nameOf: _c.nameOf,
                objectOf: _c.objectOf,
                onOpenMaps: () => _openMaps(plan.cars[i]),
                onCopy: () => _copyLink(plan.cars[i]),
              ),
              const SizedBox(height: 12),
            ],
            for (final idle in _c.idleDrivers)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _InfoLine(
                  key: Key('idle-${idle.id}'),
                  icon: Icons.no_crash_outlined,
                  text: idle.id == _c.self.id
                      ? 'Your car is not needed: you ride along.'
                      : "${_c.possessiveOf(idle.id)} car is not needed: "
                            '${_c.nameOf(idle.id)} rides along.',
                ),
              ),
            if (_staleNames(plan) case final names?)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _Banner(
                  key: const Key('warning-stale_gps_location'),
                  icon: Icons.history_rounded,
                  text: 'Old position for $names: the times may be off.',
                  actionKey: const Key('refresh-positions'),
                  action: 'Refresh',
                  onAction: _c.loading ? null : _c.refreshPositions,
                ),
              ),
            for (final warning in plan.warnings)
              if (warning.code != 'unroutable_location' &&
                  warning.code != 'stale_gps_location')
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _Banner(
                    key: Key('warning-${warning.code}'),
                    icon: Icons.info_outline_rounded,
                    text: _c.describeWarning(warning),
                  ),
                ),
          ],
        ),
      ),
    );
    return out;
  }

  /// Who the plan uses an old position for, as "Bob and Cy"; null if nobody.
  String? _staleNames(RidePlan plan) {
    final ids = [
      for (final warning in plan.warnings)
        if (warning.code == 'stale_gps_location') warning.userId,
    ];
    if (ids.isEmpty) return null;
    if (ids.contains(null)) return 'someone';
    return _names({for (final id in ids) _c.objectOf(id!)});
  }

  Widget _buildPeople(BuildContext context, List<Color> colors) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final ordered = [..._c.drivers, ..._c.passengers];
    final seats = _c.passengerSeats;
    final riders = _c.riders;
    final short = _c.drivers.isNotEmpty && riders > seats;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "Who's coming",
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    _c.drivers.isEmpty
                        ? _plural(_c.members.length, 'person', 'people')
                        : '${_plural(_c.drivers.length, 'car', 'cars')} · '
                              '$seats free ${seats == 1 ? 'seat' : 'seats'} · '
                              '${_plural(riders, 'rider', 'riders')}',
                    key: const Key('squad-summary'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: short ? scheme.error : scheme.onSurfaceVariant,
                      fontWeight: short ? FontWeight.w600 : null,
                    ),
                  ),
                ],
              ),
            ),
            FilledButton.icon(
              key: const Key('add-person'),
              onPressed: _c.members.length >= kMaxRidePeople
                  ? null
                  : _showAddSheet,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 40),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                shape: const StadiumBorder(),
              ),
              icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
              label: const Text('Add'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Material(
          color: scheme.surfaceContainerHigh,
          borderRadius: AppShape.lg,
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < ordered.length; i++) ...[
                if (i > 0)
                  Divider(height: 1, indent: 68, color: scheme.outlineVariant),
                _PersonRow(
                  member: ordered[i],
                  name: _c.nameOf(ordered[i].id),
                  status: _statusOf(ordered[i]),
                  note: _routeNote(ordered[i]),
                  issue: _c.issueFor(ordered[i].id),
                  carColor: switch (_c.carIndexOf(ordered[i].id)) {
                    final int car => colors[car % colors.length],
                    null => null,
                  },
                  onTap: () => _showPerson(ordered[i]),
                  onSeats: (seats) => _c.setSeats(ordered[i].id, seats),
                  onFix: (issue) => _fixIssue(ordered[i], issue),
                ),
              ],
            ],
          ),
        ),
        if (_c.candidates.isNotEmpty && _c.members.length < 2) ...[
          const SizedBox(height: 10),
          Text(
            'Tap someone to change their role, seats or where they are '
            'picked up.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// One colour per car: the route on the map, the card and the people in it.
/// The same palette as the web planner, with one colour per supported car.
List<Color> rideCarColors(ColorScheme scheme) => [
  scheme.primary,
  AppPalette.paused,
  AppPalette.online,
  AppPalette.arrival,
  AppPalette.beam,
  AppPalette.ridePink,
];

String _capitalized(String text) =>
    text.isEmpty ? text : '${text[0].toUpperCase()}${text.substring(1)}';

String _plural(int count, String one, String many) =>
    '$count ${count == 1 ? one : many}';

String _names(Iterable<String> names) {
  final list = names.toList();
  if (list.length <= 1) return list.join();
  return '${list.sublist(0, list.length - 1).join(', ')} and ${list.last}';
}

String _clock(DateTime time) {
  final local = time.toLocal();
  return '${local.hour}:${local.minute.toString().padLeft(2, '0')}';
}

/// A clock time, with "tomorrow" when it is not today.
String _dayClock(DateTime time) {
  final now = DateTime.now();
  final local = time.toLocal();
  final today =
      local.year == now.year &&
      local.month == now.month &&
      local.day == now.day;
  return today ? 'at ${_clock(local)}' : 'tomorrow at ${_clock(local)}';
}

String _duration(int seconds) {
  final minutes = (seconds / 60).round();
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} h ${(minutes % 60).toString().padLeft(2, '0')} min';
}

String _distance(int meters) => meters < 1000
    ? '$meters m'
    : '${(meters / 1000).toStringAsFixed(meters < 100000 ? 1 : 0)} km';

// --- Pieces. ---

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onBack, required this.title});

  final VoidCallback onBack;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Material(
          color: scheme.surfaceContainerHigh,
          shape: const CircleBorder(),
          elevation: 2,
          shadowColor: AppPalette.black,
          child: IconButton(
            tooltip: 'Back',
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back_rounded),
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Material(
            color: scheme.surfaceContainerHigh,
            borderRadius: AppShape.full,
            elevation: 2,
            shadowColor: AppPalette.black,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.directions_car_filled_rounded,
                    size: 18,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Grabber extends StatelessWidget {
  const _Grabber();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        margin: const EdgeInsets.only(top: 10, bottom: 14),
        width: 36,
        height: 4,
        decoration: BoxDecoration(
          color: Theme.of(
            context,
          ).colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
          borderRadius: AppShape.full,
        ),
      ),
    );
  }
}

/// An icon (or [child]) on a round tinted disc.
class _IconDisc extends StatelessWidget {
  const _IconDisc({
    required this.icon,
    required this.color,
    required this.background,
    this.size = 36,
    this.child,
  });

  final IconData icon;
  final Color color;
  final Color background;
  final double size;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: background, shape: BoxShape.circle),
      child: child ?? Icon(icon, size: size * 0.55, color: color),
    );
  }
}

class _Step {
  const _Step({
    required this.key,
    required this.label,
    required this.done,
    this.onTap,
  });
  final Key key;
  final String label;
  final bool done;
  final VoidCallback? onTap;
}

/// What is left before there is a plan, ticked off as it gets done; the
/// first open step is the one to tap.
class _Checklist extends StatelessWidget {
  const _Checklist({super.key, required this.steps});

  final List<_Step> steps;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final next = steps.indexWhere((step) => !step.done);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.45),
        borderRadius: AppShape.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Plan the ride in three steps',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          for (var i = 0; i < steps.length; i++)
            InkWell(
              key: steps[i].key,
              borderRadius: AppShape.md,
              onTap: steps[i].done ? null : steps[i].onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    AnimatedSwitcher(
                      duration: AppMotion.of(context, AppMotion.medium),
                      child: steps[i].done
                          ? Icon(
                              Icons.check_circle_rounded,
                              key: const ValueKey('done'),
                              color: scheme.primary,
                              size: 24,
                            )
                          : Container(
                              key: const ValueKey('open'),
                              width: 24,
                              height: 24,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: i == next
                                      ? scheme.primary
                                      : scheme.outline,
                                  width: 2,
                                ),
                              ),
                              child: Text(
                                '${i + 1}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color: i == next
                                      ? scheme.primary
                                      : scheme.outline,
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        steps[i].label,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: i == next ? FontWeight.w700 : null,
                          color: steps[i].done
                              ? scheme.onSurfaceVariant
                              : scheme.onSurface,
                        ),
                      ),
                    ),
                    if (i == next && steps[i].onTap != null)
                      Icon(Icons.chevron_right_rounded, color: scheme.primary),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PlanLoading extends StatelessWidget {
  const _PlanLoading({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Planning rides',
    liveRegion: true,
    child: const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TravelSkeletonBlock(width: 132, height: 14),
        SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TravelSkeletonBlock(width: 90, height: 34),
            TravelSkeletonBlock(width: 96, height: 14),
          ],
        ),
        SizedBox(height: 14),
        Card(
          shape: RoundedRectangleBorder(borderRadius: AppShape.lg),
          child: Padding(
            padding: EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    TravelSkeletonBlock(width: 36, height: 36),
                    SizedBox(width: 12),
                    Flexible(
                      child: TravelSkeletonBlock(width: 112, height: 16),
                    ),
                  ],
                ),
                SizedBox(height: 14),
                TravelSkeletonBlock(width: 142, height: 12),
                SizedBox(height: 10),
                TravelSkeletonBlock(width: 114, height: 12),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

enum _BannerTone { info, error }

/// A tinted line with an optional text action.
class _Banner extends StatelessWidget {
  const _Banner({
    super.key,
    required this.icon,
    required this.text,
    this.tone = _BannerTone.info,
    this.action,
    this.actionKey,
    this.onAction,
  });

  final IconData icon;
  final String text;
  final _BannerTone tone;
  final String? action;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final error = tone == _BannerTone.error;
    final foreground = error
        ? scheme.onErrorContainer
        : scheme.onSecondaryContainer;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        color: error ? scheme.errorContainer : scheme.secondaryContainer,
        borderRadius: AppShape.lg,
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: foreground),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(color: foreground),
            ),
          ),
          if (action != null)
            TextButton(
              key: actionKey,
              onPressed: onAction,
              style: TextButton.styleFrom(foregroundColor: foreground),
              child: Text(
                action!,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
        ],
      ),
    );
  }
}

class _InfoLine extends StatelessWidget {
  const _InfoLine({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// − n + for a driver's free seats.
class _SeatStepper extends StatelessWidget {
  const _SeatStepper({
    required this.id,
    required this.seats,
    required this.onSeats,
    this.keyPrefix = '',
    this.large = false,
  });

  final String id;
  final int seats;
  final ValueChanged<int> onSeats;
  final String keyPrefix;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final button = large ? 40.0 : 32.0;
    Widget step(String key, IconData icon, String tooltip, VoidCallback? tap) =>
        IconButton(
          key: Key('$keyPrefix$key-$id'),
          onPressed: tap,
          tooltip: tooltip,
          icon: Icon(icon, size: large ? 20 : 16),
          padding: EdgeInsets.zero,
          constraints: BoxConstraints.tightFor(width: button, height: button),
          style: IconButton.styleFrom(
            backgroundColor: scheme.onSurface.withValues(alpha: 0.08),
            foregroundColor: scheme.onSurface,
            disabledBackgroundColor: AppPalette.transparent,
            shape: const CircleBorder(),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: AppShape.full,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          step(
            'seats-minus',
            Icons.remove_rounded,
            'Fewer seats',
            seats > 1 ? () => onSeats(seats - 1) : null,
          ),
          SizedBox(
            width: large ? 72 : 44,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.event_seat_rounded,
                  size: large ? 18 : 14,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 3),
                Text(
                  '$seats',
                  key: Key('${keyPrefix}seats-value-$id'),
                  style:
                      (large
                              ? theme.textTheme.titleMedium
                              : theme.textTheme.labelLarge)
                          ?.copyWith(
                            fontWeight: FontWeight.w800,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                ),
              ],
            ),
          ),
          step(
            'seats-plus',
            Icons.add_rounded,
            'More seats',
            seats < kMaxPassengerSeats ? () => onSeats(seats + 1) : null,
          ),
        ],
      ),
    );
  }
}

/// An avatar with a small car badge for drivers and a ring in the colour of
/// the car they are in.
class _PersonAvatar extends StatelessWidget {
  const _PersonAvatar({
    required this.member,
    required this.color,
    this.size = 44,
  });

  final RideMember member;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final badge = size * 0.42;
    return SizedBox(
      width: size + 2,
      height: size + 2,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          UserAvatar(
            userId: member.id,
            name: member.name,
            size: size,
            ringColor: color,
            ringWidth: color == null ? 0 : 2.5,
          ),
          if (member.isDriver)
            Positioned(
              right: -2,
              bottom: -2,
              child: Container(
                width: badge,
                height: badge,
                decoration: BoxDecoration(
                  color: color ?? scheme.primary,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: scheme.surfaceContainerHigh,
                    width: 2,
                  ),
                ),
                child: Icon(
                  Icons.directions_car_filled_rounded,
                  size: badge * 0.58,
                  color: AppPalette.white,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({
    required this.member,
    required this.name,
    required this.status,
    required this.note,
    required this.issue,
    required this.carColor,
    required this.onTap,
    required this.onSeats,
    required this.onFix,
  });

  final RideMember member;
  final String name;
  final String status;
  final String? note;
  final RideIssue? issue;
  final Color? carColor;
  final VoidCallback onTap;
  final ValueChanged<int> onSeats;
  final ValueChanged<RideIssue> onFix;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final issue = this.issue;
    return InkWell(
      key: Key('member-${member.id}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _PersonAvatar(member: member, color: carColor),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (note != null)
                        Text(
                          note!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                if (member.isDriver)
                  _SeatStepper(
                    id: member.id,
                    seats: member.passengerSeats,
                    onSeats: onSeats,
                  )
                else
                  Icon(
                    Icons.chevron_right_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
            if (issue != null)
              Padding(
                padding: const EdgeInsets.only(left: 58, top: 6),
                child: _IssueChip(
                  key: Key('issue-${member.id}'),
                  issue: issue,
                  onTap: () => onFix(issue),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _IssueChip extends StatelessWidget {
  const _IssueChip({super.key, required this.issue, required this.onTap});

  final RideIssue issue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final urgent = issue.blocking;
    final background = urgent
        ? scheme.errorContainer
        : scheme.tertiaryContainer;
    final foreground = urgent
        ? scheme.onErrorContainer
        : scheme.onTertiaryContainer;
    final action = issue.refresh
        ? 'Refresh'
        : issue.fixOrigin == null
        ? null
        : 'Choose';
    return Material(
      color: background,
      borderRadius: AppShape.full,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: action == null ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 10, 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                urgent ? Icons.error_outline_rounded : Icons.history_rounded,
                size: 14,
                color: foreground,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: issue.text),
                      if (action != null)
                        TextSpan(
                          text: ' · $action',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: foreground,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Everything about one person: role, seats, car, where they start and end.
class _PersonSheet extends StatelessWidget {
  const _PersonSheet({
    required this.member,
    required this.pinnedDriverId,
    required this.name,
    required this.status,
    required this.drivers,
    required this.carOf,
    required this.from,
    required this.to,
    required this.onRole,
    required this.onSeats,
    required this.onCar,
    required this.onPickFrom,
    required this.onPickTo,
    required this.onRemove,
    required this.driverRequired,
    this.onDriverRequired,
  });

  final RideMember member;
  final String? pinnedDriverId;
  final String name;
  final String status;
  final List<RideMember> drivers;
  final String Function(String driverId) carOf;
  final String from;
  final String to;
  final ValueChanged<bool> onRole;
  final ValueChanged<int> onSeats;
  final ValueChanged<String?> onCar;
  final VoidCallback? onPickFrom;
  final VoidCallback? onPickTo;
  final ValueChanged<bool>? onDriverRequired;
  final bool driverRequired;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final id = member.id;
    Widget label(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Text(
        text,
        style: theme.textTheme.labelLarge?.copyWith(
          color: scheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    Widget place(
      String key,
      IconData icon,
      String title,
      String value,
      VoidCallback onTap,
    ) => ListTile(
      key: Key(key),
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      leading: _IconDisc(
        icon: icon,
        color: scheme.onSurfaceVariant,
        background: scheme.surfaceContainerHighest,
      ),
      title: Text(title, style: theme.textTheme.bodySmall),
      subtitle: Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
      ),
      trailing: Icon(Icons.edit_outlined, size: 18, color: scheme.primary),
    );

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                _PersonAvatar(member: member, color: null, size: 52),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        status,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: Key('member-remove-$id'),
                  tooltip: 'Remove from the ride',
                  onPressed: onRemove,
                  icon: Icon(Icons.person_remove_outlined, color: scheme.error),
                ),
              ],
            ),
            const SizedBox(height: 16),
            AppSegmentedControl(
              options: [
                SegmentOption(
                  key: Key('role-passenger-$id'),
                  value: false,
                  icon: Icons.airline_seat_recline_normal_rounded,
                  label: 'Passenger',
                ),
                SegmentOption(
                  key: Key('role-driver-$id'),
                  value: true,
                  icon: Icons.directions_car_filled_rounded,
                  label: 'Driver',
                ),
              ],
              selected: member.isDriver,
              onSelected: onRole,
            ),
            if (member.isDriver) ...[
              label('Free seats for passengers'),
              Center(
                child: _SeatStepper(
                  id: id,
                  seats: member.passengerSeats,
                  onSeats: onSeats,
                  keyPrefix: 'sheet-',
                  large: true,
                ),
              ),
            ] else if (drivers.isNotEmpty) ...[
              label('Rides in'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    key: const Key('car-option-any'),
                    avatar: const Icon(Icons.auto_awesome_rounded, size: 16),
                    showCheckmark: false,
                    label: const Text('Any car'),
                    selected: pinnedDriverId == null,
                    onSelected: (_) => onCar(null),
                  ),
                  for (final driver in drivers)
                    ChoiceChip(
                      key: Key('car-option-${driver.id}'),
                      avatar: UserAvatar(
                        userId: driver.id,
                        name: driver.name,
                        size: 22,
                      ),
                      showCheckmark: false,
                      label: Text(_capitalized(carOf(driver.id))),
                      selected: pinnedDriverId == driver.id,
                      onSelected: (_) => onCar(driver.id),
                    ),
                ],
              ),
            ],
            if (onDriverRequired != null)
              SwitchListTile(
                title: const Text('Car always needed'),
                value: driverRequired,
                onChanged: onDriverRequired,
              ),
            label('Route'),
            Material(
              color: scheme.surfaceContainerHigh,
              borderRadius: AppShape.lg,
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  if (onPickFrom != null)
                    place(
                      'from-selector-$id',
                      Icons.trip_origin_rounded,
                      member.isDriver ? 'Starts from' : 'Picked up from',
                      from,
                      onPickFrom!,
                    ),
                  if (onPickFrom != null && onPickTo != null)
                    Divider(
                      height: 1,
                      indent: 64,
                      color: scheme.outlineVariant,
                    ),
                  if (onPickTo != null)
                    place(
                      'to-selector-$id',
                      Icons.flag_outlined,
                      member.isDriver ? 'Ends at' : 'Dropped at',
                      to,
                      onPickTo!,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            FilledButton(
              key: const Key('person-done'),
              onPressed: () => Navigator.of(context).pop(),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                shape: const StadiumBorder(),
              ),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Pick several people at once, marking drivers on the way.
class _AddPeopleSheet extends StatefulWidget {
  const _AddPeopleSheet({
    required this.candidates,
    required this.controller,
    this.tokenService,
    this.devToken = '',
  });

  final List<UserProfile> candidates;
  final RidePlannerController controller;
  final MapboxTokenService? tokenService;
  final String devToken;

  @override
  State<_AddPeopleSheet> createState() => _AddPeopleSheetState();
}

class _AddPeopleSheetState extends State<_AddPeopleSheet> {
  /// Picked people, in the order they were tapped, each with "drives".
  final Map<String, bool> _picked = {};
  String _query = '';
  String _guest = '';
  String _radius = '5';
  String _latitude = '';
  String _longitude = '';
  bool _useSelf = true;
  String _radiusMessage = '';

  void _selectNearby() => setState(() {
    final self = widget.controller.self.lastLocation;
    final lat = _useSelf ? self?.latitude : double.tryParse(_latitude);
    final lng = _useSelf ? self?.longitude : double.tryParse(_longitude);
    final radius = double.tryParse(_radius);
    if (lat == null ||
        lng == null ||
        !lat.isFinite ||
        !lng.isFinite ||
        lat.abs() > 90 ||
        lng.abs() > 180 ||
        radius == null ||
        !radius.isFinite ||
        radius <= 0) {
      _radiusMessage = 'Enter a valid center and a radius greater than zero.';
      return;
    }
    var found = 0;
    var skipped = 0;
    for (final user in widget.candidates) {
      final location = user.lastLocation;
      if (!user.sharesWithMe ||
          location == null ||
          metersBetween(
                LatLng(lat, lng),
                LatLng(location.latitude, location.longitude),
              ) >
              radius * 1000) {
        continue;
      }
      found++;
      if (_picked.containsKey(user.id)) continue;
      if (widget.controller.members.length + _picked.length >= kMaxRidePeople) {
        skipped++;
        continue;
      }
      _picked[user.id] = false;
    }
    _radiusMessage =
        '$found nearby people found. ${skipped > 0 ? '$skipped could not be selected because the ride is full. ' : ''}People without a visible position are excluded.';
  });

  void _toggle(UserProfile user) => setState(() {
    if (_picked.remove(user.id) == null &&
        widget.controller.members.length + _picked.length < kMaxRidePeople) {
      _picked[user.id] = false;
    }
  });

  void _toggleDriver(UserProfile user) => setState(() {
    if (_picked.containsKey(user.id) ||
        widget.controller.members.length + _picked.length < kMaxRidePeople) {
      _picked[user.id] = !(_picked[user.id] ?? false);
    }
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final query = _query.trim().toLowerCase();
    final shown = [
      for (final user in widget.candidates)
        if (query.isEmpty || user.name.toLowerCase().contains(query)) user,
    ];
    final count = _picked.length;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Text(
                    "Who's coming?",
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    'Tap people to add them. Tap the car to make someone a '
                    'driver.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('Select nearby people'),
                      TextButton(
                        onPressed:
                            widget.tokenService == null &&
                                widget.devToken.isEmpty
                            ? null
                            : () async {
                                final self =
                                    widget.controller.self.lastLocation;
                                final result = await Navigator.of(context)
                                    .push<(LatLng, double)>(
                                      MaterialPageRoute(
                                        builder: (_) => _RideRadiusMap(
                                          initialCenter: self == null
                                              ? const LatLng(42.5, 12.5)
                                              : LatLng(
                                                  self.latitude,
                                                  self.longitude,
                                                ),
                                          selfCenter: self == null
                                              ? null
                                              : LatLng(
                                                  self.latitude,
                                                  self.longitude,
                                                ),
                                          initialRadius:
                                              double.tryParse(_radius) ?? 5,
                                          candidates: widget.candidates,
                                          self: widget.controller.self,
                                          selectedIds: _picked.keys.toSet(),
                                          availableSlots:
                                              kMaxRidePeople -
                                              widget.controller.members.length -
                                              _picked.length,
                                          tokenService: widget.tokenService,
                                          devToken: widget.devToken,
                                        ),
                                      ),
                                    );
                                if (!mounted || result == null) return;
                                setState(() {
                                  _useSelf = false;
                                  _latitude = result.$1.latitude.toString();
                                  _longitude = result.$1.longitude.toString();
                                  _radius = result.$2.toStringAsFixed(1);
                                });
                                _selectNearby();
                                if (!mounted) return;
                                Navigator.of(this.context).pop([
                                  for (final user in widget.candidates)
                                    if (_picked.containsKey(user.id))
                                      (user, _picked[user.id]!),
                                ]);
                              },
                        child: const Text('Choose area on map'),
                      ),

                      if (_radiusMessage.isNotEmpty)
                        Text(_radiusMessage, style: theme.textTheme.bodySmall),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              maxLength: 80,
                              decoration: const InputDecoration(
                                labelText: 'Guest name',
                                counterText: '',
                              ),
                              onChanged: (v) => setState(() => _guest = v),
                            ),
                          ),
                          TextButton(
                            onPressed:
                                _guest.trim().isEmpty ||
                                    widget.controller.members.length +
                                            _picked.length >=
                                        kMaxRidePeople
                                ? null
                                : () {
                                    widget.controller.addMembers([
                                      for (final user in widget.candidates)
                                        if (_picked.containsKey(user.id))
                                          (user, _picked[user.id]!),
                                    ]);
                                    widget.controller.addGuest(_guest);
                                    Navigator.of(context).pop();
                                  },
                            child: const Text('Add guest'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (widget.candidates.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 8, 20, 24),
                    child: Text('Everyone is already in the ride.'),
                  )
                else ...[
                  if (widget.candidates.length > 6)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: _SearchField(
                        onChanged: (value) => setState(() => _query = value),
                      ),
                    ),
                  ListView(
                    physics: const NeverScrollableScrollPhysics(),
                    shrinkWrap: true,
                    children: [
                      for (final user in shown)
                        _CandidateTile(
                          user: user,
                          picked: _picked.containsKey(user.id),
                          driver: _picked[user.id] ?? false,
                          onTap: () => _toggle(user),
                          onDriver: () => _toggleDriver(user),
                        ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: FilledButton.icon(
                      key: const Key('add-confirm'),
                      onPressed: count == 0
                          ? null
                          : () => Navigator.of(context).pop([
                              for (final user in widget.candidates)
                                if (_picked.containsKey(user.id))
                                  (user, _picked[user.id]!),
                            ]),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(50),
                        shape: const StadiumBorder(),
                      ),
                      icon: const Icon(Icons.group_add_rounded),
                      label: Text(
                        count == 0
                            ? 'Choose people'
                            : 'Add ${_plural(count, 'person', 'people')}',
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RideRadiusMap extends StatefulWidget {
  const _RideRadiusMap({
    required this.initialCenter,
    required this.initialRadius,
    this.selfCenter,
    required this.candidates,
    required this.self,
    required this.selectedIds,
    required this.availableSlots,
    this.tokenService,
    required this.devToken,
  });
  final LatLng initialCenter;
  final LatLng? selfCenter;
  final double initialRadius;
  final List<UserProfile> candidates;
  final UserProfile self;
  final Set<String> selectedIds;
  final int availableSlots;
  final MapboxTokenService? tokenService;
  final String devToken;
  @override
  State<_RideRadiusMap> createState() => _RideRadiusMapState();
}

class _RideRadiusMapState extends State<_RideRadiusMap> {
  late LatLng center = widget.initialCenter;
  late double radius = widget.initialRadius.clamp(0.1, 50);
  final scene = MapScene();
  MapboxMap? map;
  Timer? previewTimer;
  final icons = MarkerIconFactory();
  List<UserProfile> get nearby => [
    for (final person in widget.candidates)
      if (person.sharesWithMe &&
          person.lastLocation != null &&
          metersBetween(
                center,
                LatLng(
                  person.lastLocation!.latitude,
                  person.lastLocation!.longitude,
                ),
              ) <=
              radius * 1000)
        person,
  ];
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_markersStarted) {
      _markersStarted = true;
      _loadMarkers(Theme.of(context).colorScheme.primary);
    }
  }

  bool _markersStarted = false;
  Future<void> _loadMarkers(Color color) async {
    final markers = <MapMarker>[];
    final groups = <String, List<UserProfile>>{};
    for (final person in [
      widget.self,
      ...widget.candidates.where((person) => person.id != widget.self.id),
    ]) {
      final location = person.lastLocation;
      if (!person.sharesWithMe || location == null) continue;
      final key =
          '${location.latitude.toStringAsFixed(5)},${location.longitude.toStringAsFixed(5)}';
      groups.putIfAbsent(key, () => []).add(person);
    }
    for (final group in groups.values) {
      for (var index = 0; index < group.length; index++) {
        final person = group[index];
        final location = person.lastLocation!;
        final image = await icons.rideAvatar(
          MarkerPerson(id: person.id, name: person.name),
          color,
        );
        if (!mounted) return;
        markers.add(
          MapMarker(
            id: person.id,
            position: LatLng(location.latitude, location.longitude),
            image: image,
            layer: MapMarkerLayer.person,
            iconOffset: Offset((index - (group.length - 1) / 2) * 28, 0),
          ),
        );
      }
    }
    scene.markers = markers;
    scene.markChanged();
  }

  String? sceneSpec;
  void sync() {
    final spec =
        '${center.latitude},${center.longitude},$radius,${Theme.of(context).colorScheme.primary.toARGB32()}';
    if (spec == sceneSpec) return;
    sceneSpec = spec;
    scene.checkpoints = [
      MapCheckpointOverlay(
        id: 'ride-radius',
        center: center,
        radiusMeters: radius * 1000,
        color: Theme.of(context).colorScheme.primary,
      ),
    ];
    scene.markChanged();
  }

  @override
  void dispose() {
    previewTimer?.cancel();
    scene.dispose();
    icons.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    sync();
    final settings = context.watch<MapSettings?>();
    return Scaffold(
      appBar: AppBar(title: const Text('Choose an area')),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                MapboxTokenGate(
                  service: widget.tokenService,
                  devToken: widget.devToken,
                  builder: (context, session) => MapboxMapWidget(
                    key: ValueKey('radius-map-${session.generation}'),
                    accessToken: session.token,
                    initialCenter: widget.initialCenter,
                    initialZoom: 11,
                    style: settings?.defaultLayer ?? MapLayer.standard,
                    lightPreset: resolveMapPreset(
                      settings?.mapVariant ?? MapVariant.auto,
                      DateTime.now(),
                    ),
                    scene: scene,
                    onMapCreated: (created) => map = created,
                    onLoadError: (_) => session.recover(),
                    onCameraChanged: (state) {
                      final next = LatLng(
                        state.center.coordinates.lat.toDouble(),
                        state.center.coordinates.lng.toDouble(),
                      );
                      if (next == center) return;
                      center = next;
                      sync();
                      previewTimer ??= Timer(
                        const Duration(milliseconds: 100),
                        () {
                          previewTimer = null;
                          if (mounted) setState(() {});
                        },
                      );
                    },
                  ),
                ),
                IgnorePointer(
                  child: Center(
                    child: Icon(
                      Icons.add_rounded,
                      size: 28,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'People nearby',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(
                    'Move the map to choose the center',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (widget.selfCenter case final self?)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => map?.setCamera(
                          CameraOptions(
                            center: Point(
                              coordinates: Position(
                                self.longitude,
                                self.latitude,
                              ),
                            ),
                            zoom: 11,
                          ),
                        ),
                        icon: const Icon(Icons.my_location),
                        label: const Text('Center on me'),
                      ),
                    ),
                  Text(
                    'Radius · ${radius.toStringAsFixed(1)} km',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  Slider(
                    value: radius,
                    min: 0.1,
                    max: 50,
                    divisions: 499,
                    onChanged: (value) => setState(() => radius = value),
                  ),
                  Text(
                    '${nearby.length} ${nearby.length == 1 ? 'person' : 'people'} in this area',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  if (nearby.isEmpty)
                    const Text('No available people in this area.')
                  else
                    SizedBox(
                      height: 56,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: nearby.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, index) => Chip(
                          avatar: UserAvatar(
                            userId: nearby[index].id,
                            name: nearby[index].name,
                            size: 28,
                          ),
                          label: Text(nearby[index].name),
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    'Only visible positions are shown.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (nearby
                          .where(
                            (person) => !widget.selectedIds.contains(person.id),
                          )
                          .length >
                      widget.availableSlots)
                    Text(
                      'Some people will not fit in this ride.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: nearby.isEmpty
                        ? null
                        : () => Navigator.of(context).pop((center, radius)),
                    child: const Text('Select people'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CandidateTile extends StatelessWidget {
  const _CandidateTile({
    required this.user,
    required this.picked,
    required this.driver,
    required this.onTap,
    required this.onDriver,
  });

  final UserProfile user;
  final bool picked;
  final bool driver;
  final VoidCallback onTap;
  final VoidCallback onDriver;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListTile(
      key: Key('add-member-${user.id}'),
      onTap: onTap,
      selected: picked,
      selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.35),
      contentPadding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
      leading: Stack(
        clipBehavior: Clip.none,
        children: [
          UserAvatar(userId: user.id, name: user.name, size: 40),
          if (picked)
            Positioned(
              right: -3,
              bottom: -3,
              child: Container(
                decoration: BoxDecoration(
                  color: scheme.primaryAction,
                  shape: BoxShape.circle,
                  border: Border.all(color: scheme.surface, width: 2),
                ),
                child: Icon(
                  Icons.check_rounded,
                  size: 14,
                  color: AppPalette.black,
                ),
              ),
            ),
        ],
      ),
      title: Text(
        user.name,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
      ),
      subtitle: Text(
        !picked
            ? (user.sharesWithMe ? 'Tap to add' : 'Location hidden from you')
            : driver
            ? 'Driving'
            : 'Riding',
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
      trailing: IconButton(
        key: Key('add-driver-${user.id}'),
        tooltip: driver ? 'Passenger instead' : 'Make a driver',
        isSelected: driver,
        onPressed: onDriver,
        style: IconButton.styleFrom(
          backgroundColor: driver ? scheme.primaryAction : null,
          foregroundColor: driver ? AppPalette.black : scheme.onSurfaceVariant,
        ),
        icon: const Icon(Icons.directions_car_outlined),
        selectedIcon: const Icon(Icons.directions_car_filled_rounded),
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.onChanged, this.initialValue = ''});

  final String initialValue;

  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TextFormField(
      initialValue: initialValue,
      key: const Key('sheet-search'),
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: 'Search',
        prefixIcon: const Icon(Icons.search_rounded),
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        isDense: true,
        border: const OutlineInputBorder(
          borderRadius: AppShape.full,
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}

/// A titled sheet of choices: some fixed ones on top, then a list that gets
/// a search field once it is long.
class _SearchSheet<T> extends StatefulWidget {
  const _SearchSheet({
    super.key,
    required this.title,
    required this.items,
    required this.searchText,
    required this.itemBuilder,
    this.header = const [],
    this.sectionTitle,
    this.empty,
    this.searchPlaces = false,
    this.initialQuery = '',
    this.searchResult,
  });

  final String title;
  final List<T> items;
  final String Function(T item) searchText;
  final Widget Function(BuildContext context, T item) itemBuilder;
  final List<Widget> header;
  final String? sectionTitle;
  final String? empty;
  final bool searchPlaces;
  final String initialQuery;
  final Object Function(PlaceResult)? searchResult;

  @override
  State<_SearchSheet<T>> createState() => _SearchSheetState<T>();
}

class _SearchSheetState<T> extends State<_SearchSheet<T>> {
  String _query = '';
  final _placeSearch = PlaceSearchService();
  Timer? _searchTimer;
  int _searchSequence = 0;
  List<PlaceResult> _results = const [];
  bool _searching = false;
  bool _searchError = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.isNotEmpty) _onQuery(widget.initialQuery);
  }

  @override
  void dispose() {
    _searchSequence++;
    _searchTimer?.cancel();
    _placeSearch.close();
    super.dispose();
  }

  void _onQuery(String value) {
    final sequence = ++_searchSequence;
    _searchTimer?.cancel();
    setState(() {
      _query = value;
      _results = const [];
      _searchError = false;
      _searching = widget.searchPlaces && value.trim().length >= 3;
    });
    if (!_searching) return;
    _searchTimer = Timer(const Duration(milliseconds: 500), () async {
      try {
        await nominatimThrottle.acquire();
        if (!mounted || sequence != _searchSequence) return;
        final results = await _placeSearch.search(value);
        if (mounted && sequence == _searchSequence) {
          setState(() {
            _results = results;
            _searching = false;
          });
        }
      } catch (_) {
        if (mounted && sequence == _searchSequence) {
          setState(() {
            _searchError = true;
            _searching = false;
          });
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final query = _query.trim().toLowerCase();
    final shown = [
      for (final item in widget.items)
        if (query.isEmpty ||
            widget.searchText(item).toLowerCase().contains(query))
          item,
    ];
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  widget.title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (widget.searchPlaces || widget.items.length > 8)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: _SearchField(
                    onChanged: _onQuery,
                    initialValue: widget.initialQuery,
                  ),
                ),
              if (!widget.searchPlaces &&
                  widget.items.isEmpty &&
                  widget.empty != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                  child: Text(widget.empty!),
                )
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      if (query.isEmpty) ...widget.header,
                      if (widget.sectionTitle != null &&
                          widget.items.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                          child: Text(
                            widget.sectionTitle!,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      for (final item in shown)
                        widget.itemBuilder(context, item),
                      if (widget.searchPlaces && _searching)
                        const ListTile(title: Text('Searching…')),
                      if (widget.searchPlaces && _searchError)
                        const ListTile(
                          title: Text('Search failed. Please try again.'),
                        ),
                      if (widget.searchPlaces)
                        for (final place in _results)
                          ListTile(
                            leading: const Icon(Icons.place_outlined),
                            title: Text(place.label),
                            onTap: () => Navigator.of(context).pop(
                              widget.searchResult?.call(place) ??
                                  Checkpoint(
                                    id: '',
                                    name: place.label,
                                    latitude: place.point.latitude,
                                    longitude: place.point.longitude,
                                    radiusM: 10,
                                    canEdit: false,
                                  ),
                            ),
                          ),
                      if (shown.isEmpty &&
                          query.isNotEmpty &&
                          (!_searching && _results.isEmpty && !_searchError))
                        Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(
                            'Nothing matches "$_query".',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RouteVisibility extends StatelessWidget {
  const _RouteVisibility({
    required this.cars,
    required this.colors,
    required this.visible,
    required this.solo,
    required this.nameOf,
    required this.onToggle,
    required this.onSolo,
    required this.onShowAll,
  });

  final List<RideCar> cars;
  final List<Color> colors;
  final Set<String>? visible;
  final String? solo;
  final String Function(String) nameOf;
  final ValueChanged<String> onToggle;
  final ValueChanged<String> onSolo;
  final VoidCallback onShowAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: AppShape.lg,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Routes on map',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                TextButton(
                  onPressed: visible == null ? null : onShowAll,
                  child: const Text('Show all'),
                ),
              ],
            ),
            for (var i = 0; i < cars.length; i++)
              Row(
                children: [
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: colors[i % colors.length],
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      nameOf(cars[i].driverId),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    key: Key('toggle-route-${cars[i].driverId}'),
                    tooltip:
                        'Show route for ${nameOf(cars[i].driverId)} on map',
                    isSelected:
                        visible == null || visible!.contains(cars[i].driverId),
                    icon: const Icon(Icons.visibility_off_outlined, size: 20),
                    selectedIcon: const Icon(
                      Icons.visibility_outlined,
                      size: 20,
                    ),
                    onPressed: () => onToggle(cars[i].driverId),
                  ),
                  FilterChip(
                    key: Key('solo-route-${cars[i].driverId}'),
                    tooltip:
                        'Show only the route for ${nameOf(cars[i].driverId)}',
                    label: const Text('Only'),
                    showCheckmark: false,
                    selected: solo == cars[i].driverId,
                    onSelected: (_) => onSolo(cars[i].driverId),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// One car's plan: who drives, how full it is, every stop with its time, and
/// the way to start navigating.
class _CarCard extends StatelessWidget {
  const _CarCard({
    required this.car,
    required this.color,
    required this.title,
    required this.nameOf,
    required this.objectOf,
    required this.onOpenMaps,
    required this.onCopy,
  });

  final RideCar car;
  final Color color;
  final String title;
  final String Function(String userId) nameOf;
  final String Function(String userId) objectOf;
  final VoidCallback onOpenMaps;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final extra = car.extraMinutes;
    final details = [
      '${car.seatsUsed} of ${car.seatsTotal} seats',
      _distance(car.totalDistanceM),
      if (extra > 0) '+$extra min for riders',
    ].join(' · ');
    return Material(
      key: Key('route-${car.driverId}'),
      color: scheme.surfaceContainerHigh,
      borderRadius: AppShape.lg,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: color.withValues(alpha: 0.16),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Row(
              children: [
                UserAvatar(
                  userId: car.driverId,
                  name: nameOf(car.driverId),
                  size: 40,
                  ringColor: color,
                  ringWidth: 2.5,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      _SeatDots(
                        used: car.seatsUsed,
                        total: car.seatsTotal,
                        color: color,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _duration(car.totalDurationS),
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
            child: Text(
              details,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            child: _Timeline(
              car: car,
              color: color,
              nameOf: nameOf,
              objectOf: objectOf,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    key: Key('open-maps-${car.driverId}'),
                    onPressed: onOpenMaps,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 46),
                      shape: const StadiumBorder(),
                    ),
                    icon: const Icon(Icons.navigation_rounded, size: 18),
                    label: const Text('Navigate in Google Maps'),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.outlined(
                  key: Key('copy-link-${car.driverId}'),
                  tooltip: 'Copy the route link',
                  onPressed: onCopy,
                  style: IconButton.styleFrom(
                    minimumSize: const Size(46, 46),
                    side: BorderSide(color: scheme.outlineVariant),
                  ),
                  icon: const Icon(Icons.link_rounded),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A seat per dot: filled ones are taken.
class _SeatDots extends StatelessWidget {
  const _SeatDots({
    required this.used,
    required this.total,
    required this.color,
  });

  final int used;
  final int total;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: '$used of $total seats taken',
      child: Row(
        children: [
          for (var i = 0; i < total.clamp(0, kMaxPassengerSeats); i++)
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Icon(
                i < used ? Icons.person_rounded : Icons.person_outline_rounded,
                size: 16,
                color: i < used ? color : scheme.outline,
              ),
            ),
        ],
      ),
    );
  }
}

class _Timeline extends StatelessWidget {
  const _Timeline({
    required this.car,
    required this.color,
    required this.nameOf,
    required this.objectOf,
  });

  final RideCar car;
  final Color color;
  final String Function(String userId) nameOf;
  final String Function(String userId) objectOf;

  /// Seconds a position may be old before the timeline says so.
  static const _staleAfterS = 15 * 60;

  /// Where a stop is, in words: the server names live positions after the
  /// person, which the headline already does.
  static String _where(RideStop stop) =>
      stop.source == RideSource.live ? 'Live position' : stop.label;

  /// The row's headline and the line under it.
  (String, String) _text(List<RideStop> group) {
    final first = group.first;
    switch (first.type) {
      case RideStopType.start:
        final age = first.fixAgeS;
        return (
          'Start',
          '${_where(first)}'
              '${age != null && age > _staleAfterS ? ' · ${(age / 60).round()} min old' : ''}',
        );
      case RideStopType.pickup:
        // The rider's detour is the same on pickup and dropoff: say it once.
        final detours = [
          for (final stop in group)
            if ((stop.detourDeltaS / 60).round() >= 1)
              group.length == 1
                  ? '+${(stop.detourDeltaS / 60).round()} min'
                  : '${objectOf(stop.userId)} +${(stop.detourDeltaS / 60).round()} min',
        ];
        return (
          'Pick up ${_names(group.map((s) => objectOf(s.userId)))}',
          [_where(first), ...detours].join(' · '),
        );
      case RideStopType.dropoff:
        return (
          'Drop off ${_names(group.map((s) => objectOf(s.userId)))}',
          _where(first),
        );
      case RideStopType.destination:
        final riders = first.passengerIds;
        return (
          'Arrive',
          '${first.label}'
              '${riders.isEmpty ? '' : ' · with ${_names(riders.map(objectOf))}'}',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final rows = groupRideStops(car.stops);
    return Column(
      children: [
        for (var i = 0; i < rows.length; i++)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 44,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _clock(rows[i].first.eta),
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 36,
                  child: Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      Positioned(
                        top: i == 0 ? 14 : 0,
                        bottom: i == rows.length - 1 ? null : 0,
                        height: i == rows.length - 1 ? 14 : null,
                        child: Container(
                          width: 3,
                          color: color.withValues(alpha: 0.5),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: _StopNode(
                          group: rows[i],
                          color: color,
                          nameOf: nameOf,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      top: 3,
                      bottom: i == rows.length - 1 ? 0 : 14,
                    ),
                    child: Builder(
                      builder: (context) {
                        final (title, subtitle) = _text(rows[i]);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              subtitle,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// The dot on the timeline: the riders' faces at a pickup or dropoff, a ring
/// at the start, a flag at the end.
class _StopNode extends StatelessWidget {
  const _StopNode({
    required this.group,
    required this.color,
    required this.nameOf,
  });

  final List<RideStop> group;
  final Color color;
  final String Function(String userId) nameOf;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final first = group.first;
    switch (first.type) {
      case RideStopType.start:
        return Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 4),
          ),
        );
      case RideStopType.destination:
        return Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          child: const Icon(
            Icons.flag_rounded,
            size: 15,
            color: AppPalette.white,
          ),
        );
      case RideStopType.pickup:
      case RideStopType.dropoff:
        const size = 26.0;
        final shown = group.take(3).toList();
        return SizedBox(
          width: size,
          height: size + (shown.length - 1) * 10,
          child: Stack(
            children: [
              for (var j = 0; j < shown.length; j++)
                Positioned(
                  top: j * 10,
                  child: UserAvatar(
                    userId: shown[j].userId,
                    name: nameOf(shown[j].userId),
                    size: size,
                    ringColor: color,
                    ringWidth: 2,
                  ),
                ),
            ],
          ),
        );
    }
  }
}
