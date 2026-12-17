import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'account.dart';
import 'forum.dart';
import 'notifications.dart';
import 'session.dart';
import 'site_view.dart';
import 'ui_text.dart';

// Read only a fresh same-origin username from the visible login tab.
Future<String> linuxWebUsername(
    Future<Object> Function(String) evaluate) async {
  const start = r'''
    (() => {
      if (location.origin !== 'https://linux.do') return false;
      const check = {status: 'pending', code: 0};
      window.__v2doLoginCheck = check;
      fetch('/session/current.json', {
        credentials: 'same-origin', cache: 'no-store',
        headers: {'Accept': 'application/json', 'X-Requested-With': 'XMLHttpRequest'}
      }).then(async response => {
        check.code = response.status;
        if (response.status === 429) { check.status = 'limited'; return; }
        if (response.status === 403) { check.status = 'denied'; return; }
        const data = await response.json().catch(() => null);
        if (!data) { check.status = 'invalid'; return; }
        if (response.ok && typeof data?.current_user?.username === 'string') {
          check.status = 'user:' + data.current_user.username;
        } else if (data?.current_user === null || response.status === 401 ||
                   (response.status === 404 && data?.error_type === 'not_found')) {
          check.status = 'guest';
        } else { check.status = 'unknown'; }
      }).catch(() => check.status = 'network');
      return true;
    })()
  ''';
  const poll = """
    (() => {
      if (location.origin !== 'https://linux.do') return 'redirect';
      const check = window.__v2doLoginCheck;
      return check ? check.code + '|' + check.status : 'redirect';
    })()
  """;
  for (var attempt = 0; attempt < 2; attempt++) {
    if (attempt > 0) await Future<void>.delayed(const Duration(milliseconds: 800));
    final elapsed = Stopwatch()..start();
    if (await evaluate(start) != true) {
      Session.loginEvent('web', 'redirect', web: true, attempt: attempt + 1);
      continue;
    }
    for (var tick = 0; tick < 25; tick++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final raw = await evaluate(poll);
      // Android returns a JSON-quoted JS string, other platforms may unwrap it.
      final value = raw is String && raw.startsWith('"') ? jsonDecode(raw) : raw;
      final parts = value is String ? value.split('|') : const ['unknown'];
      final status = parts.last;
      if (status == 'pending' && tick < 24) continue;
      final result = status.startsWith('user:') ? 'signedIn'
          : status == 'pending' ? 'timeout'
          : const {'guest', 'limited', 'invalid', 'network', 'redirect', 'denied'}.contains(status)
              ? status : 'unknown';
      Session.loginEvent('web', result, web: true, attempt: attempt + 1,
          status: int.tryParse(parts.first) ?? 0, ms: elapsed.elapsedMilliseconds);
      if (status == 'limited') throw const ForumError('登录检查访问频繁，请稍后重试', rateLimited: true);
      if (status.startsWith('user:') && status.length > 5) {
        return status.substring(5);
      }
      if (status == 'guest' && attempt == 1) {
        throw const ForumError('请先完成登录或网站验证');
      }
      break;
    }
  }
  throw const ForumError('暂时无法确认登录状态，请稍后重试');
}

class LinuxLoginPage extends StatefulWidget {
  final Forum forum;
  const LinuxLoginPage(this.forum, {super.key});

  @override
  State<LinuxLoginPage> createState() => _LinuxLoginPageState();
}

class _LinuxLoginPageState extends State<LinuxLoginPage> {
  WebViewController? controller;
  bool checking = false;
  int submissions = 0;
  String? error;

  Future<void> complete() async {
    final web = controller;
    if (checking || web == null) return;
    final elapsed = Stopwatch()..start();
    Session.loginEvent('manual', 'begin', attempt: ++submissions);
    setState(() {
      checking = true;
      error = null;
    });
    try {
      final name = await linuxWebUsername((script) {
        if (!mounted) throw const ForumError('登录已取消');
        return web.runJavaScriptReturningResult(script);
      }).timeout(const Duration(seconds: 13));
      if (!mounted) return;
      final flushed = await Session.channel.invokeMethod<bool>('flushWebCookies');
      if (flushed == false) throw const ForumError('网页已登录，应用暂未同步，请重试');
      if (!mounted) return;
      await UnreadMessages.refreshWithAccount(widget.forum,
          afterLogin: true, expectedUser: name);
      if (!mounted) return;
      final state = Accounts.states[Accounts.index(widget.forum)].value;
      if (!state.verified || state.account?.username.toLowerCase() != name.toLowerCase()) {
        throw ForumError(state.error ?? '网页已登录，应用暂未同步，请重试');
      }
      Session.loginEvent('manual', 'ok', attempt: submissions, ms: elapsed.elapsedMilliseconds);
      if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context, true);
    } catch (e) {
      Session.loginEvent('manual', e is TimeoutException ? 'timeout' : 'failed',
          attempt: submissions, ms: elapsed.elapsedMilliseconds);
      if (mounted) {
        setState(() {
          checking = false;
          error = e is ForumError ? e.message : '暂时无法确认登录状态，请稍后重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const UiText('LINUX DO · 登录与验证'), actions: [
        TextButton(
            onPressed: checking ? null : complete,
            child: UiText(checking ? '验证中…' : error == null ? '完成' : '重试')),
      ]),
      body: SafeArea(child: Column(children: [
        if (checking) const LinearProgressIndicator(),
        if (error != null)
          Padding(padding: const EdgeInsets.all(10), child: UiText(error!)),
        Expanded(child: SiteView(widget.forum.url('/login'),
            onController: (value) => controller = value)),
      ])));
}
