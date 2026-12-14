import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../../anymex_extension_runtime_bridge.dart';
import '../Aniyomi/Models/Source.dart';

class TsundokuSourceMethods extends SourceMethods {
  @override
  final ASource source;

  TsundokuSourceMethods(Source source) : source = source as ASource;

  static const platform = MethodChannel('tsundokuExtensionBridge');

  String _sanitizeUrl(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '';
    var u = raw.trim();
    final base = (source.baseUrl ?? '').trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isNotEmpty && u.startsWith(base)) {
      u = u.substring(base.length);
    }
    if (u.startsWith('http://') || u.startsWith('https://')) {
      return u;
    }
    if (u.startsWith('//')) {
      return 'https:$u';
    }
    return u;
  }

  @override
  Future<DMedia> getDetail(DMedia media, {SourceParams? parameters}) async {
    final result = await platform.invokeMethod('getDetail', {
      'sourceId': source.id,
      'media': {
        'title': media.title,
        'url': _sanitizeUrl(media.url),
        'thumbnail_url': media.cover,
        'description': media.description,
        'author': media.author,
        'artist': media.artist,
        'genre': media.genre,
      },
      if (parameters != null) 'parameters': parameters.toJson(),
    });

    return await compute(
      DMedia.fromJson,
      Map<String, dynamic>.from(result as Map),
    );
  }

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) async {
    final result = await platform.invokeMethod('getLatestUpdates', {
      'sourceId': source.id,
      'page': page,
      if (parameters != null) 'parameters': parameters.toJson(),
    });

    return await compute(
      Pages.fromJson,
      Map<String, dynamic>.from(result as Map),
    );
  }

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) async {
    final result = await platform.invokeMethod('getPopular', {
      'sourceId': source.id,
      'page': page,
      if (parameters != null) 'parameters': parameters.toJson(),
    });

    return await compute(
      Pages.fromJson,
      Map<String, dynamic>.from(result as Map),
    );
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters,
      {SourceParams? parameters}) async {
    final result = await platform.invokeMethod('search', {
      'sourceId': source.id,
      'query': query,
      'page': page,
      'filters': filters.map((e) {
        if (e is Map) return e;
        try {
          return (e as dynamic).toJson();
        } catch (_) {
          return e;
        }
      }).toList(),
      if (parameters != null) 'parameters': parameters.toJson(),
    });

    return await compute(
      Pages.fromJson,
      Map<String, dynamic>.from(result as Map),
    );
  }

  @override
  Future<List<dynamic>> getFilterList() async {
    final result = await platform.invokeMethod('getFilterList', {
      'sourceId': source.id,
    });
    if (result is List) {
      return result;
    }
    return [];
  }

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode,
      {SourceParams? parameters}) async {
    final result = await platform.invokeMethod('getPageList', {
      'sourceId': source.id,
      'episode': {
        'name': episode.name,
        'url': _sanitizeUrl(episode.url),
        'date_upload': int.tryParse(episode.dateUpload ?? '') ?? 0,
        'episode_number': double.tryParse(episode.episodeNumber) ?? 0.0,
        'scanlator': episode.scanlator,
        if (episode.description != null) 'description': episode.description,
      },
      if (parameters != null) 'parameters': parameters.toJson(),
    });

    final list = result as List;
    return list
        .map((e) => PageUrl.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  @override
  Future<List<Video>> getVideoList(DEpisode episode,
      {SourceParams? parameters}) async {
    return [];
  }

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters}) async {
    final episode =
        DEpisode(name: chapterTitle, url: chapterId, episodeNumber: '0');
    final pages = await getPageList(episode, parameters: parameters);
    if (pages.isEmpty) {
      final text = await platform.invokeMethod('getNovelPageText', {
        'sourceId': source.id,
        'page': {
          'index': 0,
          'url': _sanitizeUrl(chapterId),
        },
        if (parameters != null) 'parameters': parameters.toJson(),
      });
      return text?.toString();
    }

    final parts = <String>[];
    for (var i = 0; i < pages.length; i++) {
      final p = pages[i];
      final text = await platform.invokeMethod('getNovelPageText', {
        'sourceId': source.id,
        'page': {
          'index': i,
          'url': p.url,
          'imageUrl': p.url,
        },
        if (parameters != null) 'parameters': parameters.toJson(),
      });
      if (text is String && text.isNotEmpty) {
        parts.add(text);
      }
    }
    return parts.join('\n');
  }

  @override
  Future<void> cancelRequest(String token) async {
    await AnymeXRuntimeBridge.cancelRequest(token);
  }

  @override
  Future<List<SourcePreference>> getPreference() async {
    final result = await platform.invokeMethod('getPreference', {
      'sourceId': source.id,
    });
    if (result is List) {
      return result
          .map((e) =>
              SourcePreference.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    }
    return [];
  }

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async {
    final result = await platform.invokeMethod('saveSourcePreference', {
      'sourceId': source.id,
      'key': pref.key,
      'action': pref.type,
      'value': value,
    });
    return result == true;
  }
}
