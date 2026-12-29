import 'checkpoint.dart';
import 'ride_plan.dart';

class CalendarRideLink {
  const CalendarRideLink(this.event, this.leg);

  final String event;
  final String leg;

  RideDirection get direction =>
      leg == 'return' ? RideDirection.fromPlace : RideDirection.toPlace;

  static final _eventIdPattern = RegExp(r'^[1-9][0-9]{0,15}$');

  static bool validEventId(String event) => _eventIdPattern.hasMatch(event);

  static CalendarRideLink? parse(String? value) {
    final uri = Uri.tryParse(value ?? '');
    if (uri == null ||
        uri.scheme != 'com.legacy.legacytracker.open' ||
        uri.host != 'app' ||
        uri.path != '/ride') {
      return null;
    }
    final event = uri.queryParameters['event'];
    final leg = uri.queryParameters['leg'];
    if (event == null ||
        !validEventId(event) ||
        (leg != 'outbound' && leg != 'return')) {
      return null;
    }
    return CalendarRideLink(event, leg!);
  }
}

class CalendarRideParticipant {
  CalendarRideParticipant.fromJson(Map<String, dynamic> json)
    : id = json['id'] as int,
      authId = json['authId'] as String?,
      name = json['name'] as String,
      driver = json['role'] == 'driver',
      seats = json['passengerSeats'] as int,
      driverId = json['driverId'] as int?;

  final int id;
  final String? authId;
  final String name;
  final bool driver;
  final int seats;
  final int? driverId;
}

class CalendarRideDraft {
  CalendarRideDraft.fromJson(Map<String, dynamic> json)
    : title = json['title'] as String,
      address = json['address'] as String?,
      participants = [
        for (final item in json['participants'] as List)
          CalendarRideParticipant.fromJson(item as Map<String, dynamic>),
      ],
      place = switch (json['point']) {
        final Map<String, dynamic> point => Checkpoint(
          id: '',
          name: json['address'] as String? ?? json['title'] as String,
          latitude: (point['latitude'] as num).toDouble(),
          longitude: (point['longitude'] as num).toDouble(),
          radiusM: 10,
          canEdit: false,
        ),
        _ => null,
      };

  final String title;
  final String? address;
  final Checkpoint? place;
  final List<CalendarRideParticipant> participants;
}
