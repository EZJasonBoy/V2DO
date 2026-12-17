import 'imgur_session.dart';
import 'reader_store.dart';
import 'image_store.dart';
import 'avatar.dart';

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'site_view.dart';
import 'login_diagnostics.dart';
import 'session.dart';
import 'account.dart';
import 'ui_text.dart';

const appVersion = String.fromEnvironment(
  'V2DO_VERSION_OVERRIDE',
  defaultValue: '0.20.16',
);
const githubRepository = String.fromEnvironment('GITHUB_REPOSITORY');

enum EchMode {
  system('系统网络', '使用手机当前的网络设置'),
  prefer('ECH 优先', 'ECH 连接失败时，可改用系统 HTTPS，域名可能对网络可见'),
  strict('仅 ECH', '论坛请求必须通过 ECH，连接失败时停止');

  const EchMode(this.label, this.description);
  final String label, description;

  static EchMode read(Map<String, dynamic> data, String key) =>
      values.firstWhere((mode) => mode.name == data[key],
          orElse: () => data['echEnabled'] == true ? strict : system);
}

class AppPreferences extends ChangeNotifier {
  static final instance = AppPreferences();
  static const channel = MethodChannel('dualforum/session');
  ThemeMode mode = ThemeMode.system;
  static const plainWhite = 0xffffffff;
  static const teal = 0xff27675d;
  int accent = plainWhite;
  bool get isPlain => accent == plainWhite;
  ThemeData themeFor(Brightness brightness) {
    if (!isPlain) {
      return ThemeData(useMaterial3: true, brightness: brightness,
          colorSchemeSeed: Color(accent));
    }
    final dark = brightness == Brightness.dark;
    final surface = dark ? const Color(0xff181818) : Colors.white;
    final scheme = ColorScheme.fromSeed(seedColor: Colors.grey,
        dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
        brightness: brightness).copyWith(
      surface: surface,
      surfaceContainerLow: surface,
      primary: dark ? const Color(0xffdddddd) : const Color(0xff373737),
      onPrimary: dark ? const Color(0xff202020) : Colors.white,
      primaryContainer: dark ? const Color(0xff343434) : const Color(0xffeeeeee),
      onPrimaryContainer: dark ? Colors.white : const Color(0xff222222),
      outlineVariant: dark ? const Color(0xff494949) : const Color(0xffdddddd),
    );
    return ThemeData(useMaterial3: true, colorScheme: scheme,
        scaffoldBackgroundColor: surface,
        appBarTheme: AppBarTheme(backgroundColor: surface, surfaceTintColor: Colors.transparent),
        navigationBarTheme: NavigationBarThemeData(backgroundColor: surface,
            indicatorColor: scheme.primaryContainer),
        badgeTheme: const BadgeThemeData(backgroundColor: Color(0xffb3261e), textColor: Colors.white));
  }
  bool autoUpdate = true;
  EchMode echV2 = EchMode.system, echLinux = EchMode.system;
  String language = 'zh';
  int startForum = 0;
  int fontSize = 1;
  double get fontScale => const [0.9, 1.0, 1.15, 1.3][fontSize];
  int lastUpdateCheck = 0;
  Future<void> load() async {
    try {
      final data =
          await channel.invokeMapMethod<String, dynamic>('getPreferences') ??
              {};
      mode = ThemeMode.values.firstWhere(
        (m) => m.name == data['theme'],
        orElse: () => ThemeMode.system,
      );
      final saved = (data['accent'] as int? ?? plainWhite) & 0xffffffff;
      // Older versions also saved their default teal when changing unrelated settings.
      accent = saved == teal && data['accentChosen'] != true ? plainWhite : saved;
      autoUpdate = data['autoUpdate'] as bool? ?? true;
      echV2 = EchMode.read(data, 'echV2');
      echLinux = EchMode.read(data, 'echLinux');
      language = data['language'] == 'en' ? 'en' : 'zh';
      UiLanguage.current = language;
      startForum = data['startForum'] == 1 ? 1 : 0;
      final size = data['fontSize'];
      fontSize = size is int && size >= 0 && size <= 3 ? size : 1;
      lastUpdateCheck = data['lastUpdateCheck'] as int? ?? 0;
    } on PlatformException {
      /* Use defaults when local storage is unavailable. */
    } on MissingPluginException {
      /* Other platforms require a storage bridge. */
    }
  }

