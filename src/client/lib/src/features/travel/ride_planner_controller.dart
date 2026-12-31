import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/models/checkpoint.dart';
import '../../data/models/calendar_ride.dart';
import '../../data/models/ride_plan.dart';
import '../../data/models/user_model.dart';
import '../../data/network/api_client.dart';
import '../../data/network/ride_service.dart';

/// Seats besides the driver's own that a new driver starts with.
const int kDefaultPassengerSeats = 3;
const int kMaxPassengerSeats = 8;
const int kMaxRidePeople = 25;
const int kMaxRideDrivers = 6;

/// One person in the squad and what the planner knows about their ride.
class RideMember {
  RideMember(
    this.user, {
    this.isDriver = false,
    this.passengerSeats = kDefaultPassengerSeats,
    this.manualName,
  });

  final UserProfile user;
  bool isDriver;
  final String? manualName;
  bool? driverRequired;

  /// Seats besides the driver's own; only meaningful for drivers.
  int passengerSeats;

  /// A driver this passenger must ride with; null lets the planner choose.
  String? pinnedDriverId;
  bool overridesCalendarCar = false;

  /// Null means the direction's default (live position going there, the place
  /// coming back from it; the place going there, home coming back).
  RideLocation? origin;
  RideLocation? destination;

  /// [origin] and [destination] as chosen for the other direction, put back
  /// when the trip flips again.
  (RideLocation?, RideLocation?) otherDirection = (null, null);

  String get id => user.id;
  String get name => user.name;
}

/// Something that stops a plan from being asked for at all, with the person
/// to blame.
class RideBlocker {
  const RideBlocker(this.userId, this.message);
  final String userId;
  final String message;
}

/// Something wrong with one person, short enough for their row: what it is
/// and which end of their trip to choose to fix it.
class RideIssue {
  const RideIssue(
    this.text, {
    this.fixOrigin,
    this.refresh = false,
    this.blocking = false,
  });

  final String text;

  /// True: choose where they start; false: where they end; null: nothing to
  /// choose (see [refresh]).
  final bool? fixOrigin;

  /// An old position: asking their phone again may fix it.
  final bool refresh;

  /// There is no plan until this is fixed.
  final bool blocking;
}

/// A position older than this is not worth asking the phone again for: the
/// phone has been silent for long, so the row offers to choose a spot.
const _hopelessFixAgeS = 6 * 3600;

/// Holds the squad, the trip and the mode, and asks the server for a plan
/// whenever any of them changes: after a short pause, with the newest request
/// winning, so toggling a seat count a few times asks once.
class RidePlannerController extends ChangeNotifier {
  RidePlannerController({
    required this._service,
    required this._getAccessToken,
    required this.self,
    required List<UserProfile> peers,
    required this.checkpoints,
    required this._selfHomeCheckpointId,
    this.debounce = const Duration(milliseconds: 350),
  }) : _roster = [self, ...peers] {
    members.add(RideMember(self, isDriver: true));
  }

  final RideService _service;
  final String? Function() _getAccessToken;
  final Duration debounce;
  final UserProfile self;
  final List<Checkpoint> checkpoints;
  final String? _selfHomeCheckpointId;
  final List<UserProfile> _roster;

  /// The squad, in the order people were added.
  final List<RideMember> members = [];

  String? eventTitle;
  String? venueQuery;
  final _calendarMembers = <String, RideMember>{};
  final _calendarDrivers = <String>{};
  final _calendarAssignments = <String, String>{};
  bool get calendarRide => eventTitle != null;
  bool _ignorePreviousPlan = false;
  bool get ignorePreviousPlan => _ignorePreviousPlan;
  bool _allCarsAlwaysNeeded = false;
  bool get allCarsAlwaysNeeded => _allCarsAlwaysNeeded;

  RideDirection _direction = RideDirection.toPlace;
  RideMode _mode = RideMode.fastestTotal;
  bool _avoidHighways = false;
  bool get avoidHighways => _avoidHighways;
  Checkpoint? _place;
  DateTime? _departAt;

