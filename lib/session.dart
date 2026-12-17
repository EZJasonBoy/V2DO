import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;

class ForumResponse {
  final int status;
  final String body, location;
  final int? retrySeconds;
  final bool recoveryLimited;
  const ForumResponse(
    this.status,
    this.body, [
    this.location = '',
    this.retrySeconds,
    this.recoveryLimited = false,
  ]);

  static int? retryDelay(String body, String? header) {
    final value = header?.trim() ?? '';
    int? seconds = int.tryParse(value);
    if (seconds == null && value.isNotEmpty) {
      try {
        final date = HttpDate.parse(value);
        seconds = (date.difference(DateTime.now()).inMilliseconds / 1000)
            .ceil();
      } catch (_) {
        // Some proxies send non-standard headers.
      }
    }
    if (seconds == null && body.trimLeft().startsWith('{')) {
      try {
        final payload = jsonDecode(body);
        final extras = payload is Map ? payload['extras'] : null;
        if (extras is Map) seconds = int.tryParse('${extras['wait_seconds']}');
      } on FormatException {
        // No usable interval. Never invent one.
      }
    }
    return seconds != null && seconds > 0 && seconds <= 2147483647
        ? seconds
        : null;
  }
}

typedef Requester = Future<ForumResponse> Function(
  Uri uri, {
  String method,
  Map<String, String> headers,
  String? body,
});

enum LinuxRecovery { ready, signedIn, guest, limited, unknown, unavailable }

// One background page per session, shared by overlapping account/feed reads.
class _LinuxAttempt {
  final int id;
  final Future<LinuxRecovery> result;
  int readers = 0;
  final cancelled = Completer<void>();
  _LinuxAttempt(this.id, this.result);
  Future<void> settle(Duration duration) =>
      Future.any([Future<void>.delayed(duration), cancelled.future]);
}

