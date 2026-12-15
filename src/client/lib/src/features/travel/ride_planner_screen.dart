import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:url_launcher/url_launcher.dart';

import '../../core/tokens.dart';
import '../../core/widgets.dart';
import '../../data/models/checkpoint.dart';
import '../../data/models/ride_plan.dart';
import '../tracking/widgets/user_avatar.dart';
import 'ride_planner_controller.dart';

/// Plans a group ride on the server: who drives, who rides with whom, in which
/// order everyone is picked up and dropped, going to a place or coming back
/// from it. The screen only shows [controller]'s state and sends the user's
/// choices to it.
class RidePlannerScreen extends StatefulWidget {
  const RidePlannerScreen({
    super.key,
    required this.controller,
    this.onClosed,
    @visibleForTesting this.openUrl,
  });

  /// Owned by the screen: it is disposed with it.
  final RidePlannerController controller;

  /// Called once when the screen goes away (to close what the controller
  /// used).
  final VoidCallback? onClosed;
  final Future<bool> Function(Uri url)? openUrl;

  @override
  State<RidePlannerScreen> createState() => _RidePlannerScreenState();
}

class _RidePlannerScreenState extends State<RidePlannerScreen> {
  RidePlannerController get _c => widget.controller;

  @override
  void dispose() {
    _c.dispose();
    widget.onClosed?.call();
    super.dispose();
  }

  void _say(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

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
    final going = _c.direction == RideDirection.toPlace;
    if (origin) return going ? 'Live location' : _placeName;
    return going ? _placeName : 'Home';
  }

