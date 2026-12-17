import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forum_app/main.dart' show Feed;

import 'package:flutter_test/flutter_test.dart';
import 'package:forum_app/forum.dart';
import 'package:forum_app/notifications.dart';
import 'package:forum_app/session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(Session.linuxSessionChanged);
  testWidgets(
    'LINUX DO pull-to-refresh keeps old rows on 429 and allows the next refresh',
    (tester) async {
      var attempts = 0;
      final forum = Forum(
        'LINUX DO',
        'linux.do',
        true,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
          if (uri.path == '/session/current.json') {
            return const ForumResponse(200, '{"current_user":null}');
          }
          if (uri.queryParameters['page'] != '0') {
            return const ForumResponse(200, '{"topic_list":{"topics":[]}}');
          }
          attempts++;
          if (attempts == 2) return const ForumResponse(429, '', '', 45);
          return ForumResponse(
            200,
            '{"topic_list":{"topics":[{"id":1,"title":"row $attempts"}]}}',
          );
        },
      );
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Feed(forum))));
      await tester.pumpAndSettle();
      expect(find.text('row 1'), findsOneWidget);
      final indicator = tester.state<RefreshIndicatorState>(
        find.byType(RefreshIndicator),
      );
      unawaited(indicator.show());
      await tester.pumpAndSettle();
      expect(find.text('row 1'), findsOneWidget);
      expect(find.textContaining('45 秒'), findsOneWidget);
      expect(find.text('登录 / 验证'), findsNothing);
      unawaited(indicator.show());
      await tester.pumpAndSettle();
      expect(find.text('row 3'), findsOneWidget);
      expect(attempts, 3);
    },
  );

  test(
    'Reply preflight identifies a real 429 without asking the user to log in',
    () async {
      final forum = Forum(
        'LINUX DO',
        'linux.do',
        true,
        transport: (uri, {method = 'GET', headers = const {}, body}) async =>
            const ForumResponse(429, ''),
      );
      await expectLater(
        forum.prepareReply(42),
        throwsA(
          isA<ForumError>()
              .having((e) => e.rateLimited, 'limited', true)
              .having((e) => e.needsLogin, 'login', false),
        ),
      );
    },
  );
  test('Only explicit anonymous Linux session triggers quiet recovery', () {
    final uri = Uri.https('linux.do', '/session/current.json');
    expect(
      Session.linuxGuest(
        uri,
        'GET',
        const ForumResponse(200, '{"current_user":null}'),
      ),
      true,
    );
    expect(
      Session.linuxGuest(
        uri,
        'GET',
        const ForumResponse(200, '{"current_user":{"username":"a"}}'),
      ),
      false,
    );
    expect(
      Session.linuxGuest(uri, 'GET', const ForumResponse(200, 'not json')),
      false,
    );
    expect(
      Session.linuxGuest(
        uri,
        'POST',
        const ForumResponse(200, '{"current_user":null}'),
      ),
      false,
    );
  });
  test(
    'Only Linux read challenges and current-session expiry request recovery',
    () {
      const challenge = ForumResponse(403, '<html>Just a moment</html>');
      expect(
        Session.needsRecovery(
          Uri.https('linux.do', '/latest.json'),
          'GET',
          challenge,
        ),
        true,
      );
      expect(
        Session.needsRecovery(
          Uri.https('linux.do', '/posts.json'),
          'POST',
          challenge,
        ),
        false,
      );
      expect(
        Session.needsRecovery(Uri.https('www.v2ex.com', '/'), 'GET', challenge),
        false,
      );
      expect(
        Session.needsRecovery(
          Uri.https('linux.do', '/t/1.json'),
          'GET',
          const ForumResponse(403, '{"error":"forbidden"}'),
        ),
        false,
      );
      expect(
        Session.needsRecovery(
          Uri.https('linux.do', '/session/current.json'),
          'GET',
          const ForumResponse(404, '{}'),
        ),
        true,
      );
    },
  );
  test('Concurrent reads share one recovery and retry once; cooldown prevents loops', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final gate = Completer<bool>();
    var recoveries = 0;
    var ready = false;
    var calls = 0;
    messenger.setMockMethodCallHandler(Session.channel, (call) async {
      if (call.method == 'refreshLinuxSession') {
        recoveries++;
        return gate.future;
      }
      if (call.method != 'request') return null;
      calls++;
      return {
        'status': ready ? 200 : 403,
        'body': ready ? '{}' : '<html>Just a moment</html>',
        'location': '',
      };
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(Session.channel, null),
    );
    final a = Session.request(Uri.https('linux.do', '/latest.json'));
    final b = Session.request(Uri.https('linux.do', '/session/current.json'));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(recoveries, 1);
    ready = true;
    gate.complete(true);
    expect((await a).status, 200);
    expect((await b).status, 200);
    expect(calls, 4);
    ready = false;
    expect(
      (await Session.request(Uri.https('linux.do', '/latest.json'))).status,
      403,
    );
    expect(recoveries, 1);
    expect(calls, 5);
  });
  test(
    'One 429 does not block topics, the feed, sessions or manual retries',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final paths = <String>[];
      messenger.setMockMethodCallHandler(Session.channel, (call) async {
        expect(call.method, 'request');
        paths.add(Uri.parse(call.arguments['url'] as String).path);
        return {
          'status': paths.length == 1 ? 429 : 200,
          'body': '{"extras":{"wait_seconds":60}}',
        };
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(Session.channel, null),
      );
      final linux = Uri.https('linux.do', '/t/123.json');
      final limited = await Session.request(linux);
      expect(limited.status, 429);
      expect(limited.retrySeconds, 60);
      expect(
        () => checkResponse(limited),
        throwsA(
          isA<ForumError>()
              .having((e) => e.message, 'wait', contains('60 秒'))
              .having((e) => e.needsLogin, 'needs login', false),
        ),
      );
      for (final path in [
        '/session/current.json',
        '/latest.json',
        '/t/124.json',
        '/t/123.json',
      ]) {
        expect(
          (await Session.request(Uri.https('linux.do', path))).status,
          200,
        );
      }
      expect(
        (await Session.request(Uri.https('www.v2ex.com', '/'))).status,
        200,
      );
      expect(paths, [
        '/t/123.json',
        '/session/current.json',
        '/latest.json',
        '/t/124.json',
        '/t/123.json',
        '/',
      ]);
    },
  );

  test(
    'Server delay applies only to optional polls until manual success',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const forum = Forum('LINUX DO', 'linux.do', true);
      final uri = forum.url('/session/current.json');
      var calls = 0;
      messenger.setMockMethodCallHandler(Session.channel, (call) async {
        if (call.method != 'request') return null;
        calls++;
        if (calls == 1) return {'status': 429, 'body': '<html>busy</html>'};
        if (calls == 3)
          return {'status': 429, 'body': '{}', 'retryAfter': '120'};
        return {'status': 200, 'body': '{}'};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(Session.channel, null),
      );
      expect((await Session.request(uri)).retrySeconds, isNull);
      expect(Session.canRefreshInBackground(uri), true);
      expect((await Session.request(uri)).status, 200);
      expect((await Session.request(uri)).retrySeconds, 120);
      expect(Session.canRefreshInBackground(uri), false);
      await UnreadMessages.refreshWithAccount(forum, automatic: true);
      await UnreadMessages.refresh(forum);
      expect(calls, 3);
      expect((await forum.get('/latest.json')).status, 200);
      expect((await Session.request(uri)).status, 200);
      expect(Session.canRefreshInBackground(uri), true);
      expect(calls, 5);
    },
  );

  test('Retry hints support HTTP dates, seconds and Discourse fallbacks', () {
    final date = HttpDate.format(
      DateTime.now().toUtc().add(const Duration(seconds: 60)),
    );
    expect(ForumResponse.retryDelay('', date), inInclusiveRange(59, 60));
    expect(ForumResponse.retryDelay('{"extras":{"wait_seconds":25}}', '7'), 7);
    expect(
      ForumResponse.retryDelay('{"extras":{"wait_seconds":"25"}}', 'bad'),
      25,
    );
    expect(ForumResponse.retryDelay('{', '-1'), isNull);
    expect(ForumResponse.retryDelay('{}', '0'), isNull);
  });

  test(
    'Only matching in-flight reads share a request, not writes or login checks',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var calls = 0;
      final gate = Completer<void>();
      messenger.setMockMethodCallHandler(Session.channel, (call) async {
        calls++;
        await gate.future;
        return {'status': 200, 'body': '{}'};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(Session.channel, null),
      );
      final uri = Uri.https('linux.do', '/session/current.json');
      final pending = [
        Session.request(uri),
        Session.request(uri),
        Session.request(uri, allowRecovery: false),
        Session.request(uri, headers: {'Accept': 'application/json'}),
        Session.request(uri, method: 'POST'),
        Session.request(uri, method: 'POST'),
      ];
      Session.linuxSessionChanged();
      pending.add(Session.request(uri));
      gate.complete();
      await Future.wait(pending);
      expect(calls, 6);
      await Session.request(uri);
      expect(calls, 7);
    },
  );

  test(
    'Rate limited WebView recovery does not fabricate a topic 429 or log out',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var calls = 0;
      messenger.setMockMethodCallHandler(Session.channel, (call) async {
        if (call.method == 'refreshLinuxSession') return 'limited';
        if (call.method != 'request') return null;
        calls++;
        if (calls == 1) return {'status': 401, 'body': '{}'};
        if (calls == 3)
          return {'status': 403, 'body': '<html>Just a moment</html>'};
        return {'status': 200, 'body': '{}'};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(Session.channel, null),
      );
      const forum = Forum('LINUX DO', 'linux.do', true);
      await expectLater(
        forum.get('/session/current.json'),
        throwsA(
          isA<ForumError>()
              .having((e) => e.rateLimited, 'limited', true)
              .having((e) => e.needsLogin, 'login', false),
        ),
      );
      expect((await forum.get('/t/1.json')).status, 200);
      Session.linuxSessionChanged();
      expect((await forum.get('/t/2.json')).status, 403);
      expect((await forum.get('/t/3.json')).status, 200);
      expect(calls, 4);
    },
  );
}
