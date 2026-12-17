import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forum_app/session.dart';
import 'package:forum_app/main.dart' show Feed;
import 'package:forum_app/forum.dart';
import 'package:forum_app/reader_store.dart';
import 'package:forum_app/login_diagnostics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final forum = forums.last;
  final key = '${readerScope(forum)}list/latest/null/null/null/false';
  final valid = {
    'status': 200,
    'body': '{"topic_list":{"topics":[{"id":101,"title":"Fresh"}]}}',
  };
  var calls = 0;
  void mock(Future<Object?> Function() fn) {
    messenger.setMockMethodCallHandler(Session.channel, (call) async {
      if (call.method != 'request') return null;
      calls++;
      return fn();
    });
  }

  Widget view({bool active = true}) => MaterialApp(
    home: Scaffold(body: Feed(forum, active: active)),
  );
  setUp(() {
    Session.changeNetwork(true);
    Session.linuxSessionChanged();
    calls = 0;
    ReaderStore.instance.invalidate('linux.do/');
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(Session.channel, null);
    Session.changeNetwork(true);
    ReaderStore.instance.invalidate('linux.do/');
  });
  testWidgets(
    'Keep cache while offline, reconnect once, never refresh a healthy feed',
    (tester) async {
      ReaderStore.instance.putFeed(key, [const Topic(2, 'Cached')]);
      mock(() async {
        if (calls == 1)
          throw PlatformException(code: 'NETWORK', message: '连接超时，请检查网络或代理');
        return valid;
      });
      await tester.pumpWidget(view());
      await tester.pumpAndSettle();
      expect(find.text('Cached'), findsOneWidget);
      expect(find.text('当前显示缓存'), findsOneWidget);
      Session.changeNetwork(false);
      await tester.pumpAndSettle();
      expect(calls, 1);
      Session.changeNetwork(true);
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('Fresh'), findsOneWidget);
      expect(find.text('Cached'), findsNothing);
      expect(Session.feedResults['linux.do']!.status, '列表已加载');
      Session.changeNetwork(true);
      await tester.pumpAndSettle();
      expect(calls, 2);
    },
  );
  testWidgets(
    'Returning to a failed hidden forum uses new network and retries once',
    (tester) async {
      mock(() async {
        if (calls == 1) throw PlatformException(code: 'ECH_NETWORK');
        return valid;
      });
      await tester.pumpWidget(view());
      await tester.pumpAndSettle();
      await tester.pumpWidget(view(active: false));
      Session.changeNetwork(true);
      await tester.pumpAndSettle();
      expect(calls, 1);
      await tester.pumpWidget(view());
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('Fresh'), findsOneWidget);
    },
  );
  testWidgets(
    'A network change during a pending request followed by timeout retries only that page',
    (tester) async {
      final first = Completer<void>();
      mock(() async {
        if (calls == 1) {
          await first.future;
          throw PlatformException(code: 'NETWORK', message: '连接超时，请检查网络或代理');
        }
        return valid;
      });
      await tester.pumpWidget(view());
      await tester.pump();
      Session.changeNetwork(true);
      first.complete();
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('Fresh'), findsOneWidget);
    },
  );
  testWidgets(
    'V2EX retries the selected tab after switching networks and reuses cached rows until success',
    (tester) async {
      final v2 = forums.first;
      final feedKey = '${readerScope(v2)}list/latest/tab/all//false';
      ReaderStore.instance.putFeed(feedKey, [const Topic(46, 'Saved V2')]);
      var attempts = 0;
      messenger.setMockMethodCallHandler(Session.channel, (call) async {
        if (call.method != 'request') return null;
        final uri = Uri.parse(call.arguments['url']);
        if (uri.queryParameters['tab'] == 'all') {
          attempts++;
          if (attempts == 1)
            throw PlatformException(code: 'NETWORK', message: '连接超时，请检查网络或代理');
        }
        return {
          'status': 200,
          'body': '<div id="Tabs"><a href="/?tab=all">全部</a></div><h1>Top</h1><div class="cell"><a href="/t/22" class="topic-link">New V2</a></div>',
        };
      });
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Feed(v2))));
      await tester.pumpAndSettle();
      expect(find.text('Saved V2'), findsOneWidget);
      expect(find.text('当前显示缓存'), findsOneWidget);
      Session.changeNetwork(true);
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text('New V2'), findsOneWidget);
      expect(find.text('当前显示缓存'), findsNothing);
      ReaderStore.instance.invalidate('www.v2ex.com/');
    },
  );
  for (final status in [429, 403, 404]) {
    testWidgets('Never retry HTTP $status due to a network change', (
      tester,
    ) async {
      mock(() async => {'status': status, 'body': '{"errors":["forbidden"]}'});
      await tester.pumpWidget(view());
      await tester.pumpAndSettle();
      Session.changeNetwork(true);
      await tester.pumpAndSettle();
      expect(calls, 1);
    });
  }
  testWidgets(
    'Interrupted background verification releases the old session and reads the new feed',
    (tester) async {
      var opens = 0;
      messenger.setMockMethodCallHandler(Session.channel, (call) async {
        if (call.method == 'refreshLinuxSession') {
          opens++;
          return 'ready';
        }
        if (call.method != 'request') return null;
        calls++;
        return calls == 1
            ? {'status': 403, 'body': '<html>Just a moment</html>'}
            : valid;
      });
      await tester.pumpWidget(view());
      await tester.pump();
      expect(Session.recoveringFeed.value, true);
      Session.changeNetwork(true);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(opens, 1);
      expect(calls, 2);
      expect(find.text('Fresh'), findsOneWidget);
    },
  );
  test(
    'Network transition cannot replay a POST or reset a real Retry-After',
    () async {
      mock(() async => {'status': 429, 'retryAfter': '60', 'body': '{}'});
      final uri = forum.url('/session/current.json');
      await Session.request(uri);
      await Session.request(
        forum.url('/posts.json'),
        method: 'POST',
        body: 'draft',
      );
      Session.changeNetwork(true);
      expect(Session.canRefreshInBackground(uri), false);
      expect(calls, 2);
    },
  );
  test(
    'V2EX diagnostics include queue and route cost without logging user data',
    () {
      final line = diagnosticLine({
        'time': 1700000000000,
        'stage': 'feed',
        'site': 'v2',
        'route': 'fallback',
        'result': 'ok',
        'queue': 45,
        'echMs': 456,
        'systemMs': 124,
        'configMs': 98,
        'ms': 702,
        'url': 'private-url',
        'cookie': 'private-cookie',
        'username': 'private-name',
      });
      expect(line, contains('V2EX'));
      expect(line, contains('排队 45 ms'));
      expect(line, contains('系统建连 124 ms'));
      expect(line, contains('ECH 456 ms'));
      expect(line, isNot(contains('private-')));
      expect(line, isNot(contains('current.json')));
    },
  );
}
