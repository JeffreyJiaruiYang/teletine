import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/audio/companion_voice.dart';
import 'package:otolith_ring/audio/replay_gate.dart';
import 'package:otolith_ring/ble/pendant_controller.dart';
import 'package:otolith_ring/models/app_models.dart';
import 'package:otolith_ring/search/local_search.dart';
import 'package:otolith_ring/storage/local_db.dart';
import 'package:otolith_ring/ui/companion.dart';
import 'package:otolith_ring/ui/friend_personality.dart';
import 'package:otolith_ring/ui/mascot.dart';
import 'package:otolith_ring/ui/search_page.dart';
import 'package:sqflite/sqflite.dart';

class _Db extends Fake implements Database {
  int reads = 0;
  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? args,
  ]) async {
    reads++;
    if (sql.contains('AS days'))
      return [
        {'topic': 'BGM', 'days': 2, 'stamp': '2026-12-04 09:12:12'},
        {'topic': '咖啡', 'days': 1, 'stamp': '2026-12-02 10:20:30'},
      ];
    if (sql.contains('AS relevance'))
      return [
        {
          'day': '2026-12-02',
          'time': '10:20:30',
          'text': '私人原句咖啡',
          'id': 1,
          'relevance': 4,
        },
      ];
    return [];
  }
}

class _Store extends LocalDb {
  final data = _Db();
  @override
  Future<Database> get db async => data;
}

class _Controller extends Fake implements PendantController {
  @override
  final _Store db = _Store();
  @override
  final settings = const AppSettings();
  @override
  final replayGate = ReplayGate();
  @override
  int? get freshItemId => null;
  @override
  String get linkState => 'offline';
  @override
  int get commandReplySeq => 0;
  @override
  String? get commandReply => null;
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}

void main() {
  test(
    'Each friend has distinct interests, fallback, and a short local voice',
    () async {
      final now = DateTime(2026, 12, 13);
      const topics = {
        'wheat': '咖啡',
        'bingbing': 'Dog',
        'blueberry': 'BGM',
        'taro': '日落',
        'bun': '磁铁',
      };
      final cards = topics.values
          .map((t) => Moment(t, '2026-12-12 10:02:00', 1))
          .toList();
      final starts = <String>{};
      for (final e in topics.entries) {
        final first = orderMoments(cards, e.key, now).first;
        expect(first.topic, e.value);
        expect(personalityLine(e.key, first, now)!.question, contains('昨天'));
        starts.add(personalityLine(e.key, null, now)!.question);
        for (final question in [true, false]) {
          final wav = companionVoice(e.key, question: question);
          expect(String.fromCharCodes(wav.take(4)), 'RIFF');
          expect(wav.length, lessThan(14000));
          if (const bool.fromEnvironment('EXPORT_VOICE')) {
            await File('build/${e.key}-$question.wav').writeAsBytes(wav);
          }
        }
      }
      expect(starts.length, 5);
    },
  );

  testWidgets(
    'Friend speaks up on the home bubble, answers inline, opens the day',
    (t) async {
      final c = _Controller();
      // 用小麦的兴趣（咖啡）验证对话流程；固定在下午，不出饭点关心
      companion.value = const FriendStyle(preset: 0, name: '小麦');
      addTearDown(() => companion.value = const FriendStyle());
      t.view.physicalSize = const Size(320, 590);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MascotFriend(
              controller: c,
              clock: () => DateTime(2026, 12, 5, 15),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      // 不点击就开口：主页直接说出片段，私人原句不出现
      expect(find.textContaining('咖啡'), findsOneWidget);
      expect(find.textContaining('私人原句'), findsNothing);
      await t.tap(find.text('给你留一口'));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('奶泡'), findsOneWidget);
      expect(c.replayGate.muted, isFalse);
      await t.tap(find.text('看看那天'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      await t.pump(const Duration(milliseconds: 450));
      expect(find.byType(SearchPage), findsOneWidget);
      expect(find.text('2026-12-02'), findsOneWidget);
      expect(find.textContaining('私人原句', findRichText: true), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
}
