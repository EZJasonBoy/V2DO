import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:forum_app/image_store.dart';
import 'package:forum_app/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forum_app/account.dart';
import 'package:forum_app/forum.dart';
import 'package:forum_app/main.dart';
import 'package:forum_app/reader_store.dart';
import 'package:forum_app/session.dart';
import 'package:forum_app/notifications.dart';

Map row(int n) => {
  'id': 100 + n,
  'post_number': n,
  'username': n == 1 || n % 100 == 0 ? 'owner' : 'other',
  'cooked': 'row $n',
};
ForumResponse linux(List<int> numbers, [List<int>? stream]) => ForumResponse(
  200,
  jsonEncode({
    'post_stream': {
      'posts': numbers.map(row).toList(),
      if (stream != null) 'stream': stream.map((n) => n + 100).toList(),
    },
  }),
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    messenger.setMockMethodCallHandler(Session.channel, (_) async => null);
  });
  tearDown(() {
    ReaderStore.instance.seen.clear();
    ReaderStore.instance.drafts.clear();
    messenger.setMockMethodCallHandler(Session.channel, null);
  });

  test('Cold start restores only the selected forum/account feed, history and drafts', () async {
    final dir = await Directory.systemTemp.createTemp('v2do-local-test-');
    addTearDown(() => dir.delete(recursive: true));
    final first = ReaderStore();
    await first.load(dir);
    first.putFeed('linux.do/bob/latest', [
      const Topic(123, 'Topic', replies: 6),
    ]);
    first.mark('linux.do/bob/123', 4);
    first.draft('linux.do/bob/0', {
      'title': 'Draft',
      'tags': 'flutter',
      'section': '4',
      'body': 'text',
    });
    first.draft('linux.do/bob/123', {
      'target': [77, 5, 'op', 'body'],
      'body': 'reply',
    });
    await first.flushed;
    final second = ReaderStore();
    await second.load(dir);
    expect(second.seen['linux.do/bob/123'], 4);
    expect(second.drafts['linux.do/bob/0']?['section'], '4');
    expect(second.drafts['linux.do/bob/123']?['target'][1], 5);
    expect(second.feed('linux.do/bob/latest').single.replies, 6);
    expect(second.feed('linux.do/other/latest'), isEmpty);
    expect(second.drafts['linux.do/other/123'], isNull);
    second.invalidate('linux.do/');
    second.draft('linux.do/bob/123', null);
    await second.flushed;
    final third = ReaderStore();
    await third.load(dir);
    expect(third.feed('linux.do/bob/latest'), isEmpty);
    expect(third.drafts.containsKey('linux.do/bob/123'), false);
    expect(third.drafts.length, 1);
  });

  test('Topic memory cache is bounded and invalidated after a mutation', () {
    final store = ReaderStore();
    for (int i = 0; i < 11; i++) {
      store.putTopic('forum/u/$i', Discussion('body $i', []));
    }
    expect(store.topic('forum/u/0'), isNull);
    expect(store.topic('forum/u/10')?.body, 'body 10');
    store.forgetTopic('forum/u/10');
    expect(store.topic('forum/u/10'), isNull);
  });

  test(
    'Image cache shares simultaneous reads, persists, evicts and clears',
    () async {
      final dir = await Directory.systemTemp.createTemp('v2do-cache-test-');
      addTearDown(() => dir.delete(recursive: true));
      final initial = ImageStore(budget: 40);
      await initial.init(dir);
      var calls = 0;
      Future<Uint8List> fetch() async {
        calls++;
        return Uint8List(10);
      }

      await Future.wait([initial.load('a', fetch), initial.load('a', fetch)]);
      expect(calls, 1);
      final next = ImageStore(budget: 40);
      await next.init(dir);
      await next.load('a', fetch);
      expect(calls, 1);
      for (final id in ['b', 'c', 'd', 'e']) {
        await next.load(id, fetch);
      }
      expect(next.bytes, 40);
      await next.load('a', fetch);
      expect(calls, 6);
      await next.clear();
      expect(next.bytes, 0);
      expect(await dir.list().length, 0);
    },
  );
  testWidgets(
    'Cold start contacts only the chosen forum; switching loads the other one once',
    (tester) async {
      final prefs = AppPreferences.instance;
      prefs.startForum = 0;
      prefs.autoUpdate = false;
      Accounts.states[0].value = const AccountState(
        account: ForumAccount('test', ''),
        verified: true,
      );
      Accounts.states[1].value = const AccountState(
        account: ForumAccount('fixture', ''),
        verified: true,
      );
      final paths = <Uri>[];
      messenger.setMockMethodCallHandler(Session.channel, (call) async {
        if (call.method != 'request') return null;
        final uri = Uri.parse(call.arguments['url']);
        paths.add(uri);
        return {
          'status': 200,
          'body': uri.host == 'linux.do'
              ? '{"topic_list":{"topics":[]},"current_user":{"username":"fixture"}}'
              : '<h1>Home</h1><div id="menu-body"><a href="/member/test">test</a></div><a href="/notifications">12 unread</a>每日登录奖励已领取',
        };
      });
      await tester.pumpWidget(const MaterialApp(home: HomePage()));
      await tester.pumpAndSettle();
      expect(paths.where((p) => p.host == 'linux.do'), isEmpty);
      expect(UnreadMessages.counts[0].value, 12);
      expect(paths.where((p) => p.path == '/' && !p.hasQuery).length, 1);
      await tester.tap(find.text('LINUX DO').last);
      await tester.pumpAndSettle();
      expect(paths.where((p) => p.path == '/latest.json').length, 1);
      await tester.tap(find.text('V2EX').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('LINUX DO').last);
      await tester.pumpAndSettle();
      expect(paths.where((p) => p.path == '/latest.json').length, 1);
      expect(paths.where((p) => p.path == '/session/current.json').length, 1);
      await tester.pumpWidget(const SizedBox());
      Accounts.states[0].value = const AccountState();
      Accounts.states[1].value = const AccountState();
    },
  );

  testWidgets(
    'A 2000-reply topic fetches just the tail in reverse and filters the author on the server',
    (tester) async {
      final calls = <Uri>[];
      final forum = Forum(
        'LINUX DO',
        'linux.do',
        true,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
          calls.add(uri);
          if (uri.queryParameters['username_filters'] == 'owner')
            return linux([1, 100, 200], [1, 100, 200]);
          if (uri.path.endsWith('/posts.json')) {
            return linux(
              uri.queryParametersAll['post_ids[]']!
                  .map((id) => int.parse(id) - 100)
                  .toList(),
            );
          }
          return linux(
            List.generate(20, (i) => i + 1),
            List.generate(2001, (i) => i + 1),
          );
        },
      );
      await tester.pumpWidget(
        MaterialApp(home: TopicPage(forum, const Topic(40, 'Long'))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('正序'));
      await tester.pumpAndSettle();
      expect(calls.length, 2);
      expect(calls.last.queryParametersAll['post_ids[]']!.length, 20);
      expect(calls.last.queryParametersAll['post_ids[]']!.last, '2101');
      expect(find.text('row 2001', findRichText: true), findsOneWidget);
      await tester.tap(find.text('只看楼主'));
      await tester.pumpAndSettle();
      expect(calls.length, 3);
      expect(calls.last.queryParameters['username_filters'], 'owner');
      expect(find.text('row 200', findRichText: true), findsOneWidget);
      expect(find.text('row 2001', findRichText: true), findsNothing);
      await tester.tap(find.text('✓ 只看楼主'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('倒序'));
      await tester.pumpAndSettle();
      expect(find.text('row 2', findRichText: true), findsOneWidget);
    },
  );

  test(
    'V2 reverse fetches page 30 without scanning intermediate pages',
    () async {
      final paths = <String>[];
      final forum = Forum(
        'V2EX',
        'www.v2ex.com',
        false,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
          paths.add(uri.query);
          return const ForumResponse(
            200,
            '<h1>title</h1><span class="page_current">30</span>',
          );
        },
      );
      final last = await forum.lastWindow(
        const Topic(1, 'T'),
        const Discussion('', [], pages: 30),
      );
      expect(paths, ['p=30']);
      expect(last.hasEarlier, true);
      expect(last.hasMore, false);
    },
  );

  testWidgets(
    'Draft survives closing the editor, restoring its target and reusing a ticket once',
    (tester) async {
      var gets = 0, posts = 0;
      final forum = Forum(
        'V2EX',
        'www.v2ex.com',
        false,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
          if (method == 'POST') {
            posts++;
            expect(Uri.splitQueryString(body!)['reply_parent_id'], '909');
            return const ForumResponse(302, '', '/t/91');
          }
          gets++;
          return const ForumResponse(
            200,
            '<input name="once" value="123"><textarea name="content"></textarea>',
          );
        },
      );
      const topic = Topic(91, 'T');
      await tester.pumpWidget(
        MaterialApp(
          home: Composer(
            forum,
            topic,
            quote: const Post(909, 5, 'alice', 'target'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Important');
      await tester.pump(const Duration(milliseconds: 500));
      expect(ReaderStore.instance.drafts.values.single['body'], 'Important');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(home: Composer(forum, topic)));
      await tester.pumpAndSettle();
      expect(find.text('Important'), findsOneWidget);
      expect(find.text('正在回复 @alice · #5'), findsOneWidget);
      await tester.tap(find.text('发送'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发布'));
      await tester.pumpAndSettle();
      expect(posts, 1);
      expect(gets, 2);
      expect(ReaderStore.instance.drafts, isEmpty);
    },
  );

  testWidgets(
    'New reply badge jumps to the correct Linux floor and supports jump back',
    (tester) async {
      final paths = <Uri>[];
      final forum = Forum(
        'LINUX DO',
        'linux.do',
        true,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
          paths.add(uri);
          if (uri.path == '/latest.json')
            return const ForumResponse(
              200,
              '{"topic_list":{"topics":[{"id":92,"title":"Topic","posts_count":101}]}}',
            );
          if (uri.path.endsWith('/posts.json'))
            return linux(
              uri.queryParametersAll['post_ids[]']!
                  .map((s) => int.parse(s) - 100)
                  .toList(),
            );
          if (uri.path.endsWith('/100.json')) return linux([100]);
          return linux(
            List.generate(20, (i) => i + 1),
            List.generate(101, (i) => i + 1),
          );
        },
      );
      ReaderStore.instance.mark('${readerScope(forum)}92', 98);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Feed(forum))));
      await tester.pumpAndSettle();
      await tester.tap(find.text('+2'));
      await tester.pumpAndSettle();
      expect(paths.any((u) => u.path == '/t/topic/92/100.json'), false);
      expect(
        paths.any(
          (u) => u.queryParametersAll['post_ids[]']?.contains('200') == true,
        ),
        true,
      );
      expect(find.text('row 100', findRichText: true), findsOneWidget);
      await tester.tap(find.byTooltip('楼层导航'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '5');
      await tester.tap(find.text('跳转'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('返回刚才位置'), findsOneWidget);
      await tester.tap(find.byTooltip('返回刚才位置'));
      await tester.pumpAndSettle();
      expect(find.text('row 100', findRichText: true), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('已读'), findsOneWidget);
      expect(find.text('+2'), findsNothing);
    },
  );
}