  RidePlan? _plan;
  Object? _error;
  bool _loading = false;
  int _sequence = 0;
  Timer? _timer;
  bool _disposed = false;

  void importCalendar(
    CalendarRideLink link,
    CalendarRideDraft draft,
    Map<String, String?> profiles,
  ) {
    eventTitle = draft.title;
    _ignorePreviousPlan = false;
    _allCarsAlwaysNeeded = true;
    _avoidHighways = false;
    venueQuery = draft.place == null ? draft.address : null;
    _direction = link.direction;
    _place = draft.place;
    final ids = <int, String>{
      for (final person in draft.participants)
        person.id: profiles.containsKey(person.authId)
            ? person.authId!
            : 'calendar:${person.id}',
    };
    members.clear();
    _calendarMembers.clear();
    _calendarDrivers.clear();
    _calendarAssignments.clear();
    for (final person in draft.participants) {
      final id = ids[person.id]!;
      final member = RideMember(
        UserProfile(id: id, name: person.name, homeCheckpointId: profiles[id]),
        isDriver: person.driver,
        passengerSeats: person.seats,
        manualName: id.startsWith('calendar:')
            ? person.name.substring(0, person.name.length.clamp(0, 80)).trim()
            : null,
      );
      members.add(member);
      _calendarMembers[id] = member;
      if (person.driver) _calendarDrivers.add(id);
      final driver = ids[person.driverId];
      if (driver != null) _calendarAssignments[id] = driver;
    }
    _changed();
  }

  List<({bool added, String text})>? get assignmentChanges {
    final result = plan;
    if (!calendarRide || result == null) return null;
    final cars = {for (final car in result.cars) car.driverId};
    final assignments = <String, String>{};
    for (final car in result.cars) {
      for (final stop in car.stops) {
        if (stop.type == RideStopType.pickup) {
          assignments[stop.userId] = car.driverId;
        }
        for (final id in stop.passengerIds) {
          assignments[id] = car.driverId;
        }
      }
    }
    return [
      for (final id in _calendarDrivers.difference(cars))
        (added: false, text: "${nameOf(id)}'s car is unused"),
      for (final id in cars.difference(_calendarDrivers))
        (added: true, text: '${nameOf(id)} drives'),
      for (final id in {..._calendarAssignments.keys, ...assignments.keys})
        if (_calendarAssignments[id] != assignments[id]) ...[
          if (_calendarAssignments[id] case final previous?)
            (added: false, text: '${nameOf(id)} with ${nameOf(previous)}'),
          if (assignments[id] case final next?)
            (added: true, text: '${nameOf(id)} with ${nameOf(next)}'),
        ],
    ];
  }

  void setDriverRequired(String id, bool required) {
    final member = _member(id);
    if (member == null || !member.isDriver) return;
    member.driverRequired = required;
    _changed();
  }

  RideDirection get direction => _direction;
  RideMode get mode => _mode;

  /// The place everyone goes to, or leaves from.
  Checkpoint? get place => _place;

  /// When the cars leave; null means now.
  DateTime? get departAt => _departAt;

  /// The newest plan the server gave; kept on screen (dimmed) while the next
  /// one is on its way.
  RidePlan? get plan => _plan;
  bool get loading => _loading;

  /// Why there is no plan: a refusal or a failure of the call itself.
  Object? get error => _error;

  List<RideMember> get drivers => [
    for (final member in members)
      if (member.isDriver) member,
  ];

  List<RideMember> get passengers => [
    for (final member in members)
      if (!member.isDriver) member,
  ];

  /// People in the roster who are not in the squad yet.
  List<UserProfile> get candidates => [
    for (final user in _roster)
      if (!members.any((member) => member.id == user.id)) user,
    for (final member in _calendarMembers.values)
      if (!_roster.any((user) => user.id == member.id) &&
          !members.contains(member))
        member.user,
  ];

