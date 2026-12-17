import 'ui_text.dart';
import 'editor_tools.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:html/parser.dart' as html_parser;
import 'imgur_session.dart';
import 'dart:async';
import 'package:flutter/rendering.dart' show RenderAbstractViewport, RenderBox;
import 'reading_position.dart';
import 'reader_store.dart';
import 'floor_picker.dart';
import 'image_store.dart';
import 'dart:io' show Directory;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'forum.dart';
import 'avatar.dart';
import 'account.dart';
import 'scrolling.dart';
import 'perf_probe.dart';
import 'check_in.dart';
import 'section_picker.dart';
import 'site_view.dart';
import 'settings.dart';
import 'notifications.dart';
import 'notifications_page.dart';
import 'uploads.dart';
import 'image_preview.dart';
import 'social_bar.dart';
import 'profile_page.dart';
import 'new_topic.dart';
import 'session.dart';
import 'linux_login.dart';
import 'relations_page.dart';
import 'relations.dart';
import 'recent.dart';
import 'v2_wallet.dart';
import 'v2_thread_settings.dart';
import 'v2_search.dart';

class ThreadLines extends CustomPainter {
  final List<({int from, int to, int lane, Color color})> lines;
  final int row;
  const ThreadLines(this.lines, this.row);
  @override
  void paint(Canvas canvas, Size size) {
    for (final line in lines) {
      if (row < line.from || row > line.to) continue;
      final x = 16.0 + line.lane * 5;
      final paint = Paint()
        ..color = line.color
        ..strokeWidth = 1.4
        ..style = PaintingStyle.stroke;
      final mid = size.height / 2;
      if (row == line.from) {
        final path = Path()
          ..moveTo(42, mid)
          ..lineTo(x + 6, mid)
          ..quadraticBezierTo(x, mid, x, mid + 6)
          ..lineTo(x, size.height);
        canvas.drawPath(path, paint);
      } else if (row == line.to) {
        final path = Path()
          ..moveTo(x, 0)
          ..lineTo(x, mid - 6)
          ..quadraticBezierTo(x, mid, x + 6, mid)
          ..lineTo(42, mid);
        canvas.drawPath(path, paint);
      } else {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant ThreadLines old) =>
      old.lines != lines || old.row != row;
}

class TreeReplyLines extends CustomPainter {
  final List<Post> posts;
  final int row;
  final Color color;
  const TreeReplyLines(this.posts, this.row, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final byId = {for (var i = 0; i < posts.length; i++) posts[i].id: i};
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    for (var child = 0; child < posts.length; child++) {
      final parent = byId[posts[child].parentId];
      if (parent == null || parent >= child || row < parent || row > child)
        continue;
      final depth = posts[parent].threadDepth.clamp(0, 3);
      final x = 12.0 + depth * 22;
      final y1 =
          row == parent ? (size.height - 10).clamp(0.0, size.height) : 0.0;
      final y2 = row == child ? 18.0.clamp(0.0, size.height) : size.height;
      if (row == child && y2 >= y1 + 8) {
        final path = Path()
          ..moveTo(x, y1)
          ..lineTo(x, y2 - 8)
          ..quadraticBezierTo(x, y2, x + 8, y2)
          ..lineTo(x + 10, y2);
        canvas.drawPath(path, paint);
      } else if (y2 >= y1) {
        canvas.drawLine(Offset(x, y1), Offset(x, y2), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant TreeReplyLines old) =>
      old.posts != posts || old.row != row || old.color != color;
}

List<({int from, int to, int lane, Color color})> threadLines(
    List<Post> posts) {
  final positions = {for (var i = 0; i < posts.length; i++) posts[i].id: i};
  final laneEnds = <int>[];
  final result = <({int from, int to, int lane, Color color})>[];
  for (var i = 0; i < posts.length; i++) {
    final parent = positions[posts[i].parentId];
    if (!['c', 'd', 'f'].contains(posts[i].threadStyle) ||
        parent == null ||
        parent >= i) continue;
    var lane = laneEnds.indexWhere((end) => end < parent);
    if (lane < 0) {
      lane = laneEnds.length;
      laneEnds.add(i);
    } else {
      laneEnds[lane] = i;
    }
    if (lane >= 5) lane = 4;
    var root = posts[parent].id;
    final seen = <int>{};
    while (seen.add(root)) {
      final index = positions[root];
      final ancestor = index == null ? null : posts[index].parentId;
      if (ancestor == null || !positions.containsKey(ancestor)) break;
      root = ancestor;
    }
    final colors = [
      Colors.teal,
      Colors.blue,
      Colors.deepOrange,
      Colors.purple,
      Colors.indigo
    ];
    result.add((
      from: parent,
      to: i,
      lane: lane,
      color: colors[root.abs() % colors.length]
    ));
  }
  return result;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Session.monitorNetwork();
  await Future.wait([AppPreferences.instance.load(), RecentStore.instance.load(),
    Accounts.load(), ReaderStore.instance.init()]);
  final dir = ReaderStore.instance.directory;
  if (dir != null) unawaited(ImageStore.instance.init(Directory('${dir.path}/media')));
  runApp(const ForumApp());
}

class ForumApp extends StatelessWidget {
  const ForumApp({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: AppPreferences.instance,
      builder: (context, _) => MaterialApp(
          title: 'V2DO',
          locale: Locale(AppPreferences.instance.language),
          supportedLocales: const [Locale('zh'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          themeMode: AppPreferences.instance.mode,
          scrollBehavior: const ExdoScrollBehavior(),
          builder: (context, child) {
            final systemScaler = MediaQuery.textScalerOf(context);
            final content = MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: AppTextScaler(
                    systemScaler, AppPreferences.instance.fontScale),
              ),
              child: child!,
            );
            return const bool.fromEnvironment('PERF_TRACE')
                ? PerfProbe(child: content)
                : content;
          },
          debugShowCheckedModeBanner: false,
          theme: AppPreferences.instance.themeFor(Brightness.light),
          darkTheme: AppPreferences.instance.themeFor(Brightness.dark),
          home: const HomePage()));
}

class AppTextScaler extends TextScaler {
  const AppTextScaler(this.system, this.factor);
  final TextScaler system;
  final double factor;

  @override
  double scale(double fontSize) => system.scale(fontSize) * factor;

  @override
  double get textScaleFactor => system.scale(1) * factor;
}

Future<bool> authenticate(BuildContext context, Forum forum) async {
  if (forum.discourse) {
    if (Session.linuxLoginOpen) return false;
    Session.linuxLoginOpen = true;
    Session.cancelRecovery();
    try {
      return await Navigator.push<bool>(context,
          MaterialPageRoute(builder: (_) => LinuxLoginPage(forum))) == true;
    } finally {
      Session.linuxLoginOpen = false;
    }
  }
  final completed = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
          builder: (_) => Scaffold(
              appBar: AppBar(title: UiText('${forum.name} · 登录与验证'), actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context,true),
                    child: const UiText('完成'))
              ]),
              body: SafeArea(
                  child: SiteView(
                      forum.url('/signin'))))));
  if (completed!=true) return false;
  await UnreadMessages.refreshWithAccount(forum, afterLogin: true);
  if (!forum.discourse &&
      context.mounted &&
      Accounts.states[0].value.account != null) await showCheckIn(context);
  return true;
}

Future<void> showCheckIn(BuildContext context) async {
  String? message;
  try {
    message = await DailyCheckIn.run();
  } catch (e) {
    message = 'V2EX 自动签到：$e';
  }
  if (context.mounted && message != null)
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: UiText(message), duration: const Duration(seconds: 6)));
}

class ForumAccountButton extends StatelessWidget {
  final AccountState state;
  final bool linux;
  final VoidCallback onPressed;
  const ForumAccountButton({super.key, required this.state,
      required this.linux, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final refreshing = linux && state.loading;
    final account = state.account;
    return TextButton.icon(
      onPressed: onPressed,
      icon: SizedBox.square(
        dimension: 28,
        child: Stack(alignment: Alignment.center, children: [
          if (account != null)
            UserAvatar(account.avatar, account.username, size: 24)
          else if (!refreshing)
            const Icon(Icons.account_circle_outlined, size: 22),
          if (refreshing)
            Positioned.fill(child: CircularProgressIndicator(
                strokeWidth: 2, semanticsLabel: uiTr(context, '正在刷新账号'))),
        ]),
      ),
      label: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 75),
          child: UiText(refreshing && account == null ? '刷新中…' : state.label,
              maxLines: 1, overflow: TextOverflow.ellipsis)),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomeState();
}

class _HomeState extends State<HomePage> with WidgetsBindingObserver {
  Timer? messageTimer;
  bool accountBusy = false;
  late final opened = <int>{selected};
  final lastPoll = <int,DateTime>{};
  void retryAccount() {
    final failed=Accounts.states[selected].value.failedNetwork;
    if (failed==null || failed==Session.networkEpoch.value || !Session.online ||
        WidgetsBinding.instance.lifecycleState!=AppLifecycleState.resumed) return;
    lastPoll.remove(selected);
    poll();
  }
  void poll({bool first = false}) {
    final i = selected;
    final forum = forums[i];
    if (accountBusy || (forum.discourse && Session.linuxLoginOpen)) return;
    final last = lastPoll[i];
    if (!first && last != null && DateTime.now().difference(last).inSeconds < 90) return;
    lastPoll[i] = DateTime.now();
    if (first && i == 0) showCheckIn(context);
    UnreadMessages.refreshWithAccount(forum, automatic: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      keys[selected].currentState?.retryAfterNetworkChange();
      retryAccount();
      poll();
    }
  }

  @override
  void dispose() {
    messageTimer?.cancel();
    Session.networkEpoch.removeListener(retryAccount);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Session.networkEpoch.addListener(retryAccount);
    messageTimer = Timer.periodic(const Duration(seconds: 90), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) poll();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      poll(first: true);
      AppUpdates.check(context, automatic: true);
    });
  }

  late int selected = AppPreferences.instance.startForum;
  final keys = [GlobalKey<_FeedState>(), GlobalKey<_FeedState>()];
  final scaffold = GlobalKey<ScaffoldState>();
  double drawerDrag = 0;
  Future<void> signIn(int i) async {
    final forum = forums[i];
    final original = readerScope(forum);
    if (!await authenticate(context,forum)) return;
    if (mounted && original == readerScope(forum)) keys[i].currentState?.reload();
  }
  Future<void> accountMenu(int i) async {
    if (accountBusy) return;
    final forum = forums[i];
    final state = Accounts.states[i].value;
    if (state.needsLogin || (state.account == null && state.verified)) {
      await signIn(i);
      return;
    }
    if (!mounted) return;
    final action = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (c) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                  leading: UserAvatar(state.account?.avatar ?? '',
                      state.account?.username ?? ''),
                  title: UiText(state.account?.username ?? '账号'),
                  subtitle: UiText(state.verified && state.account != null
                      ? '${forum.name} · 已登录'
                      : forum.name)),
              ListTile(
                  leading: const Icon(Icons.refresh),
                  title: const UiText('刷新登录状态'),
                  onTap: () => Navigator.pop(c, 'refresh')),
              if (state.account != null) ...[
                ListTile(
                    leading: const Icon(Icons.person_outline),
                    title: const UiText('我的资料与主题'),
                    onTap: () => Navigator.pop(c, 'profile')),
                if (!forum.discourse)
                  ListTile(
                      leading:
                          const Icon(Icons.account_balance_wallet_outlined),
                      title: const UiText('签到与余额'),
                      onTap: () => Navigator.pop(c, 'wallet')),
                ListTile(
                    leading: const Icon(Icons.bookmark_outline),
                    title: const UiText('我的收藏'),
                    onTap: () => Navigator.pop(c, 'bookmarks')),
                if (!forum.discourse)
                  ListTile(
                      leading: const Icon(Icons.people_outline),
                      title: const UiText('我的关注'),
                      onTap: () => Navigator.pop(c, 'relations')),
                ListTile(
                    leading: const Icon(Icons.switch_account_outlined),
                    title: const UiText('切换账号'),
                    subtitle: const UiText('退出当前账号并打开登录页'),
                    onTap: () => Navigator.pop(c, 'switch')),
                ListTile(
                    leading: const Icon(Icons.logout),
                    title: UiText('退出 ${forum.name}'),
                    onTap: () => Navigator.pop(c, 'logout')),
              ],
              if (state.account == null || (forum.discourse && !state.verified && !state.loading))
                ListTile(
                    leading: const Icon(Icons.login),
                    title: const UiText('登录 / 验证'),
                    onTap: () => Navigator.pop(c, 'login')),
            ])));
    if (action == null || !mounted) return;
    if (action == 'wallet') {
      await Navigator.push(context,
          MaterialPageRoute<void>(builder: (_) => V2WalletPage(forum)));
      return;
    }
    if (action == 'relations') {
      await Navigator.push(context,
          MaterialPageRoute<void>(builder: (_) => const RelationsPage()));
      keys[i].currentState?.reload();
      return;
    }
    if (action == 'profile' || action == 'bookmarks') {
      await Navigator.push(
          context,
          MaterialPageRoute<void>(
              builder: (_) => ProfilePage(forum, state.account!.username,
                  initial: action == 'bookmarks' ? 'bookmarks' : 'topics')));
      return;
    }
    if (action == 'refresh') {
      await UnreadMessages.refreshWithAccount(forum);
      if (mounted && Accounts.states[i].value.error != null) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: UiText(Accounts.states[i].value.error!)));
      }
      return;
    }
    if (action == 'login') {
      await signIn(i);
      return;
    }
    setState(() => accountBusy = true);
    try {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: UiText('正在退出账号…')));
      await Accounts.logout(forum);
      await UnreadMessages.refresh(forum);
      ReaderStore.instance.invalidate('${forum.host}/');
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      if (action == 'switch') {
        await signIn(i);
      } else {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: UiText('已退出 ${forum.name}')));
      }
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: UiText(e.toString())));
    } finally {
      if (mounted) setState(() => accountBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      key: scaffold,
      drawer: Drawer(
          width:
              (MediaQuery.sizeOf(context).width * .84).clamp(0, 360).toDouble(),
          child: SafeArea(
              child: RecentPage(forums[selected],
                  key: ValueKey(forums[selected].host),
                  login: () async {
                    await authenticate(context, forums[selected]);
                  },
                  back: () => scaffold.currentState?.closeDrawer(),
                  drafts: () {
                    final forum = forums[selected];
                    scaffold.currentState?.closeDrawer();
                    openDrafts(context,forum);
                  },
                  open: (topic, sequence) {
                    final forum = forums[selected];
                    scaffold.currentState?.closeDrawer();
                    Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                            builder: (_) =>
                                TopicPage(forum, topic, sequence: sequence)));
                  },
                  choose: (section) {
                    scaffold.currentState?.closeDrawer();
                    keys[selected].currentState?.choose(section);
                  }))),
      appBar: AppBar(
          toolbarHeight: 48,
          automaticallyImplyLeading: false,
          title: ForumTitle(forums[selected]),
          actions: [
            ValueListenableBuilder<int?>(
                valueListenable: UnreadMessages.counts[selected],
                builder: (context, count, _) => IconButton(
                    tooltip: uiTr(context,
                        count == null ? '消息 · 未读数待刷新' : '消息 · $count 条未读'),
                    icon: Badge(
                        isLabelVisible: count != null && count > 0,
                        label: Text(count != null && count > 99
                            ? '99+'
                            : '${count ?? 0}'),
                        child:
                            const Icon(Icons.notifications_outlined, size: 22)),
                    onPressed: () async {
                      final forum = forums[selected];
                      await Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                              builder: (_) => NotificationsPage(forum)));
                    })),
            ValueListenableBuilder<AccountState>(
                valueListenable: Accounts.states[selected],
                builder: (context, state, _) => ForumAccountButton(
                    state: state,
                    linux: forums[selected].discourse,
                    onPressed: () => accountMenu(selected))),
            IconButton(
                tooltip: uiTr(context, '应用设置'),
                icon: const Icon(Icons.settings_outlined, size: 22),
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                        builder: (_) => const SettingsPage()))),
          ]),
      body: SafeArea(
          child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragStart: (_) => drawerDrag = 0,
              onHorizontalDragUpdate: (event) {
                drawerDrag += event.delta.dx;
                if (drawerDrag > 48) {
                  drawerDrag = -10000;
                  scaffold.currentState?.openDrawer();
                }
              },
              child: IndexedStack(index: selected, children: [
                for (var i = 0; i < 2; i++)
                  if (opened.contains(i)) Feed(forums[i], key: keys[i], active:i==selected)
                  else const SizedBox.shrink()
              ]))),
      floatingActionButton: Column(mainAxisSize: MainAxisSize.min, children: [
        FloatingActionButton.small(
            heroTag: 'search',
            tooltip: uiTr(context, '搜索'),
            onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                    builder: (_) => ForumSearchPage(forums[selected]))),
            child: const Icon(Icons.search)),
        const SizedBox(height: 8),
        FloatingActionButton.small(
            heroTag: 'compose',
            tooltip: uiTr(context, '发帖'),
            child: const Icon(Icons.edit_outlined),
            onPressed: () async {
              final forum = forums[selected];
              final result = await Navigator.push<Topic>(
                  context,
                  MaterialPageRoute(
                      builder: (_) =>
                          Composer(forum, const Topic(0, ''), creating: true)));
              if (result != null && context.mounted) {
                keys[selected].currentState?.reload();
                await Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => TopicPage(forum, result)));
              }
            }),
      ]),
      bottomNavigationBar: NavigationBar(
          height: 58,
          selectedIndex: selected,
          onDestinationSelected: (i) {
            if (i == selected) return;
            final first = opened.add(i);
            setState(() => selected = i);
            if(!first) retryAccount();
            poll(first: first);
          },
          destinations: [
            for (final forum in forums)
              NavigationDestination(
                  icon: ValueListenableBuilder<int?>(
                      valueListenable:
                          UnreadMessages.counts[Accounts.index(forum)],
                      builder: (context, count, _) => Badge(
                          isLabelVisible: count != null && count > 0,
                          child: ForumIcon(forum))),
                  label: forum.name),
          ]));
}