class Session {
  static const channel = MethodChannel('dualforum/session');
  static final networkEpoch = ValueNotifier(0);
  static bool online = true;
  static final feedResults = <String, ({String status, DateTime time})>{};
  static void monitorNetwork() {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'networkChanged') {
        changeNetwork(call.arguments != 'offline');
      }
    });
  }

  static void changeNetwork(bool connected) {
    online = connected;
    // Separate the two generations of GETs. Do not clear the account, cookies
    // or Retry-After hints and never resubmit a mutating request.
    _pending.clear();
    cancelRecovery();
    _lastRecovery = null;
    feedResults.clear();
    networkEpoch.value++;
  }

  static Future<void> loginEvent(
    String stage,
    String result, {
    int attempt = 0,
    int status = 0,
    int ms = 0,
    bool web = false,
  }) async {
    try {
      await channel.invokeMethod<void>('loginEvent', {
        'stage': stage,
        'result': result,
        'attempt': attempt,
        'status': status,
        'ms': ms,
        'route': web ? 'webview' : '',
      });
    } catch (_) {
      // Diagnostics must not interrupt login.
    }
  }

  // Only optional background work consults these hints. Foreground requests
  // always reach the transport, even when the last response was a 429.
  static final _backgroundAfter = <Uri, DateTime>{};
  static final _pending = <(Uri, String), Future<ForumResponse>>{};
  static int _sessionVersion = 0;
  static void linuxSessionChanged() {
    _sessionVersion++;
    _pending.clear();
    _backgroundAfter.clear();
    final attempt = _linuxRecovery;
    if (attempt != null) _close(attempt);
    _lastRecovery = null;
  }

  static bool canRefreshInBackground(Uri uri) {
    final until = _backgroundAfter[uri];
    if (until == null) return true;
    if (DateTime.now().isBefore(until)) return false;
    _backgroundAfter.remove(uri);
    return true;
  }

  static _LinuxAttempt? _linuxRecovery;
  static int _nextId = 0;
  static final recoveringFeed = ValueNotifier(false);
  static int _feedChecks = 0;
  static bool isFeed(Uri uri) =>
      uri.host == 'linux.do' &&
      RegExp(r'^(?:/(?:c|tag)/.+/l)?/(latest|hot|new|unread|unseen|top)\.json$')
          .hasMatch(uri.path);
  static bool isChallenge(ForumResponse r) => requiresVerification(r);

  static bool requiresLogin(ForumResponse r) {
    if (r.status == 401 || loginRedirect(r)) return true;
    if (r.status != 403 || !r.body.trimLeft().startsWith('{')) return false;
    try {
      final data = jsonDecode(r.body);
      return data is Map &&
          const {
            'not_logged_in',
            'login_required',
          }.contains(data['error_type']);
    } on FormatException {
      return false;
    }
  }

  static bool requiresVerification(ForumResponse r) {
    if (r.status != 403 && r.status != 200) return false;
    final text = r.body.trimLeft();
    if (text.startsWith('{') || text.startsWith('[')) return false;
    return text.contains('cf-chl-') ||
        text.contains('challenge-platform/') ||
        RegExp(
          r'(?:<title[^>]*>|^\s*<html[^>]*>)\s*(?:Just a moment|challenge\s*<)',
          caseSensitive: false,
          dotAll: true,
        ).hasMatch(text);
  }

  static bool loginRedirect(ForumResponse r) {
    if (![301, 302, 303, 307, 308].contains(r.status)) return false;
    final uri = Uri.tryParse(r.location);
    return uri != null &&
        (uri.host.isEmpty ||
            const {
              'linux.do',
              'www.v2ex.com',
              'v2ex.com',
            }.contains(uri.host)) &&
        const {'/login', '/signin', '/login/', '/signin/'}.contains(uri.path);
  }

  static bool validFeed(Object? data) =>
      data is Map &&
      data['topic_list'] is Map &&
      data['topic_list']['topics'] is List;
  static DateTime? _lastRecovery;
  static bool linuxLoginOpen = false;
  static bool needsRecovery(Uri uri, String method, ForumResponse r) =>
      uri.host == 'linux.do' &&
      method == 'GET' &&
      (requiresLogin(r) ||
          (r.status == 404 && uri.path == '/session/current.json') ||
          isChallenge(r));
  static bool linuxGuest(Uri uri, String method, ForumResponse response) {
    if (uri.host != 'linux.do' ||
        uri.path != '/session/current.json' ||
        method != 'GET' ||
        response.status != 200)
      return false;
    try {
      final value = jsonDecode(response.body);
      return value is Map &&
          value.containsKey('current_user') &&
          value['current_user'] == null;
    } catch (_) {
      return false;
    }
  }

  static _LinuxAttempt? _beginRecovery() {
    if (linuxLoginOpen) return null;
    if (_linuxRecovery != null) return _linuxRecovery!;
    if (_lastRecovery != null &&
        DateTime.now().difference(_lastRecovery!).inSeconds < 10)
      return null;
    final id = ++_nextId;
    final task = channel
        .invokeMethod<Object>('refreshLinuxSession', {'id': id})
        .timeout(const Duration(seconds: 22), onTimeout: () => 'timeout')
        .then(
          (value) => switch (value) {
            'ready' => LinuxRecovery.ready,
            'timeout' || 'network' => LinuxRecovery.unavailable,
            'signedIn' || true => LinuxRecovery.signedIn,
            'guest' => LinuxRecovery.guest,
            'limited' => LinuxRecovery.limited,
            _ => LinuxRecovery.unknown,
          },
        )
        .catchError((_) => LinuxRecovery.unknown);
    return _linuxRecovery = _LinuxAttempt(id, task);
  }

  static void _close(_LinuxAttempt attempt) {
    if (!identical(_linuxRecovery, attempt)) return;
    _linuxRecovery = null;
    _lastRecovery = DateTime.now();
    attempt.cancelled.complete();
    _feedChecks = 0;
    recoveringFeed.value = false;
    unawaited(
      channel
          .invokeMethod<void>('closeLinuxSessionView', {'id': attempt.id})
          .catchError((_) {}),
    );
  }

  static void cancelRecovery() {
    final attempt = _linuxRecovery;
    if (attempt != null) _close(attempt);
  }

  static Future<ForumResponse> _recoverRead(
    Uri uri,
    ForumResponse first,
    Future<ForumResponse> Function() send,
    int version,
  ) async {
    final feed = isFeed(uri);
    final account = uri.path == '/session/current.json';
    final attempt = _beginRecovery();
    // A cancelled or coalesced probe cannot confirm that a cached account
    // has signed out. Keep its identity until the site confirms the change.
    ForumResponse unconfirmed() {
      if (account) throw const ForumError('暂时无法确认登录状态，请稍后重试');
      return first;
    }

    if (attempt == null) return unconfirmed();
    attempt.readers++;
    if (feed) {
      _feedChecks++;
      recoveringFeed.value = true;
    }
    final clock = Stopwatch()..start();
    bool expired() =>
        version != _sessionVersion ||
        attempt.cancelled.isCompleted ||
        linuxLoginOpen;
    try {
      final result = await attempt.result;
      if (expired()) return unconfirmed();
      if (result == LinuxRecovery.limited) {
        if (!account && !feed) {
          return ForumResponse(
            first.status,
            first.body,
            first.location,
            first.retrySeconds,
            true,
          );
        }
        throw const ForumError('登录检查访问频繁，请稍后重试', rateLimited: true);
      }
      if (result == LinuxRecovery.unavailable && !account) {
        throw const ForumError('验证网页连接失败，请检查系统网络或代理', network: true);
      }
      if (result == LinuxRecovery.guest && !account) {
        throw const ForumError('请登录 LINUX DO 后继续', needsLogin: true);
      }
      final ready = result == LinuxRecovery.ready;
      if (!account && !ready && result != LinuxRecovery.signedIn) return first;
      // Give the official page time to finish its own work. Retry only the
      // originating GET and stop on rate limits, permission errors or success.
      if (ready) await attempt.settle(const Duration(seconds: 2));
      if (expired()) return unconfirmed();
      var response = await send();
      if (ready && !expired() && isChallenge(response)) {
        if (feed)
          loginEvent('access', 'waiting', status: response.status, attempt: 1);
        await attempt.settle(const Duration(seconds: 6));
        if (expired()) return unconfirmed();
        response = await send();
      }
      if (feed && !expired()) {
        final status = response.status;
        var outcome = isChallenge(response)
            ? 'challenge'
            : status == 429
            ? 'limited'
            : status == 403
            ? 'denied'
            : 'http';
        if (status == 200 && outcome != 'challenge') {
          try {
            outcome = validFeed(jsonDecode(response.body)) ? 'ok' : 'invalid';
          } on FormatException {
            outcome = 'invalid';
          }
        }
        loginEvent(
          'access',
          outcome,
          status: status,
          ms: clock.elapsedMilliseconds,
        );
      }
      if (account &&
          (expired() || result != LinuxRecovery.guest) &&
          (linuxGuest(uri, 'GET', response) ||
              [401, 404].contains(response.status))) {
        throw const ForumError('暂时无法确认登录状态，请稍后重试');
      }
      return response;
    } finally {
      if (identical(_linuxRecovery, attempt)) {
        if (feed && --_feedChecks == 0) recoveringFeed.value = false;
        if (--attempt.readers == 0) _close(attempt);
      }
    }
  }

  static Future<ForumResponse> request(
    Uri uri, {
    String method = 'GET',
    bool allowRecovery = true,
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final linuxRead = uri.host == 'linux.do' && method == 'GET';
    final sessionVersion = _sessionVersion;
    final epoch = networkEpoch.value;
    Future<ForumResponse> perform() async {
      try {
        Future<ForumResponse> send() async {
          final value = await channel.invokeMapMethod<String, dynamic>(
            'request',
            {
              'url': uri.toString(),
              'method': method,
              'headers': linuxRead && uri.path == '/session/current.json'
                  ? {
                      ...headers,
                      'X-Requested-With': 'XMLHttpRequest',
                      'Referer': 'https://linux.do/',
                    }
                  : headers,
              'body': body,
            },
          );
          final status = value!['status'] as int;
          final content = value['body'] as String;
          final delay = status == 429
              ? ForumResponse.retryDelay(
                  content,
                  value['retryAfter'] as String?,
                )
              : null;
          if (linuxRead &&
              sessionVersion == _sessionVersion &&
              const {
                '/session/current.json',
                '/site.json',
              }.contains(uri.path)) {
            if (delay != null) {
              _backgroundAfter[uri] = DateTime.now().add(
                Duration(seconds: delay),
              );
            } else if (status >= 200 && status < 300) {
              _backgroundAfter.remove(uri);
            }
          }
          return ForumResponse(
            status,
            content,
            value['location'] as String? ?? '',
            delay,
          );
        }

        final first = await send();
        if (epoch != networkEpoch.value &&
            linuxRead &&
            (needsRecovery(uri, method, first) ||
                linuxGuest(uri, method, first))) {
          throw const ForumError('网络已切换，请重试', network: true);
        }
        if (!allowRecovery ||
            sessionVersion != _sessionVersion ||
            !(needsRecovery(uri, method, first) ||
                linuxGuest(uri, method, first))) {
          return first;
        }
        return await _recoverRead(uri, first, send, sessionVersion);
      } on PlatformException catch (e) {
        throw ForumError(
          e.message ?? '连接失败',
          network: const {'NETWORK', 'ECH_NETWORK'}.contains(e.code),
        );
      }
    }

    // Never share writes, explicit login checks or completed responses.
    final v2Home = method == 'GET' && uri == Uri.https('www.v2ex.com', '/');
    if ((!linuxRead && !v2Home) ||
        !allowRecovery ||
        linuxLoginOpen ||
        body != null)
      return perform();
    final key = (uri, jsonEncode(headers));
    final pending = _pending[key];
    if (pending != null) return pending;
    final task = perform();
    _pending[key] = task;
    try {
      return await task;
    } finally {
      if (identical(_pending[key], task)) _pending.remove(key);
    }
  }
}

