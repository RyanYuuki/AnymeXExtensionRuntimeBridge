import 'dart:convert';
import 'dart:typed_data';

class PostcardEncoder {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  Uint8List toBytes() => _builder.toBytes();

  void writeBool(bool value) {
    _builder.addByte(value ? 1 : 0);
  }

  void writeU8(int value) {
    _builder.addByte(value & 0xFF);
  }

  void writeVarInt(int value) {
    var v = value;
    while (true) {
      final b = v & 0x7F;
      v = v >>> 7;
      if (v == 0) {
        _builder.addByte(b);
        return;
      }
      _builder.addByte(b | 0x80);
    }
  }

  void writeZigZagVarInt(int value) {
    final zigzag = (value << 1) ^ (value >> 63);
    writeVarInt(zigzag);
  }

  void writeF32(double value) {
    final bd = ByteData(4);
    bd.setFloat32(0, value, Endian.little);
    _builder.add(bd.buffer.asUint8List());
  }

  void writeF64(double value) {
    final bd = ByteData(8);
    bd.setFloat64(0, value, Endian.little);
    _builder.add(bd.buffer.asUint8List());
  }

  void writeStringMap(Map<String, String> values) {
    writeVarInt(values.length);
    values.forEach((k, v) {
      writeString(k);
      writeString(v);
    });
  }

  void writeString(String value) {
    final bytes = utf8.encode(value);
    writeVarInt(bytes.length);
    _builder.add(bytes);
  }

  void writeOption<T>(T? value, void Function(T) writer) {
    if (value == null) {
      writeU8(0);
    } else {
      writeU8(1);
      writer(value);
    }
  }

  void writeSeq<T>(List<T> values, void Function(T) writer) {
    writeVarInt(values.length);
    for (final v in values) {
      writer(v);
    }
  }

  void writeStringList(List<String> values) {
    writeSeq<String>(values, writeString);
  }

  void writeListing(Map<String, dynamic> listing) {
    final id = listing['id']?.toString() ?? listing['name']?.toString() ?? '';
    final name = listing['name']?.toString() ?? id;
    final kind = listing['kind'] is int ? listing['kind'] as int : 0;
    writeString(id);
    writeString(name);
    writeVarInt(kind);
  }

  void writeManga(Map<String, dynamic> manga) {
    final key = manga['key']?.toString() ??
        manga['id']?.toString() ??
        manga['url']?.toString() ??
        '';
    final title = manga['title']?.toString() ?? '';
    writeString(key);
    writeString(title);
    writeOption<String>(_nonEmpty(manga['cover']), writeString);
    writeOption<List<String>>(_stringList(manga['artists']), writeStringList);
    writeOption<List<String>>(_stringList(manga['authors']), writeStringList);
    writeOption<String>(_nonEmpty(manga['description']), writeString);
    writeOption<String>(_nonEmpty(manga['url']), writeString);
    writeOption<List<String>>(_stringList(manga['tags']), writeStringList);
    writeVarInt(_asInt(manga['status']));
    writeVarInt(_asInt(manga['content_rating']));
    writeVarInt(_asInt(manga['viewer']));
    writeVarInt(_asInt(manga['update_strategy']));
    writeOption<int>(
      manga['next_update_time'] is num
          ? (manga['next_update_time'] as num).toInt()
          : null,
      writeZigZagVarInt,
    );
    final rawChapters = manga['chapters'];
    writeOption<List<Map<String, dynamic>>>(
      rawChapters is List
          ? rawChapters
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : null,
      (list) => writeSeq<Map<String, dynamic>>(list, writeChapter),
    );
  }

  void writeChapter(Map<String, dynamic> chapter) {
    final key = chapter['key']?.toString() ??
        chapter['id']?.toString() ??
        chapter['url']?.toString() ??
        '';
    writeString(key);
    writeOption<String>(_nonEmpty(chapter['title']), writeString);
    writeOption<double>(
      chapter['chapter_number'] is num
          ? (chapter['chapter_number'] as num).toDouble()
          : null,
      writeF32,
    );
    writeOption<double>(
      chapter['volume_number'] is num
          ? (chapter['volume_number'] as num).toDouble()
          : null,
      writeF32,
    );
    writeOption<int>(
      chapter['date_uploaded'] is num
          ? (chapter['date_uploaded'] as num).toInt()
          : null,
      writeZigZagVarInt,
    );
    writeOption<List<String>>(
      _stringList(chapter['scanlators']),
      writeStringList,
    );
    writeOption<String>(_nonEmpty(chapter['url']), writeString);
    writeOption<String>(_nonEmpty(chapter['language']), writeString);
    writeOption<String>(_nonEmpty(chapter['thumbnail']), writeString);
    writeBool(chapter['locked'] == true);
  }

  static String? _nonEmpty(Object? val) {
    if (val == null) return null;
    final s = val.toString();
    return s.isEmpty ? null : s;
  }

