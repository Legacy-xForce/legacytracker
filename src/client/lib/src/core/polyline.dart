import 'package:latlong2/latlong.dart';

/// Decodes an encoded polyline, as OSRM's `polyline6` (precision 6, the
/// default here) or Google's (precision 5).
List<LatLng> decodePolyline(String encoded, {int precision = 6}) {
  final factor = _pow10(precision);
  final points = <LatLng>[];
  var index = 0;
  var latitude = 0;
  var longitude = 0;

  int next() {
    var result = 0;
    var shift = 0;
    int byte;
    do {
      if (index >= encoded.length) {
        throw const FormatException('Truncated polyline');
      }
      byte = encoded.codeUnitAt(index++) - 63;
      result |= (byte & 0x1f) << shift;
      shift += 5;
    } while (byte >= 0x20);
    return (result & 1) != 0 ? ~(result >> 1) : result >> 1;
  }

  while (index < encoded.length) {
    latitude += next();
    longitude += next();
    points.add(LatLng(latitude / factor, longitude / factor));
  }
  return points;
}

double _pow10(int exponent) {
  var value = 1.0;
  for (var i = 0; i < exponent; i++) {
    value *= 10;
  }
  return value;
}
