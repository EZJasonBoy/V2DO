import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'session.dart';
import 'ui_text.dart';

const _stages = {
  'home': ('网站首页', 'Site home'),
  'link': ('网络切换', 'Network change'),
  'queue': ('请求排队', 'Request queue'),
  'daily': ('签到页面', 'Daily check-in'),
  'start': ('应用启动', 'App start'),
  'account': ('原生账号检查', 'Native account check'),
  'feed': ('帖子列表', 'Feed'),
  'topic': ('帖子详情', 'Topic'),
  'notifications': ('消息列表', 'Notifications'),
  'other': ('其他请求', 'Other request'),
  'recover': ('后台恢复', 'Background recovery'),
  'access': ('原生列表复查', 'Native feed recheck'),
  'probe': ('后台网页检查', 'Background web check'),
  'flush': ('Cookie 写入磁盘', 'Cookie flush'),
  'manual': ('点击完成或重试', 'Done or retry'),
  'web': ('登录网页检查', 'Login web check'),
  'webPage': ('加载登录网页', 'Open sign-in page'),
  'confirm': ('原生账号核对', 'Native account match'),
  'state': ('账号状态', 'Account state'),
  'retry': ('ECH 连接', 'ECH connection'),
  'cooldown': ('请求冷却', 'Request cooldown'),
};

const _results = {
  'vpn': ('VPN', 'VPN'),
  'offline': ('网络断开', 'Disconnected'),
  'online': ('已连接', 'Connected'),
  'wifi': ('Wi-Fi', 'Wi-Fi'),
  'mobile': ('移动数据', 'Mobile data'),
  'changed': ('网络已切换', 'Network changed'),
  'begin': ('开始', 'Started'),
  'waiting': ('等待原生请求确认', 'Waiting for native response'),
  'ok': ('成功', 'OK'),
  'guest': ('游客', 'Guest'),
  'signedIn': ('已登录', 'Signed in'),
  'unknown': ('暂未确认', 'Unknown'),
  'challenge': ('网站验证', 'Challenge'),
  'denied': ('拒绝访问', 'Denied'),
  'limited': ('访问频繁', 'Rate limited'),
  'timeout': ('超时', 'Timed out'),
  'invalid': ('响应异常', 'Invalid response'),
  'network': ('网络错误', 'Network error'),
  'tls': ('TLS 失败', 'TLS failure'),
  'dns': ('DNS 失败', 'DNS failure'),
  'tcp': ('TCP 失败', 'TCP failure'),
  'atlas': ('Atlas 失败', 'Atlas failure'),
  'failed': ('失败', 'Failed'),
  'mismatch': ('账号不一致', 'Account mismatch'),
  'retained': ('保留缓存账号', 'Kept cached account'),
  'unverified': ('未确认', 'Unverified'),
  'redirect': ('跳转中', 'Redirect'),
  'http': ('HTTP 异常', 'HTTP error'),
};

const _routes = {
  'recent': ('复用系统回退', 'Recent system fallback'),
  'system': ('系统网络', 'System network'),
  'ech': ('ECH', 'ECH'),
  'fallback': ('ECH 回退到系统网络', 'ECH fallback to system'),
  'webview': ('网页 · 系统网络', 'WebView · System network'),
};

String _label((String, String) pair) =>
    UiLanguage.current == 'en' ? pair.$2 : pair.$1;

String diagnosticLine(Map event) {
  final stage = event['stage'];
  final date = DateTime.fromMillisecondsSinceEpoch(event['time'] as int)
      .toString()
      .substring(5, 23);
  final route = _routes[event['route']];
  final v2 = event['site'] == 'v2';
  final path = switch (stage) {
    'home' => '/',
    'account' || 'probe' || 'web' => '/session/current.json',
    'recover' || 'webPage' => '/login',
    _ => '',
  };
  final details = [
    if (route != null) _label(route),
    if (path.isNotEmpty) path,
    if (event['status'] is int) 'HTTP ${event['status']}',
    if (event['ms'] is int) '${event['ms']} ms',
    if (event['queue'] is int)
      '${_label(('排队', 'Queue'))} ${event['queue']} ms',
    if (event['configMs'] is int)
      '${_label(('DNS / 路由配置', 'DNS / route'))} ${event['configMs']} ms',
    if (event['reused'] == true)
      _label(('连接复用', 'Reused connection'))
    else if (event['connectMs'] is int)
      '${_label(('ECH 建连含解析', 'ECH connect incl. lookup'))} ${event['connectMs']} ms',
    if (event['echMs'] is int && event['route'] == 'fallback')
      'ECH ${event['echMs']} ms',
    if (event['systemMs'] is int)
      '${_label(('系统建连', 'System connect'))} ${event['systemMs']} ms',
  ];
  final title = [
    date,
    if (stage != 'start' && stage != 'link') v2 ? 'V2EX' : 'LINUX DO',
    _label(_stages[stage] ?? ('检查', 'Check')),
    if (event['attempt'] is int) '#${event['attempt']}',
    _label(_results[event['result']] ?? _results['unknown']!),
  ].join('  ');
  return [title, if (details.isNotEmpty) details.join(' · ')].join('\n');
}

class LoginDiagnosticsPage extends StatefulWidget {
  const LoginDiagnosticsPage({super.key});
  @override
  State<LoginDiagnosticsPage> createState() => _LoginDiagnosticsPageState();
}

class _LoginDiagnosticsPageState extends State<LoginDiagnosticsPage> {
  List<String>? lines;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final raw = await Session.channel.invokeMethod<String>(
        'loginDiagnostics',
      );
      final events = jsonDecode(raw ?? '[]') as List;
      final formatted = events.whereType<Map>().map(diagnosticLine).toList();
      if (mounted)
        setState(() {
          lines = formatted;
          failed = false;
        });
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  Future<void> copy() async {
    final log = lines;
    if (log == null || log.isEmpty) return;
    await Clipboard.setData(
      ClipboardData(text: 'V2DO · V2EX / LINUX DO\n${log.join('\n')}'),
    );
    if (mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: UiText('诊断日志已复制')));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const UiText('网络与登录诊断'),
      actions: [
        IconButton(
          tooltip: uiTr(context, '刷新'),
          onPressed: load,
          icon: const Icon(Icons.refresh),
        ),
        IconButton(
          tooltip: uiTr(context, '复制日志'),
          onPressed: lines?.isNotEmpty == true ? copy : null,
          icon: const Icon(Icons.copy_outlined),
        ),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 6, 16, 12),
            child: UiText('两个论坛共保留最近 300 条本机记录，最新在前。各阶段耗时包含在总耗时内。'),
          ),
          Expanded(
            child: failed
                ? const Center(child: UiText('日志读取失败'))
                : lines == null
                ? const Center(child: CircularProgressIndicator())
                : lines!.isEmpty
                ? const Center(child: UiText('暂无登录记录'))
                : ListView.separated(
                    itemCount: lines!.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) => Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      child: Text(
                        lines![lines!.length - 1 - index],
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(height: 1.55),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    ),
  );
}