class ForumSearchPage extends StatefulWidget {
  final Forum forum;
  const ForumSearchPage(this.forum, {super.key});
  @override
  State<ForumSearchPage> createState() => _ForumSearchPageState();
}

class _ForumSearchPageState extends State<ForumSearchPage> {
  final query = TextEditingController();
  final scroll = ScrollController();
  List<Topic> results = [];
  String activeQuery = '', error = '';
  String? searchAction;
  int page = 0, generation = 0;
  bool loading = false, more = false, searched = false;
  int sovOffset = 0;
  late final Future<List<ForumSection>> nodes;

  @override
  void initState() {
    super.initState();
    nodes = widget.forum.discourse
        ? Future.value([])
        : widget.forum.sections('node');
    scroll.addListener(() {
      if (scroll.position.extentAfter < 500 && more && !loading)
        search(next: true);
    });
  }

  @override
  void dispose() {
    query.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> search({bool next = false}) async {
    final text = next ? activeQuery : query.text.trim();
    if (text.isEmpty || (next && loading)) return;
    if (!widget.forum.discourse) {
      final token = next ? generation : ++generation;
      final offset = next ? sovOffset : 0;
      setState(() {
        loading = true;
        error = '';
        if (!next) {
          activeQuery = text;
          results = [];
          more = false;
          searched = true;
        }
      });
      try {
        final found = await Sov2exSearch.search(text, offset: offset);
        if (!mounted || token != generation) return;
        setState(() {
          final ids = results.map((p) => p.id).toSet();
          results.addAll(found.topics.where((p) => ids.add(p.id)));
          sovOffset = offset + 20;
          more = found.hasMore;
          loading = false;
        });
      } catch (e) {
        if (mounted && token == generation)
          setState(() {
            error = 'SoV2EX 搜索失败：$e';
            loading = false;
            more = false;
          });
      }
      return;
    }
    final token = next ? generation : ++generation;
    final targetPage = next ? page + 1 : 1;
    searchAction = null;
    setState(() {
      loading = true;
      error = '';
      if (!next) {
        activeQuery = text;
        results = [];
        more = false;
        searched = true;
      }
    });
    try {
      final uri = widget.forum
          .url('/search.json')
          .replace(queryParameters: {'q': text, 'page': '$targetPage'});
      final data = decodeResponse(await widget.forum
          .transport(uri, headers: {'Accept': 'application/json'}));
      final topics = <int, Map>{
        for (final t in data['topics'] as List? ?? [])
          if (t['id'] is int) t['id'] as int: t as Map
      };
      final posts = data['posts'] as List? ?? [];
      final rows = <Topic>[];
      final seen = <int>{...results.map((e) => e.id)};
      for (final p in posts) {
        final id = p['topic_id'];
        final topic = topics[id];
        if (id is! int || topic == null || !seen.add(id)) continue;
        rows.add(Topic(id, topic['title']?.toString() ?? '',
            author: p['username']?.toString() ?? '',
            activityExcerpt:
                html_parser.parseFragment(p['blurb']?.toString() ?? '').text ??
                    '',
            createdAt: parseTime(p['created_at']),
            replies: ((topic['posts_count'] as int?) ?? 1) - 1));
      }
      if (!mounted || token != generation) return;
      setState(() {
        results.addAll(rows);
        page = targetPage;
        more = data['grouped_search_result']?['more_full_page_results'] == true;
        loading = false;
      });
    } catch (e) {
      if (mounted && token == generation)
        setState(() {
          error = e.toString();
          searchAction = ForumError.actionFor(e);
          loading = false;
          more = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: UiText('${widget.forum.name} 搜索')),
      body: Column(children: [
        Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
                controller: query,
                autofocus: true,
                onChanged: widget.forum.discourse
                    ? null
                    : (_) => setState(() {
                          generation++;
                          results = [];
                          more = false;
                          searched = false;
                          error = '';
                          loading = false;
                        }),
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => search(),
                decoration: InputDecoration(
                    hintText: uiTr(context,
                        widget.forum.discourse ? '搜索帖子' : '搜索节点，或输入 @用户名'),
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: IconButton(
                        tooltip: uiTr(context, '搜索'),
                        onPressed: search,
                        icon: const Icon(Icons.arrow_forward)),
                    border: const OutlineInputBorder()))),
        if (error.isNotEmpty)
          Padding(padding: const EdgeInsets.all(12), child: Wrap(children:[
            UiText(error),
            if (widget.forum.discourse && searchAction != null)
              TextButton(onPressed: () async {
                if (await authenticate(context,widget.forum) && mounted) search();
              },child: UiText(searchAction!)),
          ])),
        if (!widget.forum.discourse)
          Expanded(
              child: FutureBuilder<List<ForumSection>>(
                  future: nodes,
                  builder: (context, snapshot) {
                    final text = query.text.trim();
                    if (text.isEmpty)
                      return const Center(child: UiText('输入节点名称或 @用户名'));
                    if (text.startsWith('@')) {
                      final name = text.substring(1).trim();
                      if (!RegExp(r'^[A-Za-z0-9_]{1,40}$').hasMatch(name))
                        return const Center(child: UiText('请输入有效的用户名'));
                      return ListView(controller: scroll, children: [
                        ListTile(
                            leading: const Icon(Icons.person_outline),
                            title: Text('@$name'),
                            subtitle: const UiText('查看用户资料'),
                            onTap: () =>
                                openMember(context, widget.forum, name))
                      ]);
                    }
                    if (snapshot.connectionState != ConnectionState.done)
                      return const Center(child: CircularProgressIndicator());
                    if (snapshot.hasError)
                      return const Center(child: UiText('节点列表加载失败，请稍后重试'));
                    final lower = text.toLowerCase();
                    final matches = (snapshot.data ?? [])
                        .where((s) =>
                            s.id.toLowerCase().contains(lower) ||
                            s.name.toLowerCase().contains(lower))
                        .toList();
                    return ListView(children: [
                      const Padding(
                          padding: EdgeInsets.fromLTRB(16, 12, 16, 6),
                          child: UiText('节点',
                              style: TextStyle(fontWeight: FontWeight.bold))),
                      if (matches.isEmpty)
                        const ListTile(title: UiText('没有匹配的节点')),
                      for (final node in matches.take(30))
                        ListTile(
                            leading: const Icon(Icons.tag),
                            title: Text(node.name),
                            subtitle: Text(node.id),
                            onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                    builder: (_) => Scaffold(
                                        appBar: AppBar(title: Text(node.name)),
                                        body: SafeArea(
                                            child: Feed(widget.forum,
                                                initialSection: node)))))),
                      Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(children: [
                            FilledButton.tonalIcon(
                                onPressed: loading ? null : () => search(),
                                icon: const Icon(Icons.search, size: 18),
                                label: const UiText('SoV2EX 搜索帖子')),
                          ])),
                      if (searched) ...[
                        const Padding(
                            padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
                            child: UiText('SoV2EX 帖子',
                                style: TextStyle(fontWeight: FontWeight.bold))),
                        if (error.isNotEmpty)
                          Padding(
                              padding: const EdgeInsets.all(12),
                              child: UiText(error)),
                        for (final topic in results)
                          ListTile(
                              title: Text(topic.title,
                                  maxLines: 2, overflow: TextOverflow.ellipsis),
                              subtitle: Text(
                                  [topic.author, topic.activityExcerpt]
                                      .where((s) => s.isNotEmpty)
                                      .join(' · '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis),
                              trailing: TimeLabel(topic.createdAt),
                              onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                      builder: (_) =>
                                          TopicPage(widget.forum, topic)))),
                        if (loading)
                          const Center(
                              child: Padding(
                                  padding: EdgeInsets.all(16),
                                  child: CircularProgressIndicator())),
                        if (!loading && error.isEmpty && results.isEmpty)
                          const ListTile(title: UiText('没有找到帖子')),
                        if (more && !loading)
                          TextButton(
                              onPressed: () => search(next: true),
                              child: const UiText('加载更多')),
                      ],
                      const Padding(
                          padding: EdgeInsets.all(16),
                          child: UiText('SoV2EX 是第三方搜索服务，搜索结果和索引更新可能有所延迟。',
                              style: TextStyle(fontSize: 12)))
                    ]);
                  }))
        else
          Expanded(
              child: ListView.builder(
                  controller: scroll,
                  itemCount: results.length + 1,
                  itemBuilder: (context, i) {
                    if (i == results.length)
                      return Padding(
                          padding: const EdgeInsets.all(18),
                          child: Center(
                              child: loading
                                  ? const CircularProgressIndicator()
                                  : UiText(searched &&
                                          results.isEmpty &&
                                          error.isEmpty
                                      ? '没有找到结果'
                                      : more
                                          ? '继续下滑加载'
                                          : '')));
                    final topic = results[i];
                    return ListTile(
                        title: Text(topic.title,
                            maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                            [topic.author, topic.activityExcerpt]
                                .where((s) => s.isNotEmpty)
                                .join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis),
                        trailing: Text('${topic.replies}'),
                        onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                                builder: (_) =>
                                    TopicPage(widget.forum, topic))));
                  }))
      ]));
}

class _FeedTab extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onPressed;
  const _FeedTab(this.label, {required this.selected, required this.onPressed});
  @override
  Widget build(BuildContext context) {
    final plain = AppPreferences.instance.isPlain;
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: SizedBox(
          height: 32,
          child: TextButton(
              style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  backgroundColor: selected && !plain
                      ? scheme.secondaryContainer
                      : null,
                  padding: const EdgeInsets.symmetric(horizontal: 9)),
              onPressed: onPressed,
              child: !plain ? UiText(label) : Stack(
                  alignment: Alignment.bottomCenter,
                  children: [
                    Padding(padding: const EdgeInsets.symmetric(vertical: 3),
                        child: UiText(label, style: TextStyle(
                            color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w400))),
                    if (selected) Container(width: 16, height: 2,
                        decoration: BoxDecoration(color: scheme.onSurface,
                            borderRadius: BorderRadius.circular(1))),
                  ]))));
  }
}

class Feed extends StatefulWidget {
  final Forum forum;
  final ForumSection? initialSection;
  final bool active;
  const Feed(this.forum, {super.key, this.initialSection, this.active=true});
  @override
  State<Feed> createState() => _FeedState();
}

class _FeedState extends State<Feed> with AutomaticKeepAliveClientMixin {
  final reader = ReaderStore.instance;
  late String scope = readerScope(widget.forum);
  String get feedKey => '${scope}list/$linuxList/${section?.kind}/${section?.id}/${section?.slug}/$hot';
  void updateRead() { if(mounted) setState(() {}); }
  void accountChanged() {
    final next = readerScope(widget.forum);
    if (next == scope || !mounted) return;
    widget.forum.clearCategoryCache();
    scope = next;
    if (widget.forum.discourse) section = null;
    topics = [];
    reload();
  }
  @override
  bool get wantKeepAlive => true;
  late Future<List<ForumSection>> channels;
  void choose(ForumSection choice) {
    RecentStore.instance.choose(widget.forum, choice);
    setState(() {
      section = choice.kind == 'all'
          ? (widget.forum.discourse ? null : const ForumSection('all','全部','tab'))
          : choice;
      hot = false;
    });
    if (scroll.hasClients) scroll.jumpTo(0);
    reload();
  }

  final scroll = ScrollController();
  bool moreFailed = false;
  void nearEnd() {
    if (scroll.hasClients &&
        scroll.position.extentAfter < 600 &&
        !loading &&
        !more &&
        !moreFailed &&
        hasMore) loadMore();
  }

  @override
  void dispose() {
    Session.networkEpoch.removeListener(retryAfterNetworkChange);
    reader.removeListener(updateRead);
    Accounts.states[Accounts.index(widget.forum)].removeListener(accountChanged);
    Relations.changes.removeListener(reload);
    scroll.dispose();
    super.dispose();
  }

