import '../Models/XEpisode.dart';
import '../Models/XMedia.dart';
import '../Models/XSeason.dart';
import '../Models/Page.dart';
import '../Models/Pages.dart';
import '../Models/Source.dart';
import '../Models/SourceParams.dart';
import '../Models/SourcePreference.dart';
import '../Models/Video.dart';

abstract class SourceMethods {
  Source get source;
  
  SourceMethods();

  Future<Pages> getPopular(int page, {SourceParams? parameters});

  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters});

  Future<Pages> search(String query, int page, List<dynamic> filters,
      {SourceParams? parameters});

  Future<XMedia> getDetail(XMedia media, {SourceParams? parameters});

  Future<List<XEpisode>> getSeasonEpisodes(XSeason season,
          {SourceParams? parameters}) async =>
      const [];

  Future<List<PageUrl>> getPageList(XEpisode episode,
      {SourceParams? parameters});

  Future<List<Video>> getVideoList(XEpisode episode,
      {SourceParams? parameters});

  Stream<Video>? getVideoListStream(XEpisode episode,
          {SourceParams? parameters}) =>
      null;

  Future<List<dynamic>> getFilterList() async => [];

  Future<void> stopHttpServer() async {}

  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters});

  Future<void> cancelRequest(String token);

  Future<List<SourcePreference>> getPreference();

  Future<bool> setPreference(SourcePreference pref, dynamic value);

  Future<XMedia?> resolveUrl(String url) async => null;
}
