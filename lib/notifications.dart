import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:html/parser.dart' as html;
import 'account.dart';
import 'forum.dart';
import 'session.dart';
import 'reading_position.dart';

class ForumNotice {
  final String id, title, detail, author, avatar, timeLabel;
  final int? topicId;
  final int postNumber;
  final int postId, sourcePage;
  final bool unread;
  final DateTime? createdAt;
  const ForumNotice(
      {required this.id,
      required this.title,
      this.detail = '',
      this.author = '',
      this.avatar = '',
      this.timeLabel = '',
      this.topicId,
      this.postNumber = 0,
      this.postId = 0,
      this.sourcePage = 0,
      this.unread = false,
      this.createdAt});
}

class NoticePage {
  final List<ForumNotice> items;
  final bool hasMore;
  final String? nextPath;
  const NoticePage(this.items, this.hasMore, {this.nextPath});
}

class NoticeService {
  final Forum forum;
  const NoticeService(this.forum);
  Future<int> unreadCount() async {
    if (forum.discourse) {
      final r = await forum.get('/session/current.json');
      if ([401, 404].contains(r.status)) return 0;
      final user = decodeResponse(r)['current_user'];
      if (user == null) return 0;
      // The ordinary total and high-priority total are separate in Discourse.
      return AccountService.discourseUnreadCount(user as Map);
    }
    final r = await forum.get('/');
    checkResponse(r);
    final mobile = v2CountOrNull(r.body);
    if (mobile != null) return mobile;
    // V2EX's compact mobile page may omit the right-hand unread counter.
    // Request a desktop layout without opening /notifications, which marks it read.
    final desktop = await forum.transport(forum.url('/'), headers: {
      'Accept': 'text/html,application/json',
      'User-Agent': 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
    });
    checkResponse(desktop);
    final count = v2CountOrNull(desktop.body);
    if (count == null) throw const ForumError('暂时无法读取 V2EX 未读消息数');
    return count;
  }

  static int v2Count(String body) => v2CountOrNull(body) ?? 0;

  static int? v2CountOrNull(String body) => AccountService.v2Unread(html.parse(body));

  Future<NoticePage> list({int page = 0, int initialUnread = 0, String? nextPath}) async {
    if (forum.discourse) {
      final path = nextPath ?? '/notifications.json?limit=30';
      final d = decodeResponse(await forum.get(path));
      if (d is! Map || d['notifications'] is! List) {
        throw const ForumError('暂时无法读取消息列表');
      }
      final rows = (d['notifications'] as List).map((n) {
        final data = n['data'] as Map? ?? {};
        const labels = {
          1: '提到了你',
          2: '回复了你',
          3: '引用了你',
          4: '编辑了帖子',
          5: '赞了你的帖子',
          6: '发送了私信',
          9: '邀请你参与主题',
          12: '授予徽章',
          14: '关注的主题有新回复',
          17: '点赞了你的帖子'
        };
        final title = html
                .parse(n['fancy_title']?.toString() ??
                    data['topic_title']?.toString() ??
                    data['badge_name']?.toString() ??
                    '论坛通知')
                .body
                ?.text ??
            '论坛通知';
        return ForumNotice(
            id: '${n['id']}',
            title: title,
            detail: labels[n['notification_type']] ?? '有一条新动态',
            author: data['display_username']?.toString() ??
                data['original_username']?.toString() ??
                '',
            avatar: forum.avatarUrl(n['acting_user_avatar_template']),
            topicId: n['topic_id'] as int?,
            postNumber: n['post_number'] as int? ?? 0,
            unread: n['read'] == false,
            createdAt: parseTime(n['created_at']));
      }).toList();
      final more = d['load_more_notifications'];
      String? next;
      if (more is String && more.isNotEmpty) {
        final uri = Uri.tryParse(more);
        if (uri != null &&
            (!uri.hasScheme || uri.scheme == 'https') &&
            (!uri.hasAuthority || uri.host == forum.host) &&
            const {'/notifications', '/notifications.json'}.contains(uri.path) &&
            uri.hasQuery) {
          next = '/notifications.json?${uri.query}';
        }
      }
      return NoticePage(rows, next != null && next != path, nextPath: next);
    }
    final r = await forum.get('/notifications?p=${page + 1}');
    checkResponse(r);
    return parseV2(r.body, page: page, initialUnread: initialUnread);
  }

