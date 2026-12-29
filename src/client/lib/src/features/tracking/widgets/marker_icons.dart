import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../avatar_pictures.dart';
import 'user_avatar.dart';
import '../../../core/tokens.dart';
import '../../../core/palette.dart';
import '../../../core/theme.dart';
import '../../../core/battery_icon.dart';

/// Accent used by the map markers, matching the app's teal/blue accents.
const markerAccentColor = AppPalette.beam;

/// A bitmap ready to be added to the Mapbox style as a symbol image.
class MarkerImage {
  const MarkerImage({
    required this.id,
    required this.width,
    required this.height,
    required this.scale,
    required this.png,
    this.anchorOffsetY = 0,
  });

  final String id;

  /// Physical pixel size. Divide by [scale] for the logical size.
  final int width;
  final int height;

  /// Device pixel ratio the image was rendered at. Mapbox divides the icon by
  /// this, so a 2x bitmap stays sharp without changing its logical size.
  final double scale;

  /// Encoded PNG bytes. Mapbox decodes these natively (Android
  /// `BitmapFactory`, iOS `UIImage`); raw RGBA is not accepted here.
  final Uint8List png;

  /// Downward shift applied with a bottom anchor so the tail dot, not the
  /// image edge, sits on the coordinate.
  final double anchorOffsetY;
}

/// Bounded least-recently-used cache of rendered marker bitmaps, shared by the
/// live map and the replay screen. Also tracks which keys are being rendered,
/// so concurrent frames ask for a bitmap once.
class MarkerImageCache {
  MarkerImageCache({this.maxEntries = 160});

  final int maxEntries;
  final Map<String, MarkerImage> _images = {};
  final Set<String> _pending = {};

  /// The cached bitmap for [key], marking it as most recently used.
  MarkerImage? get(String key) {
    final cached = _images.remove(key);
    if (cached == null) return null;
    _images[key] = cached;
    return cached;
  }

  /// Whether this call should start rendering [key] (false when it is already
  /// cached or pending).
  bool begin(String key) => _pending.add(key);

  /// The render for [key] finished (landed or failed).
  void end(String key) => _pending.remove(key);

  bool get hasPending => _pending.isNotEmpty;

  void put(String key, MarkerImage image) {
    _images[key] = image;
    while (_images.length > maxEntries) {
      _images.remove(_images.keys.first);
    }
  }

  void clear() {
    _images.clear();
    _pending.clear();
  }
}

/// One person drawn on the map. Mirrors the web client's `PeerMarker`: an
/// avatar in a ring, a speed badge while moving and a battery badge below.
class MarkerPerson {
  const MarkerPerson({
    required this.id,
    required this.name,
    this.isStale = false,
    this.isSelected = false,
    this.isSelf = false,
    this.isMoving = false,
    this.speedKmh = 0,
    this.batteryLevel,
    this.isCharging = false,
  });

  final String id;
  final String name;
  final bool isStale;
  final bool isSelected;

  /// Own marker: the ring and badges use the accent colour.
  final bool isSelf;
  final bool isMoving;
  final double speedKmh;
  final int? batteryLevel;
  final bool isCharging;
}

/// Marker colours derived from the app theme, so the avatar ring, the badge
/// pills and the heading beam follow whatever palette the user picked -
/// including dynamic Material You - instead of baking the teal scheme into
/// bitmaps that then look wrong under a light theme. The ring is the colour of
/// the pill under the avatar, which is what the web does with its badge tokens.
class MarkerColors {
  const MarkerColors({
    required this.accent,
    required this.selfPill,
    required this.selfPillText,
    required this.peerPill,
    required this.peerPillText,
  });

  factory MarkerColors.from(ColorScheme scheme) => MarkerColors(
    accent: scheme.primary,
    selfPill: scheme.primaryContainer,
    selfPillText: scheme.onPrimaryContainer,
    peerPill: scheme.surfaceContainerHighest,
    peerPillText: scheme.onSurface,
  );

  /// The default theme's look, for harnesses without an app theme. Read off
  /// that theme's own scheme, so it cannot drift from the app.
  static final teal = MarkerColors.from(
    schemeFor(defaultAppThemeId, appThemeFor(defaultAppThemeId).brightness),
  );

  /// The accent: heading beam and the cluster tail dot.
  final Color accent;

  /// Your ring and your badge pill share one colour, as do everyone else's.
  final Color selfPill;
  final Color selfPillText;
  final Color peerPill;
  final Color peerPillText;

  /// Stale is a state, not a theme: offline keeps its own greys.
  static const staleRing = AppPalette.stale;
  static const staleBadge = AppPalette.staleBadge;