  ForumSection? section;
  Future<void> pickSection() async {
    final choice = await showModalBottomSheet<ForumSection>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => FractionallySizedBox(
            heightFactor: .85, child: SectionPicker(widget.forum)));
    if (choice == null || !mounted) return;
    choose(choice);
  }

  List<Topic> topics = [];
  Widget modeTab((String,String) item) => _FeedTab(item.$2,
      selected:linuxList==item.$1,
      onPressed:(){
        setState(()=>linuxList=item.$1);
        if(scroll.hasClients) scroll.jumpTo(0);
        reload();
      });
  String linuxList = 'latest';
  bool loading = true, more = false, hot = false, hasMore = true;
  int page = 0, generation = 0;
  String? error;
  bool errorNeedsLogin = false;
  int? failedEpoch;
  bool failedNextPage = false;
  void retryAfterNetworkChange() {
    if (!mounted || !widget.active || !Session.online || Session.linuxLoginOpen ||
        failedEpoch == null || failedEpoch == Session.networkEpoch.value ||
        loading || refreshing || more) return;
    final state=WidgetsBinding.instance.lifecycleState;
    if(state!=null && state!=AppLifecycleState.resumed) return;
    failedEpoch=null;
    if (failedNextPage) {
      loadMore();
    } else {
      if(!widget.forum.discourse && widget.initialSection==null) {
        channels=widget.forum.sections('tab');
      }
      reload(pull:topics.isNotEmpty);
    }
  }

  @override
  void didUpdateWidget(covariant Feed oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.active && widget.active) retryAfterNetworkChange();
  }

  @override
  void initState() {
    super.initState();
    Session.networkEpoch.addListener(retryAfterNetworkChange);
    channels = widget.forum.discourse
        ? Future.value([])
        : widget.forum.sections('tab');
    if (!widget.forum.discourse)
      section = widget.initialSection ?? const ForumSection('all', '全部', 'tab');
    scroll.addListener(nearEnd);
    reader.addListener(updateRead);
    Accounts.states[Accounts.index(widget.forum)].addListener(accountChanged);
    if (!widget.forum.discourse) Relations.changes.addListener(reload);
    reload();
  }

  bool refreshing = false;
  bool verification = false;
  String? accessNotice;
  String get accessAction => verification ? '去验证' : '去登录';
  Future<void> verifyAccess() async {
    final previous = generation;
    if (!await authenticate(context,widget.forum)) return;
    // An account change already schedules a reload in accountChanged().
    if(mounted && previous == generation) await reload(pull:topics.isNotEmpty);
  }

  Widget recoveryStatus() => ValueListenableBuilder<bool>(
    valueListenable:Session.recoveringFeed,
    builder:(context,active,_) {
      final recovering = widget.forum.discourse && active && (refreshing || loading || more);
      if (!recovering && accessNotice == null) return const SizedBox.shrink();
      final scheme=Theme.of(context).colorScheme;
      return Material(color:scheme.surfaceContainerLow,child:Padding(
        padding:const EdgeInsets.symmetric(horizontal:12,vertical:4),
        child:Row(children:[
          if (recovering)
            const SizedBox.square(dimension:14,child:CircularProgressIndicator(strokeWidth:1.6))
          else Icon(Icons.info_outline,size:16,color:scheme.onSurfaceVariant),
          const SizedBox(width:8),
          Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            UiText(recovering ? (topics.isEmpty?'正在恢复网站访问…':'正在恢复网站访问，暂时显示缓存…')
                : accessNotice!,style:Theme.of(context).textTheme.bodySmall),
            if(!recovering && topics.isNotEmpty)
              UiText('当前显示缓存',style:Theme.of(context).textTheme.labelSmall),
          ])),
          if (!recovering) ...[
            TextButton(onPressed:()=>reload(pull:true),child:const UiText('重试')),
            if (errorNeedsLogin) TextButton(onPressed:verifyAccess,child:UiText(accessAction)),
          ],
        ])));
    });

  Future<void> reload({bool pull = false}) async {
    final token = ++generation;
    final epoch = Session.networkEpoch.value;
    failedEpoch=null;
    failedNextPage=false;
    final key = feedKey;
    if (!pull && widget.forum.transport == Session.request) {
      topics = reader.feed(key);
      page = 0;
      hasMore = false;
    }
    final keepList = topics.isNotEmpty && (pull || widget.forum.transport == Session.request);
    setState(() {
      refreshing = keepList;
      loading = !keepList;
      more = false;
      error = null;
      accessNotice = null;
      verification = false;
      errorNeedsLogin = false;
    });
    try {
      final rows = await widget.forum.latest(
          hot: hot,
          section: section,
          listType: widget.forum.discourse ? linuxList : null);
      if (mounted && token == generation)
        setState(() {
          topics = rows;
          if (epoch == Session.networkEpoch.value) {
            Session.feedResults[widget.forum.host]=(status:'列表已加载',time:DateTime.now());
          }
          if (widget.forum.transport == Session.request) reader.putFeed(key,rows);
          page = 0;
          moreFailed = false;
          hasMore = rows.isNotEmpty &&
              (widget.forum.discourse ||
                  (section == null ? !hot : section!.kind != 'tab'));
        });
    } catch (e) {
      if (mounted && token == generation) {
        if(e is ForumError && e.retryOnNetworkChange) failedEpoch=epoch;
        if(epoch==Session.networkEpoch.value) {
          Session.feedResults[widget.forum.host]=(status:e is ForumError ? e.message : '列表加载失败', time:DateTime.now());
        }
        if (keepList && e is ForumError) {
          setState((){
            accessNotice=e.message;
            errorNeedsLogin=e.needsLogin;
            verification=e.verification;
            moreFailed=true;
          });
        } else {
          setState(() {
            error = e.toString();
            errorNeedsLogin = e is ForumError && e.needsLogin;
            verification = e is ForumError && e.verification;
          });
        }
      }
    } finally {
      if (mounted && token == generation) setState(() {
        refreshing = false;
        loading = false;
      });
      if(mounted && token==generation) retryAfterNetworkChange();
    }
  }

  Future<void> loadMore() async {
    if (more || loading || refreshing || !hasMore) return;
    final token = generation;
    final epoch=Session.networkEpoch.value;
    failedEpoch=null;
    setState(() {
      more = true;
      moreFailed = false;
      accessNotice = null;
    });
    try {
      final rows = await widget.forum.latest(
          page: page + 1,
          hot: hot,
          section: section,
          listType: widget.forum.discourse ? linuxList : null);
      if (mounted && token == generation)
        setState(() {
          final ids = topics.map((t) => t.id).toSet();
          final fresh = rows.where((t) => !ids.contains(t.id)).toList();
          topics.addAll(fresh);
          page++;
          hasMore = fresh.isNotEmpty;
        });
    } catch (e) {
      if (mounted && token == generation) {
        if(e is ForumError && e.retryOnNetworkChange) {
          failedEpoch=epoch;
          failedNextPage=true;
        }
        if (e is ForumError && e.needsLogin) {
          setState((){
            moreFailed=true;
            verification=e.verification;
            accessNotice=e.message;
            errorNeedsLogin=true;
          });
        } else {
          setState(() => moreFailed = true);
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: UiText(e.toString())));
        }
      }
    } finally {
      if (mounted && token == generation) {
        setState(() => more = false);
        retryAfterNetworkChange();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final pins = reader.pins(scope);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!widget.forum.discourse)
        SizedBox(
            height: 46,
            child: Row(children: [
              Expanded(
                  child: FutureBuilder<List<ForumSection>>(
                      future: channels,
                      builder: (context, snapshot) {
                        final available = snapshot.data ??
                            const [
                              ForumSection('all', '全部', 'tab'),
                              ForumSection('tech', '技术', 'tab'),
                              ForumSection('creative', '创意', 'tab'),
                              ForumSection('play', '好玩', 'tab'),
                              ForumSection('apple', 'Apple', 'tab'),
                              ForumSection('jobs', '酷工作', 'tab'),
                              ForumSection('deals', '交易', 'tab'),
                              ForumSection('city', '城市', 'tab'),
                              ForumSection('qna', '问与答', 'tab'),
                              ForumSection('hot', '最热', 'tab')
                            ];
                        final choices = [
                          available.where((s) => s.id == 'all').firstOrNull ??
                              const ForumSection('all', '全部', 'tab'),
                          available.where((s) => s.id == 'hot').firstOrNull ??
                              const ForumSection('hot', '最热', 'tab'),
                          ...pins,
                          ...available.where((s) => s.id != 'all' && s.id != 'hot' && !pins.any(s.matches))
                        ];
                        return SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Row(children: [
                              if (section != null && section!.kind != 'tab' && !pins.any(section!.matches))
                                _FeedTab(section!.name,
                                    selected: true, onPressed: pickSection),
                              for (final choice in choices)
                                _FeedTab(choice.name,
                                    selected: choice.matches(section),
                                    onPressed: () => choose(choice))
                            ]));
                      })),
              TextButton.icon(
                  onPressed: pickSection,
                  icon: const Icon(Icons.apps, size: 17),
                  label: const UiText('全部节点'))
            ])),
      if (widget.forum.discourse)
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(children: [
              Expanded(
                  child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: [
                        for (final item in const [('latest','最新'),('hot','热门')])
                          modeTab(item),
                        for (final pin in pins)
                          _FeedTab(pin.name, selected:pin.matches(section),
                            onPressed:()=>choose(pin.matches(section)
                                ? const ForumSection('', '全部', 'all') : pin)),
                        for (final item in const [
                          ('new', '新话题'), ('unread', '追踪未读'),
                          ('unseen', '新帖与未读'), ('top', '热门排行')
                        ]) modeTab(item),
                      ]))),
              ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 125),
                  child: TextButton.icon(
                      onPressed: pickSection,
                      icon: const Icon(Icons.expand_more, size: 18),
                      label: UiText(
                          section?.name ??
                              (widget.forum.discourse ? '分类 / 标签' : '全部节点'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis))),
            ])),
      if (refreshing) const LinearProgressIndicator(minHeight: 2),
      if (widget.forum.discourse || accessNotice!=null) recoveryStatus(),
      Expanded(
          child: loading
              ? const Center(child: CircularProgressIndicator())
              : error != null
                  ? Problem(
                      error!,
                      reload,
                      verifyAccess,
                      loginLabel:accessAction,
                      needsLogin: errorNeedsLogin)
                  : RefreshIndicator(
                      onRefresh: () async {
                        await reload(pull: true);
                      },
                      child: ListView.builder(
                          controller: scroll,
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.only(bottom: 12),
                          itemCount: topics.length + 1,
                          itemBuilder: (context, i) {
                            if (i == topics.length)
                              return Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: accessNotice!=null && !hasMore
                                    ? const SizedBox.shrink()
                                    : hasMore
                                      ? TextButton(
                                          onPressed: more ? null : loadMore,
                                          child: UiText(more
                                              ? '正在加载…'
                                              : moreFailed
                                                  ? '加载失败，点击重试'
                                                  : '加载更多主题'))
                                      : UiText(
                                          topics.isEmpty
                                              ? '暂无主题'
                                              : '已显示本次返回的全部主题',
                                          textAlign: TextAlign.center));
                            final topic = topics[i];
                            final forum = widget.forum;
                            final count = reader.seen['$scope${topic.id}'];
                            final extra = count == null ? 0 : topic.replies-count;
                            void open([ReadingPosition? target]) {
                              Navigator.push(context, MaterialPageRoute<void>(
                                builder: (_) => TopicPage(forum,topic,target: target,markOnOpen:true,
                                    sequence: List.of(topics))));
                            }
                            return InkWell(
                                key: ValueKey('${forum.host}/${topic.id}'),
                                onTap: () => open(),
                                child: Container(
                                    decoration: BoxDecoration(
                                        border: Border(
                                            bottom: BorderSide(
                                                color: Theme.of(context)
                                                    .dividerColor
                                                    .withValues(alpha: .14)))),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 9),
                                    child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          MemberAvatar(
                                              forum, topic.avatar, topic.author,
                                              size: 30),
                                          const SizedBox(width: 9),
                                          Expanded(
                                              child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                Text(topic.title,
                                                    maxLines: 2,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                        color: count != null && extra <= 0
                                                            ? Theme.of(context).colorScheme.onSurfaceVariant
                                                            : null,
                                                        fontSize: 15,
                                                        fontWeight:
                                                            count != null && extra <= 0 ? FontWeight.w400 : FontWeight.w600,
                                                        height: 1.3)),
                                                const SizedBox(height: 5),
                                                Row(children: [
                                                  Expanded(
                                                      child: Text(
                                                          [
                                                            topic.author,
                                                            topic.category
                                                          ]
                                                              .where((s) =>
                                                                  s.isNotEmpty)
                                                              .join(' · '),
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                                  fontSize:
                                                                      11))),
                                                  const SizedBox(width: 6),
                                                  TimeLabel(topic.createdAt),
                                                  const SizedBox(width: 8),
                                                  const Icon(
                                                      Icons.chat_bubble_outline,
                                                      size: 12),
                                                  const SizedBox(width: 3),
                                                  Text('${topic.replies}',
                                                      style: const TextStyle(
                                                          fontSize: 11)),
                                                  if (extra > 0)
                                                    InkWell(
                                                      borderRadius: BorderRadius.circular(12),
                                                      onTap: () => open(ReadingPosition(number:
                                                          count! + (forum.discourse ? 2 : 1))),
                                                      child: Container(
                                                        margin: const EdgeInsets.only(left:5),
                                                        padding: const EdgeInsets.symmetric(horizontal:7,vertical:3),
                                                        decoration: BoxDecoration(
                                                          borderRadius: BorderRadius.circular(12),
                                                          color:Theme.of(context).colorScheme.primaryContainer),
                                                        child: Text('+$extra',style:TextStyle(fontSize:11,
                                                            color:Theme.of(context).colorScheme.onPrimaryContainer))))
                                                  else if (count != null)
                                                    Padding(padding:const EdgeInsets.only(left:5),
                                                      child:UiText('已读',style:TextStyle(fontSize:11,
                                                        color:Theme.of(context).colorScheme.onSurfaceVariant))),
                                                ]),
                                              ])),
                                        ])));
                          }))),
    ]);
  }
}

class TopicPage extends StatefulWidget {
  final Forum forum;
  final Topic topic;
  final VoidCallback? onLoaded;
  final ReadingPosition? target;
  final bool fromNotice;
  final bool markOnOpen;
  final List<Topic> sequence;
  const TopicPage(this.forum, this.topic,
      {this.onLoaded, this.target, this.fromNotice = false, this.markOnOpen=false, this.sequence = const [], super.key});
  @override
  State<TopicPage> createState() => _TopicState();
}

class _TopicState extends State<TopicPage> with TickerProviderStateMixin, WidgetsBindingObserver {
  bool onlyAuthor = false, newestFirst = false, collectingReplies = false;
  bool get flatReplies => onlyAuthor || newestFirst;
  List<Post> get orderedReplies {
    final posts = data?.posts ?? <Post>[];
    final result = posts
        .where((p) => !onlyAuthor || isOriginalPoster(p))
        .toList()
      ..sort((a, b) => newestFirst
          ? b.number.compareTo(a.number)
          : a.number.compareTo(b.number));
    return result;
  }

  Discussion? normalWindow;
  Discussion? authorWindow;
  bool get moreInDirection => (newestFirst ? data?.hasEarlier : data?.hasMore) == true;

  Future<void> selectWindow() async {
    final base = normalWindow ?? data;
    if(base == null) return;
    normalWindow = base;
    final token = ++generation;
    setState(() {
      collectingReplies = true;
      more = false;
      moreFailed = false;
      replyKeys.clear();
    });
    try {
      var window = base;
      if (onlyAuthor && widget.forum.discourse && (base.hasMore || base.hasEarlier)) {
        final author = base.original?.author ?? activeTopic.author;
        if (author.isNotEmpty && authorWindow == null) {
          try {
            final filtered = await widget.forum.discussion(activeTopic,author:author);
            if (!sameReading(token)) return;
            // Keep the original topic even when the filtered stream omits post 1.
            if (filtered.posts.every(isOriginalPoster) &&
                (filtered.original != null || filtered.posts.isNotEmpty)) {
              authorWindow = Discussion(base.body,filtered.posts,original:base.original,
                title:base.title,category:base.category,supplements:base.supplements,
                remaining:filtered.remaining,replyStream:filtered.replyStream);
            }
          } on ForumError catch (e) {
            if (e.rateLimited || e.needsLogin || !const {'网站返回 400','网站返回 422',
                '帖子不存在、已删除，或当前账号无权访问'}.contains(e.message)) rethrow;
          }
        }
        window = authorWindow ?? base;
      }
      if (!sameReading(token)) return;
      if(newestFirst && window.hasMore) {
        window = await widget.forum.lastWindow(activeTopic,window);
      } else if(!newestFirst && window.hasEarlier && flatReplies) {
        window = await widget.forum.around(activeTopic,window,
          ReadingPosition(page:1,postId:window.earlier.firstOrNull ?? 0));
      }
      if(!sameReading(token))return;
      setState(() {data = window; collectingReplies=false;});
      if (onlyAuthor && moreInDirection && authorWindow == null) {
        await loadMore(backwards:newestFirst);
      } else if(!flatReplies) {
        checkViewport();
      }
    } catch(e) {
      if (!sameReading(token)) return;
      setState((){
        collectingReplies=false;
        onlyAuthor=false;
        newestFirst=false;
        data=base;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:UiText(e.toString())));
    }
  }

