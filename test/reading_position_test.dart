import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forum_app/forum.dart';
import 'package:forum_app/main.dart';
import 'package:forum_app/reading_position.dart';
import 'package:forum_app/recent.dart';
import 'package:forum_app/session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(Session.channel, (_) async => null));

  test('V2EX anchors distinguish the reply ID from the floor', () {
    final id = ReadingPosition.fromV2Link(Uri.parse('/t/3?p=6#r_153625'));
    expect(id!.postId, 153625);
    expect(id.page, 6);
    expect(id.number, 0);
    expect(ReadingPosition.fromV2Link(Uri.parse('/t/3#reply130'))!.number, 130);
  });

  test('Discourse resumes by post ID in a bounded window and continues after it', () async {
    final requests = <List<String>>[];
    final forum = Forum('LINUX DO', 'linux.do', true, transport:
        (uri, {method = 'GET', headers = const {}, body}) async {
      expect(uri.path, '/t/42/posts.json');
      final ids = uri.queryParametersAll['post_ids[]']!;
      requests.add(ids);
      return ForumResponse(200, jsonEncode({'post_stream': {'posts': [
        for (final id in ids) {'id':int.parse(id),'post_number':int.parse(id)-1000,'cooked':'p'}
      ]}}));
    });
    final initial = Discussion('body', const [Post(1002,2,'a','p')],
        remaining: List.generate(290,(i)=>1003+i));
    final page = await forum.around(const Topic(42,'test'), initial,
        const ReadingPosition(postId:1200,number:200));
    expect(requests.single.length,20);
    expect(page.posts.any((p)=>p.id==1200),true);
    expect(page.hasEarlier,true);
    await forum.discussion(const Topic(42,'test'),previous:page);
    expect(int.parse(requests.last.first),page.posts.last.id+1);
  });

  test('V2EX loads the target page directly and can load the preceding page', () async {
    final pages = <int>[];
    final forum = Forum('V2EX', 'www.v2ex.com', false, transport:
        (uri, {method = 'GET', headers = const {}, body}) async {
      final page = int.parse(uri.queryParameters['p']!);
      pages.add(page);
      final floor = (page - 1) * 100 + 1;
      return ForumResponse(200, '<h1>T</h1><div class="topic_content">body</div>'
          '<a class="page_normal">9</a><div class="cell" id="r_${5000 + floor}">'
          '<span class="no">$floor</span><div class="reply_content">p</div></div>');
    });
    const topic = Topic(42, 'T');
    final initial = await forum.discussion(topic);
    final target = await forum.around(topic, initial, const ReadingPosition(number: 601));
    expect(target.posts.single.number, 601);
    expect(target.posts.single.sourcePage, 7);
    final earlier = await forum.discussion(topic, previous: target, backwards: true);
    expect(earlier.posts.map((p) => p.number), [501, 601]);
    expect(pages, [1, 7, 6]);
  });

  test('deleted Discourse floor can fall back to a nearby reply in stream order', () async {
    final paths = <String>[];
    final stream = List.generate(100, (i) => 999 - i);
    final forum = Forum('LINUX DO', 'linux.do', true, transport:
        (uri, {method = 'GET', headers = const {}, body}) async {
      paths.add(uri.path);
      if (uri.path.endsWith('/70.json')) return ForumResponse(404, '{}');
      final ids = uri.queryParametersAll['post_ids[]']!.map(int.parse);
      return ForumResponse(200, jsonEncode({'post_stream': {'posts': [
        for (final id in ids) {'id': id, 'post_number': 1001 - id >= 70 ? 1002 - id : 1001 - id}
      ]}}));
    });
    final result = await forum.around(const Topic(42, 'T'),
        Discussion('body', const [], remaining: stream, replyStream: stream),
        const ReadingPosition(number: 70));
    expect(paths, ['/t/topic/42/70.json', '/t/42/posts.json']);
    expect(result.posts.map((p) => p.number), containsAll([69, 71]));
    expect(result.posts.map((p) => p.number), isNot(contains(70)));
  });

  for (final linux in [false,true]) {
    testWidgets('Save, reopen, resume and preserve progress from a notification ($linux)', (tester) async {
      final topic = Topic(linux ? 921 : 920, 'Reading');
      final forum = Forum('Forum', linux ? 'linux.do' : 'www.v2ex.com', linux,
          transport:(uri,{method='GET',headers=const {},body}) async {
        if(linux) return ForumResponse(200,jsonEncode({'post_stream':{'posts':[
          for(var i=1;i<=50;i++) {'id':1000+i,'post_number':i,'username':'u','cooked':'paragraph $i'}
        ]}}));
        return ForumResponse(200,'<h1>Reading</h1><div class="topic_content">body</div>' +
          List.generate(50,(i)=>'<div class="cell" id="r_${1001+i}"><span class="no">${i+1}</span><div class="reply_content">paragraph ${i+1}</div></div>').join());
      });
      final store = RecentStore.instance;
      final key = store.positionKey(forum,topic.id);
      Future<void> open({ReadingPosition? target}) async {
        await tester.pumpWidget(MaterialApp(home:TopicPage(forum,topic,target:target,fromNotice:target!=null)));
        await tester.pumpAndSettle();
      }
      Future<void> close() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      }
      await open();
      await tester.drag(find.byType(ListView).first,const Offset(0,-560));
      await tester.pumpAndSettle();
      final saved=store.positions[key]!;
      expect(saved.number,greaterThan(1));
      await close();
      await open();
      expect(find.text('继续阅读'), findsOneWidget);
      expect(store.positions[key],same(saved));
      await tester.tap(find.text('继续阅读'));
      await tester.pumpAndSettle();
      final list=tester.widget<ListView>(find.byType(ListView).first);
      expect(list.controller!.offset,greaterThan(200));
      expect(find.text('继续阅读'), findsNothing);
      await close();
      await open(target:const ReadingPosition(number:35));
      expect(find.text('#35').hitTestable(),findsWidgets);
      expect(find.text('继续阅读'),findsNothing);
      await tester.drag(find.byType(ListView).first,const Offset(0,-100));
      await tester.pumpAndSettle();
      await close();
      expect(store.positions[key],same(saved));
      expect((RecentStore()..restore(store.serialize())).positions[key]!.postId, saved.postId);
    });
  }
}
