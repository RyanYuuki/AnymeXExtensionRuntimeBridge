import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../anymex_extension_runtime_bridge.dart';

class ShosetsuSourceMethods extends SourceMethods {
  @override
  final ShosetsuSource source;

  ShosetsuSourceMethods(Source source) : source = source as ShosetsuSource;

  static const platform = MethodChannel('shosetsuExtensionBridge');

  Future<dynamic> _invoke(
      String androidMethod, String desktopMethod, Map<String, dynamic> args) {
    if (Platform.isAndroid) {
      return platform.invokeMethod(androidMethod, args);
    }
    return BridgeDispatcher().invokeMethod(desktopMethod, args);
  }

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) async {
    final result = await _invoke('getListing', 'shosetsuGetListing', {
      'id': source.id ?? '',
      'listingIndex': 0,
      'page': page,
    });
    return await compute(
      Pages.fromJson,
      Map<String, dynamic>.from(result as Map),
    );
  }

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) async {
    final result = await _invoke('getListing', 'shosetsuGetListing', {
      'id': source.id ?? '',
      'listingIndex': 1,
      'page': page,
    });
    return await compute(
      Pages.fromJson,
      Map<String, dynamic>.from(result as Map),
    );
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters,
      {SourceParams? parameters}) async {
    final result = await _invoke('search', 'shosetsuSearch', {
      'id': source.id ?? '',
      'query': query,
      'page': page,
    });
    return await compute(
      Pages.fromJson,
      Map<String, dynamic>.from(result as Map),
    );
  }

  @override
  Future<DMedia> getDetail(DMedia media, {SourceParams? parameters}) async {
    final result = await _invoke('getDetail', 'shosetsuGetDetail', {
      'id': source.id ?? '',
      'url': media.url ?? '',
    });
    return await compute(
      DMedia.fromJson,
      Map<String, dynamic>.from(result as Map),
    );
  }

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode,
      {SourceParams? parameters}) async {
    return [];
  }

  @override
  Future<List<Video>> getVideoList(DEpisode episode,
      {SourceParams? parameters}) async {
    return [];
  }

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters}) async {
    final result = await _invoke('getPassage', 'shosetsuGetPassage', {
      'id': source.id ?? '',
      'chapterUrl': chapterId,
    });
    return result?.toString();
  }

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Future<List<SourcePreference>> getPreference() async => [];

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async =>
      false;
}
