import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:legacytracker/src/data/models/checkpoint.dart';
import 'package:legacytracker/src/data/models/location_model.dart';
import 'package:legacytracker/src/data/network/api_client.dart';
import 'package:legacytracker/src/data/network/checkpoint_service.dart';
import 'package:legacytracker/src/features/checkpoints/checkpoints_provider.dart';
import 'package:legacytracker/src/features/tracking/widgets/tracking_location_street_label.dart';
import 'package:provider/provider.dart';

Checkpoint cp(String id, double lat, double lon, int radius) => Checkpoint(
  id: id,
  name: id,
  latitude: lat,
  longitude: lon,
  radiusM: radius,
  canEdit: true,
);

void main() {
  group('resolveCheckpoint', () {
    test('nothing outside every circle', () {
      expect(resolveCheckpoint(45.01, 9, [cp('a', 45, 9, 100)]), isNull);
      expect(resolveCheckpoint(45, 9, const []), isNull);
    });

    test('inside a circle resolves to it', () {
      expect(resolveCheckpoint(45.0005, 9, [cp('a', 45, 9, 100)])?.id, 'a');
    });

    test('overlaps go to the smallest radius, then the nearest center', () {
      expect(
        resolveCheckpoint(45, 9, [
          cp('big', 45, 9, 250),
          cp('small', 45, 9, 50),
        ])?.id,
        'small',
      );
      expect(
        resolveCheckpoint(45.0001, 9, [
          cp('far', 45.001, 9, 200),
          cp('near', 45, 9, 200),
        ])?.id,
        'near',
      );
    });
  });

  group('CheckpointService', () {
    CheckpointService serviceFor(int status, [String body = '{}']) =>
        CheckpointService(
          baseUrl: 'https://example.test',
          httpClient: MockClient(
            (_) async => http.Response(
              body,
              status,
              headers: {'content-type': 'application/json; charset=utf-8'},
            ),
          ),
        );

    test('a duplicate name is reported as nameTaken', () async {
      final service = serviceFor(409);
      await expectLater(
        service.create(
          't',
          name: 'Home',
          latitude: 1,
          longitude: 1,
          radiusM: 50,
        ),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 409)),
      );
    });

    test('list parses checkpoints and can_edit', () async {
      final service = serviceFor(
        200,
        '{"checkpoints":[{"id":"a","name":"Home","emoji":"🏠","latitude":1.5,"longitude":2.5,'
        '"radius_m":80,"created_by":"u1","can_edit":false}]}',
      );
      final list = await service.list('t');
      expect(list.single.name, 'Home');
      expect(list.single.emoji, '🏠');
      expect(list.single.radiusM, 80);
      expect(list.single.canEdit, isFalse);
    });

    test('an old server response without an emoji reads as none', () async {
      final service = serviceFor(
        200,
        '{"checkpoints":[{"id":"a","name":"Home","latitude":1.5,"longitude":2.5,'
        '"radius_m":80,"created_by":"u1","can_edit":false}]}',
      );
      expect((await service.list('t')).single.emoji, isEmpty);
    });

    test('create sends the emoji', () async {
      http.Request? sent;
      final service = CheckpointService(
        baseUrl: 'https://example.test',
        httpClient: MockClient((request) async {
          sent = request;
          return http.Response(
            '{"id":"a","name":"Home","emoji":"🏠","latitude":1,"longitude":1,'
            '"radius_m":50,"created_by":"u1","can_edit":true}',
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final created = await service.create(
        't',
        name: 'Home',
        emoji: '🏠',
        latitude: 1,
        longitude: 1,
        radiusM: 50,
      );
      expect(created.emoji, '🏠');
      expect(sent!.body, contains('"emoji":"🏠"'));
    });
  });

  group('CheckpointsProvider map visibility', () {
    test('is shown by default and the choice is remembered', () async {
      SharedPreferences.setMockInitialValues({});
      final provider = CheckpointsProvider(
        service: CheckpointService(baseUrl: 'https://example.test'),
        prefs: SharedPreferences.getInstance(),
      );
      addTearDown(provider.dispose);
      expect(provider.showOnMap, isTrue);

      await provider.toggleShowOnMap();
      expect(provider.showOnMap, isFalse);
      expect(
        (await SharedPreferences.getInstance()).getBool('checkpoints_on_map'),
        isFalse,
      );

      final reopened = CheckpointsProvider(
        service: CheckpointService(baseUrl: 'https://example.test'),
        prefs: SharedPreferences.getInstance(),
      );
      addTearDown(reopened.dispose);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(reopened.showOnMap, isFalse);
    });
  });

  group('CheckpointsProvider home checkpoint', () {
    // A tiny stand-in for the server: a checkpoint list, the profile's home
    // and PUT /profile/home with the real 404 for an unknown checkpoint.
    late String? serverHome;
    late int failPutsWith;
    late List<String> calls;

    CheckpointsProvider providerForServer({List<String> known = const []}) {
      calls = [];
      failPutsWith = 0;
      final service = CheckpointService(
        baseUrl: 'https://example.test',
        httpClient: MockClient((request) async {
          calls.add('${request.method} ${request.url.path}');
          const json = {'content-type': 'application/json; charset=utf-8'};
          if (request.method == 'GET' &&
              request.url.path == '/api/v1/profile') {
            return http.Response(
              jsonEncode({
                'id': 'u',
                'name': 'U',
                'home_checkpoint_id': serverHome,
              }),
              200,
              headers: json,
            );
          }
          if (request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'checkpoints': [
                  for (final id in known)
                    {
                      'id': id,
                      'name': id,
                      'emoji': '',
                      'latitude': 45.0,
                      'longitude': 9.0,
                      'radius_m': 80,
                      'created_by': 'u',
                      'can_edit': true,
                    },
                ],
              }),
              200,
              headers: json,
            );
          }
          if (failPutsWith != 0) {
            return http.Response('{}', failPutsWith, headers: json);
          }
          final id =
              (jsonDecode(request.body)
                      as Map<String, dynamic>)['checkpoint_id']
                  as String?;
          if (id != null && !known.contains(id)) {
            return http.Response(
              '{"error":"Checkpoint not found"}',
              404,
              headers: json,
            );
          }
          serverHome = id;
          return http.Response('{}', 200, headers: json);
        }),
      );
      final provider = CheckpointsProvider(service: service);
      addTearDown(provider.dispose);
      provider.bindSession(userId: 'u', getAccessToken: () => 'token');
      return provider;
    }

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 20));

    test('loads the saved home along with the list', () async {
      serverHome = 'home';
      final provider = providerForServer(known: ['home', 'work']);
      await settle();
      expect(provider.homeCheckpoint?.id, 'home');
    });

    test('a home without a checkpoint in the list reads as none', () async {
      serverHome = 'gone';
      final provider = providerForServer(known: ['work']);
      await settle();
      expect(provider.homeCheckpointId, 'gone');
      expect(provider.homeCheckpoint, isNull);
    });

    test('picks and clears the home through the server', () async {
      serverHome = null;
      final provider = providerForServer(known: ['home', 'work']);
      await settle();
      expect(provider.homeCheckpoint, isNull);

      await provider.setHomeCheckpoint('home');
      expect(provider.homeCheckpoint?.id, 'home');
      expect(serverHome, 'home');
      expect(calls, contains('PUT /api/v1/profile/home'));

      await provider.setHomeCheckpoint(null);
      expect(provider.homeCheckpointId, isNull);
      expect(serverHome, isNull);
    });

    test('picking the current home again sends nothing', () async {
      serverHome = 'home';
      final provider = providerForServer(known: ['home']);
      await settle();
      calls.clear();
      await provider.setHomeCheckpoint('home');
      expect(calls, isEmpty);
    });

    test('a refused pick is rolled back and reported', () async {
      serverHome = 'home';
      final provider = providerForServer(known: ['home', 'work']);
      await settle();

      await expectLater(
        provider.setHomeCheckpoint('deleted-meanwhile'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            'This checkpoint no longer exists.',
          ),
        ),
      );
      expect(provider.homeCheckpointId, 'home');
      expect(serverHome, 'home');

      failPutsWith = 500;
      await expectLater(
        provider.setHomeCheckpoint('work'),
        throwsA(isA<ApiException>()),
      );
      expect(provider.homeCheckpointId, 'home');
    });

    test('a refresh does not undo a pick made while it was loading', () async {
      serverHome = null;
      final provider = providerForServer(known: ['home']);
      // The initial load is still in flight here.
      await provider.setHomeCheckpoint('home');
      await settle();
      expect(provider.homeCheckpointId, 'home');
    });

    test('signing out forgets the home', () async {
      serverHome = 'home';
      final provider = providerForServer(known: ['home']);
      await settle();
      expect(provider.homeCheckpoint, isNotNull);
      provider.bindSession(userId: null, getAccessToken: () => null);
      expect(provider.homeCheckpointId, isNull);
    });

    test('losing the profile call keeps the list and the last home', () async {
      serverHome = 'home';
      var profileFails = false;
      final provider = CheckpointsProvider(
        service: CheckpointService(
          baseUrl: 'https://example.test',
          httpClient: MockClient((request) async {
            const json = {'content-type': 'application/json; charset=utf-8'};
            if (request.url.path == '/api/v1/profile') {
              return profileFails
                  ? http.Response('{}', 500, headers: json)
                  : http.Response(
                      '{"home_checkpoint_id":"home"}',
                      200,
                      headers: json,
                    );
            }
            return http.Response(
              '{"checkpoints":[{"id":"home","name":"home","latitude":45,"longitude":9,'
              '"radius_m":80,"created_by":"u","can_edit":true}]}',
              200,
              headers: json,
            );
          }),
        ),
      );
      addTearDown(provider.dispose);
      provider.bindSession(userId: 'u', getAccessToken: () => 'token');
      await settle();
      expect(provider.homeCheckpoint?.id, 'home');

      profileFails = true;
      await provider.refresh();
      expect(provider.error, isNull);
      expect(provider.checkpoints, hasLength(1));
      expect(provider.homeCheckpoint?.id, 'home');
    });
  });

  group('LocationStreetLabel', () {
    testWidgets('shows the checkpoint name when inside one', (tester) async {
      final provider = CheckpointsProvider(
        service: CheckpointService(baseUrl: 'https://example.test'),
      );
      addTearDown(provider.dispose);
      provider.bindSession(userId: null, getAccessToken: () => null);
      provider.debugSetCheckpoints([cp('Office', 45, 9, 100)]);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: provider,
          child: MaterialApp(
            home: Scaffold(
              body: LocationStreetLabel(
                location: LocationPoint(latitude: 45.0003, longitude: 9),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Office'), findsOneWidget);
    });
  });
}
