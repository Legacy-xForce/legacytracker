import 'package:flutter/material.dart';

import '../../core/tokens.dart';
import '../../core/widgets.dart';
import '../tracking/widgets/user_avatar.dart';

/// Which arrangement of people and cars the planner is showing.
enum _PlanningMode { fastest, balanced }

const _destinationName = 'Lakeside Cabin';
const _trainStationName = 'Train Station';
const _dropoffOptions = [_destinationName, _trainStationName];
const _extraNames = ['Alex', 'Priya', 'Noah', 'Zoe', 'Omar', 'Ivy'];

/// One person in the squad: either a driver (with the car's seats) or a
/// passenger waiting for a lift.
class _PlannerPerson {
  _PlannerPerson({
    required this.id,
    required this.name,
    required this.isDriver,
    this.seats = 0,
    this.carId,
    this.dropoff = _destinationName,
  });

  final String id;
  final String name;
  final bool isDriver;
  int seats;
  String? carId;
  String dropoff;
}

class _RouteStop {
  const _RouteStop(this.time, this.label);

  final String time;
  final String label;
}

/// One car's suggested route: who drives, how full it is, and the stops in
/// order.
class _CarRoute {
  const _CarRoute({
    required this.driverId,
    required this.driverName,
    required this.seatsUsed,
    required this.seatsTotal,
    required this.distanceKm,
    required this.durationMinutes,
    required this.stops,
  });

  final String driverId;
  final String driverName;
  final int seatsUsed;
  final int seatsTotal;
  final double distanceKm;
  final int durationMinutes;
  final List<_RouteStop> stops;

  String get distanceLabel => '${distanceKm.toStringAsFixed(1)} km';
  String get durationLabel => '$durationMinutes min';
}

/// Sample data so the screen can be previewed before routing exists on the
/// backend. The real planner will replace this with live locations and homes.
List<_PlannerPerson> _defaultPeople() => [
  _PlannerPerson(id: 'you', name: 'You', isDriver: true, seats: 4),
  _PlannerPerson(id: 'maya', name: 'Maya', isDriver: true, seats: 3),
  _PlannerPerson(id: 'leo', name: 'Leo', isDriver: false, carId: 'you'),
  _PlannerPerson(id: 'sam', name: 'Sam', isDriver: false, carId: 'maya'),
  _PlannerPerson(
    id: 'nora',
    name: 'Nora',
    isDriver: false,
    carId: 'maya',
    dropoff: _trainStationName,
  ),
];

/// A preview of the group ride planner: splits a squad across cars and shows
/// the suggested route for each one. All data is mock until the backend can
/// calculate real routes.
class RidePlannerScreen extends StatefulWidget {
  const RidePlannerScreen({super.key});

  @override
  State<RidePlannerScreen> createState() => _RidePlannerScreenState();
}

class _RidePlannerScreenState extends State<RidePlannerScreen> {
  static const _startMinuteOfDay = 21 * 60 + 48;
  static const _fastestBaseMinutes = [19, 16];
  static const _balancedBaseMinutes = [20, 15];
  static const _fastestBaseKm = [16.0, 10.5];
  static const _balancedBaseKm = [15.0, 13.0];

  _PlanningMode _mode = _PlanningMode.fastest;
  late List<_PlannerPerson> _people = _defaultPeople();
  int _guestSequence = 0;

  List<_PlannerPerson> get _drivers => [
    for (final person in _people)
      if (person.isDriver) person,
  ];

  List<_PlannerPerson> get _passengers => [
    for (final person in _people)
      if (!person.isDriver) person,
  ];

  List<_PlannerPerson> _passengersFor(_PlannerPerson driver) => [
    for (final passenger in _passengers)
      if (passenger.carId == driver.id) passenger,
  ];

  int _freeSeats(_PlannerPerson driver) {
    final used = 1 + _passengersFor(driver).length;
    return driver.seats > used ? driver.seats - used : 0;
  }

  bool get _hasCustomDropoff =>
      _passengers.any((passenger) => passenger.dropoff != _destinationName);

  int _baseMinutes(int index, _PlanningMode mode) {
    final table = mode == _PlanningMode.fastest
        ? _fastestBaseMinutes
        : _balancedBaseMinutes;
    return table[index < table.length ? index : table.length - 1];
  }

