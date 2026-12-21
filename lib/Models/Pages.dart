import 'XMedia.dart';

class Pages {
  List<XMedia> list;
  bool hasNextPage;

  Pages({required this.list, this.hasNextPage = false});

  factory Pages.fromJson(Map<String, dynamic> json) {
    return Pages(
      list: json['list'] != null
          ? (json['list'] as List)
              .map((e) => XMedia.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : [],
      hasNextPage: json['hasNextPage'] ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'list': list.map((v) => v.toJson()).toList(),
        'hasNextPage': hasNextPage,
      };
}