class ForumError implements Exception {
  final String message;
  final bool needsLogin;
  final bool rateLimited;
  final bool verification;
  final bool uncertain;
  final bool network;
  bool get retryOnNetworkChange => !rateLimited && (network || verification);
  String get action => verification ? '去验证' : '去登录';
  static String? actionFor(Object? error) =>
      error is ForumError && error.needsLogin ? error.action : null;
  const ForumError(
    this.message, {
    this.needsLogin = false,
    this.rateLimited = false,
    this.verification = false,
    this.uncertain = false,
    this.network = false,
  });
  @override
  String toString() => message;
}

dynamic decodeResponse(ForumResponse response) {
  checkResponse(response);
  try {
    return jsonDecode(response.body);
  } catch (_) {
    throw const ForumError('网站返回的数据格式异常，请重试');
  }
}

void checkResponse(ForumResponse response) {
  if (response.recoveryLimited) {
    throw const ForumError('登录检查访问频繁，请稍后重试', rateLimited: true);
  }
  if (Session.requiresVerification(response)) {
    throw const ForumError('请完成网站验证', needsLogin: true, verification: true);
  }
  if (Session.requiresLogin(response)) {
    throw const ForumError('请先登录', needsLogin: true);
  }
  if (response.status == 403) {
    throw const ForumError('网站拒绝访问，请检查权限或稍后重试');
  }
  if (response.status == 429) {
    final seconds = response.retrySeconds;
    throw ForumError(
      seconds == null
          ? '网站提示访问频繁（429），请稍后重试'
          : '网站提示访问频繁（429），请在 $seconds 秒后重试',
      rateLimited: true,
    );
  }
  if (response.status < 200 || response.status >= 300)
    throw ForumError('网站返回 ${response.status}');
}
