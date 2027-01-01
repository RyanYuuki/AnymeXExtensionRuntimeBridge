import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../../AnymeXBridge.dart';
import '../../Mangayomi/http/m_client.dart';

class FetchBridge {
  static final http.Client _client = MClient.init();

  static const String defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36';

  static const int _maxTextBytes = 8 * 1024 * 1024;
  static const int _maxBinaryBytes = 2 * 1024 * 1024;

  static Future<String> executeFetch(
    String url,
    String method,
    String headersJson,
    String bodyKind,
    String bodyValue,
    bool followRedirects, {
    String redirectMode = 'follow',
    int? timeoutMs,
    bool asBase64 = false,
  }) async {
    String effectiveUrl = url;
    if (effectiveUrl.contains('api.themoviedb.org')) {
      effectiveUrl = effectiveUrl.replaceFirst('api.themoviedb.org', 'api.tmdb.org');
    }
    if (effectiveUrl.contains('arm.haglund.dev/api/v2/tmdb')) {
      if (effectiveUrl.contains('id=tt')) {
        effectiveUrl = effectiveUrl.replaceFirst('/api/v2/tmdb', '/api/v2/imdb');
      } else {
        effectiveUrl = effectiveUrl.replaceFirst('/api/v2/tmdb', '/api/v2/themoviedb');
      }
    }
    if (effectiveUrl.contains('arm.haglund.dev/api/v2/themoviedb?id=tt')) {
      effectiveUrl = effectiveUrl.replaceFirst('/themoviedb?id=', '/imdb?id=');
    }
    if (effectiveUrl.contains('arm.haglund.dev/api/v2/imdb?id=') &&
        !effectiveUrl.contains('id=tt')) {
      effectiveUrl = effectiveUrl.replaceFirst('/imdb?id=', '/themoviedb?id=');
    }

    try {
      final uri = Uri.parse(effectiveUrl);
      if (uri.scheme != 'http' && uri.scheme != 'https') {
        throw ArgumentError('Unsupported URL scheme: ${uri.scheme}');
      }
      final request = http.Request(method, uri);
      request.followRedirects = followRedirects;

      final syncedUA = AnymeXRuntimeBridge.userAgentMap[uri.host] ??
          AnymeXRuntimeBridge.userAgentMap[uri.host.replaceFirst('www.', '')];
      request.headers['User-Agent'] =
          (syncedUA != null && syncedUA.isNotEmpty) ? syncedUA : defaultUserAgent;

      if (headersJson.isNotEmpty && headersJson != '{}') {
        try {
          final decoded = jsonDecode(headersJson);
          if (decoded is Map) {
            decoded.forEach((key, val) {
              final k = key.toString();
              final lower = k.toLowerCase();
              request.headers.removeWhere((ek, _) => ek.toLowerCase() == lower);
              request.headers[k] = val.toString();
            });
          }
        } catch (_) {}
      }

      if (bodyKind == 'text') {
        final encoded = utf8.encode(bodyValue);
        if (encoded.length > _maxTextBytes) {
          throw ArgumentError('Request body exceeds 8 MiB limit');
        }
        request.body = bodyValue;
      } else if (bodyKind == 'base64' && bodyValue.isNotEmpty) {
        final decoded = base64Decode(bodyValue);
        if (decoded.length > _maxBinaryBytes) {
          throw ArgumentError('Request body exceeds 2 MiB limit');
        }
        request.bodyBytes = decoded;
      }

      final defaultSeconds = (effectiveUrl.contains('api.tmdb.org') || effectiveUrl.contains('api.themoviedb.org'))
          ? 4
          : 15;
      final clampedMs = timeoutMs != null ? timeoutMs.clamp(1000, 60000) : defaultSeconds * 1000;
      final fetchTimeout = Duration(milliseconds: clampedMs);
      final streamedResponse = await _client.send(request).timeout(fetchTimeout);
      if (redirectMode == 'error' &&
          streamedResponse.statusCode >= 300 &&
          streamedResponse.statusCode < 400) {
        throw Exception('Redirect error (HTTP ${streamedResponse.statusCode})');
      }
      final contentType = (streamedResponse.headers['content-type'] ?? '').toLowerCase();
      final isBinary = asBase64 ||
          contentType.startsWith('image/') ||
          contentType.startsWith('video/') ||
          contentType.startsWith('audio/') ||
          contentType.contains('octet-stream');
      final limit = isBinary ? _maxBinaryBytes : _maxTextBytes;
      final contentLength = streamedResponse.contentLength;
      if (contentLength != null && contentLength > limit) {
        throw Exception('Response exceeds size limit');
      }
      final response = await http.Response.fromStream(streamedResponse);
      if (response.bodyBytes.length > limit) {
        throw Exception('Response exceeds size limit');
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        return _buildResponseJson(response, effectiveUrl, asBase64: asBase64);
      }

      if (effectiveUrl.contains('api.themoviedb.org')) {
        final fallbackBody = await _resolveTmdbFallback(effectiveUrl);
        if (fallbackBody != null) {
          return jsonEncode({
            'ok': true,
            'status': 200,
            'statusText': 'OK',
            'url': effectiveUrl,
            'finalUrl': effectiveUrl,
            'headers': {'content-type': 'application/json;charset=utf-8'},
            'setCookie': <String>[],
            'body': fallbackBody,
            'bodyBase64': base64Encode(utf8.encode(fallbackBody)),
          });
        }
      }

      return _buildResponseJson(response, effectiveUrl, asBase64: asBase64);
    } catch (e) {
      if (effectiveUrl.contains('api.themoviedb.org')) {
        try {
          final fallbackBody = await _resolveTmdbFallback(effectiveUrl);
          if (fallbackBody != null) {
            return jsonEncode({
              'ok': true,
              'status': 200,
              'statusText': 'OK',
              'url': effectiveUrl,
              'finalUrl': effectiveUrl,
              'headers': {'content-type': 'application/json;charset=utf-8'},
              'setCookie': <String>[],
              'body': fallbackBody,
              'bodyBase64': base64Encode(utf8.encode(fallbackBody)),
            });
          }
        } catch (_) {}
      }

      final errorResult = {
        'ok': false,
        'status': 0,
        'statusText': e.toString(),
        'url': effectiveUrl,
        'finalUrl': effectiveUrl,
        'headers': <String, String>{},
        'setCookie': <String>[],
        'body': '',
        'bodyBase64': '',
        '__networkError': e.toString(),
      };
      return jsonEncode(errorResult);
    }
  }