  void changeReplyView(String value) {
    if(loading || locating) return;
    if(!flatReplies) normalWindow=data;
    if(value=='author') onlyAuthor=!onlyAuthor;
    if(value=='order') newestFirst=!newestFirst;
    selectWindow();
  }

  final collapsedReplies = <int>{};
  final replyKeys = <int, GlobalKey>{};
  Discussion? threadSource;
  List<Post> threadCache = [];
  List<Post> get threadPosts {
    final posts = data?.posts ?? <Post>[];
    if (!widget.forum.discourse) return posts;
    if (identical(data, threadSource)) return threadCache;
    threadSource = data;
    final byNumber = {for (final p in posts) p.number: p};
    final children = <int, List<Post>>{};
    final roots = <Post>[];
    for (final post in posts) {
      final parent = byNumber[post.parentNumber];
      if (parent == null ||
          parent.id == post.id ||
          parent.number >= post.number) {
        roots.add(post);
      } else {
        (children[parent.id] ??= []).add(post);
      }
    }
    final result = <Post>[];
    void visit(Post p, int depth, int? parent) {
      result.add(Post(p.id, p.number, p.author, p.html,
          avatar: p.avatar,
          createdAt: p.createdAt,
          timeLabel: p.timeLabel,
          liked: p.liked,
          likes: p.likes,
          updatedAt: p.updatedAt,
          version: p.version,
          editReason: p.editReason,
          parentNumber: p.parentNumber,
          parentId: parent,
          threadDepth: depth,
          threadStyle: 'd',
          sourcePage: p.sourcePage));
      for (final child in children[p.id] ?? <Post>[]) {
        visit(child, depth + 1, p.id);
      }
    }

    for (final root in roots) {
      visit(root, 0, null);
    }
    threadCache = result;
    return threadCache;
  }

  List<Post> get visibleReplies {
    if (collectingReplies) return [];
    if (flatReplies) return orderedReplies;
    final posts = threadPosts;
    final byId = {for (final p in posts) p.id: p};
    return posts.where((post) {
      if (!['c', 'd'].contains(post.threadStyle)) return true;
      var parent = post.parentId;
      final seen = <int>{};
      while (parent != null && seen.add(parent)) {
        if (collapsedReplies.contains(parent)) return false;
        parent = byId[parent]?.parentId;
      }
      return true;
    }).toList();
  }

  int childCount(int id) => threadPosts.where((p) => p.parentId == id).length;
  Future<void> jumpToParent(Post post) async {
    final uri = Uri.tryParse(post.parentLink);
    if (uri != null && uri.hasAuthority && uri.host != widget.forum.host)
      return;
    final linked = uri == null ? null : ReadingPosition.fromV2Link(uri);
    await goToPosition(ReadingPosition(postId: post.parentId ?? linked?.postId ?? 0,
        number: post.parentNumber ?? linked?.number ?? 0, page: linked?.page ?? 0));
  }

  late String readingKey = RecentStore.instance.positionKey(widget.forum, activeTopic.id);
  late ReadingPosition? offer = widget.fromNotice || widget.target != null
      ? null : RecentStore.instance.positions[readingKey];
  late ReadingPosition? entryTarget = widget.target;
  late bool protectProgress = widget.fromNotice || (widget.target != null && !widget.markOnOpen);
  bool userScrolled = false, locating = false;
  int? highlighted;
  Timer? highlightTimer;
  final bodyKey = GlobalKey();
  String? pendingKey;
  ReadingPosition? pendingPoint;

  // Measure a mounted row relative to the scroll viewport, including the intra-row offset.
  (double, double)? rowBounds(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;
    return (viewport.getOffsetToReveal(box, 0).offset, box.size.height);
  }

  void samplePosition() {
    if (!userScrolled || protectProgress || locating || !scroll.hasClients || data == null ||
        RecentStore.instance.positionKey(widget.forum, activeTopic.id) != readingKey) return;
    final point = currentPosition();
    if (point != null) { pendingKey = readingKey; pendingPoint = point; }
  }

  ReadingPosition? currentPosition() {
    if(!scroll.hasClients || data==null) return null;
    final y = scroll.offset.clamp(0.0, scroll.position.maxScrollExtent);
    final body = rowBounds(bodyKey);
    ReadingPosition? point;
    if (body != null && y < body.$1 + body.$2) {
      point = ReadingPosition(offset: y < 8 ? 0 : y.toDouble());
    } else {
      Post? nearest;
      double best = double.infinity, inside = 0;
      for (final post in data!.posts) {
        final key = replyKeys[post.id];
        final bounds = key == null ? null : rowBounds(key);
        if (bounds == null) continue;
        final delta = y - bounds.$1;
        final distance = delta < 0 ? -delta : (delta - bounds.$2).clamp(0.0, double.infinity);
        if (distance < best) {
          best = distance; nearest = post; inside = delta.clamp(0.0, bounds.$2);
          if (distance == 0) break;
        }
      }
      if (nearest != null) point = ReadingPosition(postId: nearest.id,
          number: nearest.number, page: nearest.sourcePage, offset: inside);
    }
    return point;
  }

  ReadingPosition? returnTo;
  int get lastFloor {
    final window = flatReplies ? normalWindow ?? data : data;
    if (window == null) return 1;
    final loaded = window.posts.fold<int>(1,(n,p)=>p.number>n?p.number:n);
    if(!window.hasMore) return loaded;
    final estimate = widget.forum.discourse ? window.replyStream.length+1 :
        (activeTopic.replies>loaded ? activeTopic.replies :
        window.pages*(window.publicApi?20:100));
    return estimate>loaded?estimate:loaded;
  }

  Future<void> floorPicker() async {
    final topic = activeTopic;
    final floor = await showModalBottomSheet<int>(context:context,
        isScrollControlled:true,showDragHandle:true,
        builder:(_)=>FloorPicker(current:currentPosition()?.number??0,last:lastFloor));
    if(!mounted || floor==null || topic!=activeTopic) return;
    await goToPosition(ReadingPosition(number:floor<0?lastFloor:floor),last:floor<0);
  }

  void persistPosition() {
    if (pendingPoint != null && pendingKey != null) {
      RecentStore.instance.savePosition(pendingKey!, pendingPoint!);
      pendingPoint = null;
    }
  }

