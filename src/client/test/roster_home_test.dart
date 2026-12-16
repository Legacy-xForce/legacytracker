import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legacytracker/src/data/models/user_model.dart';
import 'package:legacytracker/src/data/network/remote_backend.dart';

void main() {
  group('UserProfile.fromJson', () {
    test('reads the home checkpoint', () {
      final profile = UserProfile.fromJson({
        'id': 'u1',
        'name': 'Ann',
        'home_checkpoint_id': 'cp-1',
      });
      expect(profile.homeCheckpointId, 'cp-1');
    });

    test('is null when none is picked or the server predates it', () {
      expect(
        UserProfile.fromJson({
          'id': 'u1',
          'name': 'Ann',
          'home_checkpoint_id': null,
        }).homeCheckpointId,
        isNull,
      );
      expect(
        UserProfile.fromJson({'id': 'u1', 'name': 'Ann'}).homeCheckpointId,
        isNull,
      );
    });
  });

  group('roster over the socket', () {
    late HttpServer server;
    late RemoteBackend backend;
    late WebSocket socket;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final connected = Completer<WebSocket>();
      server.listen((request) async {
        if (request.uri.path == '/api/v1/streams/ticket') {
          request.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'ticket': 't'}));
          await request.response.close();
        } else if (WebSocketTransformer.isUpgradeRequest(request)) {
          connected.complete(await WebSocketTransformer.upgrade(request));
        } else {
          request.response.statusCode = 404;
          await request.response.close();
        }
      });
      backend = RemoteBackend(
        baseUrl: 'http://127.0.0.1:${server.port}',
        getAccessToken: () => 'token',
        selfId: 'me',
      );
      await backend.initialize();
      socket = await connected.future;
    });

    tearDown(() async {
      await backend.dispose();
      await socket.close();
      await server.close(force: true);
    });

    /// Sends [users] as a snapshot and returns the roster the app derives.
    Future<List<UserProfile>> snapshot(List<Map<String, dynamic>> users) async {
      final next = backend.peerStream.first;
      socket.add(jsonEncode({'type': 'snapshot', 'users': users}));
      return next.timeout(const Duration(seconds: 5));
    }

    test('carries each person home checkpoint, hidden or not', () async {
      final peers = await snapshot([
        {
          'user_id': 'bob',
          'username': 'Bob',
          'home_checkpoint_id': 'cp-1',
          'latitude': 43.7,
          'longitude': 11.2,
          'recorded_at': DateTime.now().toUtc().toIso8601String(),
        },
        // Hidden from us: no position, but the home still arrives.
        {
          'user_id': 'cy',
          'username': 'Cy',
          'home_checkpoint_id': 'cp-2',
          'sharing': false,
        },
        {'user_id': 'dee', 'username': 'Dee', 'home_checkpoint_id': null},
      ]);
      final homes = {for (final p in peers) p.id: p.homeCheckpointId};
      expect(homes['bob'], 'cp-1');
      expect(homes['cy'], 'cp-2');
      expect(homes['dee'], isNull);
    });

    test(
      'keeps a home when an update does not mention it, clears on null',
      () async {
        await snapshot([
          {'user_id': 'bob', 'username': 'Bob', 'home_checkpoint_id': 'cp-1'},
        ]);
        var peers = await snapshot([
          {'user_id': 'bob', 'username': 'Bob', 'battery_level': 80},
        ]);
        expect(peers.single.homeCheckpointId, 'cp-1');

        peers = await snapshot([
          {'user_id': 'bob', 'username': 'Bob', 'home_checkpoint_id': null},
        ]);
        expect(peers.single.homeCheckpointId, isNull);
      },
    );
  });
}