  double _baseKm(int index, _PlanningMode mode) {
    final table = mode == _PlanningMode.fastest
        ? _fastestBaseKm
        : _balancedBaseKm;
    return table[index < table.length ? index : table.length - 1];
  }

  static String _clock(int minuteOfDay) {
    final minutes = minuteOfDay % (24 * 60);
    final hours = minutes ~/ 60;
    final remainder = minutes % 60;
    return '$hours:${remainder.toString().padLeft(2, '0')}';
  }

  List<_CarRoute> get _routes {
    final drivers = _drivers;
    final routes = <_CarRoute>[];
    for (var i = 0; i < drivers.length; i++) {
      final driver = drivers[i];
      final riders = _passengersFor(driver);
      var duration = _baseMinutes(i, _mode);
      var distance = _baseKm(i, _mode);
      var clock = _startMinuteOfDay;
      final stops = <_RouteStop>[
        _RouteStop(
          _clock(clock),
          driver.id == 'you'
              ? 'Start · Your live GPS'
              : "Start · ${driver.name}'s live GPS",
        ),
      ];
      for (final rider in riders) {
        duration += 2;
        distance += 0.9;
        clock += 2;
        stops.add(
          _RouteStop(_clock(clock), 'Pick up ${rider.name} · +2 min detour'),
        );
        if (rider.dropoff != _destinationName) {
          duration += 3;
          distance += 1.2;
          clock += 3;
          stops.add(
            _RouteStop(
              _clock(clock),
              'Drop off ${rider.name} · ${rider.dropoff}',
            ),
          );
        }
      }
      stops.add(
        _RouteStop(
          _clock(_startMinuteOfDay + duration),
          'Arrive at $_destinationName',
        ),
      );
      routes.add(
        _CarRoute(
          driverId: driver.id,
          driverName: driver.name,
          seatsUsed: 1 + riders.length,
          seatsTotal: driver.seats,
          distanceKm: distance,
          durationMinutes: duration,
          stops: stops,
        ),
      );
    }
    return routes;
  }

  int get _totalMinutes =>
      _routes.fold(0, (sum, route) => sum + route.durationMinutes);

  int get _longestMinutes => _routes.fold(
    0,
    (max, route) => route.durationMinutes > max ? route.durationMinutes : max,
  );

  String get _arrangementSummary {
    final total = _totalMinutes;
    if (_hasCustomDropoff) {
      return '$total min of driving · custom drop-offs included';
    }
    return '$total min of driving · longest ride $_longestMinutes min';
  }