  bool observeReading(ScrollNotification n) {
    if (n.depth != 0 || locating || protectProgress || loading) return false;
    if (n is ScrollUpdateNotification && n.dragDetails != null) userScrolled = true;
    if (userScrolled && n is ScrollEndNotification) {
      samplePosition();
      persistPosition();
      userScrolled = false;
    }
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) { samplePosition(); persistPosition(); }
  }

  @override
  void deactivate() {
    samplePosition();
    persistPosition();
    super.deactivate();
  }

  bool sameReading(int token) => mounted && token == generation;

  Future<bool> revealRow(int id, double offset, int token) async {
    final posts = visibleReplies;
    final index = posts.indexWhere((p) => p.id == id);
    if (index < 0) return false;
    double low = 0, high = double.infinity;
    for (var step = 0; step < 32 && sameReading(token) && scroll.hasClients; step++) {
      final key = replyKeys[id];
      final bounds = key == null ? null : rowBounds(key);
      if (bounds != null) {
        final y = bounds.$1 + offset.clamp(0.0, (bounds.$2 - 1).clamp(0.0, double.infinity));
        scroll.jumpTo(y.clamp(0.0, scroll.position.maxScrollExtent));
        return true;
      }
      final visible = <int>[];
      for (var i = 0; i < posts.length; i++) {
        if (replyKeys[posts[i].id]?.currentContext != null) visible.add(i);
      }
      if (visible.isEmpty || index > visible.last) { low = scroll.offset; }
      else if (index < visible.first) { high = scroll.offset; }
      final max = scroll.position.maxScrollExtent;
      final guess = step == 0 ? max * (index + 1) / (posts.length + 1)
          : (low + high.clamp(low, max < low ? low : max)) / 2;
      scroll.jumpTo(guess.clamp(0.0, max));
      await WidgetsBinding.instance.endOfFrame;
    }
    return false;
  }

  Future<void> goToPosition(ReadingPosition point, {bool last=false,bool remember=true}) async {
    final initial = flatReplies ? normalWindow ?? data : data;
    if (initial == null || loading || locating || !scroll.hasClients) return;
    final origin = remember ? currentPosition() : null;
    final token = ++generation;
    userScrolled = false;
    setState(() { locating = true; more = false; collectingReplies = false; });
    try {
      final body = !last && (point.isBody || (widget.forum.discourse && point.number == 1));
      bool matches(Post p) => point.postId > 0 ? p.id == point.postId : p.number == point.number;
      var window = initial;
      if (last) {
        window = await widget.forum.lastWindow(activeTopic,initial);
        if (window.posts.isNotEmpty) {
          final end = window.posts.reduce((a,b)=>a.number>b.number?a:b);
          point = ReadingPosition(postId:end.id,number:end.number,page:end.sourcePage);
        }
      } else if (!body && !window.posts.any(matches)) {
        window = await widget.forum.around(activeTopic, initial, point);
      }
      if (!sameReading(token)) return;
      var post = window.posts.where(matches).firstOrNull;
      final exact = post != null || body;
      if (!body && post == null && window.posts.isNotEmpty && point.number > 0) {
        post = window.posts.reduce((a,b) => (a.number - point.number).abs() <= (b.number - point.number).abs() ? a : b);
      }
      setState(() {
        data = window; collapsedReplies.clear(); onlyAuthor = false; newestFirst = false;
      });
      await WidgetsBinding.instance.endOfFrame;
      if (!sameReading(token) || !scroll.hasClients) return;
      if (body || post == null) scroll.jumpTo(0);
      await WidgetsBinding.instance.endOfFrame;
      if (!sameReading(token) || !scroll.hasClients) return;
      var reached = false;
      if (body) {
        final box = rowBounds(bodyKey);
        scroll.jumpTo(point.offset.clamp(0.0, (box?.$2 ?? 0.0).clamp(0.0, scroll.position.maxScrollExtent)));
        reached = true;
      } else if (post != null) {
        reached = await revealRow(post.id, exact ? point.offset : 0, token);
      }
      if (!sameReading(token)) return;
      if (reached) {
        setState(() { highlighted = post?.id ?? 0; offer = null; returnTo=origin; });
        highlightTimer?.cancel();
        highlightTimer = Timer(const Duration(milliseconds: 1600), () {
          if (mounted) setState(() => highlighted = null);
        });
      }
      if (!exact || !reached) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: UiText(reached ? '该回复不可见，已定位到附近楼层' : '未能定位该回复')));
    } catch (e) {
      if (sameReading(token)) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: UiText(e.toString()), action: SnackBarAction(label: uiTr(context,'重试'),
              onPressed: () { if (sameReading(token)) goToPosition(point); })));
    } finally {
      if (sameReading(token)) setState(() => locating = false);
    }
  }

  late final pageSlide = AnimationController.unbounded(vsync: this);
  late final cardInset = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 200));
  bool switchingTopic = false, draggingTopic = false;
  late Topic activeTopic = widget.topic;
  Offset? swipeStart;
  Duration swipeTime = Duration.zero;
  int? swipePointer;
  bool textSelected = false;
  bool actionsChanged = false;
  void changedAction() {
    actionsChanged=true;
    ReaderStore.instance.forgetTopic(readingKey);
  }
  final previewCache = <int, Discussion>{};
  late final List<Topic> sequence =
      {for (final t in widget.sequence) t.id: t}.values.toList();
  Topic? adjacent(int direction) {
    final items = sequence;
    final index = items.indexWhere((t) => t.id == activeTopic.id);
    final next = index + direction;
    return index < 0 || next < 0 || next >= items.length ? null : items[next];
  }

  Future<void> settleCards({int? direction}) async {
    if (switchingTopic) return;
    final next = direction == null ? null : adjacent(direction);
    setState(() {
      switchingTopic = true;
      draggingTopic = false;
    });
    final reduced = MediaQuery.disableAnimationsOf(context);
    try {
      if (next == null) {
        await Future.wait([
          pageSlide
              .animateTo(0,
                  duration: Duration(milliseconds: reduced ? 0 : 220),
                  curve: Curves.easeOutCubic)
              .orCancel,
          cardInset
              .animateTo(0,
                  duration: Duration(milliseconds: reduced ? 0 : 220),
                  curve: Curves.easeOutCubic)
              .orCancel,
        ]);
      } else {
        await Future.wait([
          pageSlide
              .animateTo(-direction!.toDouble(),
                  duration: Duration(milliseconds: reduced ? 0 : 220),
                  curve: Curves.easeOutCubic)
              .orCancel,
          cardInset
              .animateTo(0,
                  duration: Duration(milliseconds: reduced ? 0 : 220),
                  curve: Curves.easeOutCubic)
              .orCancel,
        ]);
        if (!mounted) return;
        if (data != null && !loading && error == null && !actionsChanged && !flatReplies && !data!.hasEarlier) {
          previewCache[activeTopic.id] = data!;
        }
        samplePosition();
        persistPosition();
        userScrolled = false;
        actionsChanged = false;
        setState(() {
          activeTopic = next;
          readingKey = RecentStore.instance.positionKey(widget.forum, next.id);
          offer = RecentStore.instance.positions[readingKey];
          entryTarget = null;
          highlighted = null;
          protectProgress = false;
          locating = false;
          normalWindow = authorWindow = null;
          returnTo = null;
          collectingReplies = false;
          onlyAuthor = false;
          newestFirst = false;
          collapsedReplies.clear();
          replyKeys.clear();
          textSelected = false;
          data = null;
          gallerySource = null;
          galleryImages = [];
        });
        reload(cached: previewCache.remove(next.id));
        if (scroll.hasClients) scroll.jumpTo(0);
        pageSlide.value = 0;

        final keep = {adjacent(-1)?.id, adjacent(1)?.id};
        previewCache.removeWhere((id, _) => !keep.contains(id));
      }
    } on TickerCanceled {
      return;
    }
    if (mounted) setState(() => switchingTopic = false);
  }

  void pointerDown(PointerDownEvent event) {
    if (switchingTopic ||
        swipePointer != null ||
        textSelected ||
        sequence.isEmpty) {
      swipeStart = null;
      return;
    }
    swipePointer = event.pointer;
    swipeStart = event.position;
    swipeTime = event.timeStamp;
  }

  void pointerMove(PointerMoveEvent event) {
    if (event.pointer != swipePointer || swipeStart == null || switchingTopic)
      return;
    final delta = event.position - swipeStart!;
    if (!draggingTopic) {
      if (event.timeStamp - swipeTime >= const Duration(milliseconds: 500) ||
          (delta.dy.abs() > 18 && delta.dy.abs() >= delta.dx.abs())) {
        swipeStart = null;
        return;
      }
      if (delta.dx.abs() < 18 || delta.dx.abs() < delta.dy.abs() * 1.8) return;
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => draggingTopic = true);
    }
    final travel =
        delta.dx.sign * (delta.dx.abs() - 18).clamp(0.0, double.infinity);
    var distance = travel / MediaQuery.sizeOf(context).width;
    if (adjacent(distance < 0 ? 1 : -1) == null) distance *= .18;
    pageSlide.value = distance.clamp(-1.0, 1.0);
    cardInset.value = (travel.abs() / 100).clamp(0.0, 1.0);
  }

  void pointerUp(PointerUpEvent event) {
    if (event.pointer != swipePointer) return;
    swipeStart = null;
    swipePointer = null;
    if (draggingTopic)
      settleCards(
          direction: pageSlide.value.abs() >= .22
              ? (pageSlide.value < 0 ? 1 : -1)
              : null);
  }

  void cancelSwipe() {
    swipeStart = null;
    swipePointer = null;
    if (draggingTopic) settleCards();
  }

  final scroll = ScrollController();
  bool moreFailed = false;
  final showBackToTop = ValueNotifier<bool>(false);
  int generation = 0;
  void nearEnd() {
    if (mounted && scroll.hasClients) {
      showBackToTop.value =
          scroll.offset > scroll.position.viewportDimension * .75;
    }
    if (mounted &&
        scroll.hasClients &&
        scroll.position.extentAfter < 600 &&
        !loading &&
        error == null &&
        !more &&
        !collectingReplies &&
        !locating && entryTarget == null &&
        !moreFailed &&
        (!flatReplies || (scroll.position.isScrollingNotifier.value &&
            scroll.position.pixels>0)) &&
        moreInDirection) loadMore(backwards:newestFirst);
  }

  void checkViewport() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => nearEnd());
  @override
  void dispose() {

    WidgetsBinding.instance.removeObserver(this);
    highlightTimer?.cancel();
    pageSlide.dispose();
    cardInset.dispose();
    showBackToTop.dispose();
    scroll.dispose();
    super.dispose();
  }

  Discussion? gallerySource;
  List<String> galleryImages = [];
  List<String> get gallery {
    if (!identical(gallerySource, data) || galleryImages.isEmpty) {
      gallerySource = data;
      galleryImages = <String>{
        ...imageTargets(
                data?.body ?? activeTopic.preview, widget.forum.url('/'))
            .values,
        for (final post in data?.posts ?? <Post>[])
          ...imageTargets(post.html, widget.forum.url('/')).values,
        for (final supplement in data?.supplements ?? <Supplement>[])
          ...imageTargets(supplement.body, widget.forum.url('/')).values
      }.toList();
    }
    return galleryImages;
  }

  String get category =>
      data?.category.isNotEmpty == true ? data!.category : activeTopic.category;
  bool isOriginalPoster(Post post) {
    final author = data?.original?.author.isNotEmpty == true
        ? data!.original!.author
        : activeTopic.author;
    return author.isNotEmpty &&
        post.author.toLowerCase() == author.toLowerCase();
  }

  String get topicTitle =>
      data?.title.isNotEmpty == true ? data!.title : activeTopic.title;
  Discussion? data;
  String? error;
  String? accessAction;
  Future<void> copyLink(Uri url) async {
    var message = '链接已复制';
    try {
      await Clipboard.setData(ClipboardData(text: url.toString()));
    } catch (_) {
      message = '复制失败，请重试';
    }
    if (mounted) ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: UiText(message), duration: const Duration(seconds: 2)));
  }
  bool errorNeedsLogin = false;
  bool loading = true, more = false;
  @override
  void initState() {
    super.initState();
    scroll.addListener(nearEnd);
    WidgetsBinding.instance.addObserver(this);
    reload();
  }

  Future<void> reload({Discussion? cached}) async {
    final token = ++generation;
    final key = readingKey;
    final store = ReaderStore.instance;
    final revision = store.revision;
    final showCache = data == null && cached == null && entryTarget == null &&
        widget.forum.transport == Session.request;
    setState(() {
      if (showCache) data = store.topic(key);
      normalWindow = authorWindow = null;
      collectingReplies = false;
      loading = true;
      error = null;
      more = false;
      moreFailed = false;
    });
    try {
      final result = cached ?? await widget.forum.discussion(activeTopic);
      if (mounted && token == generation) {
        setState(() => data = result);
        if (widget.forum.transport == Session.request && !result.hasEarlier &&
            revision == store.revision && key == '${readerScope(widget.forum)}${activeTopic.id}') {
          store.putTopic(key,result);
        }
        if (!protectProgress || widget.markOnOpen) {
          final count = widget.forum.discourse && result.replyStream.isNotEmpty
              ? result.replyStream.length
              : result.pages==1 ? result.posts.length : activeTopic.replies;
          if(count>0 || result.pages==1) store.mark(key,count);
        }
        RecentStore.instance.visit(
            widget.forum,
            Topic(activeTopic.id,
                result.title.isEmpty ? activeTopic.title : result.title,
                author: result.original?.author ?? activeTopic.author,
                category: result.category.isEmpty
                    ? activeTopic.category
                    : result.category));
        widget.onLoaded?.call();
        var point = entryTarget;
        if (point!=null && widget.markOnOpen && widget.forum.discourse) {
          final index=point.number-2;
          if(index>=0 && index<result.replyStream.length) {
            point=ReadingPosition(number:point.number,postId:result.replyStream[index]);
          }
        }
        if (point != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (sameReading(token)) {
              entryTarget = null;
              goToPosition(point!,remember:false);
            }
          });
        }
      }
    } catch (e) {
      if (mounted && token == generation) {
        setState(() {
          error = e.toString();
          errorNeedsLogin = e is ForumError && e.needsLogin;
          accessAction = ForumError.actionFor(e);
          if ((e is ForumError && e.needsLogin && !e.verification) || error == '帖子不存在、已删除，或当前账号无权访问') {
            store.forgetTopic(key);
            data = null;
          }
        });
      }
    } finally {
      if (mounted && token == generation) {
        setState(() => loading = false);
        if (error == null && flatReplies) {
          selectWindow();
        } else {
          checkViewport();
        }
      }
    }
  }

  Future<void> loadMore({bool backwards = false}) async {
    if (more || loading || locating || data == null ||
        !(backwards ? data!.hasEarlier : data!.hasMore)) return;
    final token = generation;
    setState(() {
      more = true;
      moreFailed = false;
    });
    try {
      final result = await widget.forum.discussion(activeTopic, previous: data, backwards: backwards);
      if (mounted && token == generation) setState(() => data = result);
    } catch (e) {
      if (mounted && token == generation) {
        setState(() => moreFailed = true);
        final action = ForumError.actionFor(e);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: UiText(e.toString()),
            action: action == null ? null : SnackBarAction(label: uiTr(context, action),
              onPressed: () async {
                if(!mounted || token!=generation) return;
                if (!await authenticate(context,widget.forum)) return;
                if(mounted && token==generation) loadMore(backwards:backwards);
              })));
      }
    } finally {
      if (mounted && token == generation) {
        setState(() => more = false);
        if (!flatReplies) checkViewport();
      }
    }
  }

  Future<void> compose([Post? post]) async {
    if (post!=null) {
      final existing = ReaderStore.instance.drafts['${readerScope(widget.forum)}${activeTopic.id}'];
      final target = existing?['target'];
      if(existing!=null && (target is! List || target.first != post.id)) {
        final useDraft=await showDialog<bool>(context:context,builder:(dialog)=>AlertDialog(
          title:const UiText('此帖有未发送的草稿'),
          content:const UiText('草稿的回复对象不同。继续编辑会保留原回复对象。'),
          actions:[
            TextButton(onPressed:()=>Navigator.pop(dialog,false),child:const UiText('取消')),
            FilledButton(onPressed:()=>Navigator.pop(dialog,true),child:const UiText('继续编辑')),
          ]));
        if(!mounted || useDraft!=true)return;
      }
    }
    final sent = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
            builder: (_) => Composer(widget.forum, activeTopic, quote: post)));
    if (sent == true && mounted) await reload();
  }

  Widget render(String body) {
    final targets = imageTargets(body, widget.forum.url('/'));
    return SelectionArea(
        key: ValueKey('${activeTopic.id}/$body'),
        onSelectionChanged: (selection) =>
            textSelected = selection?.plainText.isNotEmpty == true,
        child: HtmlWidget(body,
            factoryBuilder: ReaderWidgetFactory.new,
            onTapImage: (image) {
              final sources = image.sources.toList();
              if (sources.isEmpty) return;
              sources.sort((a, b) => (b.width ?? 0).compareTo(a.width ?? 0));
              final source =
                  widget.forum.url('/').resolve(sources.first.url).toString();
              if (targets.containsKey(source))
                previewImage(context, targets[source]!, images: gallery);
            },
            textStyle: const TextStyle(fontSize: 14, height: 1.35),
            customStylesBuilder: (element) {
              if (element.localName == 'a' && AppPreferences.instance.isPlain) {
                return {'color': Theme.of(context).brightness == Brightness.dark
                    ? '#9cbedc' : '#37678e'};
              }
              return element.localName == 'p' ? {'margin': '4px 0'} : null;
            },
            customWidgetBuilder: (element) {
              if (element.localName == 'blockquote' ||
                  (element.localName == 'aside' &&
                      element.classes.contains('quote'))) {
                return ExpansionTile(
                    backgroundColor: AppPreferences.instance.isPlain ? Theme.of(context).colorScheme.surfaceContainer : null,
                    collapsedBackgroundColor: AppPreferences.instance.isPlain ? Theme.of(context).colorScheme.surfaceContainer : null,
                    dense: true,
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(left: 10, bottom: 6),
                    title: const UiText('引用内容', style: TextStyle(fontSize: 12)),
                    children: [render(element.innerHtml)]);
              }
              return null;
            },
            baseUrl: widget.forum.url('/'),
            onTapUrl: (value) async {
              final uri = Uri.tryParse(value);
              if (uri == null) return false;
              final member = RegExp(widget.forum.discourse
                      ? r'^/u/([^/]+)'
                      : r'^/member/([^/]+)')
                  .firstMatch(uri.path);
              if (uri.host == widget.forum.host && member != null) {
                openMember(context, widget.forum,
                    Uri.decodeComponent(member.group(1)!));
                return true;
              }
              if (targets.containsValue(uri.toString()) ||
                  targets.containsKey(uri.toString())) {
                await previewImage(
                    context, targets[uri.toString()] ?? uri.toString(),
                    images: gallery);
                return true;
              }
              final match = RegExp(r'^/t/(?:[^/\d][^/]*/)?(\d+)(?:/(\d+))?/?$').firstMatch(uri.path);
              if (uri.host == widget.forum.host && match != null) {
                final number = int.tryParse(match[2] ?? '');
                final target = widget.forum.discourse
                    ? (number == null ? null : ReadingPosition(number: number))
                    : ReadingPosition.fromV2Link(uri);
                if (target != null && int.parse(match[1]!) == activeTopic.id) {
                  await goToPosition(target);
                  return true;
                }
                Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                        builder: (_) => TopicPage(widget.forum,
                            Topic(int.parse(match.group(1)!), '主题'), target: target)));
                return true;
              }
              return openExternal(uri);
            }));
  }

  Widget neighborCard(Topic topic) {
    final preview = previewCache[topic.id];
    final author = preview?.original?.author ?? topic.author;
    final category = preview?.category.isNotEmpty == true
        ? preview!.category
        : topic.category;
    return Scaffold(
        appBar: AppBar(
            automaticallyImplyLeading: false,
            toolbarHeight: 48,
            leadingWidth: 44,
            titleSpacing: 0,
            leading: const Icon(Icons.arrow_back),
            title: Row(children: [
              ForumIcon(widget.forum),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(
                      preview?.title.isNotEmpty == true
                          ? preview!.title
                          : topic.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15,
                          height: 1.2,
                          fontWeight: FontWeight.w600)))
            ])),
        bottomNavigationBar: SafeArea(
            child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                child: FilledButton.icon(
                    onPressed: () {},
                    icon: const Icon(Icons.edit_outlined),
                    label: const UiText('写回复')))),
        body: SafeArea(
            child: ListView(
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 72),
                children: [
              Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: Theme.of(context)
                              .colorScheme
                              .outlineVariant
                              .withValues(alpha: .5))),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(children: [
                          UserAvatar(
                              preview?.original?.avatar ?? topic.avatar, author,
                              size: 26),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(author,
                                  style: const TextStyle(fontSize: 12))),
                          TimeLabel(
                              preview?.original?.createdAt ?? topic.createdAt,
                              fallback: preview?.original?.timeLabel ?? ''),
                          const SizedBox(width: 8),
                          if (category.isNotEmpty)
                            Flexible(
                                child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 7, vertical: 3),
                                    decoration: BoxDecoration(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primaryContainer,
                                        borderRadius: BorderRadius.circular(5)),
                                    child: Text(category,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 11))))
                        ]),
                        const Divider(height: 16),
                        if (preview != null)
                          HtmlWidget(preview.body,
                              baseUrl: widget.forum.url('/'),
                              textStyle:
                                  const TextStyle(fontSize: 14, height: 1.35),
                              customStylesBuilder: (e) => e.localName == 'p'
                                  ? {'margin': '4px 0'}
                                  : null)
                        else if (topic.preview.isNotEmpty)
                          Text(html_parser.parseFragment(topic.preview).text ?? '',
                              maxLines: 6, overflow: TextOverflow.ellipsis)
                        else
                          const SizedBox(height: 24),
                        if (preview != null) ...[
                          for (final entry in preview.supplements.indexed)
                            Container(
                                width: double.infinity,
                                margin: const EdgeInsets.only(top: 16),
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .secondaryContainer
                                        .withValues(alpha: .4),
                                    border: Border(
                                        left: BorderSide(
                                            width: 3,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .primary))),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                          'Supplement ' +
                                              (entry.$1 + 1).toString(),
                                          style: const TextStyle(fontSize: 12)),
                                      HtmlWidget(entry.$2.body,
                                          baseUrl: widget.forum.url('/'),
                                          textStyle: const TextStyle(
                                              fontSize: 14, height: 1.35)),
                                    ])),
                          Align(
                              alignment: Alignment.centerRight,
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TextButton.icon(
                                        style: TextButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact),
                                        onPressed: () {},
                                        icon: const Icon(Icons.bookmark_border,
                                            size: 18),
                                        label: const UiText('收藏',
                                            style: TextStyle(fontSize: 12))),
                                    TextButton.icon(
                                        style: TextButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact),
                                        onPressed: () {},
                                        icon: const Icon(Icons.favorite_border,
                                            size: 16),
                                        label: UiText(
                                            widget.forum.discourse ? '赞' : '感谢',
                                            style:
                                                const TextStyle(fontSize: 12))),
                                  ])),
                        ],
                      ])),
              if (preview != null) ...[
                const SizedBox(height: 16),
                UiText('回复 · ' + preview.posts.length.toString(),
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w600)),
                for (final post in preview.posts.take(3))
                  Container(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      decoration: BoxDecoration(
                          border: Border(
                              bottom: BorderSide(
                                  color: Theme.of(context)
                                      .dividerColor
                                      .withValues(alpha: .14)))),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(children: [
                              UserAvatar(post.avatar, post.author, size: 24),
                              const SizedBox(width: 7),
                              Expanded(
                                  child: Text(post.author,
                                      style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600))),
                              TimeLabel(post.createdAt,
                                  fallback: post.timeLabel),
                              const SizedBox(width: 6),
                              Text('#' + post.number.toString(),
                                  style: const TextStyle(fontSize: 11)),
                              const SizedBox(width: 8),
                              Icon(Icons.favorite_border,
                                  size: 16,
                                  color: Theme.of(context).colorScheme.primary),
                              const SizedBox(width: 8),
                              const Icon(Icons.reply, size: 18)
                            ]),
                            Padding(
                                padding:
                                    const EdgeInsets.only(left: 31, bottom: 3),
                                child: HtmlWidget(post.html,
                                    baseUrl: widget.forum.url('/'),
                                    textStyle: const TextStyle(
                                        fontSize: 14, height: 1.35),
                                    customStylesBuilder: (e) =>
                                        e.localName == 'p'
                                            ? {'margin': '4px 0'}
                                            : null)),
                          ])),
              ]
            ])));
  }

  @override
  Widget build(BuildContext context) {
    final previous = adjacent(-1), next = adjacent(1);
    final previousPage = previous == null ? null : neighborCard(previous);
    final nextPage = next == null ? null : neighborCard(next);
    return Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: pointerDown,
        onPointerMove: pointerMove,
        onPointerUp: pointerUp,
        onPointerCancel: (_) => cancelSwipe(),
        child: ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: ClipRect(
                child: AnimatedBuilder(
                    animation: Listenable.merge([pageSlide, cardInset]),
                    builder: (context, child) {
                      final inset = cardInset.value;
                      final scale = 1 - .16 * inset;
                      Widget card(Widget page, double position, String key) =>
                          FractionalTranslation(
                              key: ValueKey(key),
                              translation:
                                  Offset(position * (1 - .12 * inset), 0),
                              child: Transform.scale(
                                  scale: scale,
                                  child: ClipRRect(
                                      borderRadius:
                                          BorderRadius.circular(18 * inset),
                                      child: RepaintBoundary(child: page))));
                      return Stack(fit: StackFit.expand, children: [
                        ...[
                          if (inset > 0 && previousPage != null)
                            IgnorePointer(child: ExcludeSemantics(child: card(
                                previousPage, pageSlide.value - 1, 'previous-topic-card'))),
                          if (inset > 0 && nextPage != null)
                            IgnorePointer(child: ExcludeSemantics(child: card(
                                nextPage, pageSlide.value + 1, 'next-topic-card'))),
                        ],
                        card(child!, pageSlide.value, 'current-topic-card'),
                      ]);
                    },
                    child: AbsorbPointer(
                        absorbing: switchingTopic || draggingTopic,
                        child: buildPage(context))))));
  }

  Widget buildPage(BuildContext context) {
    final replies = visibleReplies;
    final lines = threadLines(replies);
    return Scaffold(
        floatingActionButton: ValueListenableBuilder<bool>(
            valueListenable: showBackToTop,
            builder: (context, visible, _) => visible
                ? FloatingActionButton.small(
                    tooltip: uiTr(context, '回到顶部'),
                    onPressed: () {
                      if (scroll.hasClients)
                        scroll.animateTo(0,
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeOut);
                    },
                    child: const Icon(Icons.vertical_align_top))
                : const SizedBox.shrink()),
        appBar: AppBar(
            toolbarHeight: 48,
            leadingWidth: 44,
            titleSpacing: 0,
            actions: [
              PopupMenuButton<String>(
                    tooltip: uiTr(context, '回复展开选项'),
                    constraints:
                        const BoxConstraints(minWidth: 0, maxWidth: 148),
                    onSelected: (value) async {
                      if (value == 'copy') {
                        await copyLink(widget.forum.topicUrl(activeTopic.id));
                        return;
                      }
                      if (value == 'style') {
                        await Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                                builder: (_) =>
                                    V2ThreadSettingsPage(widget.forum)));
                        if (mounted) {
                          collapsedReplies.clear();
                          previewCache.clear();

                          await reload();
                        }
                        return;
                      }
                      setState(() {
                        if (value == 'expand') {
                          collapsedReplies.clear();
                        } else {
                          collapsedReplies.addAll(threadPosts
                              .where((p) =>
                                  p.parentId != null &&
                                  ['c', 'd'].contains(p.threadStyle))
                              .map((p) => p.parentId!));
                        }
                      });
                    },
                    itemBuilder: (_) => [
                          const PopupMenuItem(
                              value: 'copy',
                              padding: EdgeInsets.symmetric(horizontal: 12),
                              child: UiText('复制帖子链接')),
                          if (!widget.forum.discourse)
                            const PopupMenuItem(
                                value: 'style',
                                padding: EdgeInsets.symmetric(horizontal: 12),
                                child: UiText('V2EX 回复样式')),
                          if (!flatReplies &&
                              threadPosts.any((p) =>
                                  p.parentId != null &&
                                  ['c', 'd'].contains(p.threadStyle))) ...[
                            const PopupMenuItem(
                                value: 'expand',
                                padding: EdgeInsets.symmetric(horizontal: 12),
                                child: UiText('全部展开')),
                            const PopupMenuItem(
                                value: 'collapse',
                                padding: EdgeInsets.symmetric(horizontal: 12),
                                child: UiText('全部折叠')),
                          ]
                        ]),
            ],
            title: Tooltip(
                message: topicTitle,
                child: Row(children: [
                  ForumIcon(widget.forum),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(topicTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 15,
                              height: 1.2,
                              fontWeight: FontWeight.w600)))
                ]))),
        bottomNavigationBar: SafeArea(
            child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (offer != null && data != null) Row(children: [
                    Expanded(child: UiText(offer!.label)),
                    TextButton(onPressed: locating ? null : () => goToPosition(offer!),
                        child: const UiText('继续阅读')),
                    IconButton(tooltip: uiTr(context,'关闭'), icon: const Icon(Icons.close, size: 17),
                        onPressed: () => setState(() => offer = null)),
                  ]),
                  Row(children:[
                    if (returnTo!=null)
                      IconButton(tooltip:uiTr(context,'返回刚才位置'),
                        onPressed:locating || loading?null:()=>goToPosition(returnTo!,remember:false),
                        icon:const Icon(Icons.undo_rounded)),
                    Expanded(child:FilledButton.icon(onPressed: () => compose(), icon: const Icon(Icons.edit_outlined),
                      label: const UiText('写回复'))),
                    if(data!=null && (data!.posts.isNotEmpty || data!.hasMore || flatReplies))
                      IconButton(tooltip:uiTr(context,'楼层导航'),
                        onPressed:locating || loading ? null:floorPicker,
                        icon: const Icon(Icons.format_list_numbered_rounded)),
                  ]),
                ]))),
        body: SafeArea(
            child: RefreshIndicator(
                onRefresh: reload,
                child: NotificationListener<ScrollNotification>(
                  onNotification: observeReading,
                  child: ListView.builder(
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 72),
                    itemCount: replies.length + 2,
                    itemBuilder: (context, index) {
                      if (index == 0)
                        return Column(
                            key: bodyKey,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                      color: highlighted == 0 ? Theme.of(context).colorScheme.secondaryContainer : Theme.of(context)
                                          .colorScheme
                                          .surfaceContainerLow,
                                      borderRadius: AppPreferences.instance.isPlain ? null : BorderRadius.circular(12),
                                      border: AppPreferences.instance.isPlain
                                          ? Border(bottom: BorderSide(color: Theme.of(context).colorScheme.outlineVariant))
                                          : Border.all(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .outlineVariant
                                              .withValues(alpha: .5))),
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Row(children: [
                                          MemberAvatar(
                                              widget.forum,
                                              activeTopic.avatar.isNotEmpty
                                                  ? activeTopic.avatar
                                                  : data?.original?.avatar ??
                                                      '',
                                              data?.original?.author ??
                                                  activeTopic.author,
                                              size: 26),
                                          const SizedBox(width: 8),
                                          Expanded(
                                              child: InkWell(
                                                  onTap: () => openMember(
                                                      context,
                                                      widget.forum,
                                                      data?.original?.author ??
                                                          activeTopic.author),
                                                  child: Text(
                                                      data?.original?.author ??
                                                          activeTopic.author,
                                                      style: const TextStyle(
                                                          fontSize: 12)))),
                                          TimeLabel(
                                              data?.original?.createdAt ??
                                                  activeTopic.createdAt,
                                              fallback:
                                                  data?.original?.timeLabel ??
                                                      ''),
                                          const SizedBox(width: 8),
                                          if (category.isNotEmpty)
                                            Flexible(
                                                child: Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                        horizontal: 7,
                                                        vertical: 3),
                                                    decoration: BoxDecoration(
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .primaryContainer,
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(5)),
                                                    child: Text(category,
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: const TextStyle(
                                                            fontSize: 11))))
                                        ]),
                                        const Divider(height: 16),
                                        if (data != null)
                                          render(data!.body)
                                        else if (activeTopic.preview.isNotEmpty)
                                          render(activeTopic.preview),
                                        for (final entry
                                            in (data?.supplements ??
                                                    <Supplement>[])
                                                .indexed)
                                          Container(
                                              width: double.infinity,
                                              margin: const EdgeInsets.only(
                                                  top: 16),
                                              padding: const EdgeInsets.all(12),
                                              decoration: BoxDecoration(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .secondaryContainer
                                                      .withValues(alpha: .4),
                                                  border: Border(
                                                      left: BorderSide(
                                                          width: 3,
                                                          color:
                                                              Theme.of(context)
                                                                  .colorScheme
                                                                  .primary))),
                                              child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                        entry.$2.timeLabel
                                                                .isNotEmpty
                                                            ? entry.$2.timeLabel
                                                            : 'Supplement ${entry.$1 + 1}',
                                                        style: const TextStyle(
                                                            fontSize: 11)),
                                                    const SizedBox(height: 8),
                                                    render(entry.$2.body)
                                                  ])),
                                        if (widget.forum.discourse &&
                                            (data?.original?.version ?? 1) > 1)
                                          Container(
                                              width: double.infinity,
                                              margin: const EdgeInsets.only(
                                                  top: 12),
                                              padding: const EdgeInsets.all(10),
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .surfaceContainerHighest,
                                              child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Row(children: [
                                                      const Icon(
                                                          Icons.edit_note,
                                                          size: 18),
                                                      const UiText(' 正文已更新 · ',
                                                          style: TextStyle(
                                                              fontSize: 12)),
                                                      TimeLabel(data!
                                                          .original!.updatedAt)
                                                    ]),
                                                    if (data!.original!
                                                        .editReason.isNotEmpty)
                                                      Text(
                                                          data!.original!
                                                              .editReason,
                                                          style:
                                                              const TextStyle(
                                                                  fontSize: 12))
                                                  ])),
                                        if (data?.original != null)
                                          Align(
                                              alignment: Alignment.centerRight,
                                              child: SocialBar(
                                                  widget.forum,
                                                  activeTopic.id,
                                                  data!.original!.id,
                                                  source: data!.original,
                                                  bookmarked: data!.original!.bookmarked,
                                                  votes: data!.original!.votes,
                                                  onChanged: changedAction,
                                                  liked: data!.original!.liked,
                                                  likes: data!.original!.likes,
                                                  original: true,
                                                  key: ValueKey(
                                                      'social/${activeTopic.id}/${data!.original!.id}'))),
                                        if (loading)
                                          const Padding(
                                              padding: EdgeInsets.all(20),
                                              child: LinearProgressIndicator()),
                                        if (error != null)
                                          Problem(
                                              error!,
                                              reload,
                                              () async {
                                                if (await authenticate(context,widget.forum) && mounted) await reload();
                                              },
                                              loginLabel: accessAction ?? '去登录',
                                              needsLogin: errorNeedsLogin),
                                      ])),
                              if (data != null) ...[
                                const SizedBox(height: 8),
                                Row(children: [
                                  Expanded(
                                      child: UiText(
                                          onlyAuthor ? '回复 · ${replies.length}'
                                              : '回复 · ${data!.replyStream.isNotEmpty ? data!.replyStream.length : data!.pages>1 && activeTopic.replies>data!.posts.length ? activeTopic.replies : data!.posts.length}',
                                          style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600))),
                                  TextButton(
                                      style: TextButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8),
                                          minimumSize: const Size(0, 36),
                                          foregroundColor: onlyAuthor
                                              ? Theme.of(context)
                                                  .colorScheme
                                                  .primary
                                              : Theme.of(context)
                                                  .colorScheme
                                                  .onSurfaceVariant),
                                      onPressed: () =>
                                          changeReplyView('author'),
                                      child: UiText(
                                          onlyAuthor ? '✓ 只看楼主' : '只看楼主',
                                          style:
                                              const TextStyle(fontSize: 12))),
                                  TextButton.icon(
                                      style: TextButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8),
                                          minimumSize: const Size(0, 36)),
                                      onPressed: () => changeReplyView('order'),
                                      icon: Icon(
                                          newestFirst
                                              ? Icons.arrow_downward
                                              : Icons.arrow_upward,
                                          size: 14),
                                      label: UiText(newestFirst ? '倒序' : '正序',
                                          style:
                                              const TextStyle(fontSize: 12))),
                                ]),
                                if (!flatReplies && data!.hasEarlier) TextButton(onPressed: more ? null : () => loadMore(backwards: true),
                                    child: const UiText('加载更早的回复')),
                              ],
                            ]);
                      if (index == replies.length + 1) {
                        if (data == null) return const SizedBox.shrink();
                        if (collectingReplies) return const LinearProgressIndicator();
                        if (flatReplies && moreInDirection) {
                          return Center(child:TextButton(
                            onPressed:more?null:()=>loadMore(backwards:newestFirst),
                            child:UiText(more?'正在加载…':moreFailed?'加载失败，点击重试':
                              onlyAuthor?'继续查找楼主回复':'加载更早的回复')));
                        }
                        return moreInDirection
                            ? moreFailed
                                ? TextButton(
                                    onPressed: loadMore,
                                    child: const UiText('加载失败，点击重试'))
                                : Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Center(
                                        child: more
                                            ? const CircularProgressIndicator()
                                            : const UiText('继续下滑自动加载回复')))
                            : const Padding(
                                padding: EdgeInsets.all(20),
                                child: UiText('已读完全部回复',
                                    textAlign: TextAlign.center));
                      }
                      final post = replies[index - 1];
                      final isThread = !flatReplies &&
                          ['c', 'd', 'f'].contains(post.threadStyle);
                      return Stack(children: [
                        CustomPaint(
                            painter: flatReplies
                                ? null
                                : post.threadStyle == 'f'
                                    ? ThreadLines(lines, index - 1)
                                    : ['c', 'd'].contains(post.threadStyle)
                                        ? TreeReplyLines(
                                            replies,
                                            index - 1,
                                            Theme.of(context)
                                                .dividerColor
                                                .withValues(alpha: .65))
                                        : null,
                            child: Container(
                                key: replyKeys.putIfAbsent(
                                    post.id, () => GlobalKey()),
                                margin: EdgeInsets.only(
                                    left: flatReplies
                                        ? 0
                                        : post.threadStyle == 'f'
                                            ? 44
                                            : (['c', 'd']
                                                    .contains(post.threadStyle)
                                                ? (post.threadDepth > 0
                                                    ? post.threadDepth
                                                            .clamp(0, 3) *
                                                        22.0
                                                    : (post.parentId != null
                                                        ? 22.0
                                                        : 0.0))
                                                : 0)),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 7),
                                decoration: BoxDecoration(
                                    color: highlighted == post.id ? Theme.of(context).colorScheme.secondaryContainer : null,
                                    border: Border(
                                        bottom: BorderSide(
                                            color: Theme.of(context)
                                                .dividerColor
                                                .withValues(alpha: .14)))),
                                child:
                                    Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                  if (!widget.forum.discourse &&
                                      post.threadStyle != 'c' &&
                                      (post.parentId != null ||
                                          post.parentLabel.isNotEmpty))
                                    InkWell(
                                      onTap: () {
                                        if (post.threadStyle != 'b') {
                                          jumpToParent(post);
                                          return;
                                        }
                                        final parent = data!.posts
                                            .where((p) => p.id == post.parentId)
                                            .firstOrNull;
                                        showModalBottomSheet<void>(
                                            context: context,
                                            showDragHandle: true,
                                            builder: (c) => SafeArea(
                                                child: Padding(
                                                    padding:
                                                        const EdgeInsets.all(
                                                            16),
                                                    child:
                                                        SingleChildScrollView(
                                                            child: Column(
                                                                crossAxisAlignment:
                                                                    CrossAxisAlignment
                                                                        .start,
                                                                mainAxisSize:
                                                                    MainAxisSize
                                                                        .min,
                                                                children: [
                                                          UiText(
                                                              parent == null
                                                                  ? (post
                                                                          .parentLabel
                                                                          .isEmpty
                                                                      ? '上层回复'
                                                                      : post
                                                                          .parentLabel)
                                                                  : '#' +
                                                                      parent
                                                                          .number
                                                                          .toString() +
                                                                      ' ' +
                                                                      parent
                                                                          .author,
                                                              style: const TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .bold)),
                                                          const SizedBox(
                                                              height: 8),
                                                          if (parent != null)
                                                            render(parent.html)
                                                          else
                                                            UiText(post
                                                                    .parentExcerpt
                                                                    .isEmpty
                                                                ? '该回复不在当前已加载页面。'
                                                                : post
                                                                    .parentExcerpt),
                                                          TextButton(
                                                              onPressed: () {
                                                                Navigator.pop(
                                                                    c);
                                                                jumpToParent(
                                                                    post);
                                                              },
                                                              child:
                                                                  const UiText(
                                                                      '跳转到原回复')),
                                                        ])))));
                                      },
                                      child: Container(
                                          decoration: BoxDecoration(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .surfaceContainerHighest
                                                  .withValues(alpha: .55),
                                              borderRadius:
                                                  BorderRadius.circular(5)),
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 5),
                                          margin:
                                              const EdgeInsets.only(bottom: 5),
                                          child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                UiText(
                                                    post.parentLabel.isNotEmpty
                                                        ? post.parentLabel
                                                        : '↳ 回复 ${data!.posts.where((p) => p.id == post.parentId).map((p) => "#${p.number} ${p.author}").firstOrNull ?? "上层回复"}',
                                                    style: TextStyle(
                                                        fontSize: 11,
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .primary)),
                                                if (post.threadStyle == 'h' &&
                                                    post.parentHtml.isNotEmpty)
                                                  render(post.parentHtml),
                                                if (post.threadStyle != 'h' &&
                                                    post.parentExcerpt
                                                        .isNotEmpty &&
                                                    post.threadStyle != 'b')
                                                  Text(post.parentExcerpt,
                                                      maxLines:
                                                          post.threadStyle ==
                                                                  'h'
                                                              ? 4
                                                              : 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: const TextStyle(
                                                          fontSize: 11)),
                                              ])),
                                    ),
                                  Row(children: [
                                    MemberAvatar(
                                        widget.forum, post.avatar, post.author,
                                        size: 24),
                                    const SizedBox(width: 7),
                                    if (isOriginalPoster(post))
                                      Padding(
                                          padding:
                                              const EdgeInsets.only(right: 6),
                                          child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 5,
                                                      vertical: 2),
                                              decoration: BoxDecoration(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .primaryContainer,
                                                  borderRadius:
                                                      BorderRadius.circular(4)),
                                              child: const UiText('楼主',
                                                  style: TextStyle(
                                                      fontSize: 10)))),
                                    Expanded(
                                        child: InkWell(
                                            onTap: () => openMember(context,
                                                widget.forum, post.author),
                                            child: Text(post.author,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 12,
                                                    fontWeight:
                                                        FontWeight.w600)))),
                                    TimeLabel(post.createdAt,
                                        fallback: post.timeLabel),
                                    const SizedBox(width: 6),
                                    Tooltip(message: uiTr(context,'复制回复链接'),
                                      child: InkWell(
                                        onTap: () => copyLink(widget.forum.replyUrl(activeTopic.id,post)),
                                        child: Padding(padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 3),
                                          child: Text('#${post.number}', style: const TextStyle(fontSize: 11))))),
                                    SocialBar(
                                        widget.forum, activeTopic.id, post.id,
                                        onChanged: changedAction,
                                        liked: post.liked,
                                        likes: post.likes,
                                        page: post.sourcePage,
                                        key: ValueKey('social/${post.id}')),
                                    IconButton(
                                        tooltip:
                                            uiTr(context, '回复 ${post.author}'),
                                        constraints: const BoxConstraints(
                                            minWidth: 36, minHeight: 36),
                                        padding: const EdgeInsets.all(8),
                                        icon: const Icon(Icons.reply, size: 18),
                                        onPressed: () => compose(post)),
                                  ]),
                                  Padding(
                                      padding: const EdgeInsets.only(
                                          left: 31, bottom: 3),
                                      child: render(post.html)),
                                  if (isThread &&
                                      ['c', 'd'].contains(post.threadStyle) &&
                                      childCount(post.id) > 0)
                                    if (collapsedReplies.contains(post.id))
                                      Padding(
                                          padding:
                                              const EdgeInsets.only(left: 12),
                                          child: InkWell(
                                              onTap: () => setState(() => collapsedReplies
                                                  .remove(post.id)),
                                              child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Container(
                                                        width: 17,
                                                        height: 17,
                                                        decoration: BoxDecoration(
                                                            border: Border(
                                                                left: BorderSide(
                                                                    color: Theme.of(context)
                                                                        .dividerColor),
                                                                bottom: BorderSide(
                                                                    color: Theme.of(
                                                                            context)
                                                                        .dividerColor)),
                                                            borderRadius:
                                                                const BorderRadius
                                                                    .only(
                                                                    bottomLeft:
                                                                        Radius.circular(
                                                                            8)))),
                                                    const SizedBox(width: 5),
                                                    Icon(
                                                        Icons
                                                            .add_circle_outline,
                                                        size: 17,
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .onSurfaceVariant),
                                                    const SizedBox(width: 4),
                                                    UiText(
                                                        childCount(post.id)
                                                                .toString() +
                                                            ' 条回复',
                                                        style: TextStyle(
                                                            fontSize: 11,
                                                            color: Theme.of(
                                                                    context)
                                                                .colorScheme
                                                                .onSurfaceVariant)),
                                                  ])))
                                    else
                                      Align(
                                          alignment: Alignment.centerLeft,
                                          child: SizedBox(
                                              width: 28,
                                              height: 22,
                                              child: IconButton(
                                                  tooltip:
                                                      uiTr(context, '折叠回复'),
                                                  padding: EdgeInsets.zero,
                                                  onPressed: () => setState(
                                                      () => collapsedReplies
                                                          .add(post.id)),
                                                  icon: Icon(Icons.remove_circle_outline,
                                                      size: 17,
                                                      color: Theme.of(context)
                                                          .colorScheme
                                                          .onSurfaceVariant)))),
                                ]))),
                      ]);
                    })))));
  }
}

