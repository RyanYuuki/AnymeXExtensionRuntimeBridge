import '../../../Models/Source.dart';
import '../../Aniyomi/Models/Source.dart';

class TsundokuSource extends ASource {
  String? apkUrl;

  TsundokuSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.versionLast,
    super.itemType = ItemType.novel,
    super.hasUpdate,
    this.apkUrl,
    super.apkName,
    super.pkgName,
    super.repo,
    super.isPrivate,
    super.supportsLatest,
    super.supportsPopular,
  });

  factory TsundokuSource.fromJson(Map<String, dynamic> json) {
    final base = ASource.fromJson(json);
    return TsundokuSource(
      id: base.id,
      name: base.name,
      baseUrl: base.baseUrl,
      lang: base.lang,
      isNsfw: base.isNsfw,
      iconUrl: base.iconUrl,
      version: base.version,
      versionLast: base.versionLast,
      itemType: ItemType.novel,
      hasUpdate: base.hasUpdate,
      apkUrl: json['apkUrl']?.toString(),
      apkName: base.apkName,
      pkgName: base.pkgName,
      repo: base.repo,
      isPrivate: base.isPrivate,
      supportsLatest: base.supportsLatest,
      supportsPopular: base.supportsPopular,
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final map = super.toJson();
    if (apkUrl != null) map['apkUrl'] = apkUrl;
    return map;
  }
}
