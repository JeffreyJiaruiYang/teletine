import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/audio/replay_gate.dart';
import 'package:otolith_ring/models/app_models.dart';
import 'package:otolith_ring/search/local_search.dart';
import 'package:otolith_ring/storage/local_db.dart';
import 'package:otolith_ring/ui/search_page.dart';
import 'package:otolith_ring/theme/paper_theme.dart';
import 'package:sqflite/sqflite.dart';

class _Empty extends Fake implements Database {
  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async => [];
}

class _Store extends LocalDb {
  @override
  Future<Database> get db async => _Empty();
}

void main() {
  test('calendar range uses Monday and exclusive end across years', () {
    final q = RecallQuery.parse('上周的手套', now: DateTime(2027, 1, 5));
    expect([q.start, q.end, q.words], ['2026-12-28', '2027-01-04', '手套']);
    expect(
      RecallQuery.parse('上个月', now: DateTime(2027, 1, 5)).start,
      '2026-12-01',
    );
  });
  test('literal first, then all terms, partial and expanded', () {
    final q = RecallQuery.parse('USB 手套');
    expect(
      ['USB 手套', '手套 usb', '手套', '护具', '键盘'].map((s) => q.rank(s, ['护具'])),
      [4, 3, 2, 1, 0],
    );
    expect(CoreExpander.parse('["USB","手套","护具","护具",3,"/个人"]', q.words), [
      '护具',
    ]);
    expect(CoreExpander.parse('无法回答', q.words), isEmpty);
    expect(const AppSettings(apiKey: 'ignored').apiConfigured, isFalse);
    expect(const AppSettings(apiBaseUrl: 'aicore').apiConfigured, isTrue);
  });
  test(
    'replay suppresses overlapping clips and tail without changing duration',
    () {
      var now = Duration.zero;
      final gate = ReplayGate(clock: () => now);
      final pcm = Int16List.fromList([7, -2]);
      expect(gate.filter(pcm), same(pcm));
      gate.begin(1);
      gate.begin(2);
      gate.end(1);
      now += const Duration(seconds: 1);
      expect(gate.filter(pcm), [0, 0]);
      gate.end(2);
      now += const Duration(milliseconds: 599);
      expect(gate.filter(pcm), [0, 0]);
      gate.end(1);
      now += const Duration(milliseconds: 1);
      expect(gate.filter(pcm), [7, -2]);
    },
  );
  testWidgets('manual-only expansion, local fallback, no stale results', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 580);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const channel = MethodChannel('teletine/aicore');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    var ready = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'status'
          ? (ready ? 'available' : 'unavailable')
          : '["护具"]';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(
      MaterialApp(
        home: SearchPage(
          store: _Store(),
          palette: PaperPalette.fromSeed(Brightness.light),
        ),
      ),
    );
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.keyboardType, TextInputType.text);
    expect(field.enableSuggestions, isTrue);
    expect(field.enableIMEPersonalizedLearning, isFalse);
    await tester.enterText(find.byType(TextField), '上周 手套');
    await tester.pump(const Duration(milliseconds: 310));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text('AICore 扩展词'));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂不可用'), findsOneWidget);
    ready = true;
    await tester.tap(find.text('AICore 扩展词'));
    await tester.pumpAndSettle();
    expect(calls.map((c) => c.method), ['status', 'status', 'generate']);
    expect(find.text('护具'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '电池');
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pumpAndSettle();
    expect(find.text('护具'), findsNothing);
  });
}