  String nameOf(String userId) {
    if (userId == self.id) return 'You';
    if (_calendarMembers[userId] case final member?) return member.name;
    for (final user in _roster) {
      if (user.id == userId) return userId == self.id ? 'You' : user.name;
    }
    return _member(userId)?.manualName ?? 'Someone';
  }

  bool _isYou(String userId) => userId == self.id;

  /// How a sentence refers to [userId] as the object ("pick up you").
  String objectOf(String userId) => _isYou(userId) ? 'you' : nameOf(userId);

  /// "Your" or "Bob's".
  String possessiveOf(String userId) =>
      _isYou(userId) ? 'Your' : "${nameOf(userId)}'s";

  String _have(String userId) => _isYou(userId) ? 'have' : 'has';
  String _be(String userId) => _isYou(userId) ? 'are' : 'is';

  Checkpoint? checkpointById(String? id) {
    if (id == null) return null;
    for (final checkpoint in checkpoints) {
      if (checkpoint.id == id) return checkpoint;
    }
    return null;
  }

  /// The checkpoint [userId] picked as home, if it still exists.
  Checkpoint? homeOf(String userId) => checkpointById(
    _calendarMembers[userId]?.user.homeCheckpointId ??
        (userId == self.id
            ? _selfHomeCheckpointId
            : _roster
                  .where((user) => user.id == userId)
                  .map((user) => user.homeCheckpointId)
                  .firstOrNull),
  );

  /// Seats in all the cars on offer, drivers excluded.
  int get passengerSeats =>
      drivers.fold(0, (sum, driver) => sum + driver.passengerSeats);

  /// Riders who need a seat, left-out drivers not counted.
  int get riders => passengers.length;

  /// Where [member] starts, as the planner will use it: their own choice, else
  /// home for someone who hides their location, else null (the default).
  RideLocation? effectiveOrigin(RideMember member) {
    if (member.origin != null) return member.origin;
    if (calendarRide &&
        _direction == RideDirection.toPlace &&
        member.manualName == null) {
      return const RideLocation.home();
    }
    if (_direction == RideDirection.toPlace &&
        !member.user.sharesWithMe &&
        homeOf(member.id) != null) {
      return const RideLocation.home();
    }
    return null;
  }

  /// People the plan cannot be asked for yet, with a sentence each.
  List<RideBlocker> get blockers {
    final blocked = <RideBlocker>[];
    for (final member in members) {
      final name = nameOf(member.id);
      if (calendarRide || member.manualName != null) {
        final going = _direction == RideDirection.toPlace;
        final homeSide = going ? member.origin : member.destination;
        final hasHome =
            member.manualName == null &&
            (member.user.homeCheckpointId != null || homeOf(member.id) != null);
        if ((homeSide == null || homeSide.kind == RideLocationKind.home) &&
            !hasHome) {
          blocked.add(
            RideBlocker(
              member.id,
              '$name needs a pickup or drop-off location.',
            ),
          );
        }
        continue;
      }
      if (_direction == RideDirection.toPlace) {
        if (member.origin == null &&
            !member.user.sharesWithMe &&
            homeOf(member.id) == null) {
          blocked.add(
            RideBlocker(
              member.id,
              '$name hides their location and ${_have(member.id)} no home '
              'set. Choose where to pick ${objectOf(member.id)} up.',
            ),
          );
        }
      } else if (member.destination == null && homeOf(member.id) == null) {
        blocked.add(
          RideBlocker(
            member.id,
            '$name ${_have(member.id)} no home set. Choose where to drop '
            '${objectOf(member.id)} off.',
          ),
        );
      }
    }
    return blocked;
  }

