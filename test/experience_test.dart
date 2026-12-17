import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forum_app/forum.dart';
import 'package:forum_app/main.dart';
import 'package:forum_app/reader_store.dart';
import 'package:forum_app/session.dart';
import 'package:forum_app/editor_tools.dart';
import 'package:forum_app/profile.dart';
import 'package:forum_app/notifications.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    Session.linuxSessionChanged();
    messenger.setMockMethodCallHandler(Session.channel, (_) async => null);
  });
  tearDown(() {
    ReaderStore.instance.drafts.clear();
    for (final f in forums) {
      ReaderStore.instance.setPins(readerScope(f), []);
    }
    messenger.setMockMethodCallHandler(Session.channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('Login redirects and unauthorized reads recover, never writes or JSON permission failures', () {
    final endpoint = forums.last.url('/notifications.json');
    for (final r in [
      const ForumResponse(403, '{"error_type":"not_logged_in"}'),
      const ForumResponse(401, '{}'),
      const ForumResponse(302, '', '/login?next=/'),
    ]) {
      expect(Session.needsRecovery(endpoint, 'GET', r), true);
      expect(Session.needsRecovery(endpoint, 'POST', r), false);
      expect(
        () => decodeResponse(r),
        throwsA(isA<ForumError>().having((e) => e.action, 'action', '去登录')),
      );
    }
    for (final r in [
      const ForumResponse(403, '{"errors":["forbidden"]}'),
      const ForumResponse(403, '<html>Forbidden</html>'),
      const ForumResponse(200, '<html>Server error</html>'),
      const ForumResponse(429, ''),
    ]) {
      expect(Session.needsRecovery(endpoint, 'GET', r), false);
      expect(
        () => decodeResponse(r),
        throwsA(isA<ForumError>().having((e) => e.needsLogin, 'login', false)),
      );
    }
  });
  test('Topic, member, reply form and messages distinguish a real challenge from permission denial', () async {
    var response = const ForumResponse(
      403,
      '<html><head><title>Just a moment...</title></head></html>',
    );
    final forum = Forum(
      'LINUX DO',
      'linux.do',
      true,
      transport: (uri, {method = 'GET', headers = const {}, body}) async =>
          response,
    );
    for (final verification in [true, false]) {
      for (final fn in <Future<Object?> Function()>[
        () => forum.discussion(const Topic(1, 'T')),
        () => ProfileService(forum).member('alice'),
        () => forum.prepareReply(1),
        () => NoticeService(forum).list(),
      ]) {
        await expectLater(
          fn(),
          throwsA(
            isA<ForumError>()
                .having((e) => e.verification, 'verification', verification)
                .having((e) => e.needsLogin, 'actionable', verification),
          ),
        );
      }
      response = const ForumResponse(403, '{"errors":["forbidden"]}');
    }
  });
  testWidgets(
    'One background recovery for multiple protected reads and no replay for POST',
    (tester) async {
      final calls = <String>[];
      var ready = false;
      messenger.setMockMethodCallHandler(Session.channel, (call) async {
        if (call.method == 'refreshLinuxSession') {
          calls.add('open');
          return 'ready';
        }
        if (call.method == 'request') {
          final uri = Uri.parse(call.arguments['url']);
          calls.add(call.arguments['method'] + uri.path);
          return ready
              ? {'status': 200, 'body': '{}'}
              : {'status': 401, 'body': '{}'};
        }
        return null;
      });
      final a = forums.last.get('/notifications.json');
      final b = forums.last.get('/u/alice.json');
      final c = Session.request(forums.last.url('/posts.json'), method: 'POST');
      await tester.pump();
      ready = true;
      await tester.pump(const Duration(seconds: 2));
      expect((await a).status, 200);
      expect((await b).status, 200);
      expect((await c).status, 401);
      expect(calls.where((x) => x == 'open'), hasLength(1));
      expect(calls.where((x) => x.startsWith('POST')), hasLength(1));
    },
  );

  testWidgets(
    'Lost response is kept in the draft and never retried automatically',
    (tester) async {
      var sends = 0;
      final forum = Forum(
        'V2EX',
        'www.v2ex.com',
        false,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
          if (method == 'POST') {
            sends++;
            throw const SocketException('Disconnected');
          }
          return const ForumResponse(
            200,
            '<input name="once" value="123"><textarea name="content"></textarea>',
          );
        },
      );
      Widget editor() =>
          MaterialApp(home: Composer(forum, const Topic(45, 'T')));
      await tester.pumpWidget(editor());
      await tester.pumpAndSettle();
      expect(find.byTooltip('加粗'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Keep this reply');
      await tester.tap(find.text('发送'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发布'));
      await tester.pumpAndSettle();
      expect(find.text('已核对，继续编辑'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(editor());
      await tester.pumpAndSettle();
      expect(find.text('Keep this reply'), findsOneWidget);
      await tester.tap(find.text('已核对，继续编辑'));
      await tester.pumpAndSettle();
      expect(find.text('已核对，继续编辑'), findsNothing);
      expect(sends, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Pinned V2EX nodes appear after All and Hot, and use the node route',
    (tester) async {
      final urls = <Uri>[];
      final forum = Forum(
        'V2EX',
        'www.v2ex.com',
        false,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
          urls.add(uri);
          return const ForumResponse(
            200,
            '<div id="Tabs"><a href="/?tab=tech">技术</a></div><h1>Topics</h1>',
          );
        },
      );
      ReaderStore.instance.setPins(readerScope(forum), [
        const ForumSection('flutter', 'Flutter', 'node'),
      ]);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Feed(forum))));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('最热')).dx,
        lessThan(tester.getTopLeft(find.text('Flutter')).dx),
      );
      expect(
        tester.getTopLeft(find.text('技术')).dx,
        greaterThan(tester.getTopLeft(find.text('Flutter')).dx),
      );
      await tester.tap(find.text('Flutter'));
      await tester.pumpAndSettle();
      expect(urls.last.path, '/go/flutter');
      expect(find.text('Flutter'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  test('Canonical topic and floor URLs', () {
    const reply = Post(8123, 125, 'A', 'B', sourcePage: 2);
    expect(forums.first.topicUrl(23).toString(), 'https://www.v2ex.com/t/23');
    expect(
      forums.first.replyUrl(23, reply).toString(),
      'https://www.v2ex.com/t/23?p=2#r_8123',
    );
    expect(
      forums.last.replyUrl(23, reply).toString(),
      'https://linux.do/t/topic/23/125',
    );
  });

  testWidgets(
    'Copy the topic URL and the precise floor without changing pages',
    (tester) async {
      String? copied;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      final forum = Forum(
        'LINUX DO',
        'linux.do',
        true,
        transport: (uri, {method = 'GET', headers = const {}, body}) async =>
            const ForumResponse(
              200,
              '{"post_stream":{"posts":[{"id":71,"post_number":1,"username":"A","cooked":"topic"},{"id":72,"post_number":2,"username":"B","cooked":"reply"}],"stream":[71,72]}}',
            ),
      );
      await tester.pumpWidget(
        MaterialApp(home: TopicPage(forum, const Topic(23, 'T'))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('回复展开选项'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制帖子链接'));
      await tester.pumpAndSettle();
      expect(copied, 'https://linux.do/t/topic/23');
      await tester.tap(find.byTooltip('复制回复链接'));
      await tester.pumpAndSettle();
      expect(copied, 'https://linux.do/t/topic/23/2');
      await tester.pumpWidget(const SizedBox());
    },
  );
  test(
    'Pins survive restart with order, account, section kind and slug preserved',
    () async {
      final dir = await Directory.systemTemp.createTemp('v2do-pins-');
      addTearDown(() => dir.delete(recursive: true));
      final a = ReaderStore(), b = ReaderStore();
      await a.load(dir);
      const tag = ForumSection('5', 'Tips', 'tag', slug: 'tips');
      const cat = ForumSection(
        '5',
        'Tools',
        'category',
        slug: 'tools',
        parentName: 'Tech',
      );
      a.setPins('linux.do/alice/', [cat, tag, cat]);
      await a.flushed;
      await b.load(dir);
      expect(b.pins('linux.do/bob/'), isEmpty);
      expect(b.pins('www.v2ex.com/alice/'), isEmpty);
      expect(b.pins('linux.do/alice/').map((s) => s.slug), ['tools', 'tips']);
      expect(b.pins('linux.do/alice/').first.parentName, 'Tech');
    },
  );
  testWidgets('Pin, select and remove a category from the feed', (
    tester,
  ) async {
    final paths = <String>[];
    final f = Forum(
      'LINUX DO',
      'linux.do',
      true,
      transport: (uri, {method = 'GET', headers = const {}, body}) async {
        paths.add(uri.path);
        return ForumResponse(
          200,
          uri.path == '/site.json'
              ? '{"categories":[{"id":5,"name":"Tools","slug":"tools"}]}'
              : '{"topic_list":{"topics":[]}}',
        );
      },
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Feed(f))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分类 / 标签'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('固定到首页'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tools'));
    await tester.pumpAndSettle();
    expect(paths.last, '/c/tools/5/l/latest.json');
    await tester.tap(find.text('Tools').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('已固定'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('取消固定'));
    await tester.pumpAndSettle();
    expect(ReaderStore.instance.pins(readerScope(f)), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
  test(
    'Markdown wraps selected text, prefixes multiple lines and selects the URL',
    () {
      const value = TextEditingValue(
        text: 'ab\ncd',
        selection: TextSelection(baseOffset: 0, extentOffset: 5),
      );
      expect(formatSelection(value, FormatAction.quote).text, '> ab\n> cd');
      expect(formatSelection(value, FormatAction.bold).text, '**ab\ncd**');
      final link = formatSelection(value, FormatAction.link);
      expect(link.selection.textInside(link.text), 'https://');
      expect(
        formatSelection(
          const TextEditingValue(),
          FormatAction.italic,
        ).selection.baseOffset,
        1,
      );
    },
  );
  test('Preview contains safe local formatting only', () {
    final result = previewMarkup(
      '**Welcome** ![test](https://example.org/img.jpg)\n\n<img src="https://example.org/track"><iframe src="https://example.org"></iframe>',
    );
    expect(result, contains('<strong>Welcome</strong>'));
    expect(result, isNot(contains('src=')));
    expect(result, isNot(contains('<img')));
    expect(result, isNot(contains('<iframe')));
  });
  testWidgets(
    'Small screen and keyboard keep writing, formatting and preview accessible without posting',
    (tester) async {
      tester.view.physicalSize = const Size(340, 640);
      tester.view.devicePixelRatio = 1;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final methods = <String>[];
      final forum = Forum(
        'LINUX DO',
        'linux.do',
        true,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
          methods.add(method);
          return const ForumResponse(
            200,
            '{"categories":[{"id":3,"name":"Test","permission":1}]}',
          );
        },
      );
      await tester.pumpWidget(
        MaterialApp(home: Composer(forum, const Topic(0, 'T'), creating: true)),
      );
      await tester.pumpAndSettle();
      final editor = find.byType(TextField).last;
      await tester.enterText(editor, 'hello');
      await tester.tap(find.byTooltip('加粗'));
      await tester.pump();
      expect(tester.widget<TextField>(editor).controller!.text, 'hello****');
      await tester.tap(find.byTooltip('预览'));
      await tester.pumpAndSettle();
      expect(find.byType(DraftPreview), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(editor).controller!.text, 'hello****');
      expect(methods, ['GET']);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
