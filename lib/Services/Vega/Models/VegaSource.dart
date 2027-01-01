import '../../../Models/Source.dart';

class VegaSource extends Source {
  String? value;
  String? moduleBaseUrl;
  String? bundlePath;
  bool? hasSettings;
  bool? hasSearch;
  List<String>? tvTypes;

  VegaSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.repo,
    super.itemType = ItemType.anime,
    super.managerId = 'vega',
    this.value,
    this.moduleBaseUrl,
    this.bundlePath,
    this.hasSettings,
    this.hasSearch,
    this.tvTypes,
  });

  factory VegaSource.fromJson(Map<String, dynamic> json) {
    return VegaSource(
      id: json['id']?.toString(),
      name: json['name']?.toString(),
      baseUrl: json['baseUrl']?.toString(),
      lang: json['lang']?.toString(),
      isNsfw: json['isNsfw'] == true,
      iconUrl: json['iconUrl']?.toString(),
      version: json['version']?.toString(),
      repo: json['repo']?.toString(),
      managerId: json['managerId']?.toString() ?? 'vega',
      itemType: ItemType.anime,
      value: json['value']?.toString(),
      moduleBaseUrl: json['moduleBaseUrl']?.toString(),
      bundlePath: json['bundlePath']?.toString(),
      hasSettings: json['hasSettings'] == true,
      hasSearch: json['hasSearch'] != false,
      tvTypes: (json['tvTypes'] as List?)?.map((e) => e.toString()).toList(),
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final map = super.toJson();
    map['value'] = value;
    map['moduleBaseUrl'] = moduleBaseUrl;
    map['bundlePath'] = bundlePath;
    map['hasSettings'] = hasSettings;
    map['hasSearch'] = hasSearch;
    map['tvTypes'] = tvTypes;
    return map;
  }
}