  Future<void> save() async {
    UiLanguage.current = language;
    await channel.invokeMethod<void>('setPreferences', {
      'theme': mode.name,
      'accent': accent,
      'accentChosen': true,
      'autoUpdate': autoUpdate,
      'echV2': echV2.name,
      'echLinux': echLinux.name,
      'language': language,
      'startForum': startForum,
      'fontSize': fontSize,
      'lastUpdateCheck': lastUpdateCheck,
    });
    notifyListeners();
  }
}

class ReleaseInfo {
  final String version, notes;
  final Uri page;
  final List<dynamic> assets;
  const ReleaseInfo(this.version, this.notes, this.page, this.assets);
}

class AppUpdates {
  static bool busy = false;
  static bool get configured =>
      RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$').hasMatch(githubRepository);
  static bool newer(String candidate, String installed) {
    List<int>? parts(String s) {
      final match =
          RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:\+\d+)?$').firstMatch(s.trim());
      return match == null
          ? null
          : [for (var i = 1; i <= 3; i++) int.parse(match.group(i)!)];
    }

    final a = parts(candidate), b = parts(installed);
    if (a == null || b == null) return false;
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }

  static Future<ReleaseInfo?> latest() async {
    if (!configured) throw Exception('尚未配置发布仓库');
    final response = await http.get(
      Uri.https(
        'api.github.com',
        '/repos/$githubRepository/releases/latest',
      ),
      headers: {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'V2DO/$appVersion',
        'X-GitHub-Api-Version': '2022-11-28',
      },
    ).timeout(const Duration(seconds: 15));
    if (response.statusCode == 404) throw Exception('仓库尚无公开正式版本');
    if (response.statusCode == 403 || response.statusCode == 429)
      throw Exception('GitHub 请求受限，请稍后再试');
    if (response.statusCode != 200)
      throw Exception('检查更新失败（${response.statusCode}）');
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    if (data['draft'] == true || data['prerelease'] == true) return null;
    final version = data['tag_name'] as String? ?? '';
    if (!RegExp(r'^v?\d+\.\d+\.\d+(?:\+\d+)?$').hasMatch(version))
      throw Exception('发布版本号格式无法识别');
    if (!newer(version, appVersion)) return null;
    final page = Uri.tryParse(data['html_url'] as String? ?? '');
    if (page == null ||
        page.scheme != 'https' ||
        page.host != 'github.com' ||
        !page.path.startsWith('/$githubRepository/releases/'))
      throw Exception('发布地址无效');
    return ReleaseInfo(
      version,
      data['body'] as String? ?? '',
      page,
      data['assets'] as List<dynamic>? ?? [],
    );
  }

  static Map<String, dynamic> selectAsset(
    ReleaseInfo release,
    List<String> abis,
  ) {
    final version = release.version.replaceFirst(RegExp(r'^v'), '');
    for (final abi in [...abis, 'universal']) {
      if (!['arm64-v8a', 'armeabi-v7a', 'x86_64', 'universal'].contains(abi))
        continue;
      final name = 'V2DO-$version-$abi.apk';
      for (final asset in release.assets) {
        if (asset is! Map || asset['name'] != name) continue;
        final url = Uri.tryParse(
          asset['browser_download_url'] as String? ?? '',
        );
        final digest = asset['digest'] as String? ?? '';
        final size = asset['size'];
        if (url == null ||
            url.scheme != 'https' ||
            url.host != 'github.com' ||
            url.path !=
                '/$githubRepository/releases/download/${release.version}/$name' ||
            url.hasQuery ||
            url.hasFragment ||
            !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest) ||
            size is! int ||
            size <= 0 ||
            size > 209715200) continue;
        return {
          'url': url.toString(),
          'version': release.version,
          'digest': digest.substring(7),
          'size': size,
        };
      }
    }
    throw Exception('没有找到适合本设备且可校验的更新包');
  }

  static Future<void> check(
    BuildContext context, {
    bool automatic = false,
    @visibleForTesting Future<ReleaseInfo?> Function()? fetchRelease,
  }) async {
    final preferences = AppPreferences.instance;
    if (defaultTargetPlatform != TargetPlatform.android) {
      if (!automatic)
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: UiText('应用内更新目前仅支持 Android')));
      return;
    }
    if (busy) return;
    if (automatic &&
        (!configured ||
            !preferences.autoUpdate ||
            DateTime.now().millisecondsSinceEpoch -
                    preferences.lastUpdateCheck <
                const Duration(hours: 6).inMilliseconds)) return;
    if (!configured) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: UiText('尚未配置 GitHub 发布仓库，发布后即可启用更新提醒')),
      );
      return;
    }
    busy = true;
    try {
      final release = await (fetchRelease ?? latest)();
      preferences.lastUpdateCheck = DateTime.now().millisecondsSinceEpoch;
      await preferences.save();
      if (!context.mounted) return;
      if (release == null) {
        if (!automatic)
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: UiText('当前已是最新正式版本')));
        return;
      }
      final device = await AppPreferences.channel
          .invokeMapMethod<String, dynamic>('updateDevice');
      if (device?['supported'] != true) {
        if (!automatic && context.mounted) throw Exception('仅正式版支持应用内更新');
        return;
      }
      final asset = selectAsset(
        release,
        (device!['abis'] as List).cast<String>(),
      );
      if (!context.mounted) return;
      final shouldDownload = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: UiText('发现新版本 ${release.version}'),
          content: SingleChildScrollView(
            child: UiText(
              release.notes.trim().isEmpty
                  ? '是否下载并安装新版本？'
                  : '${release.notes.trim()}\n\n是否下载并安装新版本？',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const UiText('暂不更新'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const UiText('下载更新'),
            ),
          ],
        ),
      );
      if (shouldDownload != true || !context.mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(minutes: 5),
          content: UiText('正在下载 ${release.version}，请稍候…'),
        ),
      );
      final status = await AppPreferences.channel.invokeMethod<String>(
        'installUpdate',
        asset,
      );
      messenger.hideCurrentSnackBar();
      if (!context.mounted) return;
      if (status == 'permission') {
        final open = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const UiText('允许安装更新'),
            content: const UiText('Android 需要允许 V2DO 安装应用。开启后返回应用，再点击检查更新。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const UiText('稍后'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const UiText('前往设置'),
              ),
            ],
          ),
        );
        if (open == true)
          await AppPreferences.channel.invokeMethod<void>(
            'updateInstallPermission',
          );
      } else {
        messenger.showSnackBar(
          const SnackBar(content: UiText('更新包已下载，正在安装；如系统要求，请确认安装。')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      busy = false;
    }
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  int checkGeneration=0;
  @override
  void initState() {
    super.initState();
    Session.networkEpoch.addListener(resetEch);
  }
  void resetEch(){
    checkGeneration++;
    setState((){
      echResult.clear();
      checkingEch=false;
      echCheckedAt=null;
    });
  }
  @override
  void dispose(){
    Session.networkEpoch.removeListener(resetEch);
    super.dispose();
  }
  bool checkingEch = false;
  final echResult = <String, Map<Object?, Object?>>{};
  DateTime? echCheckedAt;
  static const hosts = {'www.v2ex.com': 'V2EX', 'linux.do': 'LINUX DO'};
  static const statusLabels = {
    'dns': '安全 DNS 查询失败',
    'atlas': '备用路由不可用',
    'tcp': 'TCP 连接失败',
    'tls': 'ECH 握手失败',
    'timeout': '检测超时',
    'trace': '未确认加密握手',
    'challenge': '需要网站验证',
    'invalid': '未识别到帖子列表',
    'ok': '通过',
  };

  String describe(Object? result) {
    if (result == null) return uiTr(context, '未检测');
    if (result is String && result.startsWith('HTTP ')) return result;
    return uiTr(context, statusLabels[result] ?? '连接失败');
  }

  Future<void> checkEch() async {
    if (checkingEch) return;
    final token=++checkGeneration;
    setState(() {
      checkingEch = true;
      echCheckedAt = null;
      echResult.clear();
    });
    await Future.wait(hosts.keys.map((host) async {
      Map<Object?, Object?> result;
      try {
        final report = await AppPreferences.channel.invokeMapMethod<Object?, Object?>(
            'echCheckHost', {'host': host}).timeout(const Duration(seconds: 35),
            onTimeout: () => {'trace': 'timeout'});
        result = report ?? {'trace': 'failed'};
      } catch (_) {
        result = {'trace': 'failed'};
      }
      if (mounted && token==checkGeneration) setState(() => echResult[host] = result);
    }));
    if (!mounted || token!=checkGeneration) return;
    setState(() {
      echCheckedAt = DateTime.now();
      checkingEch = false;
    });
  }

  Widget accessSummary(String host) {
    final index=host=='linux.do'?1:0;
    return ValueListenableBuilder<int>(
      valueListenable:Session.networkEpoch,
      builder:(context,_,__)=>ValueListenableBuilder<AccountState>(
        valueListenable:Accounts.states[index],
        builder:(context,account,_) {
          final feed=Session.feedResults[host];
          final state=account.loading?'检查中…':!account.verified?'暂未确认':account.account!=null?'已登录':'未登录';
          return Text([
            '${uiTr(context,"账号")} · ${uiTr(context,state)}',
            '${uiTr(context,"应用列表")} · ${feed==null?uiTr(context,"暂无记录"):uiTr(context,feed.status)}',
            if(feed!=null) TimeOfDay.fromDateTime(feed.time).format(context),
          ].join('  '),style:Theme.of(context).textTheme.bodySmall);
        }));
  }

  void showEchDetails() {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const UiText('检测详情'),
        content: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final host in hosts.keys) ...[
              Text(hosts[host]!, style: Theme.of(c).textTheme.titleSmall),
              if (echResult[host] case final report?) ...[
                Text('${uiTr(c, 'ECH 握手')} · ${describe(report['trace'])}'),
                Text('${uiTr(c, '匿名列表')} · ${describe(report['feed'])}'),
                Text([report['source'], report['protocol'], if (report['ms'] != null) "${report['ms']} ms"]
                    .whereType<String>().join(' · ')),
                if (report['feedSource'] != null && report['source'] != report['feedSource'])
                  Text("${uiTr(c, '列表路由')} · ${report['feedSource']}"),
              ],
              accessSummary(host),
              SelectableText('https://$host/cdn-cgi/trace\nhttps://$host${host == 'linux.do' ? '/latest.json' : '/?tab=all'}',
                  style: Theme.of(c).textTheme.bodySmall),
              const SizedBox(height: 12),
            ],
            const UiText('ECH 检测不携带 Cookie。匿名访问需要验证时，应用仍可能正常读帖。账号和应用列表显示最近一次实际检查结果，不额外请求。'),
            const SizedBox(height: 8),
            const UiText('安全 DNS：Google、Cloudflare、阿里。查询论坛域名的 HTTPS 和 A 记录，尝试通过 ECH 连接。'),
            const SizedBox(height: 8),
            const UiText('LINUX DO 的 DNS 配置或连接失败时，会尝试 Atlas 公开路由。'),
            const SelectableText('https://atlas.1molchuan.top/v1/routes'),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const UiText('知道了'))],
      ),
    );
  }

  Future<void> chooseMode(String host, EchMode current) async {
    final choice = await showModalBottomSheet<EchMode>(
        context: context, showDragHandle: true,
        builder: (c) => SafeArea(child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min, children: [
          Text(hosts[host]!, style: Theme.of(c).textTheme.titleMedium),
          for (final mode in EchMode.values)
            ListTile(
                title: UiText(mode.label),
                subtitle: UiText(mode.description),
                trailing: mode == current ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(c, mode)),
          const Padding(padding: EdgeInsets.all(16),
              child: UiText('登录和验证网页使用系统网络。')),
        ]))));
    if (choice == null || choice == current || !mounted) return;
    final prefs = AppPreferences.instance;
    if (host == 'linux.do') {
      prefs.echLinux = choice;
    } else {
      prefs.echV2 = choice;
    }
    await persist(context);
  }

  Widget forumNetwork(String host, EchMode mode) {
    final report = echResult[host];
    final trace = report?['trace'];
    final feed = report?['feed'];
    final ok = trace == 'ok' && feed == 'ok';
    final status = report == null ? uiTr(context, '检测中…')
        : ok ? uiTr(context, '匿名列表可读')
        : trace != 'ok' ? describe(trace)
        : '${uiTr(context, '握手通过')} · ${uiTr(context,'匿名列表')} · ${describe(feed)}';
    return InkWell(
      onTap: () => chooseMode(host, mode),
      child: Padding(padding: const EdgeInsets.symmetric(vertical: 9),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(hosts[host]!, style: Theme.of(context).textTheme.titleSmall)),
          UiText(mode.label),
          const Icon(Icons.chevron_right, size: 18),
        ]),
        if (report != null || checkingEch)
          Padding(padding: const EdgeInsets.only(top: 4),
              child: Text([status, if (report?['ms'] != null) "${report!['ms']} ms"].join(' · '),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: report != null && !ok && feed!='challenge' ? Theme.of(context).colorScheme.error : null))),
        if(report!=null || Session.feedResults.containsKey(host)) accessSummary(host),
      ])),
    );
  }

  Widget echCard(BuildContext context, AppPreferences prefs) => Card(
      margin: EdgeInsets.zero,
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        forumNetwork('www.v2ex.com', prefs.echV2),
        const Divider(height: 1),
        forumNetwork('linux.do', prefs.echLinux),
        if (echCheckedAt != null)
          Text('${uiTr(context, '上次检测')} ${TimeOfDay.fromDateTime(echCheckedAt!).format(context)}',
              style: Theme.of(context).textTheme.bodySmall),
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
          TextButton.icon(
              onPressed: checkingEch ? null : checkEch,
              icon: checkingEch
                  ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh, size: 18),
              label: const UiText('检测 ECH 连接')),
          TextButton(onPressed: checkingEch ? null : showEchDetails,
              child: const UiText('检测详情')),
        ]),
      ])));

  Future<void> resetApplication(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const UiText('重置 V2DO？'),
        content: const UiText(
          '将清除所有应用缓存、本地浏览记录、设置和未发布草稿，并退出 V2EX、LINUX DO 和 Imgur 登录。网站上的帖子、收藏及已保存到相册的图片不受影响。\n\n重置后应用会关闭，请重新打开。此操作无法撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const UiText('重置并退出'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await AppPreferences.channel.invokeMethod<void>('resetApplication');
    } catch (_) {
      if (context.mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: UiText('重置失败，请重试')));
    }
  }

  static Future<void> configureImgur(BuildContext context) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(builder: (_) => const ImgurAccountPage()),
    );
  }

  Future<void> persist(BuildContext context) async {
    try {
      await AppPreferences.instance.save();
    } catch (_) {
      if (context.mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: UiText('设置保存失败，请重试')));
    }
  }

  Widget sectionTitle(BuildContext context, String label) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 5),
        child: UiText(label,
            style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w600)),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppPreferences.instance,
        builder: (context, _) {
          final prefs = AppPreferences.instance;
          final valueStyle = Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontSize: 15,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              );
          const modes = {
            ThemeMode.system: '跟随系统',
            ThemeMode.light: '浅色',
            ThemeMode.dark: '深色',
          };
          return Scaffold(
            appBar: AppBar(title: const UiText('应用设置')),
            body: ListTileTheme(
              data: const ListTileThemeData(
                minVerticalPadding: 8,
                minLeadingWidth: 24,
                horizontalTitleGap: 12,
                contentPadding: EdgeInsets.symmetric(horizontal: 8),
              ),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  sectionTitle(context, '通用'),
                  ListTile(
                      leading: const Icon(Icons.language),
                      title: const UiText('语言 / Language'),
                      trailing: UiText(
                        prefs.language == 'en' ? 'English' : '简体中文',
                        style: valueStyle,
                      ),
                      onTap: () => showDialog<void>(
                          context: context,
                          builder: (c) => SimpleDialog(
                                  title: const UiText('语言 / Language'),
                                  children: [
                                    for (final entry in const {
                                      'zh': '简体中文',
                                      'en': 'English'
                                    }.entries)
                                      SimpleDialogOption(
                                          onPressed: () async {
                                            prefs.language = entry.key;
                                            Navigator.pop(c);
                                            await persist(context);
                                          },
                                          child: Text(
                                              '${prefs.language == entry.key ? '✓  ' : ''}${entry.value}')),
                                  ]))),
                  ListTile(
                    leading: const Icon(Icons.home_outlined),
                    title: const UiText('启动时打开'),
                    trailing: Text(prefs.startForum == 0 ? 'V2EX' : 'LINUX DO',
                        style: valueStyle),
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (c) => SimpleDialog(
                        title: const UiText('启动论坛'),
                        children: [
                          for (var i = 0; i < 2; i++)
                            SimpleDialogOption(
                              child: Text(
                                '${prefs.startForum == i ? '✓  ' : ''}${i == 0 ? 'V2EX' : 'LINUX DO'}',
                              ),
                              onPressed: () async {
                                prefs.startForum = i;
                                Navigator.pop(c);
                                await persist(context);
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                  sectionTitle(context, '网络连接'),
                  echCard(context, prefs),
                  ListTile(
                    leading: const Icon(Icons.manage_search_outlined),
                    title: const UiText('网络与登录诊断'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(context, MaterialPageRoute<void>(
                        builder: (_) => const LoginDiagnosticsPage())),
                  ),
                  ListTile(
                    leading: const Icon(Icons.add_photo_alternate_outlined),
                    title: const UiText('V2EX 图片上传 · Imgur'),
                    onTap: () => configureImgur(context),
                  ),
                  sectionTitle(context, '外观'),
                  ListTile(
                    leading: const Icon(Icons.brightness_6_outlined),
                    title: const UiText('颜色模式'),
                    trailing: UiText(modes[prefs.mode]!, style: valueStyle),
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (c) => SimpleDialog(
                        title: const UiText('颜色模式'),
                        children: [
                          for (final entry in modes.entries)
                            SimpleDialogOption(
                              onPressed: () async {
                                prefs.mode = entry.key;
                                Navigator.pop(c);
                                await persist(context);
                              },
                              child: Text(
                                '${prefs.mode == entry.key ? '✓  ' : ''}${uiTr(context, entry.value)}',
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.format_size),
                    title: const UiText('字体大小'),
                    trailing: UiText(
                      const ['较小', '标准', '较大', '特大'][prefs.fontSize],
                      style: valueStyle,
                    ),
                    onTap: () => showDialog<void>(
                      context: context,
                      builder: (c) => SimpleDialog(
                        title: const UiText('字体大小'),
                        children: [
                          for (var i = 0; i < 4; i++)
                            SimpleDialogOption(
                              onPressed: () async {
                                prefs.fontSize = i;
                                Navigator.pop(c);
                                await persist(context);
                              },
                              child: Text(
                                  '${prefs.fontSize == i ? '✓  ' : ''}${uiTr(context, const [
                                        '较小',
                                        '标准',
                                        '较大',
                                        '特大'
                                      ][i])}'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        const Icon(Icons.palette_outlined),
                        const SizedBox(width: 12),
                        const Expanded(child: UiText('主题色')),
                        Flexible(
                          flex: 2,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 208),
                            child: Row(children: [
                              for (final entry in {
                                AppPreferences.plainWhite: '简白',
                                AppPreferences.teal: '青绿',
                                0xff355bb3: '蓝色',
                                0xff7954a1: '紫色',
                                0xffa65627: '橙色',
                              }.entries)
                                Expanded(
                                  child: Semantics(
                                    label: uiTr(context, entry.value),
                                    selected: prefs.accent == entry.key,
                                    button: true,
                                    child: InkWell(
                                      onTap: () async {
                                        prefs.accent = entry.key;
                                        await persist(context);
                                      },
                                      child: SizedBox(
                                        height: 48,
                                        child: ExcludeSemantics(
                                          child: Center(
                                            child: Container(
                                              width: 28, height: 28,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                color: Color(entry.key),
                                                border: Border.all(color: Theme.of(context).colorScheme.outlineVariant)),
                                              child: prefs.accent == entry.key
                                                  ? Icon(Icons.check,
                                                      size: 19,
                                                      color: entry.key == AppPreferences.plainWhite ? Colors.black87 : Colors.white)
                                                  : null,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ]),
                          ),
                        ),
                      ],
                    ),
                  ),
                  sectionTitle(context, '更新'),
                  ListTile(
                    leading: const Icon(Icons.system_update_outlined),
                    title: const UiText('检查更新'),
                    subtitle: UiText(
                      AppUpdates.configured
                          ? '当前版本 $appVersion · GitHub Releases'
                          : '当前版本 $appVersion · 尚未配置发布仓库',
                    ),
                    onTap: () => AppUpdates.check(context),
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.notifications_none),
                    title: const UiText('自动检查更新'),
                    value: prefs.autoUpdate,
                    onChanged: (value) async {
                      prefs.autoUpdate = value;
                      await persist(context);
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: const UiText('关于 V2DO'),
                    onTap: () => showAboutDialog(
                      context: context,
                      applicationName: 'V2DO',
                      applicationVersion: appVersion,
                      applicationIcon: Image.asset(
                        'assets/exdo-icon.png',
                        width: 48,
                        height: 48,
                      ),
                      applicationLegalese: '第三方论坛客户端，与 V2EX、LINUX DO 官方无隶属关系。',
                      children: [
                        const UiText('使用 Flutter 构建，支持原生看帖、回复和多论坛账号管理。'),
                        if (AppUpdates.configured)
                          TextButton(
                            onPressed: () => openExternal(
                              Uri.https('github.com', '/$githubRepository'),
                            ),
                            child: const UiText('项目主页'),
                          ),
                      ],
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: const UiText('清理阅读缓存'),
                    subtitle: const UiText('保留登录、草稿和阅读记录'),
                    trailing:Text('${((ImageStore.instance.bytes+ReaderStore.instance.feedBytes)/1048576).toStringAsFixed(1)} MB'),
                    onTap: () async {
                      AvatarLoader.clear();
                      PaintingBinding.instance.imageCache.clear();
                      ReaderStore.instance.invalidate('');
                      await ImageStore.instance.clear();
                      await ReaderStore.instance.flushed;
                      if(!mounted || !context.mounted)return;
                      setState(() {});
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content:UiText('阅读缓存已清理')));
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.restart_alt),
                    title: const UiText('重置应用'),
                    subtitle: const UiText('清空缓存、设置及所有登录状态'),
                    onTap: () => resetApplication(context),
                  ),
                ],
              ),
            ),
          );
        },
      );
}
