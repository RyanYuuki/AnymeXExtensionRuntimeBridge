import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_qjs/js_eval_result.dart';

import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/XEpisode.dart';
import '../../Models/XMedia.dart';
import '../../Models/Page.dart';
import '../../Models/Pages.dart';
import '../../Models/Source.dart';
import '../../Models/SourceParams.dart';
import '../../Models/SourcePreference.dart';
import '../../Models/Video.dart';
import '../Mangayomi/http/m_client.dart';
import 'JsEngine/JsEngine.dart';
import 'Models/Source.dart';

class SoraSourceMethods extends SourceMethods {
  @override
  final SSource source;

  late final String module = source.name ?? source.id ?? "";

  SoraSourceMethods(Source source) : source = source as SSource;

  Completer<void>? _initCompleter;

  Future<void> initialize() {
    if (_initCompleter?.isCompleted ?? false) {
      return _initCompleter!.future;
    }

    if (_initCompleter != null) {
      return _initCompleter!.future;
    }

    _initCompleter = Completer<void>();
    _doInitialize();

    return _initCompleter!.future;
  }

  Future<void> _doInitialize() async {
    try {
      String code = source.sourceCode ?? "";

      if (code.isEmpty && source.sourceCodeUrl != null) {
        final client = MClient.init();
        final res = await client.get(Uri.parse(source.sourceCodeUrl!));
        if (res.statusCode != 200) {
          throw Exception(
              "Failed to fetch source code from ${source.sourceCodeUrl}: ${res.statusCode}");
        }
        code = res.body;
      }

      if (code.isEmpty) {
        throw Exception("No source code available for ${source.name}");
      }

      await JsExtensionEngine.instance.loadModule(
        moduleName: module,
        sourceCode: code,
      );

      _initCompleter?.complete();
    } catch (e, stack) {
      _initCompleter?.completeError(e, stack);
      _initCompleter = null;
    }
  }

  dynamic _parseJs(dynamic value) {
    if (value == null) return null;

    if (value is String) {
      try {
        return jsonDecode(value);
      } catch (_) {
        return value;
      }
    }

    return value;
  }

  Future<dynamic> _call(String method, List params) async {
    await initialize();
    try {
      final res = await JsExtensionEngine.instance.call(
        moduleName: module,
        method: method,
        params: params,
      );

      if (res is JsEvalResult && res.isError) {
        Logger.log("Error calling JS method '$method': ${res.stringResult}");
        return null;
      }

      final value = res is JsEvalResult ? res.rawResult : res;
      return _parseJs(value);
    } catch (e) {
      Logger.log("Error calling JS method '$method': $e");
      return null;
    }
  }

  static bool _isErrorPayload(dynamic data) {
    if (data == null) return true;

    const errorIndicators = [
      "Error",
      "error",
      "Not Found",
      "not found",
      "Failed",
    ];

    if (data is List) {
      if (data.length == 1 && data.first is Map) {
        final map = Map<String, dynamic>.from(data.first);

        return errorIndicators.contains(map["title"]) ||
            errorIndicators.contains(map["id"]) ||
            errorIndicators.contains(map["href"]);
      }
    }

    if (data is Map) {
      final map = Map<String, dynamic>.from(data);

      return errorIndicators.contains(map["title"]) ||
          errorIndicators.contains(map["id"]) ||
          errorIndicators.contains(map["href"]);
    }

    return false;
  }