  static String _buildResponseJson(
    http.Response response,
    String fallbackUrl, {
    bool asBase64 = false,
  }) {
    final responseBytes = response.bodyBytes;
    bool utf8Ok = true;
    String bodyText;
    try {
      bodyText = utf8.decode(responseBytes);
    } catch (_) {
      utf8Ok = false;
      bodyText = latin1.decode(responseBytes);
    }
    final includeBase64 = asBase64 || !utf8Ok;
    final bodyBase64 = includeBase64 ? base64Encode(responseBytes) : '';

    final outHeaders = <String, String>{};
    final setCookies = <String>[];
    response.headers.forEach((k, v) {
      final lower = k.toLowerCase();
      if (lower == 'set-cookie') {
        setCookies.add(v);
      }
      outHeaders[lower] = v;
    });

    final finalUrl = response.request?.url.toString() ?? fallbackUrl;
    final result = {
      'ok': response.statusCode >= 200 && response.statusCode < 300,
      'status': response.statusCode,
      'statusText': response.reasonPhrase ?? '',
      'url': finalUrl,
      'finalUrl': finalUrl,
      'headers': outHeaders,
      'setCookie': setCookies,
      'body': bodyText,
      'bodyBase64': bodyBase64,
    };

    return jsonEncode(result);
  }

  static Future<String?> _resolveTmdbFallback(String tmdbUrl) async {
    try {
      final uri = Uri.parse(tmdbUrl);
      final path = uri.path;

      if (path.contains('/find/')) {
        final segments = uri.pathSegments;
        final findIndex = segments.indexOf('find');
        if (findIndex != -1 && findIndex + 1 < segments.length) {
          final id = segments[findIndex + 1];
          if (id.startsWith('tt')) {
            var metaRes = await _client.get(Uri.parse('https://v3-cinemeta.strem.io/meta/series/$id.json'));
            if (metaRes.statusCode != 200) {
              metaRes = await _client.get(Uri.parse('https://v3-cinemeta.strem.io/meta/movie/$id.json'));
            }
            if (metaRes.statusCode == 200) {
              final metaData = jsonDecode(metaRes.body)['meta'] as Map? ?? {};
              final name = metaData['name']?.toString() ?? '';
              final moviedbId = metaData['moviedb_id'] ?? 0;
              return jsonEncode({
                'movie_results': [
                  {'id': moviedbId, 'title': name, 'name': name}
                ],
                'tv_results': [
                  {'id': moviedbId, 'name': name, 'title': name}
                ],
              });
            }
          }
        }
      }

      if (path.contains('/external_ids')) {
        final segments = uri.pathSegments;
        final extIndex = segments.indexOf('external_ids');
        if (extIndex > 0) {
          final numericId = segments[extIndex - 1];
          final armRes = await _client.get(Uri.parse('https://arm.haglund.dev/api/v2/themoviedb?id=$numericId'));
          if (armRes.statusCode == 200) {
            final armData = jsonDecode(armRes.body);
            if (armData is List && armData.isNotEmpty && armData[0] is Map) {
              final imdb = armData[0]['imdb']?.toString() ?? '';
              return jsonEncode({
                'id': int.tryParse(numericId) ?? numericId,
                'imdb_id': imdb,
              });
            }
          }
        }
      }

      final isTv = path.contains('/tv/');
      final isMovie = path.contains('/movie/');
      if (isTv || isMovie) {
        final segments = uri.pathSegments;
        final targetIndex = isTv ? segments.indexOf('tv') : segments.indexOf('movie');
        if (targetIndex != -1 && targetIndex + 1 < segments.length) {
          final numericId = segments[targetIndex + 1];
          if (int.tryParse(numericId) != null) {
            final armRes = await _client.get(Uri.parse('https://arm.haglund.dev/api/v2/themoviedb?id=$numericId'));
            if (armRes.statusCode == 200) {
              final armData = jsonDecode(armRes.body);
              if (armData is List && armData.isNotEmpty && armData[0] is Map) {
                final imdb = armData[0]['imdb']?.toString() ?? '';
                final type = isTv ? 'series' : 'movie';
                final cinemetaRes = await _client.get(Uri.parse('https://v3-cinemeta.strem.io/meta/$type/$imdb.json'));
                if (cinemetaRes.statusCode == 200) {
                  final meta = jsonDecode(cinemetaRes.body)['meta'] as Map? ?? {};
                  final name = meta['name']?.toString() ?? '';
                  final released = meta['released']?.toString() ?? '';
                  return jsonEncode({
                    'id': int.tryParse(numericId) ?? numericId,
                    'name': name,
                    'title': name,
                    'first_air_date': released,
                    'release_date': released,
                  });
                }
              }
            }
          }
        }
      }
    } catch (_) {}
    return null;
  }
}
