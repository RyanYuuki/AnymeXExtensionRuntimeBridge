import '../../Models/Video.dart';

class HlsAudioFixer {
  static const int _maxEntries = 600;
  static final Map<String, String> _variantToMaster = {};

  static void recordPlaylist(String url, String body) {
    if (url.isEmpty || !body.contains('#EXTM3U')) return;
    if (!body.contains('#EXT-X-STREAM-INF')) return;

    final lines = body.split(RegExp(r'\r?\n'));
    final audioGroups = <String, bool>{};
    for (final raw in lines) {
      final line = raw.trim();
      if (!line.startsWith('#EXT-X-MEDIA:')) continue;
      if (!line.contains('TYPE=AUDIO')) continue;
      final groupMatch = RegExp(r'GROUP-ID="([^"]+)"').firstMatch(line);
      if (groupMatch == null) continue;
      final groupId = groupMatch.group(1)!;
      final hasUri = line.contains('URI="');
      audioGroups[groupId] = (audioGroups[groupId] ?? true) && hasUri;
    }

    final splitAudioGroups = audioGroups.entries
        .where((e) => e.value)
        .map((e) => e.key)
        .toSet();
    if (splitAudioGroups.isEmpty) return;

    Uri? masterUri;
    try {
      masterUri = Uri.parse(url);
    } catch (_) {
      return;
    }

    bool nextIsSplitVariant = false;
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        final audioMatch = RegExp(r'AUDIO="([^"]+)"').firstMatch(line);
        nextIsSplitVariant =
            audioMatch != null && splitAudioGroups.contains(audioMatch.group(1));
        continue;
      }
      if (line.startsWith('#')) continue;
      if (nextIsSplitVariant) {
        nextIsSplitVariant = false;
        try {
          final variantUrl = masterUri.resolve(line).toString();
          if (_variantToMaster.length >= _maxEntries) {
            _variantToMaster.remove(_variantToMaster.keys.first);
          }
          _variantToMaster[variantUrl] = url;
        } catch (_) {}
      }
    }
  }

  static List<Video> restoreMasterPlaylists(List<Video> videos) {
    final seen = <String>{};
    final out = <Video>[];
    for (final v in videos) {
      final masterUrl = (v.audios == null || v.audios!.isEmpty)
          ? _variantToMaster[v.url]
          : null;
      if (masterUrl != null) {
        if (!seen.add(masterUrl)) continue;
        out.add(Video(
          (v.title ?? '').replaceAll(RegExp(r'\b\d{3,4}p\b', caseSensitive: false), '').trim(),
          masterUrl,
          'Auto',
          headers: v.headers,
          subtitles: v.subtitles,
          audios: v.audios,
          extraData: v.extraData,
        ));
      } else {
        if (!seen.add(v.url)) continue;
        out.add(v);
      }
    }
    return out;
  }

  static void clear() {
    _variantToMaster.clear();
  }
}