  static void _collectEpisodes(dynamic data, List<XEpisode> episodes) {
    void add(Map e, {String? fallback}) {
      episodes.add(
        XEpisode(
          episodeNumber: e["number"]?.toString() ??
              e["chapter"]?.toString() ??
              fallback ??
              "",
          url: e["href"] ?? e["id"],
          name: e?["title"] ??
              "Episode ${e['number'] ?? e['chapter'] ?? fallback ?? ''}",
          scanlator: e["scanlation_group"] ?? e["scanlator_group"],
        ),
      );
    }

    if (data is List) {
      for (final e in data) {
        if (e is Map) add(Map<String, dynamic>.from(e));
      }
    } else if (data is Map) {
      for (final group in data.values) {
        if (group is List) {
          for (final item in group) {
            if (item is List && item.length >= 2) {
              final number = item[0];
              final list = item[1];

              if (list is List) {
                for (final e in list) {
                  if (e is Map) {
                    add(
                      Map<String, dynamic>.from(e),
                      fallback: number?.toString(),
                    );
                  }
                }
              }
            } else if (item is Map) {
              add(Map<String, dynamic>.from(item));
            }
          }
        }
      }
    }
  }

  static List<XEpisode> _parseEpisodesResult(dynamic raw) {
    if (raw is String) {
      try {
        raw = jsonDecode(raw);
      } catch (_) {}
    }

    if (raw == null || (raw is Map && raw.containsKey('error'))) {
      return [];
    }

    final episodes = <XEpisode>[];
    _collectEpisodes(raw, episodes);
    return episodes.reversed.toList();
  }

  @override
  Future<XMedia> getDetail(XMedia media, {SourceParams? parameters}) async {
    try {
      final resultMedia = XMedia(
        title: media.title,
        url: media.url,
        cover: media.cover,
      );

      final method = source.itemType == ItemType.anime
          ? "extractEpisodes"
          : "extractChapters";

      final rawEpisodes = await _call(method, [media.url]);

      if (_isErrorPayload(rawEpisodes)) {
        Logger.log("$method returned error");
        resultMedia.episodes = [];
        return resultMedia;
      }

      resultMedia.episodes = await compute(_parseEpisodesResult, rawEpisodes);

      try {
        final rawDetails = await _call("extractDetails", [media.url]);
        if (rawDetails != null) {
          dynamic parsedDetails = rawDetails;
          if (rawDetails is String) {
            try {
              parsedDetails = jsonDecode(rawDetails);
            } catch (_) {}
          }

          Map<String, dynamic>? detailMap;
          if (parsedDetails is List && parsedDetails.isNotEmpty) {
            detailMap = Map<String, dynamic>.from(parsedDetails.first);
          } else if (parsedDetails is Map) {
            detailMap = Map<String, dynamic>.from(parsedDetails);
          }

          if (detailMap != null) {
            resultMedia.description = detailMap['description']?.toString();
            if (detailMap.containsKey('author')) {
              resultMedia.author = detailMap['author']?.toString();
            }
            if (detailMap.containsKey('artist')) {
              resultMedia.artist = detailMap['artist']?.toString();
            }
            if (detailMap.containsKey('genre')) {
              final g = detailMap['genre'];
              if (g is List) {
                resultMedia.genre = g.map((e) => e.toString()).toList();
              } else if (g is String) {
                resultMedia.genre = g.split(',').map((e) => e.trim()).toList();
              }
            }

            final aliases = detailMap['aliases']?.toString();
            if (aliases != null) {
              final authorMatch = RegExp(
                r'Author\(s\):\s*(.*)',
                caseSensitive: false,
              ).firstMatch(aliases);
              if (authorMatch != null && resultMedia.author == null) {
                resultMedia.author = authorMatch.group(1)?.trim();
              }

              final genresMatch = RegExp(
                r'Genres:\s*(.*)',
                caseSensitive: false,
              ).firstMatch(aliases);
              if (genresMatch != null && (resultMedia.genre == null || resultMedia.genre!.isEmpty)) {
                resultMedia.genre = genresMatch
                    .group(1)
                    ?.split(',')
                    .map((e) => e.trim())
                    .toList();
              }
            }
          }
        }
      } catch (e) {
        Logger.log("Sora: extractDetails failed or not implemented: $e");
      }

      return resultMedia;
    } catch (e, s) {
      print("getDetails returned with $e - $s");
      return media;
    }
  }

