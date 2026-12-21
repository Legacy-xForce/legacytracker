import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import 'nominatim.dart';

class PlaceResult {
  const PlaceResult({required this.label, required this.point});

  final String label;
  final LatLng point;
}

/// Forward geocoding through Nominatim, the same service the street labels
/// already use for reverse lookups. Callers must debounce: the usage policy
/// allows about one request per second.
class PlaceSearchService {
  PlaceSearchService({http.Client? httpClient})
    : _httpClient = httpClient ?? http.Client();

  final http.Client _httpClient;

  // The same text searched again (a backspace, a reopened editor) costs nothing.
  static const _capacity = 50;
  static const _ttl = Duration(minutes: 10);
  final LruMap<String, ({List<PlaceResult> results, DateTime at})> _cache =
      LruMap(_capacity);

  void close() => _httpClient.close();

  Future<List<PlaceResult>> search(String query) async {
    final trimmed = query.trim();
    if (trimmed.length < 3) return const [];
    final key = trimmed.toLowerCase();
    final cached = _cache[key];
    if (cached != null) {
      if (DateTime.now().difference(cached.at) < _ttl) return cached.results;
      _cache.remove(key);
    }
    final response = await _httpClient
        .get(
          nominatimUri('/search', {
            'format': 'jsonv2',
            'q': trimmed,
            'limit': '6',
          }),
          headers: nominatimHeaders,
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw Exception('Search failed (${response.statusCode})');
    }
    final items = jsonDecode(response.body) as List<dynamic>;
    final results = [
      for (final item in items.cast<Map<String, dynamic>>())
        PlaceResult(
          label: (item['display_name'] as String?)?.trim() ?? trimmed,
          point: LatLng(
            double.parse(item['lat'] as String),
            double.parse(item['lon'] as String),
          ),
        ),
    ];
    _cache[key] = (results: results, at: DateTime.now());
    return results;
  }
}