  String get id =>
      '${accent.toARGB32()}-${selfPill.toARGB32()}-'
      '${selfPillText.toARGB32()}-${peerPill.toARGB32()}-'
      '${peerPillText.toARGB32()}';
}

/// Colours of the cluster bubble: the theme's raised surface it is painted
/// on, and the `+N` chip that must contrast with it.
class ClusterStyle {
  const ClusterStyle({
    required this.bubble,
    required this.chip,
    required this.chipText,
    required this.accent,
  });

  /// Bubble, face rings and the tail dot's border.
  final Color bubble;
  final Color chip;
  final Color chipText;

  /// The tail dot's core: the theme accent.
  final Color accent;

  static const light = ClusterStyle(
    bubble: AppPalette.white,
    chip: AppPalette.chip,
    chipText: AppPalette.white,
    accent: markerAccentColor,
  );

  String get id =>
      '${bubble.toARGB32()}-${chip.toARGB32()}-'
      '${chipText.toARGB32()}-${accent.toARGB32()}';
}

/// A person's picture, decoded for the map: one frame, or every frame of an
/// animated GIF/WebP. The map draws markers as bitmaps, so an animation is a
/// new bitmap per frame; which frame is showing is a function of the clock,
/// so any number of markers (and rebuilds) agree on it without shared state.
class AvatarArt {
  AvatarArt(this.frames, List<Duration> delays, this.startedAt)
    : durations = [for (final delay in delays) _frameDuration(delay)],
      assert(frames.isNotEmpty && frames.length == delays.length);

  final List<ui.Image> frames;
  final List<Duration> durations;

  /// When the animation began, so a picture starts on its first frame.
  final DateTime startedAt;

  /// Browsers play a GIF frame that asks for 10 ms or less at 100 ms; so do we.
  static Duration _frameDuration(Duration delay) =>
      delay.inMilliseconds <= 10 ? const Duration(milliseconds: 100) : delay;

  bool get animated => frames.length > 1;

  /// The frame showing [now]. A still picture is always frame 0.
  int frameAt(DateTime now) {
    if (!animated) return 0;
    final total = durations.fold<int>(0, (sum, d) => sum + d.inMilliseconds);
    var elapsed = now.difference(startedAt).inMilliseconds % total;
    for (var i = 0; i < durations.length; i++) {
      elapsed -= durations[i].inMilliseconds;
      if (elapsed < 0) return i;
    }
    return durations.length - 1;
  }

  /// How long until the frame showing [now] gives way to the next one.
  Duration untilNextFrame(DateTime now) {
    final total = durations.fold<int>(0, (sum, d) => sum + d.inMilliseconds);
    var elapsed = now.difference(startedAt).inMilliseconds % total;
    for (final duration in durations) {
      if (elapsed < duration.inMilliseconds) {
        return Duration(milliseconds: duration.inMilliseconds - elapsed);
      }
      elapsed -= duration.inMilliseconds;
    }
    return durations.last;
  }

  void dispose() {
    for (final frame in frames) {
      frame.dispose();
    }
  }
}

/// Builds the bitmap icons rendered through Mapbox point annotations.
///
/// Icons are cached by a deterministic id; callers add each id to the style
/// once and then only update annotation geometry/rotation as markers move.
/// Avatar downloads happen in the background: until one resolves the marker
/// shows the person's initial, and [notifyListeners] fires so the caller can
/// rebuild with the photo.
class MarkerIconFactory extends ChangeNotifier {
  MarkerIconFactory({AvatarPictures? pictures, DateTime Function()? clock})
    : _pictures = pictures ?? AvatarPictures.instance,
      _clock = clock ?? DateTime.now;

  static const double pixelRatio = 2.0;
  static const int _maxCachedIcons = 256;

  /// A photo is a few dozen logical pixels on the map, so decoding it larger
  /// only costs memory - which matters now that an animation keeps every frame.
  static const int _avatarDecodeSize = 128;
  static const int _maxAvatarFrames = 60;

  final AvatarPictures _pictures;
  final DateTime Function() _clock;

  final Map<String, MarkerImage> _icons = {};
  final Map<String, AvatarArt> _avatars = {};
  final Set<String> _avatarPending = {};
  final Set<String> _avatarFailed = {};
  bool _disposed = false;

  MarkerImage? _cached(String id) {
    final image = _icons.remove(id);
    if (image != null) _icons[id] = image;
    return image;
  }