Future<void> openDrafts(BuildContext context, Forum forum) async {
  final store = ReaderStore.instance;
  final prefix = readerScope(forum);
  final choice = await showModalBottomSheet<Map>(
    context:context, showDragHandle:true,
    builder:(sheet)=>SafeArea(child:ListenableBuilder(listenable:store,builder:(_,__) {
      final rows=store.drafts.entries.where((e)=>e.key.startsWith(prefix)).toList()
        ..sort((a,b)=> (b.value['time'] as int).compareTo(a.value['time']));
      return ListView(shrinkWrap:true,children:[
        const ListTile(title:UiText('草稿箱')),
        if(rows.isEmpty) const ListTile(title:UiText('暂无草稿')),
        for(final row in rows) ListTile(
          leading:Icon(row.value['id']==0 ? Icons.edit_outlined : Icons.reply),
          title:Text(row.value['id']==0 ? row.value['title'] : row.value['topic'],
              maxLines:1,overflow:TextOverflow.ellipsis),
          subtitle:Text(row.value['body'],maxLines:2,overflow:TextOverflow.ellipsis),
          onTap:()=>Navigator.pop(sheet,row.value),
          trailing:IconButton(icon:const Icon(Icons.delete_outline),onPressed:() async {
            final ok=await showDialog<bool>(context:sheet,builder:(d)=>AlertDialog(
              title:const UiText('删除这份草稿？'),actions:[
                TextButton(onPressed:()=>Navigator.pop(d,false),child:const UiText('取消')),
                TextButton(onPressed:()=>Navigator.pop(d,true),child:const UiText('删除')),
              ]));
            if(ok==true)store.draft(row.key,null);
          })),
      ]);
    })));
  if(choice==null || !context.mounted || readerScope(forum)!=prefix)return;
  final topic=Topic(choice['id'],choice['topic']);
  final result=await Navigator.push<Object>(context,MaterialPageRoute(
    builder:(_)=>Composer(forum,topic,creating:topic.id==0)));
  if(context.mounted && (result is Topic || result==true)) {
    await Navigator.push(context,MaterialPageRoute<void>(
        builder:(_)=>TopicPage(forum,result is Topic ? result : topic)));
  }
}