  /// What is wrong with [userId]'s part of the trip, if anything: a choice
  /// the plan waits for, the server's refusal naming them, or an old
  /// position. The most urgent wins.
  RideIssue? issueFor(String userId) {
    final going = _direction == RideDirection.toPlace;
    for (final blocker in blockers) {
      if (blocker.userId != userId) continue;
      if (calendarRide || _member(userId)?.manualName != null) {
        return RideIssue(
          _member(userId)?.manualName == null
              ? 'No home set'
              : 'Choose a location',
          fixOrigin: going,
          blocking: true,
        );
      }
      return going
          ? const RideIssue(
              'Location hidden, no home',
              fixOrigin: true,
              blocking: true,
            )
          : const RideIssue('No home set', fixOrigin: false, blocking: true);
    }
    final error = _error;
    if (error is RideRefusal) {
      if (error.kind == RideRefusalKind.notSharing &&
          error.userIds.contains(userId)) {
        return const RideIssue(
          'Hides their location',
          fixOrigin: true,
          blocking: true,
        );
      }
      for (final problem in error.problems) {
        if (problem.userId != userId) continue;
        final origin = problem.field != 'destination';
        return RideIssue(
          switch (problem.reason) {
            'no_home_set' => 'No home set',
            'no_live_location' => 'No known position',
            _ => 'Their place is gone',
          },
          fixOrigin: origin,
          blocking: true,
        );
      }
    }
    for (final warning in _plan?.warnings ?? const <RideWarning>[]) {
      if (warning.userId != userId) continue;
      if (warning.code == 'stale_gps_location') {
        final age = _fixAgeOf(userId);
        final text = age == null ? 'Old position' : 'Position ${_age(age)} old';
        return age != null && age > _hopelessFixAgeS
            ? RideIssue(text, fixOrigin: _direction == RideDirection.toPlace)
            : RideIssue(text, refresh: true);
      }
      if (warning.code == 'unroutable_location') {
        return const RideIssue('Off the road map: times are rough');
      }
    }
    return null;
  }

  int? _fixAgeOf(String userId) {
    for (final car in _plan?.cars ?? const <RideCar>[]) {
      for (final stop in car.stops) {
        if (stop.userId == userId && stop.fixAgeS != null) return stop.fixAgeS;
      }
    }
    return null;
  }

  static String _age(int seconds) {
    final minutes = (seconds / 60).round();
    if (minutes < 60) return '$minutes min';
    final hours = (minutes / 60).round();
    return hours < 48 ? '$hours h' : '${(hours / 24).round()} days';
  }

  /// Which of the plan's cars [userId] is in (driving or riding), or null.
  int? carIndexOf(String userId) {
    final cars = _plan?.cars ?? const <RideCar>[];
    for (var i = 0; i < cars.length; i++) {
      if (cars[i].driverId == userId) return i;
    }
    for (var i = 0; i < cars.length; i++) {
      for (final stop in cars[i].stops) {
        if (stop.userId == userId && stop.type != RideStopType.start) return i;
        if (stop.passengerIds.contains(userId)) return i;
      }
    }
    return null;
  }

  /// Drivers the plan leaves without their own car: they ride with someone.
  List<RideMember> get idleDrivers {
    final plan = _plan;
    if (plan == null) return const [];
    final driving = {for (final car in plan.cars) car.driverId};
    return [
      for (final driver in drivers)
        if (!driving.contains(driver.id)) driver,
    ];
  }

  /// When the last car gets where it is going.
  DateTime? get finishAt {
    DateTime? last;
    for (final car in _plan?.cars ?? const <RideCar>[]) {
      if (car.stops.isEmpty) continue;
      final eta = car.stops.last.eta;
      if (last == null || eta.isAfter(last)) last = eta;
    }
    return last;
  }

  /// Whether enough is chosen to ask for a plan.
  bool get canPlan =>
      _place != null &&
      members.length >= 2 &&
      members.length <= kMaxRidePeople &&
      drivers.isNotEmpty &&
      drivers.length <= kMaxRideDrivers &&
      blockers.isEmpty;

  /// What stops the plan, as a hint for the screen; null when it can be made.
  bool get aboveLimits =>
      members.length > kMaxRidePeople || drivers.length > kMaxRideDrivers;

  String? get missing {
    if (aboveLimits) {
      return 'Choose up to $kMaxRidePeople people and $kMaxRideDrivers drivers to calculate a plan.';
    }
    if (_place == null) {
      return _direction == RideDirection.toPlace
          ? 'Pick where everyone is going.'
          : 'Pick where everyone is leaving from.';
    }
    if (members.length < 2) return 'Add the people who are riding.';
    if (drivers.isEmpty) {
      return 'Someone has to drive: make one person a driver.';
    }
    return null;
  }

