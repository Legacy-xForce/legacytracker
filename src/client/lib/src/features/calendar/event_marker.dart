import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/theme.dart';
import '../../core/constants.dart';
import '../../core/formatters.dart';
import '../../data/models/calendar_event.dart';
import '../../data/models/calendar_ride.dart';
import '../tracking/widgets/user_avatar.dart';
import '../travel/calendar_ride_link_gate.dart';
import '../../core/tokens.dart';
import '../../core/palette.dart';

/// Fallback when the calendar gives an event no color.
const eventFallbackColor = AppPalette.eventFallback;

const _eventNavigation = MethodChannel('legacytracker/event_navigation');

Future<void> showEventDetails(BuildContext context, CalendarEvent event) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => EventDetailsSheet(event: event),
  );
}

/// Name, time until it starts (or ends, once running) and who is coming.
class EventDetailsSheet extends StatefulWidget {
  const EventDetailsSheet({super.key, required this.event});

  final CalendarEvent event;

  @override
  State<EventDetailsSheet> createState() => _EventDetailsSheetState();
}

class _EventDetailsSheetState extends State<EventDetailsSheet> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(
      const Duration(seconds: 30),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String _timing(DateTime now) {
    final event = widget.event;
    if (event.isOver(now)) return 'Ended';
    if (event.isRunning(now)) {
      return event.endTime == null
          ? 'Happening now'
          : 'Happening now · ends in ${formatUntil(event.endTime!.difference(now))}';
    }
    return 'Starts in ${formatUntil(event.startTime.difference(now))}';
  }

  Future<void> _openInCalendar() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final uri = widget.event.webUri(AppConstants.calendarWebUrl);
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object {
      // Falls through to the message below.
    }
    if (!opened) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('Could not open Legacy Calendar.')),
      );
    }
  }

  void _openRide(String leg) {
    unawaited(
      openCalendarRide(context, CalendarRideLink(widget.event.id, leg)),
    );
  }

  Future<void> _go() async {
    final event = widget.event;
    final point = event.point;
    final coordinates = point == null
        ? null
        : '${point.latitude},${point.longitude}';
    final destination = coordinates ?? event.location;
    if (destination == null) return;

    final apple = defaultTargetPlatform == TargetPlatform.iOS;
    final encoded = Uri.encodeComponent(destination);
    final wazeParam = coordinates == null ? 'q' : 'll';
    final wazeUrl = apple ? 'waze://' : 'https://waze.com/ul';
    final links = [
      if (apple) ...[
        'maps://?daddr=$encoded&dirflg=d',
        'comgooglemaps://?daddr=$encoded&directionsmode=driving',
      ] else
        'google.navigation:q=$encoded',
      '$wazeUrl?$wazeParam=$encoded&navigate=yes',
      if (coordinates != null)
        'om://v2/nav?origin=currentLocation&destination=$coordinates&mode=drive',
    ];
    var opened = false;
    try {
      opened =
          await _eventNavigation.invokeMethod<bool>('chooseMapApp', links) ??
          false;
    } on PlatformException {
      // Falls through to the message below.
    } on MissingPluginException {
      // Falls through to the message below.
    }
    if (!opened && mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Could not open a navigation app.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final event = widget.event;
    final theme = Theme.of(context);
    final attendees = event.attendees;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: event.color ?? eventFallbackColor,
                    borderRadius: AppShape.xs,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(event.title, style: theme.textTheme.titleLarge),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(_timing(DateTime.now()), style: theme.textTheme.titleSmall),
            if (event.location != null) ...[
              const SizedBox(height: 4),
              Text(
                event.location!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Text(
              attendees.isEmpty ? 'Nobody yet' : '${attendees.length} going',
              style: theme.textTheme.labelLarge,
            ),
            if (attendees.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  for (final person in attendees)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        UserAvatar(
                          userId: person.id,
                          name: person.name,
                          avatarUrl: person.avatarUrl,
                          size: 28,
                        ),
                        const SizedBox(width: 6),
                        Text(person.name),
                      ],
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            if (event.point != null || event.location != null) ...[
              FilledButton.icon(
                onPressed: _go,
                icon: const Icon(Icons.directions_rounded, size: 18),
                label: const Text('Go'),
              ),
              const SizedBox(height: 8),
            ],
            if (CalendarRideLink.validEventId(event.id)) ...[
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      style: tonalActionStyle(theme.colorScheme),
                      key: const Key('ride-there'),
                      onPressed: () => _openRide('outbound'),
                      icon: const Icon(Icons.directions_car_rounded, size: 18),
                      label: const Text('Ride there'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      style: tonalActionStyle(theme.colorScheme),
                      key: const Key('ride-home'),
                      onPressed: () => _openRide('return'),
                      icon: const Icon(Icons.directions_car_rounded, size: 18),
                      label: const Text('Ride home'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            FilledButton.tonalIcon(
              style: tonalActionStyle(theme.colorScheme),
              onPressed: _openInCalendar,
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              label: const Text('Open in Legacy Calendar'),
            ),
          ],
        ),
      ),
    );
  }
}