  static List<XMedia> _parseSearchResults(dynamic raw) {
    if (raw is String) {
      try {
        raw = jsonDecode(raw);
      } catch (_) {}
    }

    if (raw == null || raw is! List || (raw is Map)) {
      return [];
    }

    return raw.map<XMedia>((e) {
      final map = Map<String, dynamic>.from(e);
      return XMedia(
        title: map['title'],
        url: map['href'] ?? map['id'],
        cover: map['image'] ?? map['imageURL'],
      );
    }).toList();
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters,
      {SourceParams? parameters}) async {
    try {
      final callRes = await _call("searchResults", [query, page, filters]);
      final list = await compute(_parseSearchResults, callRes);
      return Pages(list: list);
    } catch (e) {
      throw Exception(e.toString());
    }
  }

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) =>
      search("One Piece", page, []);

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) =>
      search("One Piece", page, []);

  static List<PageUrl> _parsePageListResult(dynamic data) {
    if (data is String) {
      try {
        data = jsonDecode(data);
      } catch (_) {}
    }

    if (_isErrorPayload(data)) {
      Logger.log("extractImages returned error");
      return [];
    }

    final pages = <PageUrl>[];
    if (data is List) {
      for (final item in data) {
        if (item is String) {
          pages.add(PageUrl(item));
        }
      }
    }
    return pages;
  }

  @override
  Future<List<PageUrl>> getPageList(XEpisode episode,
      {SourceParams? parameters}) async {
    final data = await _call("extractImages", [episode.url]);
    return await compute(_parsePageListResult, data);
  }

  @override
  Future<List<Video>> getVideoList(XEpisode episode,
      {SourceParams? parameters}) async {

    final data = (await _call("extractStreamUrl", [episode.url]));

    if (_isErrorPayload(data)) {
      Logger.log("extractStreamUrl returned error");
      return [];
    }

    final client = MClient.init();
    final videos = <Video>[];

    const defaultHeaders = {
      "User-Agent":
          "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36",
    };

    Future<List<Video>> expandM3U8(
      String title,
      String url,
      Map<String, String> headers,
      List<Track> subtitles,
    ) async {
      try {
        final res = await client.get(Uri.parse(url), headers: headers);
        final body = res.body;

        if (!body.contains("#EXT-X-STREAM-INF")) {
          return [
            Video(title, url, "auto", headers: headers, subtitles: subtitles)
          ];
        }

        final parsed = <Video>[];
        final lines = body.split('\n');

        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];

          if (!line.startsWith("#EXT-X-STREAM-INF")) continue;

          final match = RegExp(r'RESOLUTION=\d+x(\d+)').firstMatch(line);
          final quality = match?.group(1);

          final streamUrl = lines[i + 1].trim();
          final fullUrl = Uri.parse(url).resolve(streamUrl).toString();

          parsed.add(
            Video(
              quality != null ? "$title - ${quality}p" : title,
              fullUrl,
              quality ?? "auto",
              headers: headers,
              subtitles: subtitles,
            ),
          );
        }

        return parsed.isEmpty
            ? [
                Video(title, url, "auto",
                    headers: headers, subtitles: subtitles)
              ]
            : parsed;
      } catch (_) {
        return [
          Video(title, url, "auto", headers: headers, subtitles: subtitles)
        ];
      }
    }

    Future<void> addVideo(
      String title,
      dynamic urlData, {
      Map<String, String>? headers,
      List<Track>? subtitles,
    }) async {
      final h = headers ?? defaultHeaders;
      final subs = subtitles ?? const <Track>[];

      dynamic parsedUrlData = urlData;
      if (urlData is String) {
        final urlStr = urlData.trim();
        if ((urlStr.startsWith('{') && urlStr.endsWith('}')) || (urlStr.startsWith('[') && urlStr.endsWith(']'))) {
          try {
            parsedUrlData = jsonDecode(urlStr);
          } catch (_) {}
        }
      }

      if (parsedUrlData is Map || parsedUrlData is List) {
        List<dynamic> streamsToParse = [];
        
        if (parsedUrlData is Map && parsedUrlData.containsKey('streams') && parsedUrlData['streams'] is List) {
          streamsToParse = parsedUrlData['streams'];
        } else if (parsedUrlData is List) {
          streamsToParse = parsedUrlData;
        }

        if (streamsToParse.isNotEmpty) {
          for (var stream in streamsToParse) {
            if (stream is Map) {
              final streamMap = Map<String, dynamic>.from(stream);
              final streamTitle = streamMap['title']?.toString();
              final finalTitle = streamTitle != null ? (title == 'Video' || title == 'Server' ? streamTitle : "$title - $streamTitle") : title;
              
              final streamUrl = streamMap['streamUrl']?.toString() ?? streamMap['url']?.toString() ?? streamMap['stream']?.toString() ?? '';
              if (streamUrl.isEmpty) continue;
              
              Map<String, String> finalHeaders = Map.from(h);
              final streamHeaders = (streamMap['headers'] as Map?)?.cast<String, String>();
              if (streamHeaders != null) {
                finalHeaders.addAll(streamHeaders);
              }
              
              final streamSubs = streamMap["subtitles"] is List
                ? (streamMap["subtitles"] as List)
                    .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
                    .toList()
                : subs;
              
              if (streamUrl.contains(".m3u8")) {
                 videos.addAll(await expandM3U8(finalTitle, streamUrl, finalHeaders, streamSubs));
              } else {
                 videos.add(Video(finalTitle, streamUrl, "auto", headers: finalHeaders, subtitles: streamSubs));
              }
            }
          }
          return; 
        }
      }

      final url = urlData.toString();
      if (url.contains(".m3u8")) {
        videos.addAll(await expandM3U8(title, url, h, subs));
      } else {
        videos.add(Video(title, url, "auto", headers: h, subtitles: subs));
      }
    }

    if (data is String) {
      await addVideo("Video", data);
    } else if (data is Map) {
      if (data.containsKey("stream")) {
        final subs = data["subtitles"] != null
            ? [Track(file: data["subtitles"], label: "Default")]
            : <Track>[];

        await addVideo("Video", data["stream"], subtitles: subs);
      } else if (data["streams"] is Map) {
        for (final e in (data["streams"] as Map).entries) {
          if (e.value != null) {
            await addVideo(e.key.toString(), e.value.toString());
          }
        }
      } else if (data["streams"] is List) {
        for (final stream in data["streams"]) {
          final url = stream["streamUrl"] ?? stream["url"] ?? stream["stream"];

          if (url == null || (url is String && url.isEmpty)) continue;

          final headers = (stream["headers"] as Map?)?.cast<String, String>();

          final subs = stream["subtitles"] is List
              ? (stream["subtitles"] as List)
                  .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
                  .toList()
              : <Track>[];

          await addVideo(
            stream["title"] ?? "Server",
            url,
            headers: headers,
            subtitles: subs,
          );
        }
      }
    } else if (data is List) {
      for (final item in data) {
        await addVideo("Video", item);
      }
    }

    videos.sort((a, b) {
      final qa = int.tryParse(a.quality.replaceAll(RegExp(r'\D'), '')) ?? 0;
      final qb = int.tryParse(b.quality.replaceAll(RegExp(r'\D'), '')) ?? 0;
      return qb.compareTo(qa);
    });

    return videos;
  }

  @override
  Future<List<SourcePreference>> getPreference() => Future.value([]);

  @override
  Future<String?> getNovelContent(String chapterTitle, String chapterId,
      {SourceParams? parameters}) async {
    try {
      final res = await _call("extractText", [chapterId]);
      if (res is String) {
        return res;
      }
      return null;
    } catch (e) {
      Logger.log("Sora: getNovelContent failed: $e");
      return null;
    }
  }

  @override
  Future<bool> setPreference(SourcePreference pref, value) {
    throw UnimplementedError();
  }

  @override
  Future<void> cancelRequest(String token) {
    throw UnimplementedError();
  }
}