  void _store(MarkerImage image) {
    _icons[image.id] = image;
    while (_icons.length > _maxCachedIcons) {
      _icons.remove(_icons.keys.first);
    }
  }

  // PeerMarker geometry in logical pixels, copied from the web client. The
  // box is the heading beam's footprint and the avatar sits in its centre, so
  // the marker anchors on the person.
  static const _personWidth = 152.0;
  static const _personHeight = 168.0;
  static const _personCenter = Offset(76, 84);
  // A 2 px ring around the 53 px avatar. The old 60 px ring read as a thick
  // white border on a phone; the web marker now uses the same 57 px ring.
  static const _personRingSize = 57.0;
  static const _personAvatarSize = 53.0;
  static const _badgeHeight = 20.0;
  static const _badgeIconSize = 12.0;
  static const _badgeFontSize = 10.0;
  static const _badgeGap = 4.0;
  static const _badgePadX = 8.0;

  /// A compact ride avatar with a ring matching its car's route.
  Future<MarkerImage> rideAvatar(MarkerPerson person, Color color) {
    final id = 'ride-avatar-${color.toARGB32()}-${_personToken(person)}';
    final cached = _cached(id);
    if (cached != null) return Future.value(cached);
    final avatar = _avatarFor(person);
    const center = Offset(13, 13);
    return _render(26, 26, (canvas) {
      canvas.drawCircle(center, 13, Paint()..color = color);
      _drawRoundAvatar(
        canvas,
        person: person,
        image: avatar,
        center: center,
        size: 20,
      );
    }, id: id);
  }

  /// The web client's person marker: the avatar inside a ring, a speed badge
  /// while moving and the battery badge below. Selection and
  /// motion scaling are applied by the caller as the annotation's icon size.
  /// The ring and both pills take [colors] from the app theme; stale keeps its
  /// fixed offline greys because that is a state, not a palette.
  Future<MarkerImage> personMarker(
    MarkerPerson person, {
    MarkerColors? colors,
  }) => _personMarker(person, colors ?? MarkerColors.teal);

  Future<MarkerImage> _personMarker(
    MarkerPerson person,
    MarkerColors colors,
  ) async {
    // Badge text and cache id share one 5 km/h bucket: that bounds how often a
    // 304x336 bitmap is re-rendered (roughly twice a second at motorway speed)
    // while still matching the web's rounded readout closely.
    final speed = person.isMoving ? (person.speedKmh / 5).round() * 5 : 0;
    final id =
        'person-${colors.id}-${_personToken(person)}'
        '-${person.isMoving ? speed : 'parked'}'
        '-${person.batteryLevel ?? '-'}'
        '${person.isCharging ? 'c' : ''}';
    final cached = _cached(id);
    if (cached != null) return cached;

    final avatar = _avatarFor(person);
    // The ring is the colour of the badge pill under it, both from the theme.
    final ring = person.isStale
        ? MarkerColors.staleRing
        : person.isSelf
        ? colors.selfPill
        : colors.peerPill;
    final badge = person.isStale
        ? MarkerColors.staleBadge
        : person.isSelf
        ? colors.selfPill
        : colors.peerPill;
    final badgeText = person.isStale
        ? AppPalette.white
        : person.isSelf
        ? colors.selfPillText
        : colors.peerPillText;

    return _render(_personWidth, _personHeight, (canvas) {
      final ringPath = Path()
        ..addOval(
          Rect.fromCircle(center: _personCenter, radius: _personRingSize / 2),
        );
      canvas.drawShadow(ringPath, AppPalette.black, 6, false);
      canvas.drawPath(ringPath, Paint()..color = ring);
      _drawRoundAvatar(
        canvas,
        person: person,
        image: avatar,
        center: _personCenter,
        size: _personAvatarSize,
      );

      if (person.isMoving) {
        _badge(
          canvas,
          icon: Icons.speed_rounded,
          text: '$speed km/h',
          right: _personWidth - 18,
          top: 48,
          background: badge,
          foreground: badgeText,
        );
      }
      final battery = person.batteryLevel?.clamp(0, 100);
      if (battery != null) {
        _badge(
          canvas,
          icon: batteryIcon(battery, person.isCharging),
          text: '$battery%',
          centerX: _personCenter.dx,
          top: 116,
          background: badge,
          foreground: badgeText,
        );
      }
    }, id: id);
  }

  // ClusterMarker geometry, the same numbers the web client uses.
  static const _clusterFaceSize = 46.0;
  static const _clusterFaceStep = 35.0;
  static const _clusterPadding = 4.0;
  static const _clusterBubbleHeight = 54.0;
  static const _clusterTailHeight = 8.0;
  static const _clusterDotSize = 12.0;
  static const _clusterHeight =
      _clusterBubbleHeight + _clusterTailHeight + _clusterDotSize - 2;
  static const _clusterMaxFaces = 3;