  Future<void> _pickPlace() async {
    final picked = await showModalBottomSheet<Checkpoint>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final scheme = theme.colorScheme;
        final going = _c.direction == RideDirection.toPlace;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    going ? 'Where is everyone going?' : 'Where do you start?',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (_c.checkpoints.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 4, 20, 20),
                    child: Text(
                      'There are no checkpoints yet. Create one from the '
                      'map, then plan the ride.',
                    ),
                  )
                else
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final checkpoint in _c.checkpoints)
                          ListTile(
                            key: Key('place-option-${checkpoint.id}'),
                            selected: checkpoint.id == _c.place?.id,
                            leading: const Icon(Icons.place_rounded),
                            title: Text(_checkpointLabel(checkpoint)),
                            trailing: checkpoint.id == _c.place?.id
                                ? Icon(
                                    Icons.check_circle_rounded,
                                    color: scheme.primary,
                                  )
                                : null,
                            onTap: () =>
                                Navigator.of(sheetContext).pop(checkpoint),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (picked != null) _c.setPlace(picked);
  }

  /// Lets the user choose where [member] starts or ends. The sheet pops the
  /// choice; [_noChoice] means "back to the default".
  Future<void> _pickLocation(RideMember member, {required bool origin}) async {
    const noChoice = Object();
    final going = _c.direction == RideDirection.toPlace;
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
          required bool selected,
          required Object? value,
          bool enabled = true,
        }) => ListTile(
          key: Key(key),
          enabled: enabled,
          selected: selected,
          leading: Icon(icon),
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
          trailing: selected
              ? Icon(Icons.check_circle_rounded, color: scheme.primary)
              : null,
          onTap: () => Navigator.of(sheetContext).pop(value),
        );

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    origin
                        ? 'Pick up ${_c.objectOf(member.id)} from'
                        : 'Drop ${_c.objectOf(member.id)} at',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      option(
                        key: 'location-option-default',
                        icon: Icons.auto_awesome_rounded,
                        title: 'Automatic',
                        subtitle: origin
                            ? (going
                                  ? 'Their live location'
                                  : 'Where the ride starts')
                            : (going ? 'Where the ride ends' : 'Their home'),
                        selected: current == null,
                        value: noChoice,
                      ),
                      if (origin && going)
                        option(
                          key: 'location-option-live',
                          icon: Icons.my_location_rounded,
                          title: 'Live location',
                          selected: current?.kind == RideLocationKind.live,
                          value: const RideLocation.live(),
                        ),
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
                      option(
                        key: 'location-option-place',
                        icon: Icons.place_rounded,
                        title: _placeName,
                        subtitle: 'The trip\'s place',
                        selected: current?.kind == RideLocationKind.place,
                        value: const RideLocation.place(),
                      ),
                      for (final checkpoint in _c.checkpoints)
                        option(
                          key: 'location-option-${checkpoint.id}',
                          icon: Icons.pin_drop_outlined,
                          title: _checkpointLabel(checkpoint),
                          selected:
                              current?.kind == RideLocationKind.checkpoint &&
                              current?.checkpointId == checkpoint.id,
                          value: RideLocation.checkpoint(checkpoint.id),
                        ),
                    ],
                  ),
                ),
              ],
            ),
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

  Future<void> _pickCar(RideMember passenger) async {
    const anyCar = Object();
    final picked = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final scheme = theme.colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  'Car for ${_c.objectOf(passenger.id)}',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              ListTile(
                key: const Key('car-option-any'),
                selected: passenger.pinnedDriverId == null,
                leading: const Icon(Icons.auto_awesome_rounded),
                title: const Text('Any car'),
                subtitle: const Text('Let the planner choose'),
                trailing: passenger.pinnedDriverId == null
                    ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(anyCar),
              ),
              for (final driver in _c.drivers)
                ListTile(
                  key: Key('car-option-${driver.id}'),
                  selected: driver.id == passenger.pinnedDriverId,
                  leading: UserAvatar(
                    userId: driver.id,
                    name: driver.name,
                    size: 32,
                  ),
                  title: Text(_c.nameOf(driver.id)),
                  subtitle: Text('${driver.passengerSeats} passenger seats'),
                  trailing: driver.id == passenger.pinnedDriverId
                      ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                      : null,
                  onTap: () => Navigator.of(sheetContext).pop(driver.id),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (picked == null) return;
    _c.pinCar(
      passenger.id,
      identical(picked, anyCar) ? null : picked as String,
    );
  }

  Future<void> _showAddSheet() {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final candidates = _c.candidates;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    'Add to the squad',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (candidates.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 4, 20, 20),
                    child: Text('Everyone is already in the squad.'),
                  )
                else
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final user in candidates)
                          ListTile(
                            key: Key('add-member-${user.id}'),
                            leading: UserAvatar(
                              userId: user.id,
                              name: user.name,
                              size: 34,
                            ),
                            title: Text(user.name),
                            subtitle: const Text('Tap to add as a passenger'),
                            trailing: IconButton(
                              key: Key('add-driver-${user.id}'),
                              tooltip: 'Add as a driver',
                              icon: const Icon(Icons.directions_car_rounded),
                              onPressed: () {
                                Navigator.of(sheetContext).pop();
                                _c.addMember(user, driver: true);
                              },
                            ),
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              _c.addMember(user);
                            },
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _pickTime() async {
    final now = DateTime.now();
    final current = _c.departAt?.toLocal() ?? now;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Group Ride Planner'),
            Text(
              'Who drives, who rides with whom',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      body: ListenableBuilder(
        listenable: _c,
        builder: (context, _) => Column(
          children: [
            SizedBox(
              height: 200,
              child: _RouteMapPreview(
                plan: _c.plan,
                place: _c.place,
                dimmed: _c.loading,
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: [
                  _buildTrip(context),
                  const SizedBox(height: 22),
                  _SectionHeader(
                    title: 'Squad & Cars',
                    trailing:
                        '${_plural(_c.members.length, 'person', 'people')} · '
                        '${_plural(_c.drivers.length, 'driver', 'drivers')} · '
                        '${_plural(_c.passengers.length, 'passenger', 'passengers')}',
                  ),
                  const SizedBox(height: 10),
                  _buildSquad(context),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: const Key('add-person'),
                      onPressed: _showAddSheet,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 42),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        shape: const StadiumBorder(),
                        side: BorderSide(color: scheme.outlineVariant),
                        textStyle: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      icon: const Icon(Icons.group_add_rounded, size: 18),
                      label: const Text('Add person'),
                    ),
                  ),
                  const SizedBox(height: 22),
                  const _SectionHeader(title: 'Optimal arrangement'),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _ModeChoice(
                          key: const Key('mode-fastest'),
                          icon: Icons.bolt_rounded,
                          label: 'Fastest total',
                          selected: _c.mode == RideMode.fastestTotal,
                          onTap: () => _c.setMode(RideMode.fastestTotal),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _ModeChoice(
                          key: const Key('mode-balanced'),
                          icon: Icons.balance_rounded,
                          label: 'Balanced detours',
                          selected: _c.mode == RideMode.balancedDetours,
                          onTap: () => _c.setMode(RideMode.balancedDetours),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  ..._buildResult(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrip(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final going = _c.direction == RideDirection.toPlace;
    final place = _c.place;
    final depart = _c.departAt?.toLocal();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _ModeChoice(
                key: const Key('direction-to'),
                icon: Icons.arrow_forward_rounded,
                label: 'To a place',
                selected: going,
                onTap: () => _c.setDirection(RideDirection.toPlace),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _ModeChoice(
                key: const Key('direction-from'),
                icon: Icons.home_rounded,
                label: 'Back home',
                selected: !going,
                onTap: () => _c.setDirection(RideDirection.fromPlace),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(borderRadius: AppShape.lg),
          child: InkWell(
            key: const Key('place-card'),
            onTap: _pickPlace,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: AppShape.md,
                    ),
                    child: Icon(
                      Icons.place_rounded,
                      size: 21,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          going ? 'Destination' : 'Starting from',
                          style: theme.textTheme.bodySmall?.copyWith(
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
                          ),
                        ),
                        Text(
                          going
                              ? 'Everyone is picked up where they are'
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
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            ActionChip(
              key: const Key('depart-pill'),
              avatar: const Icon(Icons.schedule_rounded, size: 16),
              label: Text(
                depart == null ? 'Leave now' : 'Leave ${_clock(depart)}',
              ),
              onPressed: _pickTime,
            ),
            if (depart != null)
              IconButton(
                key: const Key('depart-clear'),
                tooltip: 'Leave now',
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () => _c.setDepartAt(null),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildSquad(BuildContext context) {
    final ordered = [..._c.drivers, ..._c.passengers];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < ordered.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _MemberCard(
              member: ordered[i],
              name: _c.nameOf(ordered[i].id),
              from: _locationLabel(ordered[i], origin: true),
              to: _locationLabel(ordered[i], origin: false),
              car: ordered[i].pinnedDriverId == null
                  ? null
                  : _c.nameOf(ordered[i].pinnedDriverId!),
              canBeDriver: true,
              onSeats: (seats) => _c.setSeats(ordered[i].id, seats),
              onRole: () => _c.setDriver(ordered[i].id, !ordered[i].isDriver),
              onRemove: () => _c.removeMember(ordered[i].id),
              onPickFrom: () => _pickLocation(ordered[i], origin: true),
              onPickTo: () => _pickLocation(ordered[i], origin: false),
              onPickCar: () => _pickCar(ordered[i]),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildResult(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final out = <Widget>[];

    final missing = _c.missing;
    if (missing != null) {
      out.add(
        Notice(
          key: const Key('plan-missing'),
          icon: Icons.info_outline_rounded,
          text: missing,
        ),
      );
      return out;
    }

    for (final blocker in _c.blockers) {
      final member = _c.members.firstWhere((m) => m.id == blocker.userId);
      out.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Notice(
            key: Key('blocker-${blocker.userId}'),
            icon: Icons.warning_amber_rounded,
            text: blocker.message,
            action: TextButton(
              key: Key('blocker-fix-${blocker.userId}'),
              onPressed: () => _pickLocation(
                member,
                origin: _c.direction == RideDirection.toPlace,
              ),
              child: const Text('Choose'),
            ),
          ),
        ),
      );
    }
    if (out.isNotEmpty) return out;

    final plan = _c.plan;
    final error = _c.error;
    if (error != null) {
      out.add(
        Notice(
          key: const Key('plan-error'),
          icon: Icons.error_outline_rounded,
          text: _c.describeError(error),
          action: TextButton(
            key: const Key('retry-plan'),
            onPressed: _c.loading ? null : _c.retry,
            child: const Text('Try again'),
          ),
        ),
      );
    }
    if (plan == null) {
      if (_c.loading) {
        out.add(
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: CircularProgressIndicator(key: Key('plan-loading')),
            ),
          ),
        );
      }
      return out;
    }

    if (_c.loading) {
      out.add(const LinearProgressIndicator(key: Key('plan-refreshing')));
      out.add(const SizedBox(height: 8));
    }
    out.add(
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Text(
          '${_duration(plan.totalDurationS)} of driving'
          '${plan.cars.length > 1 ? ' · longest ride ${_duration(plan.longestDurationS)}' : ''}',
          key: const Key('plan-summary'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
    out.add(const SizedBox(height: 10));
    for (final warning in plan.warnings) {
      out.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Notice(
            key: Key('warning-${warning.code}'),
            icon: Icons.warning_amber_rounded,
            text: _c.describeWarning(warning),
            action: warning.code == 'stale_gps_location'
                ? TextButton(
                    key: const Key('refresh-positions'),
                    onPressed: _c.loading ? null : _c.refreshPositions,
                    child: const Text('Refresh'),
                  )
                : null,
          ),
        ),
      );
    }
    final colors = [
      scheme.primary,
      scheme.tertiary,
      scheme.secondary,
      scheme.error,
    ];
    out.add(
      Opacity(
        opacity: _c.loading ? 0.5 : 1,
        child: Column(
          children: [
            for (var i = 0; i < plan.cars.length; i++) ...[
              _RouteCard(
                car: plan.cars[i],
                color: colors[i % colors.length],
                nameOf: _c.nameOf,
                objectOf: _c.objectOf,
                onOpenMaps: () => _openMaps(plan.cars[i]),
                onCopy: () => _copyLink(plan.cars[i]),
              ),
              const SizedBox(height: 12),
            ],
          ],
        ),
      ),
    );
    return out;
  }
}

String _plural(int count, String one, String many) =>
    '$count ${count == 1 ? one : many}';

String _clock(DateTime time) {
  final local = time.toLocal();
  return '${local.hour}:${local.minute.toString().padLeft(2, '0')}';
}

String _duration(int seconds) {
  final minutes = (seconds / 60).round();
  if (minutes < 60) return '$minutes min';
  return '${minutes ~/ 60} h ${(minutes % 60).toString().padLeft(2, '0')} min';
}

String _distance(int meters) => '${(meters / 1000).toStringAsFixed(1)} km';

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.trailing});

  final String title;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 2,
        children: [
          Text(
            title,
            style: theme.textTheme.labelLarge?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
            ),
          ),
          if (trailing != null)
            Text(
              trailing!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

class _MemberCard extends StatelessWidget {
  const _MemberCard({
    required this.member,
    required this.name,
    required this.from,
    required this.to,
    required this.car,
    required this.canBeDriver,
    required this.onSeats,
    required this.onRole,
    required this.onRemove,
    required this.onPickFrom,
    required this.onPickTo,
    required this.onPickCar,
  });

  final RideMember member;
  final String name;
  final String from;
  final String to;

  /// Name of the car the passenger is locked to, if any.
  final String? car;
  final bool canBeDriver;
  final ValueChanged<int> onSeats;
  final VoidCallback onRole;
  final VoidCallback onRemove;
  final VoidCallback onPickFrom;
  final VoidCallback onPickTo;
  final VoidCallback onPickCar;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final driver = member.isDriver;
    final id = member.id;
    return SizedBox(
      width: 196,
      child: Card(
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: AppShape.lg,
          side: BorderSide(
            color: driver
                ? scheme.primary.withValues(alpha: 0.5)
                : scheme.outlineVariant,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 4, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  AppBadge(
                    text: driver ? 'Driver' : 'Passenger',
                    background: driver
                        ? scheme.primaryContainer
                        : scheme.secondaryContainer,
                    foreground: driver
                        ? scheme.onPrimaryContainer
                        : scheme.onSecondaryContainer,
                  ),
                  const Spacer(),
                  PopupMenuButton<String>(
                    key: Key('member-menu-$id'),
                    tooltip: 'More',
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      Icons.more_vert_rounded,
                      size: 18,
                      color: scheme.onSurfaceVariant,
                    ),
                    onSelected: (value) =>
                        value == 'remove' ? onRemove() : onRole(),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        key: Key('member-role-$id'),
                        value: 'role',
                        child: Text(driver ? 'Make passenger' : 'Make driver'),
                      ),
                      PopupMenuItem(
                        key: Key('member-remove-$id'),
                        value: 'remove',
                        child: const Text('Remove'),
                      ),
                    ],
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        UserAvatar(
                          userId: id,
                          name: member.name,
                          size: 38,
                          ringColor: driver ? scheme.primary : null,
                          ringWidth: driver ? 2 : 0,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (driver) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          borderRadius: AppShape.full,
                        ),
                        child: Row(
                          children: [
                            _SeatButton(
                              key: Key('seats-minus-$id'),
                              icon: Icons.remove_rounded,
                              tooltip: 'Fewer seats',
                              onTap: member.passengerSeats > 1
                                  ? () => onSeats(member.passengerSeats - 1)
                                  : null,
                            ),
                            Expanded(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      '${member.passengerSeats}',
                                      key: Key('seats-value-$id'),
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      'seats',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            _SeatButton(
                              key: Key('seats-plus-$id'),
                              icon: Icons.add_rounded,
                              tooltip: 'More seats',
                              onTap: member.passengerSeats < kMaxPassengerSeats
                                  ? () => onSeats(member.passengerSeats + 1)
                                  : null,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                    ] else ...[
                      _ChoicePill(
                        key: Key('car-selector-$id'),
                        icon: Icons.directions_car_outlined,
                        label: 'Car: ${car ?? 'Any'}',
                        onTap: onPickCar,
                      ),
                      const SizedBox(height: 6),
                    ],
                    _ChoicePill(
                      key: Key('from-selector-$id'),
                      icon: Icons.trip_origin_rounded,
                      label: 'From: $from',
                      onTap: onPickFrom,
                    ),
                    const SizedBox(height: 6),
                    _ChoicePill(
                      key: Key('to-selector-$id'),
                      icon: Icons.place_outlined,
                      label: 'To: $to',
                      onTap: onPickTo,
                    ),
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

class _SeatButton extends StatelessWidget {
  const _SeatButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      icon: Icon(icon, size: 16, color: scheme.onSurface),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 30, height: 30),
      style: IconButton.styleFrom(
        backgroundColor: scheme.surfaceContainerHigh,
        shape: const CircleBorder(),
      ),
    );
  }
}

class _ChoicePill extends StatelessWidget {
  const _ChoicePill({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest,
      borderRadius: AppShape.full,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            children: [
              Icon(icon, size: 14, color: scheme.onSurfaceVariant),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(
                Icons.expand_more_rounded,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeChoice extends StatelessWidget {
  const _ModeChoice({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = selected
        ? scheme.onSecondaryContainer
        : scheme.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? scheme.secondaryContainer : scheme.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: AppShape.lg,
          side: BorderSide(
            color: selected
                ? scheme.primary.withValues(alpha: 0.6)
                : scheme.outlineVariant,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 48,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 16, color: foreground),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: foreground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RouteCard extends StatelessWidget {
  const _RouteCard({
    required this.car,
    required this.color,
    required this.nameOf,
    required this.objectOf,
    required this.onOpenMaps,
    required this.onCopy,
  });

  final RideCar car;
  final Color color;
  final String Function(String userId) nameOf;
  final String Function(String userId) objectOf;
  final VoidCallback onOpenMaps;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final driverName = nameOf(car.driverId);
    final extra = car.extraMinutes;
    return Card(
      key: Key('route-${car.driverId}'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: AppShape.lg),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 4, color: color),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        UserAvatar(
                          userId: car.driverId,
                          name: driverName,
                          size: 36,
                          ringColor: color,
                          ringWidth: 2,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '$driverName (driver)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                '${car.seatsUsed} of ${car.seatsTotal} seats · '
                                '${_distance(car.totalDistanceM)}'
                                '${extra > 0 ? ' · +$extra min for riders' : ''}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _duration(car.totalDurationS),
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _RouteTimeline(car: car, color: color, objectOf: objectOf),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.tonalIcon(
                            key: Key('open-maps-${car.driverId}'),
                            onPressed: onOpenMaps,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 42),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              shape: const StadiumBorder(),
                            ),
                            icon: const Icon(
                              Icons.navigation_rounded,
                              size: 17,
                            ),
                            label: const Text(
                              'Open in Maps',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: Key('copy-link-${car.driverId}'),
                            onPressed: onCopy,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 42),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              shape: const StadiumBorder(),
                              side: BorderSide(color: scheme.outlineVariant),
                            ),
                            icon: const Icon(Icons.link_rounded, size: 16),
                            label: const Text(
                              'Copy link',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RouteTimeline extends StatelessWidget {
  const _RouteTimeline({
    required this.car,
    required this.color,
    required this.objectOf,
  });

  final RideCar car;
  final Color color;
  final String Function(String userId) objectOf;

  /// Minutes a position may be old before the timeline says so.
  static const _staleAfterS = 15 * 60;

  String _text(RideStop stop) {
    switch (stop.type) {
      case RideStopType.start:
        final age = stop.fixAgeS;
        return 'Start · ${stop.label}'
            '${age != null && age > _staleAfterS ? ' · position ${(age / 60).round()} min old' : ''}';
      case RideStopType.pickup:
        // The rider's detour is the same on pickup and dropoff: say it once.
        final detour = (stop.detourDeltaS / 60).round();
        return 'Pick up ${objectOf(stop.userId)} · ${stop.label}'
            '${detour >= 1 ? ' · +$detour min' : ''}';
      case RideStopType.dropoff:
        return 'Drop off ${objectOf(stop.userId)} · ${stop.label}';
      case RideStopType.destination:
        final riders = stop.passengerIds;
        return 'Arrive · ${stop.label}'
            '${riders.isEmpty ? '' : ' (with ${riders.map(objectOf).join(', ')})'}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final stops = car.stops;
    return Stack(
      children: [
        Positioned(
          left: 3,
          top: 8,
          bottom: 10,
          child: Container(
            width: 2,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.35),
              borderRadius: AppShape.full,
            ),
          ),
        ),
        Column(
          children: [
            for (var i = 0; i < stops.length; i++)
              Padding(
                padding: EdgeInsets.only(
                  bottom: i == stops.length - 1 ? 0 : 10,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: color,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 44,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          _clock(stops[i].eta),
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          _text(stops[i]),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// The routes drawn from the server's polylines, fitted to the box. A simple
/// local drawing: no map tiles, so it needs no token and works offline.
class _RouteMapPreview extends StatelessWidget {
  const _RouteMapPreview({
    required this.plan,
    required this.place,
    required this.dimmed,
  });

  final RidePlan? plan;
  final Checkpoint? place;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = [
      scheme.primary,
      scheme.tertiary,
      scheme.secondary,
      scheme.error,
    ];
    return Semantics(
      label: 'Route preview',
      child: ColoredBox(
        color: scheme.surfaceContainerHigh,
        child: CustomPaint(
          key: const Key('route-map'),
          size: Size.infinite,
          painter: _RouteMapPainter(
            lines: [
              for (final car in plan?.cars ?? const <RideCar>[]) car.line,
            ],
            stops: [
              for (final car in plan?.cars ?? const <RideCar>[])
                [for (final stop in car.stops) stop.position],
            ],
            place: place?.center,
            colors: colors,
            background: scheme.surfaceContainerHigh,
            grid: scheme.outlineVariant.withValues(alpha: 0.35),
            placeColor: scheme.onSurface,
            alpha: dimmed ? 0.45 : 1,
          ),
          child: plan == null
              ? Center(
                  child: Text(
                    place == null
                        ? 'Pick a place to see the route'
                        : 'The route will show here',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

class _RouteMapPainter extends CustomPainter {
  _RouteMapPainter({
    required this.lines,
    required this.stops,
    required this.place,
    required this.colors,
    required this.background,
    required this.grid,
    required this.placeColor,
    required this.alpha,
  });

  final List<List<LatLng>> lines;
  final List<List<LatLng>> stops;
  final LatLng? place;
  final List<Color> colors;
  final Color background;
  final Color grid;
  final Color placeColor;
  final double alpha;

  @override
  void paint(Canvas canvas, Size size) {
    final points = <LatLng>[
      for (final line in lines) ...line,
      for (final group in stops) ...group,
      ?place,
    ];
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 32) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (var y = 0.0; y < size.height; y += 32) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    if (points.isEmpty) return;

    var minLat = points.first.latitude, maxLat = minLat;
    var minLng = points.first.longitude, maxLng = minLng;
    for (final p in points) {
      minLat = math.min(minLat, p.latitude);
      maxLat = math.max(maxLat, p.latitude);
      minLng = math.min(minLng, p.longitude);
      maxLng = math.max(maxLng, p.longitude);
    }
    // Degrees of longitude are shorter away from the equator.
    final lngScale = math.cos((minLat + maxLat) / 2 * math.pi / 180);
    final spanX = math.max((maxLng - minLng) * lngScale, 1e-5);
    final spanY = math.max(maxLat - minLat, 1e-5);
    const pad = 28.0;
    final scale = math.min(
      (size.width - pad * 2) / spanX,
      (size.height - pad * 2) / spanY,
    );
    final offsetX = (size.width - spanX * scale) / 2;
    final offsetY = (size.height - spanY * scale) / 2;
    Offset project(LatLng p) => Offset(
      offsetX + (p.longitude - minLng) * lngScale * scale,
      offsetY + (maxLat - p.latitude) * scale,
    );

    for (var i = 0; i < lines.length; i++) {
      final color = colors[i % colors.length].withValues(alpha: alpha);
      final path = Path();
      final line = lines[i].isEmpty ? stops[i] : lines[i];
      for (var j = 0; j < line.length; j++) {
        final o = project(line[j]);
        j == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      for (final stop in stops[i]) {
        final o = project(stop);
        canvas.drawCircle(o, 5, Paint()..color = background);
        canvas.drawCircle(o, 3.5, Paint()..color = color);
      }
    }
    final target = place;
    if (target != null) {
      final o = project(target);
      canvas.drawCircle(o, 8, Paint()..color = background);
      canvas.drawCircle(
        o,
        6,
        Paint()..color = placeColor.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_RouteMapPainter old) =>
      old.lines != lines ||
      old.stops != stops ||
      old.place != place ||
      old.alpha != alpha ||
      old.colors != colors;
}
