import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forum_app/account.dart';
import 'package:forum_app/forum.dart';
import 'package:forum_app/main.dart';
import 'package:forum_app/linux_login.dart';
import 'package:forum_app/login_diagnostics.dart';
import 'package:forum_app/notifications.dart';
import 'package:forum_app/session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Web probe logs HTTP status and timing without the account name', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final events = <Map>[];
    messenger.setMockMethodCallHandler(Session.channel, (call) async {
      if (call.method == 'loginEvent') events.add(call.arguments as Map);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(Session.channel, null));
    final values = <Object>[true, '"200|user:private_owner"'];
    final checked = linuxWebUsername((_) async => values.removeAt(0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(await checked, 'private_owner');
    expect(events.single['result'], 'signedIn');
    expect(events.single['status'], 200);
    expect(events.toString(), isNot(contains('private_owner')));
    final line = diagnosticLine({...events.single, 'time': 1700000000000,
        'username': 'private_owner', 'body': 'secret-cookie'});
    expect(line, contains('HTTP 200'));
    expect(line, contains('/session/current.json'));
    expect(line, isNot(contains('private_owner')));
    expect(line, isNot(contains('secret-cookie')));
  });

  test('One completion retries stale native state and beats an older guest check', () async {
    final stale = Completer<ForumResponse>();
    var reads = 0;
    final forum = Forum('LINUX DO', 'linux.do', true,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
      reads++;
      if (reads == 1) return stale.future;
      if (reads == 2) return const ForumResponse(200, '{"current_user":null}');
      if (reads == 3) return const ForumResponse(200, '{"current_user":{"username":"old"}}');
      return const ForumResponse(200, '{"current_user":{"username":"owner","unread_notifications":7}}');
    });
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(Session.channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(Session.channel, null));
    final background = UnreadMessages.refreshWithAccount(forum);
    final completed = UnreadMessages.refreshWithAccount(forum,
        afterLogin: true, expectedUser: 'owner');
    expect(Accounts.states[1].value.loading, isTrue);
    await completed;
    expect(reads, 4);
    stale.complete(const ForumResponse(200, '{"current_user":null}'));
    await background;
    expect(Accounts.states[1].value.label, 'owner');
    expect(Accounts.states[1].value.verified, isTrue);
    expect(UnreadMessages.counts[1].value, 7);
  });

  testWidgets('Website check waits for a redirect and decodes the Android username', (tester) async {
    final replies = <Object>[false, true, '"pending"', '"user:owner"'];
    final scripts = <String>[];
    final result = linuxWebUsername((script) async {
      scripts.add(script);
      return replies.removeAt(0);
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(await result, 'owner');
    expect(scripts, everyElement(contains('location.origin')));
    expect(replies, isEmpty);
  });

  testWidgets('Rate limited account sync does not retry or mark the login complete', (tester) async {
    var reads = 0;
    final forum = Forum('LINUX DO', 'linux.do', true,
        transport: (uri, {method = 'GET', headers = const {}, body}) async {
      reads++;
      return const ForumResponse(429, '');
    });
    await UnreadMessages.refreshWithAccount(forum, afterLogin: true, expectedUser: 'owner');
    expect(reads, 1);
    expect(Accounts.states[1].value.verified, isFalse);
    expect(Accounts.states[1].value.loading, isFalse);
    expect(Accounts.states[1].value.error, contains('访问频繁'));
  });

  test('An unknown recovery keeps the cached account and a new read restores it', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var requests = 0;
    var recoveries = 0;
    var signedIn = false;
    messenger.setMockMethodCallHandler(Session.channel, (call) async {
      if (call.method == 'refreshLinuxSession') {
        recoveries++;
        return 'unknown';
      }
      if (call.method == 'request') {
        requests++;
        expect(call.arguments['url'], 'https://linux.do/session/current.json');
        return {'status': 200, 'body': signedIn
            ? '{"current_user":{"username":"owner","unread_notifications":4}}'
            : '{"current_user":null}'};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(Session.channel, null));
    Accounts.states[1].value = const AccountState(
        account: ForumAccount('owner', ''), verified: true);
    UnreadMessages.counts[1].value = 3;
    await UnreadMessages.refreshWithAccount(forums.last);
    expect(recoveries, 1);
    expect(requests, 2);
    expect(Accounts.states[1].value.label, 'owner');
    expect(Accounts.states[1].value.needsLogin, isFalse);
    expect(Accounts.states[1].value.verified, isFalse);
    expect(UnreadMessages.counts[1].value, 3);
    signedIn = true;
    await UnreadMessages.refresh(forums.last);
    expect(requests, 3);
    expect(Accounts.states[1].value.verified, isTrue);
    expect(UnreadMessages.counts[1].value, 4);
  });

  testWidgets('Account refresh keeps the name, shows progress and stops on completion', (tester) async {
    Future<void> show(AccountState state) => tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ForumAccountButton(
            state: state, linux: true, onPressed: () {}))));
    const owner = ForumAccount('owner', '');
    await show(const AccountState(loading: true));
    expect(find.text('刷新中…'), findsOneWidget);
    await show(const AccountState(account: owner, loading: true));
    expect(find.text('owner'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await show(const AccountState(account: owner, verified: true));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('owner'), findsOneWidget);
  });
}
