import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'account.dart';
import 'forum.dart';
import 'session.dart';

String readerScope(Forum forum) {
  final name = Accounts.states[Accounts.index(forum)].value.account?.username;
  return '${forum.host}/${Uri.encodeComponent(name?.toLowerCase() ?? '')}/';
}

class ReaderStore extends ChangeNotifier {
  static final instance = ReaderStore();
  Directory? directory;
  final drafts = <String, Map>{};
  final seen = <String, int>{};
  final _pins = <String, List<ForumSection>>{};
  final _feeds = <String, Map>{};
  final _topics = <String, (DateTime, Discussion)>{};
  Future<void> _writes = Future.value();
  Future<void> get flushed => _writes;
  bool writeError = false;
  int revision = 0;
  int get feedBytes =>
      _feeds.isEmpty ? 0 : utf8.encode(jsonEncode(_feeds)).length;

  Future<void> init() async {
    try {
      final root = await Session.channel.invokeMethod<String>(
        'readerDirectory',
      );
      if (root != null) await load(Directory('$root/reader'));
    } catch (_) {
      writeError = true;
    }
  }

  Future<void> load(Directory dir) async {
    directory = await dir.create(recursive: true);
    Future<void> read(String name, void Function(String, dynamic) put) async {
      final file = File('${dir.path}/$name.json');
      if (!await file.exists()) return;
      try {
        final map = jsonDecode(await file.readAsString()) as Map;
        map.forEach((key, value) {
          if (key is String) put(key, value);
        });
      } catch (_) {
        if (name == 'drafts') writeError = true;
      }
    }

    await Future.wait([
      read('pins', (k, v) {
        if (v is! List) return;
        _pins[k] = [
          for (final row in v)
            if (row is List && row.length == 5 && row.every((x) => x is String))
              ForumSection(
                row[0],
                row[1],
                row[2],
                slug: row[3],
                parentName: row[4],
              ),
        ];
      }),
      read('drafts', (k, v) {
        if (v is Map) drafts[k] = v;
      }),
      read('seen', (k, v) {
        if (v is int && v >= 0) seen[k] = v;
      }),
      read('feeds', (k, v) {
        if (v is Map) _feeds[k] = v;
      }),
    ]);
  }

  void _save(String name, Map data) {
    final dir = directory;
    if (dir == null) return;
    final snapshot = jsonEncode(data);
    _writes = _writes.then((_) async {
      try {
        final path = '${dir.path}/$name.json';
        final tmp = File('$path.tmp');
        await tmp.writeAsString(snapshot, flush: true);
        await tmp.rename(path);
        if (name == 'drafts' && writeError) {
          writeError = false;
          notifyListeners();
        }
      } catch (_) {
        if (!writeError) {
          writeError = true;
          notifyListeners();
        }
      }
    });
  }

  void draft(String key, Map? value) {
    if (value == null) {
      if (drafts.remove(key) == null) return;
    } else {
      drafts[key] = value;
    }
    _save('drafts', drafts);
    notifyListeners();
  }

  List<ForumSection> pins(String scope) =>
      List.unmodifiable(_pins[scope] ?? const <ForumSection>[]);

  void setPins(String scope, List<ForumSection> items) {
    final keys = <String>{};
    final unique = items.where((s) => keys.add('${s.kind}/${s.id}')).toList();
    if (unique.isEmpty) {
      _pins.remove(scope);
    } else {
      _pins[scope] = unique;
    }
    _save('pins', {
      for (final e in _pins.entries)
        e.key: [
          for (final s in e.value) [s.id, s.name, s.kind, s.slug, s.parentName],
        ],
    });
    notifyListeners();
  }

  void mark(String key, int count) {
    if (count < 0 || seen[key] == count) return;
    seen.remove(key);
    seen[key] = count;
    if (seen.length > 1500) seen.remove(seen.keys.first);
    _save('seen', seen);
    notifyListeners();
  }

  void putFeed(String key, List<Topic> rows) {
    _feeds.remove(key);
    _feeds[key] = {
      'time': DateTime.now().millisecondsSinceEpoch,
      'rows': [
        for (final t in rows.take(60))
          [
            t.id,
            t.title,
            t.author,
            t.category,
            t.replies,
            t.avatar,
            t.createdAt?.millisecondsSinceEpoch,
          ],
      ],
    };
    while (_feeds.length > 6) _feeds.remove(_feeds.keys.first);
    _save('feeds', _feeds);
  }

  List<Topic> feed(String key) {
    final data = _feeds[key];
    if (data == null) return [];
    try {
      if (DateTime.now().millisecondsSinceEpoch - (data['time'] as int) >
          const Duration(days: 2).inMilliseconds)
        return [];
      return [
        for (final row in data['rows'] as List)
          Topic(
            row[0],
            row[1],
            author: row[2],
            category: row[3],
            replies: row[4],
            avatar: row[5],
            createdAt: row[6] == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(row[6]),
          ),
      ];
    } catch (_) {
      return [];
    }
  }

  void putTopic(String key, Discussion discussion) {
    _topics.remove(key);
    _topics[key] = (DateTime.now(), discussion);
    while (_topics.length > 10) _topics.remove(_topics.keys.first);
  }

  Discussion? topic(String key) {
    final entry = _topics[key];
    if (entry == null ||
        DateTime.now().difference(entry.$1) > const Duration(minutes: 3))
      return null;
    return entry.$2;
  }

  void invalidate(String prefix) {
    revision++;
    _topics.removeWhere((k, _) => k.startsWith(prefix));
    _feeds.removeWhere((k, _) => k.startsWith(prefix));
    _save('feeds', _feeds);
  }

  void forgetTopic(String key) => _topics.remove(key);
}