  NoticePage parseV2(String body, {int page = 0, int initialUnread = 0}) {
    final d = html.parse(body);
    if (d.querySelector('a[href="/signin"]') != null &&
        d.querySelector('#notifications .cell[id], #Main .cell[id]') == null) {
      throw const ForumError('请先登录查看消息', needsLogin: true);
    }
    final rows = <ForumNotice>[];
    for (final cell
        in d.querySelectorAll('#notifications .cell, #Main .cell')) {
      final link = cell.querySelector('a[href*="/t/"]');
      if (link == null) continue;
      final uri = forum.url(link.attributes['href'] ?? '');
      final id = RegExp(r'^/t/(\d+)').firstMatch(uri.path);
      if (id == null) continue;
      final timeNode = cell
          .querySelector('.ago, .snow, time, [data-time], [data-timestamp]');
      final rawTime = timeNode?.attributes['datetime'] ??
          timeNode?.attributes['data-time'] ??
          timeNode?.attributes['data-timestamp'] ??
          timeNode?.attributes['title'] ??
          '';
      final fullLabel = timeNode?.text.trim() ?? '';
      final fallbackText = cell.querySelector('.gray, .fade')?.text ?? '';
      final timePattern = RegExp(
          r'(?:刚刚|昨天|前天|\d+\s*(?:秒|分钟|小时|天|周|个月|年)\s*前|(?:\d+\s*[dhms]\s*)+ago|\d+\s*(?:seconds?|minutes?|hours?|days?|weeks?|months?|years?)\s+ago|\d{4}[-/]\d{1,2}[-/]\d{1,2}(?:\s+\d{1,2}:\d{2}(?::\d{2})?)?)',
          caseSensitive: false);
      final timeLabel = timePattern.firstMatch(fullLabel)?.group(0) ??
          (fullLabel.isNotEmpty
              ? fullLabel
              : timePattern.firstMatch(fallbackText)?.group(0) ?? '');
      final author = cell
          .querySelectorAll('a[href^="/member/"]')
          .where((a) => a.text.trim().isNotEmpty)
          .firstOrNull;
      final anchor = ReadingPosition.fromV2Link(uri);
      rows.add(ForumNotice(
          id: cell.id.isEmpty ? '${page}_${rows.length}' : cell.id,
          title: link.text.trim(),
          topicId: int.parse(id.group(1)!),
          postNumber: anchor?.number ?? 0,
          postId: anchor?.postId ?? 0,
          sourcePage: anchor?.page ?? 0,
          author: author?.text.trim() ?? '',
          avatar: forum
              .avatarUrl(cell.querySelector('img.avatar')?.attributes['src']),
          detail: cell.querySelector('.payload')?.text.trim() ??
              cell.querySelector('.fade')?.text.trim() ??
              '',
          timeLabel: timeLabel,
          createdAt: parseTime(rawTime) ?? parseTime(num.tryParse(rawTime)),
          unread: page == 0 && rows.length < initialUnread));
    }
    final last = d
        .querySelectorAll('.page_normal,.page_current')
        .map((e) => int.tryParse(e.text.trim()) ?? 1)
        .fold(1, (a, b) => a > b ? a : b);
    return NoticePage(rows, page + 1 < last);
  }

  Future<void> markRead(ForumNotice notice) async {
    if (!forum.discourse || !notice.unread) return;
    final csrf = decodeResponse(await forum.get('/session/csrf.json'))['csrf'];
    final r = await forum.transport(forum.url('/notifications/mark-read.json'),
        method: 'PUT',
        headers: {
          'Content-Type': 'application/json',
          'X-CSRF-Token': '$csrf',
          'X-Requested-With': 'XMLHttpRequest'
        },
        body: jsonEncode({'id': int.parse(notice.id)}));
    checkResponse(r);
  }
}

class UnreadMessages {
  static bool _deferAccountPoll(Forum forum) =>
      forum.discourse && forum.transport == Session.request &&
      !Session.canRefreshInBackground(forum.url('/session/current.json'));
  static final counts = [ValueNotifier<int?>(null), ValueNotifier<int?>(null)];
  static final _generation = [0, 0];
  static Future<void> refreshWithAccount(Forum forum,
      {bool afterLogin = false, String? expectedUser, bool automatic = false}) async {
    if (automatic && !afterLogin && _deferAccountPoll(forum)) return;
    if (!forum.discourse) {
      await Accounts.refresh(forum, afterLogin: afterLogin);
      // A failed homepage request cannot supply a badge. Do not issue an
      // identical second homepage request immediately on the failing route.
      if (Accounts.states[0].value.error != null && automatic) return;
      final account = Accounts.states[0].value.account;
      if (account?.unreadCount != null && Accounts.states[0].value.verified) {
        counts[0].value = account!.unreadCount;
        return;
      }
      await refresh(forum);
      return;
    }
    final i = Accounts.index(forum);
    final token = ++_generation[i];
    await Accounts.refresh(forum, afterLogin: afterLogin, expectedUser: expectedUser);
    final state = Accounts.states[i].value;
    if (token == _generation[i] && state.verified) {
      counts[i].value = state.account?.unreadCount ?? 0;
    }
  }

  static Future<void> refresh(Forum forum) async {
    if (_deferAccountPoll(forum)) return;
    if (forum.discourse) {
      final state = Accounts.states[1].value;
      if (state.loading) return;
      if (!state.verified) {
        await refreshWithAccount(forum);
        return;
      }
    }
    final i = Accounts.index(forum),
        token = ++_generation[Accounts.index(forum)];
    final state = Accounts.states[i].value;
    if (state.account == null) {
      if (state.verified) counts[i].value = 0;
      return;
    }
    try {
      final count = await NoticeService(forum).unreadCount();
      if (token == _generation[i]) counts[i].value = count;
    } catch (_) {
      // Keep a known positive count visible through transient network errors.
      if (token == _generation[i] && (counts[i].value ?? 0) == 0) {
        counts[i].value = null;
      }
    }
  }
}