  String? effectiveDriverId(RideMember member) {
    if (member.isDriver) return null;
    if (member.overridesCalendarCar) return member.pinnedDriverId;
    if (ignorePreviousPlan) return null;
    final assigned = _calendarAssignments[member.id];
    return assigned != null && _member(assigned)?.isDriver == true
        ? assigned
        : null;
  }

  void setIgnorePreviousPlan(bool ignore) {
    if (!calendarRide || _ignorePreviousPlan == ignore) return;
    _ignorePreviousPlan = ignore;
    _changed();
  }

  void setAllCarsAlwaysNeeded(bool required) {
    if (_allCarsAlwaysNeeded == required) return;
    _allCarsAlwaysNeeded = required;
    _changed();
  }

  RideRequest buildRequest({bool refreshStale = false}) =>
      _buildSetup(refreshStale: refreshStale);

  RideRequest _buildSetup({bool refreshStale = false, bool saving = false}) =>
      RideRequest(
        direction: _direction,
        placeCheckpointId: _place?.id == '' ? null : _place?.id,
        placeLatitude: _place?.id == '' ? _place?.latitude : null,
        placeLongitude: _place?.id == '' ? _place?.longitude : null,
        placeLabel: _place?.id == ''
            ? _place!.name.substring(0, _place!.name.length.clamp(0, 80))
            : null,
        mode: _mode,
        departAt: _departAt,
        refreshStale: refreshStale,
        avoidHighways: _avoidHighways,
        participants: [
          for (final member in members)
            RideParticipant(
              userId: member.id,
              manualName: member.manualName,
              driverRequired: member.isDriver && allCarsAlwaysNeeded
                  ? true
                  : member.driverRequired,
              isDriver: member.isDriver,
              passengerSeats: member.isDriver ? member.passengerSeats : null,
              preferredDriverId: effectiveDriverId(member),
              origin: saving && !calendarRide
                  ? member.origin
                  : effectiveOrigin(member),
              destination: member.destination,
            ),
        ],
      );

  String _savedRideToken() =>
      _getAccessToken() ?? (throw ApiException('You are signed out.'));

  Future<List<SavedRideSummary>> listSavedRides() async =>
      _service.listSaved(_savedRideToken());

  Future<SavedRideSummary> saveRide(String name, {String? id}) async =>
      _service.save(_savedRideToken(), name, _buildSetup(saving: true), id: id);

  Future<RideRequest> fetchSavedRide(String id) async =>
      _service.fetchSaved(_savedRideToken(), id);

  void restoreSetup(RideRequest setup) {
    eventTitle = null;
    venueQuery = null;
    _calendarMembers.clear();
    _calendarDrivers.clear();
    _calendarAssignments.clear();
    _ignorePreviousPlan = false;
    _allCarsAlwaysNeeded = false;
    _direction = setup.direction;
    _mode = setup.mode;
    _avoidHighways = setup.avoidHighways;
    _departAt = setup.departAt;
    final latitude = setup.placeLatitude;
    final longitude = setup.placeLongitude;
    _place = latitude != null && longitude != null
        ? Checkpoint(
            id: '',
            name: setup.placeLabel ?? 'Saved place',
            latitude: latitude,
            longitude: longitude,
            radiusM: 10,
            canEdit: false,
          )
        : checkpointById(setup.placeCheckpointId);
    members.clear();
    for (final person in setup.participants) {
      final user =
          _roster.where((user) => user.id == person.userId).firstOrNull ??
          UserProfile(id: person.userId, name: person.manualName ?? 'Someone');
      members.add(
        RideMember(
            user,
            isDriver: person.isDriver,
            manualName: person.manualName,
            passengerSeats: person.passengerSeats ?? kDefaultPassengerSeats,
          )
          ..driverRequired = person.driverRequired
          ..origin = person.origin
          ..destination = person.destination
          ..pinnedDriverId = person.preferredDriverId
          ..overridesCalendarCar = person.preferredDriverId != null,
      );
    }
    _plan = null;
    _error = null;
    _changed();
  }

