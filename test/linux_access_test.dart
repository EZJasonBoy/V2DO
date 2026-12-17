import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forum_app/forum.dart';
import 'package:forum_app/main.dart' show Feed;
import 'package:forum_app/reader_store.dart';
import 'package:forum_app/session.dart';

const blocked = {
  'status': 403,
  'body': '<html><title>Just a moment</title></html>',
};
const valid = {
  'status': 200,
  'body': '{"topic_list":{"topics":[{"id":3,"title":"New row"}]}}',
};
const signedIn = {
  'status': 200,
  'body': '{"current_user":{"username":"fixture"}}',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final forum = forums.last;
  final trace = <String>[];
  final key = '${readerScope(forum)}list/latest/null/null/null/false';
  void install(List<Map<String, Object>> responses, {String probe = 'ready'}) {
    messenger.setMockMethodCallHandler(Session.channel, (call) async {
      switch (call.method) {
        case 'request':
          final uri = Uri.parse(call.arguments['url']);
          trace.add(uri.path + (uri.hasQuery ? '?${uri.query}' : ''));
          expectSync(call.arguments['method'], 'GET');
          return responses.removeAt(0);
        case 'refreshLinuxSession':
          trace.add('open');
          return probe;
        case 'closeLinuxSessionView':
          trace.add('close');
          return null;
        case 'loginEvent':
          if (call.arguments['stage'] == 'access')
            trace.add('access-${call.arguments['result']}');
          return null;
      }
      return null;
    });
  }

  setUp(() {
    Session.linuxSessionChanged();
    trace.clear();
    ReaderStore.instance.invalidate('linux.do/');
  });
  tearDown(() {
    Session.cancelRecovery();
    messenger.setMockMethodCallHandler(Session.channel, null);
  });
  Future<void> start(WidgetTester tester, {bool cached = true}) async {
    if (cached)
      ReaderStore.instance.putFeed(key, [const Topic(2, 'Saved row')]);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Feed(forum))));
    await tester.pump();
  }

  testWidgets(
    '08:54 reproduction: account OK does not dismiss a pending challenge; second feed retry succeeds',
    (tester) async {
      install([blocked, blocked, valid]);
      await start(tester);
      expect(find.text('Saved row'), findsOneWidget);
      expect(find.textContaining('正在恢复网站访问'), findsOneWidget);
      expect(find.text('去验证'), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(trace, [
        '/latest.json?page=0',
        'open',
        '/latest.json?page=0',
        'access-waiting',
      ]);
      expect(find.text('Saved row'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('New row'), findsOneWidget);
      expect(find.text('Saved row'), findsNothing);
      expect(trace.sublist(4), ['/latest.json?page=0', 'access-ok', 'close']);
      expect(Session.recoveringFeed.value, isFalse);
    },
  );
  testWidgets(
    'A persistent site challenge keeps the list usable; manual retry can immediately succeed',
    (tester) async {
      install([blocked, blocked, blocked, valid]);
      await start(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(find.text('去验证'), findsOneWidget);
      expect(find.text('去登录'), findsNothing);
      expect(find.text('Saved row'), findsOneWidget);
      expect(trace.where((e) => e == 'open').length, 1);
      expect(trace, contains('access-challenge'));
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('New row'), findsOneWidget);
      expect(find.text('去验证'), findsNothing);
    },
  );
  testWidgets(
    'An account payload with HTTP 200 is not a feed or a sign-in prompt',
    (tester) async {
      install([blocked, signedIn]);
      await start(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('Saved row'), findsOneWidget);
      expect(find.textContaining('有效的帖子列表'), findsOneWidget);
      expect(find.text('去登录'), findsNothing);
      expect(find.text('去验证'), findsNothing);
      expect(trace, contains('access-invalid'));
    },
  );
  testWidgets(
    'A rate limit on the first recheck stops all further automatic retries',
    (tester) async {
      install([
        blocked,
        {'status': 429, 'body': '{}', 'retryAfter': '15'},
      ]);
      await start(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(trace, [
        '/latest.json?page=0',
        'open',
        '/latest.json?page=0',
        'access-limited',
        'close',
      ]);
      expect(find.textContaining('15 秒'), findsOneWidget);
      expect(find.text('去验证'), findsNothing);
    },
  );
  for (final outcome in ['timeout', 'guest', 'limited']) {
    testWidgets('No cached rows: correct action for $outcome', (tester) async {
      install([blocked], probe: outcome);
      await start(tester, cached: false);
      await tester.pumpAndSettle();
      expect(
        find.text('去登录'),
        outcome == 'guest' ? findsOneWidget : findsNothing,
      );
      expect(find.text('去验证'), findsNothing);
      expect(find.text('重试'), findsOneWidget);
    });
  }
  testWidgets('A manual login cancels pending background retries', (
    tester,
  ) async {
    install([blocked]);
    await start(tester);
    Session.cancelRecovery();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(trace, ['/latest.json?page=0', 'open', 'close']);
    expect(Session.recoveringFeed.value, isFalse);
  });
  testWidgets('Rechecks the original hot feed and does not ask for latest', (
    tester,
  ) async {
    install([blocked, valid]);
    final result = forum.latest(listType: 'hot');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect((await result).single.title, 'New row');
    expect(trace, [
      '/hot.json?page=0',
      'open',
      '/hot.json?page=0',
      'access-ok',
      'close',
    ]);
  });
  testWidgets(
    'An account recheck cannot close a pending feed or clear the account during cooldown',
    (tester) async {
      const guest = {'status': 200, 'body': '{"current_user":null}'};
      install([guest, blocked, signedIn, blocked, valid, guest]);
      final uri = forum.url('/session/current.json');
      final account = Session.request(uri);
      final rows = forum.latest();
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect((await account).status, 200);
      expect(trace.where((e) => e == 'open').length, 1);
      expect(trace, isNot(contains('close')));
      await tester.pump(const Duration(seconds: 6));
      expect((await rows).single.title, 'New row');
      expect(trace.last, 'close');
      await expectLater(Session.request(uri), throwsA(isA<ForumError>()));
      expect(trace.where((e) => e == 'open').length, 1);
    },
  );
  testWidgets('JSON permission denial is not a challenge', (tester) async {
    install([
      {'status': 403, 'body': '{"errors":["forbidden"]}'},
    ]);
    await start(tester, cached: false);
    await tester.pumpAndSettle();
    expect(find.text('去登录'), findsNothing);
    expect(find.text('去验证'), findsNothing);
    expect(trace, ['/latest.json?page=0']);
  });
  test('Feed and challenge detection are scoped to the expected responses', () {
    expect(Session.isFeed(forum.url('/c/misc/6/l/latest.json?page=2')), true);
    expect(Session.isFeed(forum.url('/tag/abc/l/top.json')), true);
    expect(Session.isFeed(forum.url('/session/current.json')), false);
    expect(
      Session.requiresVerification(
        const ForumResponse(200, '{"title":"Just a moment"}'),
      ),
      false,
    );
    expect(
      Session.requiresVerification(
        const ForumResponse(200, '<html><title>Just a moment</title>'),
      ),
      true,
    );
    expect(
      Session.validFeed({
        'topic_list': {'topics': []},
      }),
      true,
    );
  });
}
