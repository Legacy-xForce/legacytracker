import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:legacytracker/src/data/models/checkpoint.dart';
import 'package:legacytracker/src/data/models/calendar_ride.dart';
import 'package:legacytracker/src/data/models/ride_plan.dart';
import 'package:legacytracker/src/data/models/user_model.dart';
import 'package:legacytracker/src/data/network/api_client.dart';
import 'package:legacytracker/src/data/network/ride_service.dart';
import 'package:legacytracker/src/features/travel/ride_planner_controller.dart';

Checkpoint _checkpoint(String id, String name) => Checkpoint(
  id: id,
  name: name,
  latitude: 43.7,
  longitude: 11.2,
  radiusM: 50,
  canEdit: false,
);

RidePlan _plan({String label = 'Cabin'}) => RidePlan(
  direction: RideDirection.toPlace,
  mode: RideMode.fastestTotal,
  departAt: DateTime.utc(2026, 10, 20, 19),
  placeLabel: label,
  optimal: true,
  estimated: false,
  cars: const [],
  warnings: const [],
);

RideStop _stop(
  RideStopType type,
  String user,
  int minute, {
  int? fixAge,
  List<String> riders = const [],
}) => RideStop(
  type: type,
  userId: user,
  label: user,
  position: const LatLng(43.7, 11.2),
  eta: DateTime.utc(2026, 10, 20, 19, minute),
  legDurationS: 60,
  detourDeltaS: 0,
  source: RideSource.live,
  fixAgeS: fixAge,
  passengerIds: riders,
);

RideCar _car(String driver, List<RideStop> stops) => RideCar(
  driverId: driver,
  seatsUsed: 1,
  seatsTotal: 3,
  totalDurationS: 600,
  totalDistanceM: 1000,
  directDurationS: 600,
  line: const [],
  googleMapsUrl: '',
  stops: stops,
);

/// Answers from a script and remembers what it was asked.
class _FakeRides implements RideService {
  @override
  void close() {}

  final List<RideRequest> requests = [];
  final List<String> tokens = [];
  Future<RidePlan> Function(RideRequest request)? handler;

  @override
  Future<RidePlan> optimize(String accessToken, RideRequest request) {
    tokens.add(accessToken);
    requests.add(request);
    return handler?.call(request) ?? Future.value(_plan());
  }
}