class Composer extends StatefulWidget {
  final bool creating;
  final Forum forum;
  final Topic topic;
  final Post? quote;
  const Composer(this.forum, this.topic,
      {this.quote, this.creating = false, super.key});
  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> with WidgetsBindingObserver {
  final title = TextEditingController();
  final tags = TextEditingController();
  ForumSection? section;
  List<ForumSection> sections = [];
  Future<void> pickSection() async {
    String query = '';
    final pins=store.pins(readerScope(widget.forum));
    final ordered=[
      for(final pin in pins) ...sections.where(pin.matches),
      ...sections.where((s)=>!pins.any(s.matches)),
    ];
    final chosen = await showModalBottomSheet<ForumSection>(
        context: context,
        isScrollControlled: true,
        builder: (c) => StatefulBuilder(
            builder: (c, update) => SafeArea(
                minimum:EdgeInsets.only(bottom:MediaQuery.viewInsetsOf(c).bottom),
                child: SizedBox(
                    height: (MediaQuery.sizeOf(c).height-MediaQuery.viewInsetsOf(c).bottom)*.85,
                    child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(children: [
                          UiText(widget.forum.discourse ? '选择可发帖分类' : '选择节点'),
                          TextField(
                              decoration: InputDecoration(
                                  prefixIcon: Icon(Icons.search),
                                  hintText: uiTr(context, '搜索名称')),
                              onChanged: (s) =>
                                  update(() => query = s.toLowerCase())),
                          Expanded(child:Builder(builder:(context){
                            final rows=ordered.where((s)=>
                              '${s.parentName} ${s.name} ${s.id}'.toLowerCase().contains(query)).toList();
                            if(rows.isEmpty) return const Center(child:UiText('没有匹配的项目'));
                            return ListView.builder(
                              keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,
                              itemCount:rows.length,itemBuilder:(context,i){
                                final s=rows[i];
                                return ListTile(dense:true,
                                  title:Text(s.name),
                                  subtitle:s.parentName.isEmpty?null:Text(s.parentName),
                                  trailing:pins.any(s.matches)?const Icon(Icons.push_pin,size:16):null,
                                  onTap:()=>Navigator.pop(c,s));
                              });
                          }))
                        ]))))));
    if (chosen != null && mounted) {
      setState(() => section = chosen);
      scheduleSave();
    }
  }

  bool uploading = false;
  String uploadStage = '';
  String? uploadError;
  void insert(String value) {
    final selection = text.selection;
    final start = selection.isValid ? selection.start : text.text.length;
    final end = selection.isValid ? selection.end : text.text.length;
    final added = '\n$value\n';
    text.value = TextEditingValue(
        text: text.text.replaceRange(start, end, added),
        selection: TextSelection.collapsed(offset: start + added.length));
    saveDraft();
  }