  // --- Changing the setup: every change plans again. ---

  void setDirection(RideDirection direction) {
    if (calendarRide || direction == _direction) return;
    _direction = direction;
    // Choices were made for the other direction: set them aside, and bring
    // back what was chosen for this one.
    for (final member in members) {
      final (origin, destination) = member.otherDirection;
      member.otherDirection = (member.origin, member.destination);
      member.origin = origin;
      member.destination = destination;
    }
    _changed();
  }

  void setAvoidHighways(bool avoid) {
    if (_avoidHighways == avoid) return;
    _avoidHighways = avoid;
    _changed();
  }

  void setMode(RideMode mode) {
    if (mode == _mode) return;
    _mode = mode;
    _changed();
  }

  void setPlace(Checkpoint place) {
    if (_place?.id == place.id && place.id.isNotEmpty) return;
    _place = place;
    venueQuery = null;
    _changed();
  }

  /// A time in the future, or null for now.
  void setDepartAt(DateTime? time) {
    if (time == _departAt) return;
    _departAt = time;
    _changed();
  }

  void addMember(UserProfile user, {bool driver = false}) =>
      addMembers([(user, driver)]);

  /// Adds several people at once: one new plan, not one per person.
  void addMembers(Iterable<(UserProfile, bool)> people) {
    var added = false;
    for (final (user, driver) in people) {
      if (members.length >= kMaxRidePeople) break;
      if (members.any((member) => member.id == user.id)) continue;
      final member =
          _calendarMembers[user.id] ?? RideMember(user, isDriver: driver);
      member.isDriver = driver;
      members.add(member);
      added = true;
    }
    if (added) _changed();
  }

  void removeMember(String userId) {
    final before = members.length;
    members.removeWhere((member) => member.id == userId);
    if (members.length == before) return;
    for (final member in members) {
      if (member.pinnedDriverId == userId) member.pinnedDriverId = null;
    }
    _changed();
  }

  void setDriver(String userId, bool isDriver) {
    final member = _member(userId);
    if (member == null || member.isDriver == isDriver) return;
    member.isDriver = isDriver;
    member.pinnedDriverId = null;
    if (!isDriver) {
      for (final other in members) {
        if (other.pinnedDriverId == userId) other.pinnedDriverId = null;
      }
    }
    _changed();
  }

  void setSeats(String userId, int passengerSeats) {
    final member = _member(userId);
    if (member == null) return;
    final seats = passengerSeats.clamp(0, kMaxPassengerSeats);
    if (seats == member.passengerSeats) return;
    member.passengerSeats = seats;
    _changed();
  }

  /// Locks a passenger to a driver's car; null goes back to "any car".
  void pinCar(String passengerId, String? driverId) {
    final member = _member(passengerId);
    if (member == null || member.isDriver) return;
    if (driverId != null && _member(driverId)?.isDriver != true) return;
    member.pinnedDriverId = driverId;
    member.overridesCalendarCar = true;
    _changed();
  }

  void setOrigin(String userId, RideLocation? location) {
    final member = _member(userId);
    if (member == null) return;
    member.origin = location;
    _changed();
  }

  void setDestination(String userId, RideLocation? location) {
    final member = _member(userId);
    if (member == null) return;
    member.destination = location;
    _changed();
  }

  RideMember? _member(String userId) {
    for (final member in members) {
      if (member.id == userId) return member;
    }
    return null;
  }

  // --- Planning. ---

  void _changed() {
    _timer?.cancel();
    // Whatever was in flight is about an older setup.
    _sequence++;
    if (!canPlan) {
      _plan = null;
      _error = null;
      _loading = false;
      _notify();
      return;
    }
    _loading = true;
    _notify();
    if (debounce == Duration.zero) {
      unawaited(_run(_sequence, refreshStale: false));
    } else {
      final sequence = _sequence;
      _timer = Timer(
        debounce,
        () => unawaited(_run(sequence, refreshStale: false)),
      );
    }
  }

