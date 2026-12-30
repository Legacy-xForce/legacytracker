import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../../core/constants.dart';
import '../../data/models/calendar_ride.dart';
import '../../data/models/user_model.dart';
import '../../data/network/calendar_service.dart';
import '../../data/network/mapbox_token_service.dart';
import '../../data/network/ride_service.dart';
import '../auth/auth_provider.dart';
import '../checkpoints/checkpoints_provider.dart';
import '../tracking/tracking_controller.dart';
import 'ride_planner_controller.dart';
import 'ride_planner_screen.dart';
import 'travel_skeleton.dart';

/// Keeps the most recent ride link while the app restores or starts a session.
class CalendarRideLinkGate extends StatefulWidget {
  const CalendarRideLinkGate({
    super.key,
    required this.child,
    this.tracking,
    @visibleForTesting this.createClient,
  });

  final Widget child;
  final TrackingController? Function()? tracking;
  final http.Client Function()? createClient;

  @override
  State<CalendarRideLinkGate> createState() => _CalendarRideLinkGateState();
}

class _CalendarRideLinkGateState extends State<CalendarRideLinkGate> {
  static const _channel = MethodChannel('legacytracker/ride_links');
  CalendarRideLink? _pending;
  Route<void>? _route;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'available') await _takeLink();
    });
    unawaited(_takeLink());
  }

  Future<void> _takeLink() async {
    try {
      final raw = await _channel.invokeMethod<String>('takePending');
      if (!mounted) return;
      final link = CalendarRideLink.parse(raw);
      if (link == null) return;
      _pending = link;
      _scheduleOpen();
    } on MissingPluginException {
      // The scheme is only registered on iOS and Android.
    } on PlatformException {
      // The app remains usable if the operating system cannot supply the URI.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final auth = context.watch<AuthProvider>();
    if (!auth.isAuthenticated && _route != null) {
      final route = _route!;
      _route = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
    _scheduleOpen();
  }

  void _scheduleOpen() {
    if (_scheduled || _pending == null) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !context.read<AuthProvider>().isAuthenticated) return;
      final link = _pending;
      if (link == null) return;
      _pending = null;
      final navigator = Navigator.of(context);
      final previous = _route;
      if (previous != null && previous.isActive) {
        navigator.popUntil((route) => route == previous);
        navigator.removeRoute(previous);
      }
      final route = MaterialPageRoute<void>(
        builder: (_) => CalendarRidePage(
          link: link,
          tracking: widget.tracking,
          createClient: widget.createClient,
        ),
      );
      _route = route;
      unawaited(
        navigator.push(route).whenComplete(() {
          if (identical(_route, route)) _route = null;
        }),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Opens the Calendar carpool planner for [link], e.g. from an event's details.
Future<void> openCalendarRide(BuildContext context, CalendarRideLink link) {
  return Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => CalendarRidePage(link: link)));
}

class CalendarRidePage extends StatefulWidget {
  const CalendarRidePage({
    super.key,
    required this.link,
    this.tracking,
    this.createClient,
  });

  final CalendarRideLink link;
  final TrackingController? Function()? tracking;
  final http.Client Function()? createClient;

  @override
  State<CalendarRidePage> createState() => _CalendarRidePageState();
}

class _CalendarRidePageState extends State<CalendarRidePage> {
  late final _calendar = CalendarService(
    baseUrl: AppConstants.calendarBaseUrl,
    httpClient: widget.createClient?.call(),
  );
  late final _rides = RideService(
    baseUrl: AppConstants.backendBaseUrl,
    httpClient: widget.createClient?.call(),
  );
  RidePlannerController? _controller;
  MapboxTokenService? _mapTokens;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    final auth = context.read<AuthProvider>();
    final checkpoints = context.read<CheckpointsProvider>();
    try {
      final calendarToken = auth.calendarAccessToken;
      if (calendarToken == null) {
        throw CalendarException('This account does not have Calendar access.');
      }
      final token = await auth.freshAccessToken();
      final draft = await _calendar.rideDraft(calendarToken, widget.link);
      final profiles = await _rides.rideProfiles(token, [
        for (final person in draft.participants) ?person.authId,
      ]);
      await checkpoints.refresh();
      if (!mounted || !auth.isAuthenticated) return;
      final self = auth.profile ?? UserProfile(id: '', name: 'You');
      final controller = RidePlannerController(
        service: _rides,
        getAccessToken: () => auth.accessToken,
        self: self,
        peers: const [],
        checkpoints: checkpoints.checkpoints,
        selfHomeCheckpointId: checkpoints.homeCheckpointId,
      )..importCalendar(widget.link, draft, profiles);
      _mapTokens = MapboxTokenService(
        baseUrl: AppConstants.backendBaseUrl,
        getAccessToken: () => auth.accessToken,
        httpClient: widget.createClient?.call(),
      );
      setState(() => _controller = controller);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  @override
  void dispose() {
    _calendar.close();
    _rides.close();
    _mapTokens?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller case final controller?) {
      return RidePlannerScreen(
        controller: controller,
        tracking: widget.tracking?.call(),
        tokenService: _mapTokens,
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.link.leg == 'return' ? 'Plan ride home' : 'Plan ride there',
        ),
      ),
      body: _error == null
          ? Semantics(
              label: 'Loading the Calendar carpool',
              liveRegion: true,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: const [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TravelSkeletonBlock(width: 168, height: 20),
                  ),
                  SizedBox(height: 16),
                  TravelSkeletonBlock(height: 56),
                  SizedBox(height: 12),
                  TravelSkeletonBlock(height: 56),
                  SizedBox(height: 24),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TravelSkeletonBlock(width: 112, height: 16),
                  ),
                  SizedBox(height: 12),
                  TravelSkeletonBlock(height: 64),
                  SizedBox(height: 8),
                  TravelSkeletonBlock(height: 64),
                ],
              ),
            )
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    TextButton(
                      onPressed: _load,
                      child: const Text('Try again'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}