  Future<void> imageLink() async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
                title: const UiText('插入图片链接'),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (!widget.forum.discourse)
                    const UiText(
                        'V2EX 优先使用 i.imgur.com 或 i.v2ex.co 的图片链接；其他地址可能仅显示为链接。',
                        style: TextStyle(fontSize: 12)),
                  TextField(
                      controller: controller,
                      keyboardType: TextInputType.url,
                      autofocus: true,
                      decoration: InputDecoration(hintText: 'https://…'))
                ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const UiText('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, controller.text.trim()),
                      child: const UiText('插入'))
                ]));
    // Dispose after dialog animation has released its TextField.
    Future<void>.delayed(const Duration(seconds: 1), controller.dispose);
    if (value == null || !mounted) return;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        value.contains(RegExp(r'[\s\[\]()]'))) {
      setState(() => uploadError = '请输入完整的 HTTPS 图片地址');
      return;
    }
    insert(widget.forum.discourse || widget.creating ? '![图片]($value)' : value);
  }

  Future<void> uploadImage() async {
    if (uploading || sending) return;
    setState(() {
      uploadError = null;
      uploading = true;
      uploadStage = widget.forum.discourse ? '正在打开图片选择器…' : '正在检查 Imgur 登录状态…';
    });
    try {
      ImgurAccount? imgurAccount;
      if (!widget.forum.discourse) {
        try {
          imgurAccount =
              await ImgurSession.current().timeout(const Duration(seconds: 40));
        } catch (_) {}
        if (!mounted) return;
        if (imgurAccount == null) {
          setState(() => uploadStage = '请完成 Imgur 登录，完成后继续选图…');
          if (!await ImgurSession.connect(context)) return;
          if (!mounted) return;
          setState(() => uploadStage = '正在确认 Imgur 账号…');
          imgurAccount =
              await ImgurSession.current().timeout(const Duration(seconds: 40));
          if (imgurAccount == null)
            throw const ForumError('尚未取得 Imgur 登录态，请完成登录后重试');
        }
      }
      if (!mounted) return;
      setState(() => uploadStage = '请选择图片…');
      final selected = await SelectedImage.pick();
      if (selected == null || !mounted) return;
      setState(() => uploadStage = '请确认预览并上传…');
      final accepted = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
                  title: const UiText('上传图片'),
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    Image.memory(selected.bytes,
                        height: 180,
                        cacheWidth: 600,
                        errorBuilder: (_, e, s) =>
                            const Icon(Icons.image, size: 64)),
                    const SizedBox(height: 8),
                    UiText(
                        '上传到 ${widget.forum.discourse ? 'LINUX DO' : 'Imgur'}，成功后插入草稿。\n${(selected.bytes.length / 1024 / 1024).toStringAsFixed(1)} MB',
                        style: const TextStyle(fontSize: 12))
                  ]),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c, false),
                        child: const UiText('取消')),
                    FilledButton(
                        onPressed: () => Navigator.pop(c, true),
                        child: const UiText('上传'))
                  ]));
      if (accepted != true || !mounted) return;
      setState(() => uploadStage =
          '正在上传到 ${widget.forum.discourse ? 'LINUX DO' : 'Imgur'}…');
      final markup = await ImageUploads.upload(widget.forum, selected,
          imgurAccount: imgurAccount);
      if (mounted) {
        insert(widget.creating && !widget.forum.discourse
            ? '![图片]($markup)'
            : markup);
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: UiText('图片已上传并插入草稿，尚未发布')));
      }
    } catch (e) {
      if (mounted) setState(() => uploadError = e.toString());
    } finally {
      if (mounted)
        setState(() {
          uploading = false;
          uploadStage = '';
        });
    }
  }

  late final TextEditingController text;
  Post? replyTarget;
  ReplyTicket? ticket;
  DateTime? preparedAt;
  bool preparing = true, sending = false, uncertain = false;
  bool submitted = false, dirty = false;
  final bodyFocus = FocusNode();
  String? accessAction;
  bool get markdown => widget.creating || widget.forum.discourse;
  void preview() {
    saveDraft();
    Navigator.push(context,MaterialPageRoute<void>(builder:(_)=>DraftPreview(
      title: widget.creating ? title.text : widget.topic.title,
      body:text.text,markdown:markdown)));
  }
  String? error;
  Timer? draftTimer;
  late String keyName = '${readerScope(widget.forum)}${widget.topic.id}';
  String? sectionId;
  late String initialMention;
  final store = ReaderStore.instance;

  void scheduleSave() {
    if (submitted) return;
    dirty = true;
    draftTimer?.cancel();
    draftTimer = Timer(const Duration(milliseconds: 400), saveDraft);
  }

  void saveDraft() {
    draftTimer?.cancel();
    if (!dirty || submitted) return;
    dirty = false;
    final target = replyTarget;
    final empty = (text.text.trim().isEmpty || text.text == initialMention)
        && title.text.isEmpty && tags.text.isEmpty;
    store.draft(keyName, empty ? null : {
      'topic':widget.topic.title, 'id':widget.topic.id,
      'title':title.text, 'body':text.text, 'tags':tags.text,
      if(uncertain) 'uncertain':error,
      'section':section?.id ?? sectionId, 'time':DateTime.now().millisecondsSinceEpoch,
      if(target != null) 'target':[target.id,target.number,target.author, target.html.length > 2048
          ? String.fromCharCodes(target.html.runes.take(1600)) : target.html],
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) saveDraft();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final draft = store.drafts[keyName];
    final saved = draft?['target'];
    replyTarget = saved is List && saved.length == 4
        ? Post(saved[0],saved[1],saved[2],saved[3]) : (draft == null ? widget.quote : null);
    initialMention = replyTarget != null && !widget.forum.discourse
        ? '@${replyTarget!.author} ' : '';
    text = TextEditingController(text: draft?['body'] ?? initialMention);
    if (widget.creating) {
      title.text = draft?['title'] ?? '';
      tags.text = draft?['tags'] ?? '';
      sectionId = draft?['section'];
    }
    for (final field in [text,title,tags]) {field.addListener(scheduleSave);}
    if(draft?['uncertain'] is String){
      preparing=false;
      uncertain=true;
      error=draft!['uncertain'];
    } else {
      prepare();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    saveDraft();
    draftTimer?.cancel();
    bodyFocus.dispose();
    title.dispose();
    tags.dispose();
    text.dispose();
    super.dispose();
  }

  Future<void> prepare() async {
    accessAction=null;
    if(keyName!='${readerScope(widget.forum)}${widget.topic.id}'){
      setState(() {ticket=null; preparing=false;error='账号已变更，请重新打开编辑器';});
      return;
    }
    setState(() {
      preparing = true;
      ticket = null;
      error = null;
    });
    try {
      final ReplyTicket result;
      if (widget.creating) {
        final publisher = TopicPublisher(widget.forum);
        if (sections.isEmpty) sections = await publisher.sections();
        if (sections.isEmpty) throw const ForumError('当前账号没有可发帖的分类');
        section ??= sections.where((s) => s.id == sectionId).firstOrNull;
        // Obtain the one-time form only after publication is confirmed.
        result = const ReplyTicket('');
      } else {
        result = await widget.forum.prepareReply(widget.topic.id);
      }
      if (mounted) setState(() {ticket = result; preparedAt = DateTime.now();});
    } catch (e) {
      if (mounted) setState(() {
        error = e.toString();
        accessAction = ForumError.actionFor(e);
      });
    } finally {
      if (mounted) setState(() => preparing = false);
    }
  }

  Future<void> clearSubmitted() async {
    submitted = true;
    draftTimer?.cancel();
    store.draft(keyName, null);
    store.forgetTopic(keyName);
    await store.flushed;
  }

  Future<void> send() async {
    if (sending || uploading || uncertain || preparing) return;
    accessAction = null;
    if (text.text.trim().isEmpty || (initialMention.isNotEmpty && text.text.trim()==initialMention.trim())) {
      setState(()=>error='请填写正文');
      bodyFocus.requestFocus();
      return;
    }
    if (widget.creating && (title.text.trim().isEmpty || section == null)) {
      setState(() => error = '请填写标题并选择${widget.forum.discourse ? '分类' : '节点'}');
      return;
    }
    final accepted = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                title: UiText(widget.creating ? '发布这个主题？' : '发布这条回复？'),
                content: UiText(
                    '将发布到 ${widget.forum.name}${widget.creating ? ' · ${section!.name}' : ''}：\n${widget.creating ? title.text.trim() : widget.topic.title}${widget.creating && !widget.forum.discourse ? '\nV2EX 发帖可能消耗铜币，以网站规则为准。' : ''}'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const UiText('继续编辑')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: const UiText('发布'))
                ]));
    if (accepted != true || !mounted) return;
    if (keyName != '${readerScope(widget.forum)}${widget.topic.id}') {
      setState(() => error = '账号已变更，请重新打开编辑器');
      return;
    }
    saveDraft();
    setState(() {
      sending = true;
      error = null;
    });
    try {
      if (widget.creating) {
        final result = await TopicPublisher(widget.forum).publish(
            title.text, text.text, section!,
            tags: tags.text
                .split(RegExp(r'[,，\s]+'))
                .where((s) => s.isNotEmpty)
                .toSet()
                .toList());
        await clearSubmitted();
        if (mounted) {
          if (result == null)
            ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: UiText('主题已提交审核，请勿重复发布')));
          Navigator.pop(context, result);
        }
        return;
      }
      final fresh = ticket != null && preparedAt != null &&
          DateTime.now().difference(preparedAt!) < const Duration(minutes: 2)
          ? ticket! : await widget.forum.prepareReply(widget.topic.id);
      if (keyName != '${readerScope(widget.forum)}${widget.topic.id}') {
        throw const ForumError('账号已变更，请重新打开编辑器');
      }
      ticket = null;
      await widget.forum.submit(widget.topic.id, text.text, fresh,
          replyTo:
              widget.forum.discourse ? replyTarget?.number : replyTarget?.id);
      await clearSubmitted();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted)
        setState(() {
          error = e.toString();
          uncertain = e is ForumError && e.uncertain;
          if (uncertain) {
            dirty=true;
            saveDraft();
          }
          accessAction = ForumError.actionFor(e);
        });
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !sending && !uploading,
      child: Scaffold(
          appBar: AppBar(
              title:
                  UiText(widget.creating ? '${widget.forum.name} · 发帖' : '写回复'),
              actions: [
                IconButton(tooltip:uiTr(context,'预览'),icon:const Icon(Icons.visibility_outlined),
                    onPressed: sending || uploading ? null : preview),
                TextButton(
                    onPressed: ticket != null &&
                            !preparing &&
                            !sending &&
                            !uploading &&
                            !uncertain
                        ? send
                        : null,
                    child: UiText(sending ? '发送中…' : '发送'))
              ]),
          body: SafeArea(
              child: Padding(
                  padding: const EdgeInsets.fromLTRB(14,4,14,2),
                  child: LayoutBuilder(builder:(context,bounds)=>Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ConstrainedBox(constraints:BoxConstraints(maxHeight:(bounds.maxHeight-55).clamp(0.0,bounds.maxHeight*.56)),
                          child:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
                        if (widget.creating) ...[
                          TextField(
                              controller: title,
                              textInputAction:TextInputAction.next,
                              style:Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight:FontWeight.w600),
                              enabled: !sending && !uploading,
                              maxLines: 2,
                              minLines: 1,
                              decoration: InputDecoration(
                                  hintText: uiTr(context, '标题'),
                                  border: InputBorder.none)),
                          Row(children:[
                            Flexible(flex:widget.forum.discourse?4:1,
                              child:TextButton.icon(
                                onPressed: preparing || sending || uploading ? null : pickSection,
                                icon:const Icon(Icons.folder_outlined,size:18),
                                label:UiText(section?.name ?? (widget.forum.discourse?'选择分类':'选择节点'),
                                  overflow:TextOverflow.ellipsis,maxLines:1))),
                            if(widget.forum.discourse) Expanded(flex:5,child:TextField(
                                controller:tags, enabled:!sending && !uploading,
                                decoration:InputDecoration(isDense:true,
                                  hintText:uiTr(context,'标签（逗号分隔）'),border:InputBorder.none))),
                          ]),
                          const Divider(height: 8),
                        ],
                        if (!widget.creating && replyTarget != null)
                          Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.fromLTRB(10, 6, 2, 6),
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(children: [
                              const Icon(Icons.reply, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                  child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  UiText(
                                      '正在回复 @${replyTarget!.author} · #${replyTarget!.number}',
                                      style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600)),
                                  Text(
                                      html_parser
                                              .parse(replyTarget!.html)
                                              .body
                                              ?.text
                                              .trim()
                                              .replaceAll(
                                                  RegExp(r'\s+'), ' ') ??
                                          '',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12)),
                                ],
                              )),
                              IconButton(
                                tooltip: uiTr(context, '取消回复目标'),
                                onPressed: sending || uploading
                                    ? null
                                    : () {
                                        setState(() => replyTarget = null);
                                        scheduleSave();
                                      },
                                icon: const Icon(Icons.close, size: 18),
                              ),
                            ]),
                          ),
                        if (!widget.creating && replyTarget == null)
                          Padding(padding: const EdgeInsets.only(bottom:6),
                              child:Text(widget.topic.title, maxLines:2,overflow:TextOverflow.ellipsis,
                                  style:Theme.of(context).textTheme.bodySmall)),
                        if (preparing || (sending && !submitted)) const LinearProgressIndicator(minHeight:2),
                        ListenableBuilder(listenable: store, builder: (_, __) => store.writeError
                            ? const UiText('草稿保存失败，请先复制内容')
                            : const SizedBox.shrink()),
                        if (error != null) ...[
                          UiText(error!,style:TextStyle(color:Theme.of(context).colorScheme.error,fontSize:13)),
                          if(uncertain) TextButton(onPressed:() {
                            setState(()=>uncertain=false);
                            dirty=true;
                            saveDraft();
                            prepare();
                          },child:const UiText('已核对，继续编辑'))
                          else if (ticket==null || accessAction!=null)
                            Wrap(children:[
                              if(!uncertain) TextButton(onPressed:preparing?null:prepare,child:const UiText('重试')),
                              if(accessAction!=null) TextButton(onPressed:()async{
                                if(await authenticate(context,widget.forum) && mounted) prepare();
                              },child:UiText(accessAction!)),
                            ]),
                        ],
                        if (uploadError != null) UiText(uploadError!,
                            style: TextStyle(fontSize:12,color:Theme.of(context).colorScheme.error)),
                        if (uploading) ...[
                          const LinearProgressIndicator(minHeight:2),
                          UiText(uploadStage,style: const TextStyle(fontSize:12)),
                        ],
                        ]))),
                        Expanded(
                            child: TextField(
                                focusNode:bodyFocus,
                                controller: text,
                                enabled: !sending && !uploading,
                                expands: true,
                                maxLines: null,
                                minLines: null,
                                textAlignVertical: TextAlignVertical.top,
                                decoration: InputDecoration(
                                    hintText: uiTr(
                                        context,
                                        widget.creating
                                            ? '正文（支持 Markdown）…'
                                            : '写下你的回复…'),
                                    border: InputBorder.none))),
                        EditorTools(controller:text,focus:bodyFocus,markdown:markdown,
                            enabled:!sending && !uploading,upload:uploadImage,imageLink:imageLink),
                      ]))))));
}

class Problem extends StatelessWidget {
  final String message;
  final String loginLabel;
  final VoidCallback retry, login;
  final bool needsLogin;
  const Problem(this.message, this.retry, this.login,
      {this.needsLogin = false, this.loginLabel='登录 / 验证', super.key});
  @override
  Widget build(BuildContext context) => Center(
      child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.cloud_off_outlined, size: 36),
            const SizedBox(height: 12),
            UiText(message),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              OutlinedButton(onPressed: retry, child: const UiText('重试')),
              if (needsLogin)
                FilledButton(onPressed: login, child: UiText(loginLabel))
            ])
          ])));
}

class ForumIcon extends StatelessWidget {
  final Forum forum;
  const ForumIcon(this.forum, {super.key});
  @override
  Widget build(BuildContext context) => ClipRRect(
      borderRadius: BorderRadius.circular(5),
      child: Image.asset(
          forum.discourse ? 'assets/linuxdo.png' : 'assets/v2ex.png',
          width: 24,
          height: 24));
}

class ForumTitle extends StatelessWidget {
  final Forum forum;
  const ForumTitle(this.forum, {super.key});
  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        ForumIcon(forum),
        const SizedBox(width: 8),
        Flexible(
            child: Text(forum.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)))
      ]);
}

class UserAvatar extends StatelessWidget {
  final String url, name;
  final double size;
  const UserAvatar(this.url, this.name, {this.size = 28, super.key});
  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
        color: Theme.of(context).colorScheme.secondaryContainer,
        child: Center(
            child: Text(
                name.isEmpty ? '·' : name.characters.first.toUpperCase(),
                style: TextStyle(fontSize: size * .45))));
    return ClipRRect(
        borderRadius: BorderRadius.circular(5),
        child: SizedBox(
            width: size,
            height: size,
            child: url.isEmpty
                ? fallback
                : FutureBuilder(
                    future: AvatarLoader.load(url),
                    builder: (context, snapshot) => snapshot.hasData
                        ? Image.memory(snapshot.data!,
                            cacheWidth: 96,
                            cacheHeight: 96,
                            gaplessPlayback: true,
                            filterQuality: FilterQuality.low,
                            fit: BoxFit.cover,
                            errorBuilder: (_, error, stack) => fallback)
                        : fallback)));
  }
}

class TimeLabel extends StatelessWidget {
  final DateTime? date;
  final String fallback;
  const TimeLabel(this.date, {this.fallback = '', super.key});
  @override
  Widget build(BuildContext context) {
    String label = fallback.split('·').first.trim();
    String full = label;
    if (date != null) {
      final local = date!.toLocal();
      full = local.toString().split('.').first;
      final delta = DateTime.now().difference(local);
      if (delta.isNegative || delta.inMinutes < 1) {
        label = '刚刚';
      } else if (delta.inHours < 1) {
        label = '${delta.inMinutes}分钟前';
      } else if (delta.inDays < 1) {
        label = '${delta.inHours}小时前';
      } else if (delta.inDays < 7) {
        label = '${delta.inDays}天前';
      } else {
        label =
            '${local.year == DateTime.now().year ? '' : '${local.year}/'}${local.month}/${local.day}';
      }
    }
    return Tooltip(
        message: full.isEmpty ? '时间未提供' : full,
        child: UiText(label.isEmpty ? '时间未知' : label,
            style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.onSurfaceVariant)));
  }
}