  /// Plans again right now, first asking phones with an old position for a
  /// fresh one. Slower: the server may wait for them.
  Future<void> refreshPositions() {
    if (!canPlan) return Future.value();
    _timer?.cancel();
    final sequence = ++_sequence;
    _loading = true;
    _notify();
    return _run(sequence, refreshStale: true);
  }

  /// Tries again after a failure.
  Future<void> retry() {
    if (!canPlan) return Future.value();
    _timer?.cancel();
    final sequence = ++_sequence;
    _loading = true;
    _notify();
    return _run(sequence, refreshStale: false);
  }

  Future<void> _run(int sequence, {required bool refreshStale}) async {
    final token = _getAccessToken();
    if (token == null) {
      _finish(sequence, error: ApiException('You are signed out.'));
      return;
    }
    try {
      final plan = await _service.optimize(
        token,
        buildRequest(refreshStale: refreshStale),
      );
      _finish(sequence, plan: plan);
    } catch (error) {
      _finish(sequence, error: error);
    }
  }

  void _finish(int sequence, {RidePlan? plan, Object? error}) {
    // A newer change started another request: this answer is about the past.
    if (_disposed || sequence != _sequence) return;
    _loading = false;
    _plan = plan;
    _error = error;
    _notify();
  }

  /// A sentence for [error], with names instead of ids.
  String describeError(Object error) {
    if (error is! RideRefusal) {
      return error is ApiException
          ? error.message
          : 'Something went wrong. Try again.';
    }
    String names(Iterable<String> ids) {
      final list = ids.toSet().map(nameOf).toList();
      if (list.length <= 1) return list.join();
      return '${list.sublist(0, list.length - 1).join(', ')} and ${list.last}';
    }

    switch (error.kind) {
      case RideRefusalKind.notSharing:
        final who = error.userIds.toSet();
        return '${names(who)} ${who.length == 1 ? 'hides' : 'hide'} their '
            'location from you. Pick where to collect them, or use their home.';
      case RideRefusalKind.unresolvable:
        final parts = <String>[];
        for (final problem in error.problems) {
          final name = nameOf(problem.userId);
          final have = _have(problem.userId);
          parts.add(switch (problem.reason) {
            'no_home_set' => '$name $have no home set',
            'no_live_location' => '$name $have no known position',
            _ => '${possessiveOf(problem.userId)} place is no longer there',
          });
        }
        return '${parts.join('; ')}. Choose where for them.';
      case RideRefusalKind.noFeasiblePlan:
        if (error.warningCodes.contains('pin_infeasible')) {
          return 'A rider is locked to a car that cannot take them. Unlock '
              'them or add seats.';
        }
        return 'There are not enough seats for everyone. Add seats or another '
            'driver.';
      case RideRefusalKind.unknown:
        return 'Someone in the plan, or the place, no longer exists. Pick '
            'again.';
      case RideRefusalKind.invalid:
        return error.message;
    }
  }

  /// A sentence for [warning], with names instead of ids.
  String describeWarning(RideWarning warning) {
    final id = warning.userId;
    switch (warning.code) {
      case 'stale_gps_location':
        return '${id == null ? "Someone's" : possessiveOf(id)} position is '
            'old. Refresh positions, or pick where to collect '
            '${id == null ? 'them' : objectOf(id)}.';
      case 'routing_estimated':
        return 'The road network is not available, so the times are rough '
            'estimates.';
      case 'unroutable_location':
        return '${id == null ? 'A start' : nameOf(id)} '
            '${id == null ? 'is' : _be(id)} outside the mapped area: that part '
            'is an estimate.';
      case 'solver_timeout':
        return 'This is a good plan, but there may be a slightly better one.';
      case 'maps_url_truncated':
        return 'Too many stops for one Google Maps link: some are left out of '
            'it.';
      default:
        return warning.message;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
