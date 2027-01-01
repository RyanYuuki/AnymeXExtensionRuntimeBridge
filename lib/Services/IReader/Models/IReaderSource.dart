import '../../../Models/Source.dart';

class IReaderSource extends Source {
  String? pkg;
  String? apkUrl;
  String? jarUrl;
  String? localPath;
  String? className;

  IReaderSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.repo,
    super.itemType = ItemType.novel,
    super.managerId = 'ireader',
    super.supportsLatest,
    this.pkg,
    this.apkUrl,
    this.jarUrl,
    this.localPath,
    this.className,
  });

  factory IReaderSource.fromJson(Map<String, dynamic> json) {
    return IReaderSource(
      id: json['id']?.toString(),
      name: json['name']?.toString(),
      baseUrl: json['baseUrl']?.toString(),
      lang: json['lang']?.toString(),
      isNsfw: json['isNsfw'] == true,
      iconUrl: json['iconUrl']?.toString(),
      version: json['version']?.toString(),
      repo: json['repo']?.toString(),
      managerId: json['managerId']?.toString() ?? 'ireader',
      itemType: ItemType.novel,
      pkg: json['pkg']?.toString(),
      apkUrl: json['apkUrl']?.toString(),
      jarUrl: json['jarUrl']?.toString(),
      localPath: json['localPath']?.toString(),
      className: json['className']?.toString(),
      supportsLatest: json['supportsLatest'] == true,
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final map = super.toJson();
    map['pkg'] = pkg;
    map['apkUrl'] = apkUrl;
    map['jarUrl'] = jarUrl;
    map['localPath'] = localPath;
    map['className'] = className;
    map['supportsLatest'] = supportsLatest;
    return map;
  }
}