  static List<String>? _stringList(Object? val) {
    if (val is! List) return null;
    return val.map((e) => e.toString()).toList();
  }

  static int _asInt(Object? val) => (val is num) ? val.toInt() : 0;

  static Uint8List encodeStringMap(Map<String, String> map) {
    final enc = PostcardEncoder();
    enc.writeStringMap(map);
    return enc.toBytes();
  }

  static Uint8List encodeFilterValues(List<Map<String, dynamic>> filters) {
    final enc = PostcardEncoder();
    enc.writeVarInt(filters.length);
    for (final f in filters) {
      final kind = _asInt(f['kind']);
      final id = f['id']?.toString() ?? '';
      enc.writeVarInt(kind);
      enc.writeString(id);
      switch (kind) {
        case 0:
          enc.writeString(f['value']?.toString() ?? '');
          break;
        case 1:
          enc.writeZigZagVarInt(_asInt(f['index']));
          enc.writeBool(f['ascending'] == true);
          break;
        case 2:
          enc.writeZigZagVarInt(_asInt(f['value']));
          break;
        case 3:
          enc.writeString(f['value']?.toString() ?? '');
          break;
        case 4:
          enc.writeStringList(_stringList(f['included']) ?? const []);
          enc.writeStringList(_stringList(f['excluded']) ?? const []);
          break;
        case 5:
          enc.writeOption<double>(
            f['from'] is num ? (f['from'] as num).toDouble() : null,
            enc.writeF32,
          );
          enc.writeOption<double>(
            f['to'] is num ? (f['to'] as num).toDouble() : null,
            enc.writeF32,
          );
          break;
        default:
          throw FormatException('Unsupported Aidoku filter kind: $kind');
      }
    }
    return enc.toBytes();
  }

  static Uint8List encodeEmptyFilters() {
    final enc = PostcardEncoder();
    enc.writeVarInt(0);
    return enc.toBytes();
  }

  static Uint8List encodeListing(Map<String, dynamic> listing) {
    final enc = PostcardEncoder();
    enc.writeListing(listing);
    return enc.toBytes();
  }

  static Uint8List encodeManga(Map<String, dynamic> manga) {
    final enc = PostcardEncoder();
    enc.writeManga(manga);
    return enc.toBytes();
  }

  static Uint8List encodeChapter(Map<String, dynamic> chapter) {
    final enc = PostcardEncoder();
    enc.writeChapter(chapter);
    return enc.toBytes();
  }
}

class PostcardDecoder {
  final Uint8List _bytes;
  int _offset = 0;

  PostcardDecoder(this._bytes);

  bool get hasRemaining => _offset < _bytes.length;

  int readU8() {
    if (_offset >= _bytes.length) {
      throw const FormatException('Postcard EOF reading u8');
    }
    return _bytes[_offset++];
  }

  bool readBool() => readU8() != 0;

  int readVarInt() {
    var result = 0;
    var shift = 0;
    while (true) {
      final byte = readU8();
      result |= (byte & 0x7F) << shift;
      if ((byte & 0x80) == 0) return result;
      shift += 7;
      if (shift > 63) {
        throw const FormatException('Postcard varint overflow');
      }
    }
  }

  int readZigZagVarInt() {
    final raw = readVarInt();
    return (raw >>> 1) ^ -(raw & 1);
  }

  double readF32() {
    if (_offset + 4 > _bytes.length) {
      throw const FormatException('Postcard EOF reading f32');
    }
    final bd = ByteData.sublistView(_bytes, _offset, _offset + 4);
    _offset += 4;
    return bd.getFloat32(0, Endian.little);
  }

  double readF64() {
    if (_offset + 8 > _bytes.length) {
      throw const FormatException('Postcard EOF reading f64');
    }
    final bd = ByteData.sublistView(_bytes, _offset, _offset + 8);
    _offset += 8;
    return bd.getFloat64(0, Endian.little);
  }

  String readString() {
    final len = readVarInt();
    if (len < 0 || _offset + len > _bytes.length) {
      throw const FormatException('Postcard EOF reading string');
    }
    final s = utf8.decode(
      Uint8List.sublistView(_bytes, _offset, _offset + len),
      allowMalformed: true,
    );
    _offset += len;
    return s;
  }

  T? readOption<T>(T Function() reader) {
    final tag = readU8();
    if (tag == 0) return null;
    return reader();
  }

  List<T> readSeq<T>(T Function() reader) {
    final len = readVarInt();
    if (len < 0) {
      throw const FormatException('Postcard negative seq length');
    }
    final out = <T>[];
    for (var i = 0; i < len; i++) {
      out.add(reader());
    }
    return out;
  }

  Map<String, dynamic> readListing() {
    final id = readString();
    final name = readString();
    final kind = readVarInt();
    return {'id': id, 'name': name, 'kind': kind};
  }

  Map<String, String> readStringMap() {
    final len = readVarInt();
    final out = <String, String>{};
    for (var i = 0; i < len; i++) {
      final k = readString();
      final v = readString();
      out[k] = v;
    }
    return out;
  }

