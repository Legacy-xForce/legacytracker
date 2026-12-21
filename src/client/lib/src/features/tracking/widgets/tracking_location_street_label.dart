import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../../data/models/location_model.dart';
import '../../../data/network/nominatim.dart';
import '../../checkpoints/checkpoints_provider.dart';

const _unavailable = 'Location unavailable';
const _cacheFile = 'street_names.json';
// 5000 ~11 m cells is tens of km of unique path: enough that a day of moving
// around does not evict everything the next launch would reuse.
const _capacity = 5000;
const _cacheTtl = Duration(days: 30);
const _saveDelay = Duration(seconds: 2);

// ~11 m, like the web: enough to name the street, coarse enough that GPS
// jitter of a moving peer doesn't cost a lookup per fix.
final LruMap<String, String> _streetNames = LruMap(_capacity);
final Map<String, Future<String>> _streetLookups = {};
final http.Client _streetClient = http.Client();

File? _streetCacheFile;
Future<void>? _streetLoading;
Timer? _streetSaveTimer;

/// The saved street names, or none when the saved copy is malformed or older
/// than [ttl].
Map<String, String> decodeStreetCache(
  String raw, {
  DateTime? now,
  Duration ttl = _cacheTtl,
}) {
  try {
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final at = decoded['at'];
    final entries = decoded['entries'];
    if (at is! int || entries is! Map<String, dynamic>) return const {};
    if ((now ?? DateTime.now()).millisecondsSinceEpoch - at >
        ttl.inMilliseconds) {
      return const {};
    }
    return {
      for (final entry in entries.entries)
        if (entry.value is String) entry.key: entry.value as String,
    };
  } catch (_) {
    return const {};
  }
}

/// Serializes street names with the time they were saved, for [decodeStreetCache].
String encodeStreetCache(Map<String, String> names, {DateTime? now}) =>
    jsonEncode({
      'at': (now ?? DateTime.now()).millisecondsSinceEpoch,
      'entries': names,
    });

Future<String> streetNameFor(LocationPoint location) {
  final key =
      '${location.latitude.toStringAsFixed(4)},${location.longitude.toStringAsFixed(4)}';
  final known = _streetNames[key];
  if (known != null) return Future.value(known);
  return _streetLookups.putIfAbsent(key, () => _resolveStreet(key, location));
}

Future<String> _resolveStreet(String key, LocationPoint location) async {
  try {
    await (_streetLoading ??= _loadStreetCache());
    final known = _streetNames[key];
    if (known != null) return known;
    final name = await _lookupStreet(location);
    // A failure is not remembered: the next request tries again.
    if (name != _unavailable) {
      _streetNames[key] = name;
      _scheduleStreetSave();
    }
    return name;
  } finally {
    _streetLookups.remove(key);
  }
}

Future<void> _loadStreetCache() async {
  try {
    final dir = await getApplicationCacheDirectory();
    final file = _streetCacheFile = File('${dir.path}/$_cacheFile');
    if (!await file.exists()) return;
    for (final entry in decodeStreetCache(await file.readAsString()).entries) {
      _streetNames[entry.key] = entry.value;
    }
  } catch (_) {
    // No cache directory here (tests, a locked device): keep working in memory only.
  }
}

// A burst of names is written once, not once per name.
void _scheduleStreetSave() {
  _streetSaveTimer ??= Timer(_saveDelay, () {
    _streetSaveTimer = null;
    unawaited(_saveStreetCache());
  });
}

Future<void> _saveStreetCache() async {
  final file = _streetCacheFile;
  if (file == null) return;
  try {
    final data = encodeStreetCache({
      for (final entry in _streetNames.entries) entry.key: entry.value,
    });
    // Write beside it, then swap, so a kill mid-write cannot leave half a cache.
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(data, flush: true);
    await temp.rename(file.path);
  } catch (_) {
    // Storage full or blocked: the in-memory cache still works.
  }
}

Future<String> _lookupStreet(LocationPoint location) async {
  try {
    await nominatimThrottle.acquire();
    final response = await _streetClient
        .get(
          nominatimUri('/reverse', {
            'format': 'jsonv2',
            'lat': location.latitude.toString(),
            'lon': location.longitude.toString(),
            'zoom': '18',
            'addressdetails': '1',
          }),
          headers: nominatimHeaders,
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return _unavailable;
    }
    final payload =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    return describeAddress(payload) ?? _unavailable;
  } catch (_) {
    return _unavailable;
  }
}

/// The label for a Nominatim reverse-geocoding payload: "road number, city",
/// else the city, else its display name.
String? describeAddress(Map<String, dynamic> payload) {
  final address = payload['address'] as Map<String, dynamic>?;
  final road = _firstNonEmptyString([
    address?['road'],
    address?['pedestrian'],
    address?['footway'],
    address?['path'],
    address?['street'],
  ]);
  final city = _firstNonEmptyString([
    address?['city'],
    address?['town'],
    address?['village'],
    address?['hamlet'],
    address?['suburb'],
    address?['municipality'],
  ]);
  if (road != null) {
    final number = _firstNonEmptyString([address?['house_number']]);
    final street = number != null ? '$road $number' : road;
    return city != null ? '$street, $city' : street;
  }
  if (city != null) return city;
  final displayName = payload['display_name'];
  if (displayName is String && displayName.trim().isNotEmpty) {
    return displayName.trim();
  }
  return null;
}

String? _firstNonEmptyString(Iterable<Object?> values) {
  for (final value in values) {
    final text = value?.toString().trim();
    if (text != null && text.isNotEmpty) {
      return text;
    }
  }
  return null;
}

class LocationStreetLabel extends StatelessWidget {
  const LocationStreetLabel({
    super.key,
    required this.location,
    this.style,
    this.maxLines = 2,
    this.placeholder = 'Looking up location...',
  });

  final LocationPoint location;
  final TextStyle? style;
  final int maxLines;
  final String placeholder;

  @override
  Widget build(BuildContext context) {
    // Nullable lookup: the label also renders where no provider is mounted.
    final checkpoint = context.watch<CheckpointsProvider?>()?.resolve(
      location.latitude,
      location.longitude,
    );
    if (checkpoint != null) {
      final textStyle = style ?? Theme.of(context).textTheme.bodySmall;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (checkpoint.emoji.isEmpty)
            Icon(
              Icons.place_rounded,
              size: (textStyle?.fontSize ?? 12) + 2,
              color: textStyle?.color,
            )
          else
            Text(
              checkpoint.emoji,
              style: TextStyle(fontSize: (textStyle?.fontSize ?? 12) + 2),
            ),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              checkpoint.name,
              style: textStyle,
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      );
    }
    return FutureBuilder<String>(
      future: streetNameFor(location),
      builder: (context, snapshot) {
        final text = snapshot.data ?? placeholder;
        return Text(
          text,
          style: style ?? Theme.of(context).textTheme.bodySmall,
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
        );
      },
    );
  }
}
