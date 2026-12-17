import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'package:html/parser.dart' as html;
import 'package:html/dom.dart' show Document;
import 'forum.dart';
import 'session.dart';

class ForumAccount {
  final String username, avatar, logoutPath;
  final int? unreadCount;
  const ForumAccount(this.username, this.avatar, {this.logoutPath = '', this.unreadCount});
}

class AccountService {
  final Forum forum;
  const AccountService(this.forum);

  Future<ForumAccount?> current({bool allowRecovery = true}) async {
    if (forum.discourse) {
      const path = '/session/current.json';
      final response = !allowRecovery && forum.transport == Session.request
          ? await Session.request(forum.url(path),
              headers: const {'Accept': 'application/json'}, allowRecovery: false)
          : await forum.get(path);
      if (response.status == 404 || response.status == 401) {
        final Object? error = _jsonObject(response.body);
        if (error is Map &&
            (response.status == 401 || error['error_type'] == 'not_found')) {
          return null;
        }
        throw const ForumError('暂时无法读取账号信息，请稍后重试');
      }
      checkResponse(response);
      final data = _jsonObject(response.body);
      if (data is! Map || !data.containsKey('current_user')) {
        throw const ForumError('账号接口暂未返回有效数据');
      }
      final user = data['current_user'];
      if (user == null) return null;
      if (user is! Map ||
          user['username'] is! String ||
          (user['username'] as String).isEmpty) {
        throw const ForumError('账号接口暂未返回有效数据');
      }
      return ForumAccount(
          user['username'] as String, forum.avatarUrl(user['avatar_template']),
          unreadCount: discourseUnreadCount(user));
    }
    final response = await forum.get('/');
    checkResponse(response);
    return parseV2(response.body);
  }

  static int discourseUnreadCount(Map user) =>
      (int.tryParse('${user['unread_notifications']}') ?? 0) +
      (int.tryParse('${user['unread_high_priority_notifications']}') ?? 0);

  static Object? _jsonObject(String body) {
    try {
      return jsonDecode(body);
    } on FormatException {
      return null;
    }
  }

  ForumAccount? parseV2(String body) {
    final doc = html.parse(body);
    final member = doc.querySelector(
        '#menu-body a[href^="/member/"], .tools a[href^="/member/"]');
    if (member == null) {
      final guest = doc
          .querySelectorAll('#menu-body a[href], .tools a[href]')
          .any((link) {
        final uri = Uri.tryParse(link.attributes['href']!);
        if (uri == null) return false;
        final target = forum.url('/').resolveUri(uri);
        return target.scheme == 'https' &&
            const {
              'v2ex.com',
              'www.v2ex.com',
              'edge.v2ex.com',
            }.contains(target.host) &&
            target.path == '/signin';
      });
      if (guest) return null;
      throw const ForumError('无法确认登录状态，请刷新或完成验证');
    }
    final username =
        Uri.decodeComponent(member.attributes['href']!.split('/').last);
    final avatar = doc.querySelector(
        '#menu-entry img.avatar, #site-header img.avatar, #Right img.avatar, #menu-body img.avatar');
    final logout =
        RegExp(r'''/signout\?once=\d+''').firstMatch(body)?.group(0) ?? '';
    return ForumAccount(username, forum.avatarUrl(avatar?.attributes['src']),
        logoutPath: logout, unreadCount: v2Unread(doc));
  }

  static int? v2Unread(Document doc) {
    for (final link in doc.querySelectorAll('a[href]')) {
      final uri = Uri.tryParse(link.attributes['href'] ?? '');
      if (uri == null || uri.path != '/notifications') continue;
      final label = [
        link.text,
        link.attributes['title'],
        link.attributes['aria-label'],
        link.attributes['data-count']
      ].whereType<String>().join(' ');
      final match = RegExp(r'\d[\d,]*').firstMatch(label);
      if (match != null)
        return int.tryParse(match.group(0)!.replaceAll(',', ''));
    }
    final title = doc.querySelector('title')?.text ?? '';
    final titleCount = RegExp(r'^\s*\((\d+)\)').firstMatch(title);
    return titleCount == null ? null : int.tryParse(titleCount.group(1)!);
  }

  Future<void> logout() async {
    final account = await current();
    if (account == null) return;
    if (forum.discourse) {
      final csrf = decodeResponse(await forum.get('/session/csrf.json'))['csrf']
          as String?;
      if (csrf == null || csrf.isEmpty)
        throw const ForumError('退出失败，请刷新登录状态后重试');
      final response = await forum.transport(
          forum.url('/session/${Uri.encodeComponent(account.username)}'),
          method: 'DELETE',
          headers: {
            'X-CSRF-Token': csrf,
            'X-Requested-With': 'XMLHttpRequest',
            'Referer': forum.url('/').toString()
          });
      if (![200, 204].contains(response.status))
        throw const ForumError('退出未成功，请重试');
    } else {
      if (account.logoutPath.isEmpty) throw const ForumError('未找到退出入口，请刷新后重试');
      final response = await forum.transport(forum.url(account.logoutPath),
          headers: {'Referer': forum.url('/').toString()});
      if (![200, 302, 303].contains(response.status))
        throw const ForumError('退出未成功，请重试');
    }
    if (await current(allowRecovery: false) != null) {
      throw const ForumError('退出状态未确认，请重试');
    }
  }
}