void main() {
  final cabin = _checkpoint('cabin', 'Cabin');
  final flat = _checkpoint('flat', "Bob's flat");
  final yours = _checkpoint('yours', 'Your flat');
  late _FakeRides rides;
  late UserProfile me;
  late UserProfile bob;
  late UserProfile cy;

  RidePlannerController make({
    String? token = 'tok',
    String? myHome = 'yours',
    Duration debounce = Duration.zero,
  }) => RidePlannerController(
    service: rides,
    getAccessToken: () => token,
    self: me,
    peers: [bob, cy],
    checkpoints: [cabin, flat, yours],
    selfHomeCheckpointId: myHome,
    debounce: debounce,
  );

  setUp(() {
    rides = _FakeRides();
    me = UserProfile(id: 'me', name: 'Me');
    bob = UserProfile(id: 'bob', name: 'Bob', homeCheckpointId: 'flat');
    cy = UserProfile(id: 'cy', name: 'Cy');
  });

  test(
    'a named guest needs a chosen location and is sent as a manual participant',
    () {
      final controller = make();
      controller.setPlace(cabin);
      controller.addGuest('  Pat  ');
      final guest = controller.members.last;
      expect(guest.id, startsWith('guest:'));
      expect(controller.nameOf(guest.id), 'Pat');
      expect(controller.canPlan, isFalse);
      controller.setOrigin(
        guest.id,
        const RideLocation.custom(latitude: 43.5, longitude: 11),
      );
      expect(controller.canPlan, isTrue);
      final request = controller.buildRequest();
      expect(request.participants.last.manualName, 'Pat');
      controller.dispose();
    },
  );

  test('loads the return leg and waits for a guest drop-off', () async {
    final link = CalendarRideLink.parse(
      'com.legacy.legacytracker.open://app/ride?event=42&leg=return',
    )!;
    final draft = CalendarRideDraft.fromJson({
      'title': 'Dinner',
      'address': 'The venue',
      'point': {'latitude': 43.5, 'longitude': 11},
      'participants': [
        {
          'id': 1,
          'authId': 'me',
          'name': 'Me',
          'role': 'driver',
          'passengerSeats': 2,
          'driverId': null,
        },
        {
          'id': -2,
          'authId': null,
          'name': 'Guest',
          'role': 'passenger',
          'passengerSeats': 0,
          'driverId': 1,
        },
      ],
    });
    final controller = make()..importCalendar(link, draft, {'me': 'yours'});
    addTearDown(controller.dispose);
    expect(controller.direction, RideDirection.fromPlace);
    expect(controller.issueFor('calendar:-2')?.fixOrigin, false);
    expect(rides.requests, isEmpty);
    controller.setDestination(
      'calendar:-2',
      const RideLocation.checkpoint('flat'),
    );
    await Future<void>.delayed(Duration.zero);
    var request = rides.requests.single;
    expect(request.participants.last.manualName, 'Guest');
    expect(controller.ignorePreviousPlan, false);
    expect(request.participants.last.preferredDriverId, 'me');

    controller.setIgnorePreviousPlan(true);
    await Future<void>.delayed(Duration.zero);
    expect(rides.requests.last.participants.last.preferredDriverId, isNull);
    controller.pinCar('calendar:-2', 'me');
    expect(controller.buildRequest().participants.last.preferredDriverId, 'me');
    controller.pinCar('calendar:-2', null);
    controller.setIgnorePreviousPlan(false);
    expect(
      controller.buildRequest().participants.last.preferredDriverId,
      isNull,
    );

    expect(
      controller.buildRequest().toJson().containsKey('avoid_highways'),
      false,
    );
    controller.setAvoidHighways(true);
    expect(controller.buildRequest().toJson()['avoid_highways'], true);
    controller.setAvoidHighways(false);
    expect(controller.allCarsAlwaysNeeded, true);
    expect(controller.buildRequest().participants.first.driverRequired, true);
    controller.setAllCarsAlwaysNeeded(false);
    controller.setDriverRequired('me', false);
    await Future<void>.delayed(Duration.zero);
    request = rides.requests.last;
    expect(request.participants.first.driverRequired, false);
    controller.setAllCarsAlwaysNeeded(true);
    expect(controller.buildRequest().participants.first.driverRequired, true);
    controller.setAllCarsAlwaysNeeded(false);
    expect(controller.buildRequest().participants.first.driverRequired, false);
  });

  group('the squad', () {
    test('starts with you as the driver', () {
      final controller = make();
      expect(controller.members.map((m) => m.id), ['me']);
      expect(controller.drivers.single.id, 'me');
      expect(controller.drivers.single.passengerSeats, 3);
      expect(controller.candidates.map((u) => u.id), ['bob', 'cy']);
      controller.dispose();
    });

    test('adds and removes people, and says who is left to add', () {
      final controller = make()..addMember(bob);
      expect(controller.passengers.map((m) => m.id), ['bob']);
      expect(controller.candidates.map((u) => u.id), ['cy']);
      controller.addMember(bob); // already there
      expect(controller.members, hasLength(2));
      controller.removeMember('bob');
      expect(controller.members, hasLength(1));
      expect(controller.candidates.map((u) => u.id), ['bob', 'cy']);
      controller.dispose();
    });

    test('keeps seats between 0 and the cap', () {
      final controller = make();
      controller.setSeats('me', 99);
      expect(controller.drivers.single.passengerSeats, kMaxPassengerSeats);
      controller.setSeats('me', -4);
      expect(controller.drivers.single.passengerSeats, 0);
      controller.dispose();
    });

    test('pins a passenger to a driver and lets go when the driver stops', () {
      final controller = make()
        ..addMember(bob)
        ..addMember(cy, driver: true)
        ..pinCar('bob', 'cy');
      expect(controller.passengers.single.pinnedDriverId, 'cy');
      controller.setDriver('cy', false);
      expect(
        controller.passengers.every((m) => m.pinnedDriverId == null),
        isTrue,
      );

      controller
        ..setDriver('cy', true)
        ..pinCar('bob', 'cy')
        ..removeMember('cy');
      expect(controller.passengers.single.pinnedDriverId, isNull);
      controller.dispose();
    });

    test('refuses a pin to someone who is not a driver', () {
      final controller = make()
        ..addMember(bob)
        ..addMember(cy)
        ..pinCar('bob', 'cy');
      expect(controller.passengers.first.pinnedDriverId, isNull);
      controller.dispose();
    });

    test('names people, "You" for yourself', () {
      final controller = make();
      expect(controller.nameOf('me'), 'You');
      expect(controller.nameOf('bob'), 'Bob');
      expect(controller.nameOf('ghost'), 'Someone');
      controller.dispose();
    });

    test('knows homes: yours from the profile, others from the roster', () {
      final controller = make();
      expect(controller.homeOf('me')?.name, 'Your flat');
      expect(controller.homeOf('bob')?.name, "Bob's flat");
      expect(controller.homeOf('cy'), isNull);
      controller.dispose();
    });
  });

  group('when a plan can be asked for', () {
    test('needs a place and at least two people', () {
      final controller = make();
      expect(controller.canPlan, isFalse);
      expect(controller.missing, contains('going'));
      controller.setPlace(cabin);
      expect(controller.missing, contains('Add the people'));
      controller.addMember(bob);
      expect(controller.canPlan, isTrue);
      expect(controller.missing, isNull);
      controller.dispose();
    });

    test('needs a driver', () {
      final controller = make()
        ..setPlace(cabin)
        ..addMember(bob)
        ..setDriver('me', false);
      expect(controller.canPlan, isFalse);
      expect(controller.missing, contains('drive'));
      controller.dispose();
    });

    test('asks nothing until it can', () async {
      final controller = make()..setPlace(cabin);
      await pumpEventQueue();
      expect(rides.requests, isEmpty);
      expect(controller.plan, isNull);
      controller.dispose();
    });

    test('going there, someone who hides their location needs a home', () {
      cy.sharesWithMe = false;
      final controller = make()
        ..setPlace(cabin)
        ..addMember(cy);
      expect(controller.canPlan, isFalse);
      expect(controller.blockers.single.userId, 'cy');
      expect(controller.blockers.single.message, contains('hides'));

      controller.setOrigin('cy', const RideLocation.checkpoint('cabin'));
      expect(controller.blockers, isEmpty);
      expect(controller.canPlan, isTrue);
      controller.dispose();
    });

    test('coming back, everyone needs a home or a chosen drop-off', () {
      final controller = make()
        ..setPlace(cabin)
        ..addMember(cy)
        ..setDirection(RideDirection.fromPlace);
      expect(controller.blockers.map((b) => b.userId), ['cy']);
      expect(controller.blockers.single.message, contains('no home'));
      controller.setDestination('cy', const RideLocation.checkpoint('flat'));
      expect(controller.blockers, isEmpty);
      controller.dispose();
    });
  });

  group('talking to you', () {
    test('says "you", not "You has"', () {
      final controller = make(myHome: null)
        ..setPlace(cabin)
        ..addMember(bob)
        ..setDirection(RideDirection.fromPlace);
      final message = controller.blockers.single.message;
      expect(message, 'You have no home set. Choose where to drop you off.');

      expect(
        controller.describeError(
          RideRefusal(
            RideRefusalKind.unresolvable,
            'x',
            problems: const [
              RideProblem(
                userId: 'me',
                field: 'destination',
                reason: 'no_home_set',
              ),
            ],
          ),
        ),
        contains('You have no home set'),
      );
      expect(
        controller.describeWarning(
          const RideWarning(
            code: 'stale_gps_location',
            message: '',
            userId: 'me',
          ),
        ),
        startsWith('Your position is old'),
      );
      expect(
        controller.describeWarning(
          const RideWarning(
            code: 'unroutable_location',
            message: '',
            userId: 'me',
          ),
        ),
        startsWith('You are outside'),
      );
      expect(controller.objectOf('me'), 'you');
      expect(controller.objectOf('bob'), 'Bob');
      expect(controller.possessiveOf('bob'), "Bob's");
      controller.dispose();
    });
  });

  group('the request', () {
    test('describes the squad, seats, pins and trip', () async {
      final controller = make()
        ..setPlace(cabin)
        ..setMode(RideMode.balancedDetours)
        ..addMember(bob)
        ..addMember(cy, driver: true)
        ..setSeats('cy', 2)
        ..pinCar('bob', 'cy');
      await pumpEventQueue();
      final request = rides.requests.last;
      expect(request.direction, RideDirection.toPlace);
      expect(request.placeCheckpointId, 'cabin');
      expect(request.mode, RideMode.balancedDetours);
      expect(request.refreshStale, isFalse);
      final byId = {for (final p in request.participants) p.userId: p};
      expect(byId['me']!.isDriver, isTrue);
      expect(byId['me']!.passengerSeats, 3);
      expect(byId['cy']!.passengerSeats, 2);
      expect(byId['bob']!.isDriver, isFalse);
      expect(byId['bob']!.preferredDriverId, 'cy');
      expect(byId['bob']!.passengerSeats, isNull);
      controller.dispose();
    });

    test('collects someone who hides from you at their home', () async {
      bob.sharesWithMe = false;
      final controller = make()
        ..setPlace(cabin)
        ..addMember(bob);
      await pumpEventQueue();
      final bobRequest = rides.requests.last.participants.last;
      expect(bobRequest.origin, const RideLocation.home());
      // ... but only on the way there.
      controller.setDirection(RideDirection.fromPlace);
      await pumpEventQueue();
      expect(rides.requests.last.participants.last.origin, isNull);
      controller.dispose();
    });

    test('keeps per-person choices per direction', () async {
      final controller = make()
        ..setPlace(cabin)
        ..addMember(bob)
        ..setDestination('bob', const RideLocation.checkpoint('cabin'));
      await pumpEventQueue();
      expect(
        rides.requests.last.participants.last.destination,
        const RideLocation.checkpoint('cabin'),
      );
      controller.setDirection(RideDirection.fromPlace);
      await pumpEventQueue();
      expect(rides.requests.last.participants.last.destination, isNull);
      expect(rides.requests.last.direction, RideDirection.fromPlace);
      // Flipping back brings the choice back.
      controller.setDirection(RideDirection.toPlace);
      await pumpEventQueue();
      expect(
        rides.requests.last.participants.last.destination,
        const RideLocation.checkpoint('cabin'),
      );
      controller.dispose();
    });

    test('sends the departure time', () async {
      final controller = make()
        ..setPlace(cabin)
        ..addMember(bob)
        ..setDepartAt(DateTime.utc(2026, 10, 20, 19, 30));
      await pumpEventQueue();
      expect(rides.requests.last.departAt, DateTime.utc(2026, 10, 20, 19, 30));
      controller.dispose();
    });
  });

  group('planning', () {
    test('asks once for a burst of changes', () async {
      final controller = make(debounce: const Duration(milliseconds: 40))
        ..setPlace(cabin)
        ..addMember(bob)
        ..setSeats('me', 4)
        ..setSeats('me', 2)
        ..setMode(RideMode.balancedDetours);
      expect(controller.loading, isTrue);
      expect(rides.requests, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(rides.requests, hasLength(1));
      expect(rides.requests.single.participants.first.passengerSeats, 2);
      expect(controller.loading, isFalse);
      expect(controller.plan, isNotNull);
      controller.dispose();
    });

    test('uses the access token of the moment', () async {
      final controller = make()
        ..setPlace(cabin)
        ..addMember(bob);
      await pumpEventQueue();
      expect(rides.tokens.single, 'tok');
      controller.dispose();
    });

    test('ignores an old answer that arrives after a newer one', () async {
      final first = Completer<RidePlan>();
      final second = Completer<RidePlan>();
      final answers = [first, second];
      rides.handler = (_) => answers.removeAt(0).future;
      final controller = make()
        ..setPlace(cabin)
        ..addMember(bob);
      await pumpEventQueue();
      controller.setMode(RideMode.balancedDetours);
      await pumpEventQueue();
      expect(rides.requests, hasLength(2));

      second.complete(_plan(label: 'new'));
      await pumpEventQueue();
      expect(controller.plan?.placeLabel, 'new');
      expect(controller.loading, isFalse);

      first.complete(_plan(label: 'old'));
      await pumpEventQueue();
      expect(controller.plan?.placeLabel, 'new');
      controller.dispose();
    });

    test(
      'drops an in-flight answer when the squad can no longer plan',
      () async {
        final slow = Completer<RidePlan>();
        rides.handler = (_) => slow.future;
        final controller = make()
          ..setPlace(cabin)
          ..addMember(bob);
        await pumpEventQueue();
        controller.removeMember('bob');
        slow.complete(_plan());
        await pumpEventQueue();
        expect(controller.plan, isNull);
        expect(controller.loading, isFalse);
        controller.dispose();
      },
    );

    test('keeps the last plan on screen while the next one loads', () async {
      final controller = make()
        ..setPlace(cabin)
        ..addMember(bob);
      await pumpEventQueue();
      expect(controller.plan, isNotNull);
      final next = Completer<RidePlan>();
      rides.handler = (_) => next.future;
      controller.setSeats('me', 1);
      expect(controller.loading, isTrue);
      expect(controller.plan, isNotNull);
      next.complete(_plan(label: 'fresh'));
      await pumpEventQueue();
      expect(controller.plan?.placeLabel, 'fresh');
      controller.dispose();
    });

    test('refreshing positions asks the server to wake stale phones', () async {
      final controller = make()
        ..setPlace(cabin)
        ..addMember(bob);
      await pumpEventQueue();
      await controller.refreshPositions();
      expect(rides.requests.last.refreshStale, isTrue);
      // The next ordinary change does not.
      controller.setSeats('me', 1);
      await pumpEventQueue();
      expect(rides.requests.last.refreshStale, isFalse);
      controller.dispose();
    });

    test('says so when signed out, and recovers on retry', () async {
      String? token;
      final controller =
          RidePlannerController(
              service: rides,
              getAccessToken: () => token,
              self: me,
              peers: [bob],
              checkpoints: [cabin],
              selfHomeCheckpointId: null,
              debounce: Duration.zero,
            )
            ..setPlace(cabin)
            ..addMember(bob);
      await pumpEventQueue();
      expect(controller.error, isA<ApiException>());
      expect(controller.plan, isNull);
      expect(rides.requests, isEmpty);

      token = 'tok';
      await controller.retry();
      expect(controller.error, isNull);
      expect(controller.plan, isNotNull);
      controller.dispose();
    });

    test('does not notify after it is disposed', () async {
      final slow = Completer<RidePlan>();
      rides.handler = (_) => slow.future;
      final controller = make()
        ..setPlace(cabin)
        ..addMember(bob);
      await pumpEventQueue();
      controller.dispose();
      slow.complete(_plan());
      await pumpEventQueue(); // would throw if it notified a disposed notifier
    });
  });

  group('explaining failures', () {
    late RidePlannerController controller;
    setUp(() => controller = make());
    tearDown(() => controller.dispose());

    test('names people who hide their location', () {
      final text = controller.describeError(
        RideRefusal(
          RideRefusalKind.notSharing,
          'x',
          userIds: const ['bob', 'cy'],
        ),
      );
      expect(text, contains('Bob and Cy hide their location'));
    });

    test('lists who has no home or position', () {
      final text = controller.describeError(
        RideRefusal(
          RideRefusalKind.unresolvable,
          'x',
          problems: const [
            RideProblem(
              userId: 'bob',
              field: 'destination',
              reason: 'no_home_set',
            ),
            RideProblem(
              userId: 'cy',
              field: 'origin',
              reason: 'no_live_location',
            ),
          ],
        ),
      );
      expect(text, contains('Bob has no home set'));
      expect(text, contains('Cy has no known position'));
    });

    test('tells seats from locks', () {
      expect(
        controller.describeError(
          RideRefusal(
            RideRefusalKind.noFeasiblePlan,
            'x',
            warningCodes: const ['insufficient_seats'],
          ),
        ),
        contains('not enough seats'),
      );
      expect(
        controller.describeError(
          RideRefusal(
            RideRefusalKind.noFeasiblePlan,
            'x',
            warningCodes: const ['pin_infeasible'],
          ),
        ),
        contains('locked'),
      );
    });

    test('passes other messages on', () {
      expect(
        controller.describeError(ApiException('Unable to reach the server.')),
        'Unable to reach the server.',
      );
      expect(
        controller.describeError(StateError('boom')),
        contains('Try again'),
      );
    });

    test('words warnings with names', () {
      final text = controller.describeWarning(
        const RideWarning(
          code: 'stale_gps_location',
          message: '',
          userId: 'bob',
        ),
      );
      expect(text, contains("Bob's position is old"));
      expect(
        controller.describeWarning(
          const RideWarning(code: 'routing_estimated', message: ''),
        ),
        contains('estimates'),
      );
      expect(
        controller.describeWarning(
          const RideWarning(code: 'other', message: 'as sent'),
        ),
        'as sent',
      );
    });
  });

  group('reading the plan', () {
    RidePlan twoCars({List<RideWarning> warnings = const []}) => RidePlan(
      direction: RideDirection.toPlace,
      mode: RideMode.fastestTotal,
      departAt: DateTime.utc(2026, 10, 20, 19),
      placeLabel: 'Cabin',
      optimal: true,
      estimated: false,
      cars: [
        _car('me', [
          _stop(RideStopType.start, 'me', 0),
          _stop(RideStopType.pickup, 'bob', 10, fixAge: 8 * 3600),
          _stop(RideStopType.destination, 'me', 40, riders: ['bob']),
        ]),
        _car('cy', [
          _stop(RideStopType.start, 'cy', 0, fixAge: 1800),
          _stop(RideStopType.destination, 'cy', 55),
        ]),
      ],
      warnings: warnings,
    );

    test('adds several people with one request', () async {
      final controller = make()..setPlace(cabin);
      controller.addMembers([(bob, false), (cy, true)]);
      await pumpEventQueue();
      expect(rides.requests, hasLength(1));
      expect(controller.drivers.map((m) => m.id), ['me', 'cy']);
      controller.dispose();
    });

    test('knows who is in which car and when the last one arrives', () async {
      rides.handler = (_) async => twoCars();
      final controller = make()
        ..setPlace(cabin)
        ..addMembers([(bob, false), (cy, true)]);
      await pumpEventQueue();
      expect(controller.carIndexOf('me'), 0);
      expect(controller.carIndexOf('bob'), 0);
      expect(controller.carIndexOf('cy'), 1);
      expect(controller.finishAt, DateTime.utc(2026, 10, 20, 19, 55));
      expect(controller.idleDrivers, isEmpty);
      controller.dispose();
    });

    test('names drivers whose car the plan leaves home', () async {
      rides.handler = (_) async => twoCars();
      final controller = make()
        ..setPlace(cabin)
        ..addMembers([(bob, true), (cy, true)]);
      await pumpEventQueue();
      expect(controller.idleDrivers.map((m) => m.id), ['bob']);
      controller.dispose();
    });

    test('words old positions per person', () async {
      rides.handler = (_) async => twoCars(
        warnings: const [
          RideWarning(code: 'stale_gps_location', message: '', userId: 'bob'),
          RideWarning(code: 'stale_gps_location', message: '', userId: 'cy'),
        ],
      );
      final controller = make()
        ..setPlace(cabin)
        ..addMembers([(bob, false), (cy, true)]);
      await pumpEventQueue();
      // Half an hour: asking the phone again may help.
      final cyIssue = controller.issueFor('cy')!;
      expect(cyIssue.text, 'Position 30 min old');
      expect(cyIssue.refresh, isTrue);
      expect(cyIssue.blocking, isFalse);
      // Eight hours: better to choose a spot.
      final bobIssue = controller.issueFor('bob')!;
      expect(bobIssue.text, 'Position 8 h old');
      expect(bobIssue.refresh, isFalse);
      expect(bobIssue.fixOrigin, isTrue);
      expect(controller.issueFor('me'), isNull);
      controller.dispose();
    });

    test('marks the people a refusal names', () async {
      rides.handler = (_) async => throw RideRefusal(
        RideRefusalKind.unresolvable,
        'x',
        problems: const [
          RideProblem(
            userId: 'cy',
            field: 'destination',
            reason: 'no_home_set',
          ),
        ],
      );
      final controller = make()
        ..setPlace(cabin)
        ..addMember(cy);
      await pumpEventQueue();
      final issue = controller.issueFor('cy')!;
      expect(issue.text, 'No home set');
      expect(issue.fixOrigin, isFalse);
      expect(issue.blocking, isTrue);
      expect(controller.issueFor('me'), isNull);
      controller.dispose();
    });

    test('a missing home on the way back blocks the plan', () {
      final controller = make()
        ..setPlace(cabin)
        ..addMember(cy)
        ..setDirection(RideDirection.fromPlace);
      final issue = controller.issueFor('cy')!;
      expect(issue.blocking, isTrue);
      expect(issue.fixOrigin, isFalse);
      controller.dispose();
    });
  });
}