  Map<String, dynamic> readChapter() {
    final key = readString();
    final title = readOption<String>(readString);
    final chapterNumber = readOption<double>(readF32);
    final volumeNumber = readOption<double>(readF32);
    final dateUploaded = readOption<int>(readZigZagVarInt);
    final scanlators = readOption<List<String>>(() => readSeq(readString));
    final url = readOption<String>(readString);
    final language = readOption<String>(readString);
    final thumbnail = readOption<String>(readString);
    final locked = readBool();

    final epNum = chapterNumber != null
        ? (chapterNumber == chapterNumber.roundToDouble()
            ? chapterNumber.toInt().toString()
            : chapterNumber.toString())
        : '0';

    return {
      'id': key,
      'key': key,
      'name': (title != null && title.isNotEmpty)
          ? title
          : (chapterNumber != null ? 'Chapter $epNum' : key),
      'title': title,
      'episode_number': epNum,
      'chapter_number': chapterNumber,
      'volume_number': volumeNumber,
      'date_upload': dateUploaded != null ? (dateUploaded * 1000).toString() : null,
      'date_uploaded': dateUploaded,
      'scanlator':
          (scanlators != null && scanlators.isNotEmpty)
              ? scanlators.join(', ')
              : null,
      'scanlators': scanlators,
      'url': url ?? key,
      'language': language,
      'thumbnail': thumbnail,
      'locked': locked,
    };
  }

  Map<String, dynamic> readManga() {
    final key = readString();
    final title = readString();
    final cover = readOption<String>(readString);
    final artists = readOption<List<String>>(() => readSeq(readString));
    final authors = readOption<List<String>>(() => readSeq(readString));
    final description = readOption<String>(readString);
    final url = readOption<String>(readString);
    final tags = readOption<List<String>>(() => readSeq(readString));
    final status = readVarInt();
    final contentRating = readVarInt();
    final viewer = readVarInt();
    final updateStrategy = readVarInt();
    final nextUpdateTime = readOption<int>(readZigZagVarInt);
    final chapters = readOption<List<Map<String, dynamic>>>(
      () => readSeq(readChapter),
    );

    return {
      'id': key,
      'key': key,
      'title': title,
      'cover': cover ?? '',
      'artist': (artists != null && artists.isNotEmpty)
          ? artists.join(', ')
          : null,
      'artists': artists,
      'author': (authors != null && authors.isNotEmpty)
          ? authors.join(', ')
          : null,
      'authors': authors,
      'description': description,
      'url': url ?? key,
      'genre': tags,
      'tags': tags,
      'status': status,
      'content_rating': contentRating,
      'viewer': viewer,
      'update_strategy': updateStrategy,
      'next_update_time': nextUpdateTime,
      if (chapters != null) 'chapters': chapters,
    };
  }

  Map<String, dynamic> readMangaPageResult() {
    final entries = readSeq(readManga);
    final hasNextPage = readBool();
    return {
      'manga': entries,
      'hasMore': hasNextPage,
    };
  }

  Map<String, dynamic> readPage() {
    final contentVariant = readVarInt();
    String url = '';
    String? text;
    Map<String, String>? context;
    int? imageDescriptor;
    List<String>? zip;

    switch (contentVariant) {
      case 0:
        url = readString();
        final ctx = readOption<Map<String, String>>(readStringMap);
        if (ctx != null && ctx.isNotEmpty) context = ctx;
        break;
      case 1:
        text = readString();
        break;
      case 2:
        imageDescriptor = readZigZagVarInt();
        break;
      case 3:
        final archiveUrl = readString();
        final entryPath = readString();
        url = archiveUrl;
        zip = [archiveUrl, entryPath];
        break;
      default:
        throw FormatException('Unknown Aidoku PageContent variant: $contentVariant');
    }

    final thumbnail = readOption<String>(readString);
    final hasDescription = readBool();
    final description = readOption<String>(readString);

    return {
      'url': url,
      if (text != null) 'text': text,
      if (context != null) 'context': context,
      if (context != null) 'headers': context,
      if (imageDescriptor != null) 'image': imageDescriptor,
      if (zip != null) 'zip': zip,
      if (thumbnail != null) 'thumbnail': thumbnail,
      'has_description': hasDescription,
      if (description != null) 'description': description,
    };
  }

  static List<Map<String, dynamic>> decodeListingList(Uint8List bytes) {
    final dec = PostcardDecoder(bytes);
    return dec.readSeq(dec.readListing);
  }

  static Map<String, dynamic> decodeMangaPageResult(Uint8List bytes) {
    return PostcardDecoder(bytes).readMangaPageResult();
  }

  static Map<String, dynamic> decodeManga(Uint8List bytes) {
    return PostcardDecoder(bytes).readManga();
  }

  static List<Map<String, dynamic>> decodePageList(Uint8List bytes) {
    final dec = PostcardDecoder(bytes);
    return dec.readSeq(dec.readPage);
  }
}