  /// Centres of the faces shown by a bubble of [memberCount] people, in
  /// logical pixels relative to the annotation coordinate (the tail dot).
  /// The `+N` overflow chip opens the member list like the rest of the bubble.
  static List<Offset> clusterFaceOffsets(int memberCount) {
    final faces = memberCount > _clusterMaxFaces
        ? _clusterMaxFaces
        : memberCount;
    final slots = memberCount > _clusterMaxFaces
        ? _clusterMaxFaces + 1
        : memberCount;
    final width =
        _clusterPadding * 2 + _clusterFaceSize + (slots - 1) * _clusterFaceStep;
    final dotCenterY = _clusterHeight - _clusterDotSize / 2;
    final faceCenterY = _clusterPadding + _clusterFaceSize / 2;
    return [
      for (var i = 0; i < faces; i++)
        Offset(
          _clusterPadding +
              i * _clusterFaceStep +
              _clusterFaceSize / 2 -
              width / 2,
          faceCenterY - dotCenterY,
        ),
    ];
  }

  /// A fully transparent square the size of one cluster face. The native
  /// annotation API names the tapped annotation but never says where on it
  /// the finger landed, so each visible face gets its own hit area drawn
  /// over the bubble and carrying that person's payload.
  Future<MarkerImage> clusterFaceHitArea() => hitArea(_clusterFaceSize);

  /// The tight hit area for a person marker. The marker bitmap itself is
  /// 152x168 logical pixels - the beam's footprint, mostly transparent - and
  /// Mapbox hit-tests that whole box, so without a tight square of its own
  /// ([_personRingSize], the visible avatar) a tap near one person can land
  /// on another's transparent margin and open the wrong one.
  Future<MarkerImage> personHitArea() => hitArea(_personRingSize);

  Future<MarkerImage> hitArea(double size) async {
    final id = 'hit-${size.round()}';
    final cached = _cached(id);
    if (cached != null) return cached;
    return _render(size, size, (canvas) {}, id: id);
  }

  /// Several people close together: their faces in one theme-coloured bubble
  /// with a tail dot on the shared location, as on the web.
  Future<MarkerImage> clusterMarker(
    List<MarkerPerson> members, {
    required ClusterStyle style,
  }) async {
    final allStale = members.every((m) => m.isStale);
    final speeds = [
      for (final member in members)
        if (member.isMoving && !member.isStale)
          (member.speedKmh / 5).round() * 5,
    ];
    final String? speed;
    if (speeds.isEmpty) {
      speed = null;
    } else {
      final low = speeds.reduce(math.min);
      final high = speeds.reduce(math.max);
      speed = '${low == high ? low : '$low–$high'} km/h';
    }
    final id = _liveId(members, allStale, style, speed);
    final cached = _cached(id);
    if (cached != null) return cached;

    final faces = members.length > _clusterMaxFaces
        ? _clusterMaxFaces
        : members.length;
    final overflow = members.length - faces;
    final slots = members.length > _clusterMaxFaces
        ? _clusterMaxFaces + 1
        : members.length;
    final width =
        _clusterPadding * 2 + _clusterFaceSize + (slots - 1) * _clusterFaceStep;
    final dotCenterY = _clusterHeight - _clusterDotSize / 2;
    final badgeSpace = speed == null ? 0.0 : _badgeHeight - 3;

    final avatarImages = <int, ui.Image?>{
      for (var i = 0; i < faces; i++) i: _avatarFor(members[i]),
    };

    return _render(
      width,
      _clusterHeight + badgeSpace,
      (canvas) {
        canvas.save();
        canvas.translate(0, badgeSpace);
        final path = _bubblePath(
          width: width,
          bubbleHeight: _clusterBubbleHeight,
          tailHeight: _clusterTailHeight,
        );
        canvas.drawShadow(path, AppPalette.black, 4, false);
        canvas.drawPath(path, Paint()..color = style.bubble);

        if (overflow > 0) {
          _drawFace(
            canvas,
            person: null,
            overflow: overflow,
            left: _clusterPadding + faces * _clusterFaceStep,
            top: _clusterPadding,
            size: _clusterFaceSize,
            style: style,
          );
        }
        // Right to left, so the leftmost face paints on top like the web stack.
        for (var i = faces - 1; i >= 0; i--) {
          _drawFace(
            canvas,
            person: members[i],
            image: avatarImages[i],
            left: _clusterPadding + i * _clusterFaceStep,
            top: _clusterPadding,
            size: _clusterFaceSize,
            style: style,
          );
        }

        final dot = Offset(width / 2, dotCenterY);
        canvas.drawCircle(
          dot,
          _clusterDotSize / 2,
          Paint()..color = style.bubble,
        );
        canvas.drawCircle(
          dot,
          _clusterDotSize / 2 - 2,
          Paint()..color = allStale ? AppPalette.staleDark : style.accent,
        );
        canvas.restore();
        if (speed != null) {
          _badge(
            canvas,
            icon: Icons.speed_rounded,
            text: speed,
            top: 0,
            centerX: width / 2,
            background: style.chip,
            foreground: style.chipText,
          );
        }
      },
      id: id,
      anchorOffsetY: _clusterHeight - dotCenterY,
    );
  }

