import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../Extensions/SourceMethods.dart';
import '../../Models/Page.dart';
import '../../Models/Pages.dart';
import '../../Models/Source.dart';
import '../../Models/SourceParams.dart';
import '../../Models/SourcePreference.dart';
import '../../Models/Video.dart';
import '../../Models/XEpisode.dart';
import '../../Models/XMedia.dart';
import '../../Runtime/Bridge/BridgeDispatcher.dart';
import 'Models/IReaderSource.dart';

class IReaderSourceMethods extends SourceMethods {
  @override
  final IReaderSource source;

  IReaderSourceMethods(Source source) : source = source as IReaderSource;

  static const platform = MethodChannel('ireaderExtensionBridge');

  Future<dynamic> _invoke(
    String androidMethod,
    String desktopMethod,
    Map<String, dynamic> args,
  ) {
    if (Platform.isAndroid) {
      return platform.invokeMethod(androidMethod, args);
    }
    return BridgeDispatcher().invokeMethod(desktopMethod, args);
  }

  Pages _mapPages(dynamic raw) {
    if (raw is! Map) return Pages(list: const [], hasNextPage: false);
    final list = <XMedia>[];
    final items = raw['list'];
    if (items is List) {
      for (final item in items.whereType<Map>()) {
        final m = Map<String, dynamic>.from(item);
        list.add(XMedia(
          title: m['name']?.toString() ?? '',
          url: m['url']?.toString() ?? '',
          cover: m['imageUrl']?.toString() ?? '',
          description: m['description']?.toString(),
          author: m['author']?.toString(),
          artist: m['artist']?.toString(),
          status: (m['status'] as num?)?.toInt(),
          genre: (m['genre'] as List?)?.map((e) => e.toString()).toList(),
        ));
      }
    }
    return Pages(list: list, hasNextPage: raw['hasNextPage'] == true);
  }

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) async {
    final res = await _invoke('getListing', 'ireaderGetListing', {
      'id': source.id ?? '',
      'latest': false,
      'page': page,
    });
    return _mapPages(res);
  }

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) async {
    final res = await _invoke('getListing', 'ireaderGetListing', {
      'id': source.id ?? '',
      'latest': true,
      'page': page,
    });
    return _mapPages(res);
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters,
      {SourceParams? parameters}) async {
    final res = await _invoke('search', 'ireaderSearch', {
      'id': source.id ?? '',
      'query': query,
      'page': page,
    });
    return _mapPages(res);
  }

  @override
  Future<XMedia> getDetail(XMedia media, {SourceParams? parameters}) async {
    final res = await _invoke('getDetail', 'ireaderGetDetail', {
      'id': source.id ?? '',
      'key': media.url ?? '',
      'title': media.title ?? '',
    });
    if (res is! Map) return media;
    final m = Map<String, dynamic>.from(res);
    final chapters = <XEpisode>[];
    if (m['chapters'] is List) {
      for (final c in (m['chapters'] as List).whereType<Map>()) {
        final cm = Map<String, dynamic>.from(c);
        chapters.add(XEpisode(
          name: cm['name']?.toString() ?? 'Chapter',
          url: cm['url']?.toString() ?? '',
          episodeNumber: cm['number']?.toString() ?? '0',
          scanlator: cm['scanlator']?.toString(),
          dateUpload: cm['dateUpload']?.toString(),
        ));
      }
    }
    return XMedia(
      title: m['name']?.toString().isNotEmpty == true ? m['name'].toString() : media.title,
      url: m['url']?.toString() ?? media.url,
      cover: m['imageUrl']?.toString().isNotEmpty == true ? m['imageUrl'].toString() : media.cover,
      description: m['description']?.toString() ?? media.description,
      author: m['author']?.toString() ?? media.author,
      artist: m['artist']?.toString() ?? media.artist,
      status: (m['status'] as num?)?.toInt() ?? media.status,
      genre: (m['genre'] as List?)?.map((e) => e.toString()).toList() ?? media.genre,
      episodes: chapters,
    );
  }

  @override
  Future<List<PageUrl>> getPageList(XEpisode episode,
      {SourceParams? parameters}) async => [];

  @override
  Future<List<Video>> getVideoList(XEpisode episode,
      {SourceParams? parameters}) async => [];

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters}) async {
    final res = await _invoke('getChapterText', 'ireaderGetChapterText', {
      'id': source.id ?? '',
      'chapterKey': chapterId,
      'chapterName': chapterTitle,
    });
    return res?.toString();
  }

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Future<List<SourcePreference>> getPreference() async => [];

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async => false;
}