  void _showPreviewMessage(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _reset() {
    setState(() {
      _mode = _PlanningMode.fastest;
      _people = _defaultPeople();
      _guestSequence = 0;
    });
    _showPreviewMessage('Plan reset to the sample setup.');
  }

  void _selectMode(_PlanningMode mode) {
    if (mode == _mode) return;
    setState(() => _mode = mode);
  }

  String _nextName() {
    final taken = {for (final person in _people) person.name.toLowerCase()};
    for (final name in _extraNames) {
      if (!taken.contains(name.toLowerCase())) return name;
    }
    return 'Guest ${_people.length + 1}';
  }

  void _changeSeats(_PlannerPerson driver, int delta) {
    final next = driver.seats + delta;
    if (next < 1 || next > 8) return;
    if (delta < 0) {
      final assigned = _passengersFor(driver);
      final overflow = (1 + assigned.length) - next;
      if (overflow > 0) {
        final others = [
          for (final other in _drivers)
            if (other.id != driver.id) other,
        ];
        final available = others.fold<int>(
          0,
          (sum, other) => sum + _freeSeats(other),
        );
        if (available < overflow) {
          _showPreviewMessage(
            '${driver.name} needs at least ${1 + assigned.length} seats for '
            'the riders. Move a passenger first.',
          );
          return;
        }
        var remaining = overflow;
        for (final rider in assigned.reversed) {
          if (remaining == 0) break;
          for (final other in others) {
            if (_freeSeats(other) > 0) {
              rider.carId = other.id;
              remaining--;
              break;
            }
          }
        }
      }
    }
    setState(() => driver.seats = next);
  }

  void _assignCar(_PlannerPerson passenger, _PlannerPerson driver) {
    if (passenger.carId == driver.id) return;
    if (_freeSeats(driver) <= 0) {
      _showPreviewMessage(
        '${driver.name} is full. Add seats or pick another car.',
      );
      return;
    }
    setState(() => passenger.carId = driver.id);
  }

  void _addPassenger() {
    _PlannerPerson? target;
    for (final driver in _drivers) {
      if (_freeSeats(driver) > 0 &&
          (target == null || _freeSeats(driver) > _freeSeats(target))) {
        target = driver;
      }
    }
    if (target == null) {
      _showPreviewMessage('No spare seats. Add a car or add seats first.');
      return;
    }
    final name = _nextName();
    setState(() {
      _people.add(
        _PlannerPerson(
          id: 'guest-${++_guestSequence}',
          name: name,
          isDriver: false,
          carId: target!.id,
        ),
      );
    });
    _showPreviewMessage('Added $name as a passenger.');
  }

  void _addDriver() {
    final name = _nextName();
    setState(() {
      _people.add(
        _PlannerPerson(
          id: 'guest-${++_guestSequence}',
          name: name,
          isDriver: true,
          seats: 4,
        ),
      );
    });
    _showPreviewMessage('Added $name as a driver with 4 seats.');
  }

  Future<void> _showAddSheet() {
    final theme = Theme.of(context);
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Add to squad',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            ListTile(
              key: const Key('add-passenger-option'),
              leading: const Icon(Icons.person_add_alt_1_rounded),
              title: const Text('Add passenger'),
              subtitle: const Text('Needs a ride to $_destinationName'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _addPassenger();
              },
            ),
            ListTile(
              key: const Key('add-driver-option'),
              leading: const Icon(Icons.directions_car_rounded),
              title: const Text('Add driver & car'),
              subtitle: const Text('Starts with 4 seats'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _addDriver();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _pickCar(_PlannerPerson passenger) {
    final drivers = _drivers;
    return showModalBottomSheet<void>(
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
                  'Ride with ${passenger.name}',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final driver in drivers)
                ListTile(
                  key: Key('car-option-${driver.id}'),
                  selected: driver.id == passenger.carId,
                  leading: UserAvatar(
                    userId: driver.id,
                    name: driver.name,
                    size: 32,
                    ringColor: driver.id == passenger.carId
                        ? scheme.primary
                        : null,
                    ringWidth: driver.id == passenger.carId ? 2 : 0,
                  ),
                  title: Text(driver.name),
                  subtitle: Text(
                    '${1 + _passengersFor(driver).length} of ${driver.seats} '
                    'seats used'
                    '${_freeSeats(driver) == 0 ? ' · full' : ''}',
                  ),
                  trailing: driver.id == passenger.carId
                      ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                      : null,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _assignCar(passenger, driver);
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Future<void> _pickDropoff(_PlannerPerson passenger) {
    return showModalBottomSheet<void>(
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
                  'Drop off ${passenger.name}',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final option in _dropoffOptions)
                ListTile(
                  key: Key('dropoff-option-$option'),
                  selected: passenger.dropoff == option,
                  leading: Icon(
                    option == _destinationName
                        ? Icons.cabin_rounded
                        : Icons.train_rounded,
                  ),
                  title: Text(option),
                  subtitle: Text(
                    option == _destinationName
                        ? 'Continue to the group destination'
                        : 'Custom stop on the way',
                  ),
                  trailing: passenger.dropoff == option
                      ? Icon(Icons.check_circle_rounded, color: scheme.primary)
                      : null,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    setState(() => passenger.dropoff = option);
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final drivers = _drivers;
    final passengers = _passengers;
    final routes = _routes;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Group Ride Planner'),
            Text(
              'Route Optimizer · Customize & Plan',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton.icon(
              onPressed: _reset,
              icon: const Icon(Icons.restart_alt_rounded, size: 18),
              label: const Text('Reset'),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          SizedBox(
            height: 220,
            child: _RouteMapPreview(
              mode: _mode,
              routes: routes,
              drivers: drivers,
              passengers: passengers,
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                _DestinationCard(
                  onEdit: () => _showPreviewMessage(
                    'Editing the destination is coming soon.',
                  ),
                ),
                const SizedBox(height: 22),
                _SectionHeader(
                  title: 'Squad & Cars Setup',
                  trailing:
                      '${_people.length} People · ${drivers.length} Drivers · '
                      '${passengers.length} Passengers',
                ),
                const SizedBox(height: 10),
                _SquadSetupRow(
                  drivers: drivers,
                  passengers: passengers,
                  onSeatsChanged: _changeSeats,
                  onPickCar: _pickCar,
                  onPickDropoff: _pickDropoff,
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    key: const Key('add-person-car'),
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
                    label: const Text('+ Add Person / Car'),
                  ),
                ),
                const SizedBox(height: 22),
                const _SectionHeader(title: 'Optimal arrangement'),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _ModeChoice(
                        icon: Icons.bolt_rounded,
                        label: 'Fastest total',
                        selected: _mode == _PlanningMode.fastest,
                        onTap: () => _selectMode(_PlanningMode.fastest),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _ModeChoice(
                        icon: Icons.balance_rounded,
                        label: 'Balanced detours',
                        selected: _mode == _PlanningMode.balanced,
                        onTap: () => _selectMode(_PlanningMode.balanced),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Text(
                    _arrangementSummary,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                for (var i = 0; i < routes.length; i++) ...[
                  _RouteCard(
                    route: routes[i],
                    routeColor: i == 0
                        ? scheme.primary
                        : i == 1
                        ? scheme.tertiary
                        : scheme.secondary,
                    onOpenMaps: () => _showPreviewMessage(
                      'Opening turn-by-turn maps is coming soon.',
                    ),
                    onShare: () =>
                        _showPreviewMessage('Sharing the plan is coming soon.'),
                  ),
                  const SizedBox(height: 12),
                ],
                const SizedBox(height: 4),
                const Notice(
                  icon: Icons.info_outline_rounded,
                  text:
                      'Preview with sample data. Live routing, homes and car '
                      'assignments will be connected to the backend later.',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DestinationCard extends StatelessWidget {
  const _DestinationCard({required this.onEdit});

  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      shape: RoundedRectangleBorder(borderRadius: AppShape.lg),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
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
                        'Destination',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        _destinationName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: onEdit,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: const Text('Edit'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                StatChip(
                  icon: Icons.my_location_rounded,
                  label: 'Live GPS (Active)',
                ),
                StatChip(icon: Icons.bookmark_rounded, label: 'Saved place'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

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

class _SquadSetupRow extends StatelessWidget {
  const _SquadSetupRow({
    required this.drivers,
    required this.passengers,
    required this.onSeatsChanged,
    required this.onPickCar,
    required this.onPickDropoff,
  });

  final List<_PlannerPerson> drivers;
  final List<_PlannerPerson> passengers;
  final void Function(_PlannerPerson driver, int delta) onSeatsChanged;
  final ValueChanged<_PlannerPerson> onPickCar;
  final ValueChanged<_PlannerPerson> onPickDropoff;

  @override
  Widget build(BuildContext context) {
    final ordered = [...drivers, ...passengers];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < ordered.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            if (ordered[i].isDriver)
              _DriverSetupCard(
                driver: ordered[i],
                onSeatsChanged: (delta) => onSeatsChanged(ordered[i], delta),
              )
            else
              _PassengerSetupCard(
                passenger: ordered[i],
                drivers: drivers,
                onPickCar: () => onPickCar(ordered[i]),
                onPickDropoff: () => onPickDropoff(ordered[i]),
              ),
          ],
        ],
      ),
    );
  }
}

class _DriverSetupCard extends StatelessWidget {
  const _DriverSetupCard({required this.driver, required this.onSeatsChanged});

  final _PlannerPerson driver;
  final ValueChanged<int> onSeatsChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      width: 196,
      child: Card(
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: AppShape.lg,
          side: BorderSide(color: scheme.primary.withValues(alpha: 0.5)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  AppBadge(
                    text: 'Driver',
                    background: scheme.primaryContainer,
                    foreground: scheme.onPrimaryContainer,
                  ),
                  const Spacer(),
                  Icon(
                    Icons.directions_car_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  UserAvatar(
                    userId: driver.id,
                    name: driver.name,
                    size: 38,
                    ringColor: scheme.primary,
                    ringWidth: 2,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          driver.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          'Driving',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: AppShape.full,
                ),
                child: Row(
                  children: [
                    _SeatButton(
                      key: Key('seats-minus-${driver.id}'),
                      icon: Icons.remove_rounded,
                      tooltip: 'Fewer seats',
                      onTap: () => onSeatsChanged(-1),
                    ),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${driver.seats}',
                              key: Key('seats-value-${driver.id}'),
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'seats',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    _SeatButton(
                      key: Key('seats-plus-${driver.id}'),
                      icon: Icons.add_rounded,
                      tooltip: 'More seats',
                      onTap: () => onSeatsChanged(1),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'To: $_destinationName',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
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
  final VoidCallback onTap;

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

class _PassengerSetupCard extends StatelessWidget {
  const _PassengerSetupCard({
    required this.passenger,
    required this.drivers,
    required this.onPickCar,
    required this.onPickDropoff,
  });

  final _PlannerPerson passenger;
  final List<_PlannerPerson> drivers;
  final VoidCallback onPickCar;
  final VoidCallback onPickDropoff;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    _PlannerPerson? car;
    for (final driver in drivers) {
      if (driver.id == passenger.carId) {
        car = driver;
        break;
      }
    }
    return SizedBox(
      width: 196,
      child: Card(
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: AppShape.lg,
          side: BorderSide(color: scheme.outlineVariant),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  AppBadge(
                    text: 'Passenger',
                    background: scheme.secondaryContainer,
                    foreground: scheme.onSecondaryContainer,
                  ),
                  const Spacer(),
                  Icon(
                    Icons.airline_seat_recline_normal_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  UserAvatar(
                    userId: passenger.id,
                    name: passenger.name,
                    size: 38,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          passenger.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          'Needs ride',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _ChoicePill(
                key: Key('car-selector-${passenger.id}'),
                icon: Icons.directions_car_outlined,
                label: 'Car: ${car?.name ?? 'Unassigned'}',
                onTap: onPickCar,
              ),
              const SizedBox(height: 6),
              _ChoicePill(
                key: Key('dropoff-selector-${passenger.id}'),
                icon: Icons.place_outlined,
                label: 'Drop: ${passenger.dropoff}',
                onTap: onPickDropoff,
              ),
            ],
          ),
        ),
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
    required this.route,
    required this.routeColor,
    required this.onOpenMaps,
    required this.onShare,
  });

  final _CarRoute route;
  final Color routeColor;
  final VoidCallback onOpenMaps;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: AppShape.lg),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 4, color: routeColor),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        UserAvatar(
                          userId: route.driverId,
                          name: route.driverName,
                          size: 36,
                          ringColor: routeColor,
                          ringWidth: 2,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${route.driverName} (driver)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                '${route.seatsUsed} of '
                                '${route.seatsTotal} seats · '
                                '${route.distanceLabel}',
                                maxLines: 1,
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
                          route.durationLabel,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _RouteTimeline(stops: route.stops, color: routeColor),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.tonalIcon(
                            onPressed: onOpenMaps,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 42),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              shape: const StadiumBorder(),
                              textStyle: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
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
                            onPressed: onShare,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 42),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              shape: const StadiumBorder(),
                              side: BorderSide(color: scheme.outlineVariant),
                              textStyle: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            icon: const Icon(Icons.ios_share_rounded, size: 16),
                            label: const Text(
                              'Share Plan',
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
  const _RouteTimeline({required this.stops, required this.color});

  final List<_RouteStop> stops;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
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
                      width: 40,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          stops[i].time,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          stops[i].label,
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

/// A stylised, theme-coloured map preview: roads, a river and the suggested
/// routes for each car. Real map tiles and road routing arrive with the
/// backend; drawing this locally keeps the preview independent of tokens.
class _RouteMapPreview extends StatelessWidget {
  const _RouteMapPreview({
    required this.mode,
    required this.routes,
    required this.drivers,
    required this.passengers,
  });

  final _PlanningMode mode;
  final List<_CarRoute> routes;
  final List<_PlannerPerson> drivers;
  final List<_PlannerPerson> passengers;

  static const _passengerAlignments = [
    Alignment(-0.28, 0.04),
    Alignment(-0.04, 0.32),
    Alignment(0.28, -0.08),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final people = routes.fold<int>(0, (sum, route) => sum + route.seatsUsed);

    return Semantics(
      label:
          'Preview map showing suggested routes for $people people to '
          '$_destinationName, ${mode == _PlanningMode.fastest ? 'fastest total' : 'balanced detours'}',
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(
              painter: _RouteMapPainter(
                background: scheme.surfaceContainerLow,
                blocks: scheme.surfaceContainer,
                roads: scheme.outlineVariant,
                water: scheme.primaryContainer,
                routeA: scheme.primary,
                routeB: scheme.tertiary,
                casing: scheme.surfaceContainerLow,
              ),
            ),
            // Each car's starting point.
            if (drivers.isNotEmpty)
              Align(
                alignment: const Alignment(-0.68, 0.32),
                child: _CarMarker(
                  color: scheme.primary,
                  foreground: scheme.onPrimary,
                  border: scheme.surfaceContainerLow,
                  shadow: scheme.shadow,
                ),
              ),
            if (drivers.length > 1)
              Align(
                alignment: const Alignment(0.20, 0.36),
                child: _CarMarker(
                  color: scheme.tertiary,
                  foreground: scheme.onTertiary,
                  border: scheme.surfaceContainerLow,
                  shadow: scheme.shadow,
                ),
              ),
            // Passengers waiting along the routes.
            for (var i = 0; i < passengers.length; i++)
              if (i < _passengerAlignments.length)
                Align(
                  alignment: _passengerAlignments[i],
                  child: _PersonMarker(
                    person: passengers[i],
                    background: scheme.surfaceContainerLow,
                  ),
                ),
            // Destination pin and label.
            Align(
              alignment: const Alignment(0.56, -0.16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: scheme.primaryContainer,
                      border: Border.all(
                        color: scheme.surfaceContainerLow,
                        width: 2.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: scheme.shadow.withValues(alpha: 0.22),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Icon(
                      Icons.flag_rounded,
                      size: 17,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh.withValues(
                        alpha: 0.94,
                      ),
                      borderRadius: AppShape.sm,
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    child: Text(
                      _destinationName,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              top: 12,
              left: 12,
              right: 12,
              child: Align(
                alignment: Alignment.topLeft,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHigh.withValues(alpha: 0.94),
                    borderRadius: AppShape.full,
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.tune_rounded, size: 14, color: scheme.primary),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Customize cars, pickup, and drop-off points',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CarMarker extends StatelessWidget {
  const _CarMarker({
    required this.color,
    required this.foreground,
    required this.border,
    required this.shadow,
  });

  final Color color;
  final Color foreground;
  final Color border;
  final Color shadow;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(color: border, width: 2.5),
        boxShadow: [
          BoxShadow(
            color: shadow.withValues(alpha: 0.22),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Icon(Icons.directions_car_rounded, size: 15, color: foreground),
    );
  }
}

class _PersonMarker extends StatelessWidget {
  const _PersonMarker({required this.person, required this.background});

  final _PlannerPerson person;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return UserAvatar(
      userId: person.id,
      name: person.name,
      size: 32,
      ringColor: background,
      ringWidth: 2.5,
    );
  }
}

class _RouteMapPainter extends CustomPainter {
  const _RouteMapPainter({
    required this.background,
    required this.blocks,
    required this.roads,
    required this.water,
    required this.routeA,
    required this.routeB,
    required this.casing,
  });

  final Color background;
  final Color blocks;
  final Color roads;
  final Color water;
  final Color routeA;
  final Color routeB;
  final Color casing;

  static const _routeAPoints = <Offset>[
    Offset(0.08, 0.86),
    Offset(0.16, 0.66),
    Offset(0.28, 0.70),
    Offset(0.36, 0.52),
    Offset(0.50, 0.54),
    Offset(0.62, 0.36),
    Offset(0.78, 0.40),
  ];

  static const _routeBPoints = <Offset>[
    Offset(0.68, 0.86),
    Offset(0.60, 0.68),
    Offset(0.48, 0.66),
    Offset(0.42, 0.50),
    Offset(0.52, 0.42),
    Offset(0.64, 0.46),
    Offset(0.78, 0.40),
  ];

  static const _minorRoads = <List<Offset>>[
    [Offset(0, 0.10), Offset(0.32, 0.16), Offset(0.68, 0.11), Offset(1, 0.18)],
    [Offset(0, 0.30), Offset(0.28, 0.25), Offset(0.62, 0.32), Offset(1, 0.28)],
    [Offset(0, 0.50), Offset(0.30, 0.55), Offset(0.66, 0.50), Offset(1, 0.56)],
    [Offset(0, 0.72), Offset(0.36, 0.76), Offset(0.70, 0.70), Offset(1, 0.78)],
    [Offset(0, 0.90), Offset(0.40, 0.86), Offset(0.72, 0.92), Offset(1, 0.88)],
    [Offset(0.08, 0), Offset(0.14, 0.30), Offset(0.08, 0.62), Offset(0.16, 1)],
    [Offset(0.28, 0), Offset(0.24, 0.34), Offset(0.32, 0.66), Offset(0.26, 1)],
    [Offset(0.46, 0), Offset(0.52, 0.28), Offset(0.46, 0.62), Offset(0.54, 1)],
    [Offset(0.66, 0), Offset(0.62, 0.30), Offset(0.70, 0.64), Offset(0.66, 1)],
    [Offset(0.86, 0), Offset(0.88, 0.30), Offset(0.82, 0.66), Offset(0.90, 1)],
  ];

  static const _majorRoads = <List<Offset>>[
    [
      Offset(0.02, 0.40),
      Offset(0.28, 0.44),
      Offset(0.56, 0.24),
      Offset(1, 0.12),
    ],
    [Offset(0.10, 1), Offset(0.20, 0.70), Offset(0.16, 0.36), Offset(0.06, 0)],
    [Offset(0.58, 1), Offset(0.48, 0.68), Offset(0.60, 0.40), Offset(0.74, 0)],
  ];

  Offset _scaled(Offset fraction, Size size) =>
      Offset(fraction.dx * size.width, fraction.dy * size.height);

  Path _pathFor(List<Offset> fractions, Size size) {
    final path = Path();
    for (var i = 0; i < fractions.length; i++) {
      final point = _scaled(fractions[i], size);
      if (i == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = background);

    // Soft city blocks between the roads.
    final blockPaint = Paint()..color = blocks.withValues(alpha: 0.55);
    final blockRects = <Rect>[
      Rect.fromLTWH(0.18, 0.16, 0.09, 0.08),
      Rect.fromLTWH(0.34, 0.12, 0.10, 0.10),
      Rect.fromLTWH(0.54, 0.14, 0.09, 0.08),
      Rect.fromLTWH(0.73, 0.19, 0.10, 0.07),
      Rect.fromLTWH(0.10, 0.52, 0.08, 0.09),
      Rect.fromLTWH(0.35, 0.58, 0.09, 0.08),
      Rect.fromLTWH(0.55, 0.56, 0.09, 0.09),
      Rect.fromLTWH(0.76, 0.60, 0.08, 0.09),
      Rect.fromLTWH(0.32, 0.80, 0.10, 0.06),
      Rect.fromLTWH(0.50, 0.80, 0.09, 0.06),
      Rect.fromLTWH(0.16, 0.22, 0.07, 0.09),
      Rect.fromLTWH(0.70, 0.72, 0.08, 0.08),
    ];
    for (final rect in blockRects) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            rect.left * size.width,
            rect.top * size.height,
            rect.width * size.width,
            rect.height * size.height,
          ),
          const Radius.circular(4),
        ),
        blockPaint,
      );
    }

    // A river winding across the top third.
    final river = Path()
      ..moveTo(0, size.height * 0.24)
      ..cubicTo(
        size.width * 0.28,
        size.height * 0.36,
        size.width * 0.46,
        size.height * 0.14,
        size.width * 0.66,
        size.height * 0.22,
      )
      ..cubicTo(
        size.width * 0.80,
        size.height * 0.28,
        size.width * 0.90,
        size.height * 0.20,
        size.width,
        size.height * 0.26,
      );
    canvas.drawPath(
      river,
      Paint()
        ..color = water.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 20,
    );
    canvas.drawPath(
      river,
      Paint()
        ..color = water.withValues(alpha: 0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 11,
    );

    final minorPaint = Paint()
      ..color = roads.withValues(alpha: 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    for (final road in _minorRoads) {
      canvas.drawPath(_pathFor(road, size), minorPaint);
    }

    final majorPaint = Paint()
      ..color = roads.withValues(alpha: 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    for (final road in _majorRoads) {
      canvas.drawPath(_pathFor(road, size), majorPaint);
    }

    _drawRoute(canvas, size, _routeAPoints, routeA);
    _drawRoute(canvas, size, _routeBPoints, routeB);
  }

  void _drawRoute(
    Canvas canvas,
    Size size,
    List<Offset> fractions,
    Color color,
  ) {
    final path = _pathFor(fractions, size);
    canvas.drawPath(
      path,
      Paint()
        ..color = casing.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _RouteMapPainter oldDelegate) {
    return oldDelegate.background != background ||
        oldDelegate.blocks != blocks ||
        oldDelegate.roads != roads ||
        oldDelegate.water != water ||
        oldDelegate.routeA != routeA ||
        oldDelegate.routeB != routeB ||
        oldDelegate.casing != casing;
  }
}
