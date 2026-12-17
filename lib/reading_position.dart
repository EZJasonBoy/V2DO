class ReadingPosition {
  final int postId, number, page;
  final double offset;
  const ReadingPosition({this.postId = 0, this.number = 0, this.page = 0, this.offset = 0});

  bool get isBody => postId == 0 && number == 0;
  String get label => isBody ? '上次读到正文' : '上次读到 #$number';
  List<num> toJson() => [postId, number, page, offset.round()];
  static ReadingPosition? fromJson(Object? row) {
    if (row is! List || row.length != 4 || row.any((v) => v is! int || v < 0)) return null;
    return ReadingPosition(postId: row[0], number: row[1], page: row[2],
        offset: (row[3] as int).toDouble());
  }

  static ReadingPosition? fromV2Link(Uri link) {
    final page = int.tryParse(link.queryParameters['p'] ?? '') ?? 0;
    final match = RegExp(r'^(reply|r_)([1-9]\d*)$').firstMatch(link.fragment);
    if (match == null) return null;
    final value = int.tryParse(match[2]!);
    if (value == null) return null;
    return match[1] == 'r_' ? ReadingPosition(postId: value, page: page)
        : ReadingPosition(number: value, page: page);
  }
}
