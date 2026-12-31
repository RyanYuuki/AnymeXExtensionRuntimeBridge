import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../ExtensionBridge.dart';

class _CachedResponse {
  final String body;
  final String? etag;
  final DateTime expiresAt;

  _CachedResponse({
    required this.body,
    this.etag,
    required this.expiresAt,
  });

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

class SharedHttpClient {
  SharedHttpClient._();

  static final http.Client _fallbackClient = http.Client();

  static http.Client get client {
    try {
      return AnymeXExtensionBridge.context.http ?? _fallbackClient;
    } catch (_) {
      return _fallbackClient;
    }
  }
  static final Map<String, Future<http.Response>> _inFlightGets = {};
  static final LinkedHashMap<String, _CachedResponse> _cache =
      LinkedHashMap<String, _CachedResponse>();
  static const int _maxCacheEntries = 100;

  static Future<String?> getStringWithEtag(
    String url, {
    Duration timeout = const Duration(seconds: 20),
    Duration cacheTtl = const Duration(minutes: 5),
  }) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;

    final cached = _cache[trimmed];
    if (cached != null && !cached.isExpired) {
      _cache.remove(trimmed);
      _cache[trimmed] = cached;
      return cached.body;
    }

    final headers = <String, String>{};
    if (cached?.etag != null && cached!.etag!.isNotEmpty) {
      headers['If-None-Match'] = cached.etag!;
    }

    try {
      final res = await client
          .get(Uri.parse(trimmed), headers: headers.isEmpty ? null : headers)
          .timeout(timeout);

      if (res.statusCode == 304 && cached != null) {
        final refreshed = _CachedResponse(
          body: cached.body,
          etag: res.headers['etag'] ?? cached.etag,
          expiresAt: DateTime.now().add(cacheTtl),
        );
        _cache.remove(trimmed);
        _cache[trimmed] = refreshed;
        return refreshed.body;
      }

      if (res.statusCode >= 200 && res.statusCode < 300) {
        final body = utf8.decode(res.bodyBytes);
        while (_cache.length >= _maxCacheEntries) {
          _cache.remove(_cache.keys.first);
        }
        _cache[trimmed] = _CachedResponse(
          body: body,
          etag: res.headers['etag'],
          expiresAt: DateTime.now().add(cacheTtl),
        );
        return body;
      }
    } catch (_) {}
    return null;
  }

  static Future<http.Response> get(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
  }) {
    if (headers != null && headers.isNotEmpty) {
      return client.get(uri, headers: headers).timeout(timeout);
    }
    final key = uri.toString();
    final existing = _inFlightGets[key];
    if (existing != null) return existing;

    final future = client.get(uri).timeout(timeout).whenComplete(() {
      _inFlightGets.remove(key);
    });
    _inFlightGets[key] = future;
    return future;
  }

  static void clearCache() {
    _cache.clear();
  }
}