class AccountState {
  final ForumAccount? account;
  final bool loading;
  final String? error;
  final bool needsLogin, verified;
  final int? failedNetwork;
  const AccountState(
      {this.account,
      this.failedNetwork,
      this.loading = false,
      this.error,
      this.needsLogin = false,
      this.verified = false});
  String get label =>
      needsLogin ? '登录 / 验证' : account?.username ?? (verified ? '登录' : '账号');
}

class Accounts {
  static final states = [
    ValueNotifier(const AccountState(loading: true)),
    ValueNotifier(const AccountState(loading: true))
  ];
  static final _generation = [0, 0];
  static final List<Future<void>?> _inFlight = [null, null];
  static Future<void> _writes = Future.value();
  static Future<void> load() async {
    try {
      final data = await Session.channel
          .invokeMapMethod<String, dynamic>('getPreferences');
      final cached =
          jsonDecode(data?['knownAccounts'] as String? ?? '{}') as Map;
      for (var i = 0; i < forums.length; i++) {
        final value = cached[forums[i].host];
        if (value is Map && value['username'] is String) {
          states[i].value = AccountState(
              loading: true,
              account: ForumAccount(value['username'] as String,
                  value['avatar'] as String? ?? ''));
        }
      }
    } catch (_) {}
  }

  static Future<void> _save() {
    final payload = jsonEncode({
      for (var i = 0; i < forums.length; i++)
        if (states[i].value.account != null)
          forums[i].host: {
            'username': states[i].value.account!.username,
            'avatar': states[i].value.account!.avatar,
          }
    });
    return _writes = _writes.then((_) async {
      try {
        await Session.channel
            .invokeMethod('setPreferences', {'knownAccounts': payload});
      } catch (_) {}
    });
  }

  static int index(Forum forum) => forum.discourse ? 1 : 0;
  static Future<void> refresh(Forum forum, {bool afterLogin = false,
      String? expectedUser}) async {
    final i = index(forum);
    if (!afterLogin && _inFlight[i] != null) return _inFlight[i];
    if (afterLogin && forum.discourse) Session.linuxSessionChanged();
    final task = _refresh(forum, expectedUser: expectedUser);
    _inFlight[i] = task;
    try {
      await task;
    } finally {
      if (identical(_inFlight[i], task)) _inFlight[i] = null;
    }
  }

  static Future<ForumAccount> _confirmLinuxLogin(
      Forum forum, String expectedUser, int token) async {
    final service = AccountService(forum);
    const delays = [0, 600, 1400];
    for (final delay in delays) {
      if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
      if (_generation[1] != token) break;
      final attempt = delays.indexOf(delay) + 1;
      final elapsed = Stopwatch()..start();
      try {
        final account = await service.current(allowRecovery: false).timeout(
            const Duration(seconds: 12),
            onTimeout: () => throw const ForumError('网页已登录，应用暂未同步，请重试'));
        if (account != null &&
            account.username.toLowerCase() == expectedUser.toLowerCase()) {
          Session.loginEvent('confirm', 'ok', attempt: attempt, ms: elapsed.elapsedMilliseconds);
          return account;
        }
        Session.loginEvent('confirm', account == null ? 'guest' : 'mismatch',
            attempt: attempt, ms: elapsed.elapsedMilliseconds);
      } on ForumError catch (error) {
        final reason = error.rateLimited ? 'limited'
            : error.message == '网页已登录，应用暂未同步，请重试' ? 'timeout' : 'failed';
        Session.loginEvent('confirm', reason, attempt: attempt, ms: elapsed.elapsedMilliseconds);
        if (error.rateLimited ||
            error.message == '网页已登录，应用暂未同步，请重试' ||
            delay == delays.last) rethrow;
      }
    }
    throw const ForumError('网页已登录，应用暂未同步，请重试');
  }

  static Future<void> _refresh(Forum forum, {String? expectedUser}) async {
    final epoch=Session.networkEpoch.value;
    final i = index(forum), token = ++_generation[index(forum)];
    final previous = states[i].value;
    states[i].value = AccountState(
        account: previous.account,
        loading: true,
        needsLogin: previous.needsLogin,
        verified: previous.verified);
    try {
      final account = expectedUser != null && forum.discourse
          ? await _confirmLinuxLogin(forum, expectedUser, token)
          : await AccountService(forum).current();
      if (token == _generation[i]) {
        if (forum.discourse) Session.loginEvent('state', account == null ? 'guest' : 'signedIn');
        states[i].value = AccountState(
            account: account,
            verified: true,
            needsLogin: account == null && (previous.account != null || previous.needsLogin));
        await _save();
      }
    } catch (e) {
      if (token == _generation[i]) {
        if (forum.discourse) {
          Session.loginEvent('state', previous.account == null ? 'unverified' : 'retained');
        }
        states[i].value = AccountState(
            account: previous.account,
            error: e.toString(),
            failedNetwork:e is ForumError && e.retryOnNetworkChange ? epoch : null,
            needsLogin:
                previous.needsLogin || (previous.account == null && e is ForumError && e.needsLogin));
      }
    }
  }

  static Future<void> logout(Forum forum) async {
    final i = index(forum);
    ++_generation[i];
    _inFlight[i] = null;
    await AccountService(forum).logout();
    if (forum.discourse) Session.linuxSessionChanged();
    ++_generation[i];
    _inFlight[i] = null;
    states[i].value = const AccountState(verified: true);
    await _save();
  }
}