  /// The web client's checkpoint name: a dark pill with a pin glyph (or the
  /// checkpoint's own emoji), shown from zoom 13. Sized to the text, so the
  /// caller caches it per name and emoji.
  Future<MarkerImage> checkpointLabel(
    String name, {
    required Color accent,
    String emoji = '',
  }) async {
    final id = 'label-${_hashed('$name|$emoji|${accent.toARGB32()}')}';
    final cached = _cached(id);
    if (cached != null) return cached;

    final iconPainter = emoji.isEmpty
        ? _iconPainter(Icons.place_rounded, 14, accent)
        : (TextPainter(
            text: TextSpan(
              text: emoji,
              style: const TextStyle(fontSize: AppType.emojiMd),
            ),
            textDirection: TextDirection.ltr,
          )..layout());
    final textPainter = TextPainter(
      text: TextSpan(
        text: name,
        style: const TextStyle(
          color: AppPalette.white,
          fontSize: AppType.labelMd,
          fontWeight: FontWeight.w600,
          height: 16 / AppType.labelMd,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    const padLeft = 6.0;
    const padRight = 10.0;
    const padY = 3.0;
    const gap = 4.0;
    final width =
        padLeft + iconPainter.width + gap + textPainter.width + padRight;
    final height = textPainter.height + padY * 2;

    final image = await _render(width, height, (canvas) {
      final rect = Rect.fromLTWH(0, 0, width, height);
      final pill = RRect.fromRectAndRadius(rect, Radius.circular(height / 2));
      canvas.drawShadow(Path()..addRRect(pill), AppPalette.black, 4, false);
      canvas.drawRRect(pill, Paint()..color = AppPalette.nameChip);
      iconPainter.paint(
        canvas,
        Offset(padLeft, rect.center.dy - iconPainter.height / 2),
      );
      textPainter.paint(
        canvas,
        Offset(
          padLeft + iconPainter.width + gap,
          rect.center.dy - textPainter.height / 2,
        ),
      );
    }, id: id);
    iconPainter.dispose();
    textPainter.dispose();
    return image;
  }

  /// A rounded-square calendar pin in the event's colour.
  Future<MarkerImage> eventMarker(Color color) async {
    final id = 'event-${color.toARGB32()}';
    final cached = _cached(id);
    if (cached != null) return cached;

    final onColor =
        ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? AppPalette.white
        : AppPalette.black.withValues(alpha: 0.87);
    return _render(44, 44, (canvas) {
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(4, 4, 36, 36),
        AppShape.mdRadius,
      );
      canvas.drawRRect(
        rect.shift(const Offset(0, 2)),
        Paint()
          ..color = AppPalette.black.withValues(alpha: 0.35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
      canvas.drawRRect(rect, Paint()..color = color);
      canvas.drawRRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = AppPalette.white,
      );
      _drawCalendarGlyph(canvas, const Rect.fromLTWH(13, 13, 18, 18), onColor);
    }, id: id);
  }

  /// A small round endpoint for replay start/finish.
  Future<MarkerImage> endpointMarker(Color color) async {
    final id = 'endpoint-${color.toARGB32()}';
    final cached = _cached(id);
    if (cached != null) return cached;
    return _render(20, 20, (canvas) {
      final center = const Offset(10, 10);
      canvas.drawCircle(center, 10, Paint()..color = AppPalette.white);
      canvas.drawCircle(
        center,
        7,
        Paint()
          ..color = color
          ..style = PaintingStyle.fill,
      );
    }, id: id);
  }

  /// The direction cone drawn under a moving marker; rotated per annotation.
  Future<MarkerImage> headingBeam(Color color) async {
    final id = 'beam-${color.toARGB32()}';
    final cached = _cached(id);
    if (cached != null) return cached;
    // PeerMarker.vue's beam: a 56 degree cone reaching 77 px from the centre.
    return _render(154, 154, (canvas) {
      final center = const Offset(77, 77);
      const radius = 77.0;
      const halfAngle = 28.0 * math.pi / 180;
      const up = -math.pi / 2;
      final rect = Rect.fromCircle(center: center, radius: radius);
      final path = Path()
        ..moveTo(center.dx, center.dy)
        ..arcTo(rect, up - halfAngle, halfAngle * 2, false)
        ..close();
      canvas.drawPath(
        path,
        Paint()
          ..color = color.withValues(alpha: 0.14)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
      );
      canvas.drawPath(
        path,
        Paint()
          ..shader = ui.Gradient.radial(center, radius, [
            color.withValues(alpha: 0.55),
            color.withValues(alpha: 0.0),
          ]),
      );
    }, id: id);
  }

  ui.Image? _avatarFor(MarkerPerson person) {
    final key = _avatarKey(person);
    if (key == null) return null;
    final loaded = _avatars[key];
    if (loaded != null) return loaded.frames[loaded.frameAt(_clock())];
    if (_avatarFailed.contains(key)) return null;
    if (_avatarPending.add(key)) {
      // Not awaited: the marker shows the initial immediately and the id
      // changes to the photo variant when this completes.
      unawaited(
        _loadAvatar(person).then((art) {
          _avatarPending.remove(key);
          if (art != null) {
            if (_disposed) {
              art.dispose();
            } else {
              _avatars[key] = art;
            }
          } else {
            _avatarFailed.add(key);
          }
          if (!_disposed) notifyListeners();
        }),
      );
    }
    return null;
  }

  /// Whether any loaded picture moves, so the caller knows to keep asking for
  /// fresh bitmaps (see [avatarFrame]).
  bool get hasAnimatedAvatars => _avatars.values.any((art) => art.animated);

  /// When the next animated picture changes frame, or null if none moves. The
  /// caller sleeps until then instead of polling, so a GIF that holds a frame
  /// for a second costs one render per second.
  Duration? get untilNextAvatarFrame {
    final now = _clock();
    Duration? soonest;
    for (final art in _avatars.values) {
      if (!art.animated) continue;
      final wait = art.untilNextFrame(now);
      if (soonest == null || wait < soonest) soonest = wait;
    }
    return soonest;
  }

  /// Which frame of [person]'s picture is showing right now: -1 for a still
  /// or missing one. Callers put it in their cache keys, so a new frame is a
  /// new bitmap and a still picture never re-renders.
  int avatarFrame(MarkerPerson person) {
    final key = _avatarKey(person);
    final art = key == null ? null : _avatars[key];
    return art == null || !art.animated ? -1 : art.frameAt(_clock());
  }

  String? _avatarKey(MarkerPerson person) {
    final urls = avatarCandidateUrls(person.id);
    return urls.isEmpty ? null : urls.join('|');
  }

  Future<AvatarArt?> _loadAvatar(MarkerPerson person) async {
    // The same session cache the people list reads, so a picture is fetched
    // once; it walks the candidates and skips ones that aren't images.
    final urls = avatarCandidateUrls(person.id);
    if (urls.isEmpty) return null;
    final picture = await _pictures.load(urls.join('|'), urls);
    final fetched = picture.bytes;
    return fetched == null ? null : _decode(fetched);
  }

  /// Every frame of a GIF/WebP (a still picture has one), small enough to keep.
  Future<AvatarArt?> _decode(Uint8List bytes) async {
    ui.Codec? codec;
    final frames = <ui.Image>[];
    final delays = <Duration>[];
    try {
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: _avatarDecodeSize,
        allowUpscaling: false,
      );
      final count = math.min(codec.frameCount, _maxAvatarFrames);
      for (var i = 0; i < count; i++) {
        final frame = await codec.getNextFrame();
        frames.add(frame.image);
        delays.add(frame.duration);
      }
      return AvatarArt(frames, delays, _clock());
    } catch (_) {
      for (final frame in frames) {
        frame.dispose();
      }
      return null;
    } finally {
      codec?.dispose();
    }
  }

  /// Identity of a cluster bitmap. Selection is not part of it: the caller
  /// scales the annotation instead of baking another bitmap. The theme style
  /// is, so a theme switch cannot leave the old colours cached under the same
  /// people.
  String _liveId(
    List<MarkerPerson> members,
    bool allStale,
    ClusterStyle style,
    String? speed,
  ) {
    final buffer = StringBuffer('cluster:${style.id}:$allStale:$speed');
    for (final member in members) {
      buffer
        ..write('|')
        ..write(_personToken(member))
        ..write(member.isStale ? ':s' : '');
    }
    return _hashed(buffer.toString());
  }

  String _personToken(MarkerPerson person) {
    final avatar = _avatarKey(person);
    final art = avatar == null ? null : _avatars[avatar];
    final avatarState = avatar == null
        ? 'none'
        : art != null
        ? (art.animated ? 'ready${art.frameAt(_clock())}' : 'ready')
        : _avatarFailed.contains(avatar)
        ? 'failed'
        : 'initial';
    return '${person.id}:${person.name}:$avatarState'
        '${person.isSelf ? ':self' : ''}${person.isStale ? ':stale' : ''}';
  }

  String _hashed(String value) {
    var hash = 0x811c9dc5;
    for (final unit in value.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16);
  }

  Future<MarkerImage> _render(
    double logicalWidth,
    double logicalHeight,
    void Function(Canvas canvas) draw, {
    required String id,
    double anchorOffsetY = 0,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(pixelRatio, pixelRatio);
    draw(canvas);
    final picture = recorder.endRecording();
    final image = await picture.toImage(
      (logicalWidth * pixelRatio).round(),
      (logicalHeight * pixelRatio).round(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    final bytes = data?.buffer.asUint8List() ?? Uint8List(0);
    final marker = MarkerImage(
      id: id,
      width: (logicalWidth * pixelRatio).round(),
      height: (logicalHeight * pixelRatio).round(),
      scale: pixelRatio,
      png: bytes,
      anchorOffsetY: anchorOffsetY,
    );
    _store(marker);
    return marker;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final art in _avatars.values) {
      art.dispose();
    }
    _avatars.clear();
    _icons.clear();
    super.dispose();
  }

  void _drawFace(
    Canvas canvas, {
    required MarkerPerson? person,
    ui.Image? image,
    int overflow = 0,
    required double left,
    required double top,
    required double size,
    required ClusterStyle style,
  }) {
    final rect = Rect.fromLTWH(left, top, size, size);
    final center = rect.center;
    if (person == null) {
      canvas.drawCircle(center, size / 2, Paint()..color = style.chip);
      _drawText(
        canvas,
        '+$overflow',
        center,
        TextStyle(
          color: style.chipText,
          fontSize: AppType.labelSm,
          fontWeight: FontWeight.w700,
        ),
      );
      return;
    }

    final color = person.isStale ? AppPalette.staleDark : userColor(person.id);
    final saturated = person.isStale ? AppPalette.stale : color;
    canvas.drawCircle(center, size / 2, Paint()..color = saturated);
    if (image != null) {
      canvas.save();
      canvas.clipPath(
        Path()..addOval(Rect.fromCircle(center: center, radius: size / 2)),
      );
      _drawImageCover(canvas, image, rect, stale: person.isStale);
      canvas.restore();
    } else {
      _drawText(
        canvas,
        userInitial(person.name),
        center,
        TextStyle(
          color: initialColorFor(saturated),
          fontSize: size * 0.42,
          fontWeight: FontWeight.w700,
        ),
      );
    }
    canvas.drawCircle(
      center,
      size / 2 - 1,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = style.bubble,
    );
  }

  /// Just the photo (or the initial) in a circle, without the badge styling.
  void _drawRoundAvatar(
    Canvas canvas, {
    required MarkerPerson person,
    ui.Image? image,
    required Offset center,
    required double size,
  }) {
    final radius = size / 2;
    final initialBackground = person.isStale
        ? AppPalette.staleDark
        : userColor(person.id);
    final circle = Rect.fromCircle(center: center, radius: radius);
    canvas.save();
    canvas.clipPath(Path()..addOval(circle));
    if (image != null) {
      _drawImageCover(canvas, image, circle, stale: person.isStale);
    } else {
      canvas.drawCircle(center, radius, Paint()..color = initialBackground);
      _drawText(
        canvas,
        userInitial(person.name),
        center,
        TextStyle(
          color: initialColorFor(initialBackground),
          fontSize: size * 0.42,
          fontWeight: FontWeight.w700,
          height: 1,
        ),
      );
    }
    canvas.restore();
  }

  TextPainter _iconPainter(IconData icon, double size, Color color) {
    return TextPainter(
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          fontSize: size,
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
  }

  /// A dark badge with a Material glyph and 10 px white text, as the web draws
  /// its speed and battery pills. Anchored by its right edge or its centre.
  Rect _badge(
    Canvas canvas, {
    required IconData icon,
    required String text,
    required double top,
    required Color background,
    required Color foreground,
    double? right,
    double? centerX,
  }) {
    final iconPainter = _iconPainter(icon, _badgeIconSize, foreground);
    final textPainter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: foreground,
          fontSize: _badgeFontSize,
          fontWeight: FontWeight.w600,
          height: 12 / 10,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final contentWidth = iconPainter.width + _badgeGap + textPainter.width;
    final width = contentWidth + _badgePadX * 2;
    final left = right != null ? right - width : (centerX ?? 0) - width / 2;
    final rect = Rect.fromLTWH(left, top, width, _badgeHeight);
    final pill = RRect.fromRectAndRadius(rect, AppShape.fullRadius);
    canvas.drawShadow(Path()..addRRect(pill), AppPalette.black, 3, false);
    canvas.drawRRect(pill, Paint()..color = background);
    iconPainter.paint(
      canvas,
      Offset(rect.left + _badgePadX, rect.center.dy - iconPainter.height / 2),
    );
    textPainter.paint(
      canvas,
      Offset(
        rect.left + _badgePadX + iconPainter.width + _badgeGap,
        rect.center.dy - textPainter.height / 2,
      ),
    );
    iconPainter.dispose();
    textPainter.dispose();
    return rect;
  }

  void _drawImageCover(
    Canvas canvas,
    ui.Image image,
    Rect target, {
    bool stale = false,
  }) {
    final src = _coverSource(image, target.size);
    final paint = Paint()..filterQuality = FilterQuality.medium;
    if (stale) {
      paint.colorFilter = const ColorFilter.matrix(markerGreyscale);
    }
    canvas.drawImageRect(image, src, target, paint);
  }

  Rect _coverSource(ui.Image image, Size target) {
    final imageRatio = image.width / image.height;
    final targetRatio = target.width / target.height;
    if (imageRatio > targetRatio) {
      final width = image.height * targetRatio;
      return Rect.fromLTWH(
        (image.width - width) / 2,
        0,
        width,
        image.height.toDouble(),
      );
    }
    final height = image.width / targetRatio;
    return Rect.fromLTWH(
      0,
      (image.height - height) / 2,
      image.width.toDouble(),
      height,
    );
  }

  void _drawText(Canvas canvas, String text, Offset center, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(
      canvas,
      center - Offset(painter.width / 2, painter.height / 2),
    );
    painter.dispose();
  }

  void _drawCalendarGlyph(Canvas canvas, Rect rect, Color color) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(rect.left, rect.top + 3, rect.width, rect.height - 3),
      AppShape.fullRadius,
    );
    canvas.drawRRect(body, stroke);
    canvas.drawLine(
      Offset(rect.left, rect.top + 8),
      Offset(rect.right, rect.top + 8),
      stroke,
    );
    canvas.drawLine(
      Offset(rect.left + 4.5, rect.top),
      Offset(rect.left + 4.5, rect.top + 5),
      stroke,
    );
    canvas.drawLine(
      Offset(rect.right - 4.5, rect.top),
      Offset(rect.right - 4.5, rect.top + 5),
      stroke,
    );
    final dot = Paint()..color = color;
    canvas.drawCircle(Offset(rect.left + 5, rect.top + 13), 1.4, dot);
    canvas.drawCircle(Offset(rect.center.dx, rect.top + 13), 1.4, dot);
    canvas.drawCircle(Offset(rect.right - 5, rect.top + 13), 1.4, dot);
  }

  Path _bubblePath({
    required double width,
    required double bubbleHeight,
    required double tailHeight,
  }) {
    const tailHalfWidth = 8.0;
    final radius = bubbleHeight / 2;
    final centerX = width / 2;
    return Path()
      ..moveTo(radius, 0)
      ..lineTo(width - radius, 0)
      ..arcToPoint(
        Offset(width - radius, bubbleHeight),
        radius: Radius.circular(radius),
      )
      ..lineTo(centerX + tailHalfWidth, bubbleHeight)
      ..quadraticBezierTo(
        centerX + 2,
        bubbleHeight + tailHeight * 0.6,
        centerX,
        bubbleHeight + tailHeight,
      )
      ..quadraticBezierTo(
        centerX - 2,
        bubbleHeight + tailHeight * 0.6,
        centerX - tailHalfWidth,
        bubbleHeight,
      )
      ..lineTo(radius, bubbleHeight)
      ..arcToPoint(Offset(radius, 0), radius: Radius.circular(radius))
      ..close();
  }
}
