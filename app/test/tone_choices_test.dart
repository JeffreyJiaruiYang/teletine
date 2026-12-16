import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/audio/playback_denoiser.dart';
import 'package:otolith_ring/llm/organizer_service.dart';
import 'package:otolith_ring/models/app_models.dart';
import 'package:otolith_ring/ui/blobmoji.dart';
import 'package:otolith_ring/ui/voice_enroll_page.dart';

void main() {
  testWidgets('tone can be corrected, and calm hides the badge', (t) async {
    String? picked;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: ToneChoices(current: 'SAD', onPick: (e) => picked = e)),
    ));
    expect(find.text('低落'), findsOneWidget);
    await t.tap(find.text('平静（不标）'));
    expect(picked, 'NEUTRAL');
    // tapping the current tone does nothing
    picked = null;
    await t.tap(find.text('低落'), warnIfMissed: false);
    expect(picked, isNull);
    await t.tap(find.text('其实在唱歌'));
    expect(picked, kSingingChoice);
  });

  test('tone only for my own spoken lines, not others or singing', () {
    TranscriptLine line({bool me = true, String? event}) => TranscriptLine(
          day: '2026-12-15', time: '08:00', text: '起床啦', me: me, emotion: 'SAD', event: event);
    expect(toneBlobForLine(line())?.label, '低落');
    expect(toneBlobForLine(line(me: false)), isNull);
    expect(toneBlobForLine(line(event: 'Singing')), isNull);
    expect(primaryBlobForLine(line(event: 'Singing'))?.label, '音乐 / 唱歌');
    expect(groupVoiceTags([line(me: false), line(event: 'BGM')]).where((g) => g.tone), isEmpty);
  });

  test('summary text only carries my own words, not a video in the background', () {
    final text = OrganizerService.segmentPromptText([
      TranscriptLine(day: '2026-12-15', time: '20:01', text: '今年国民经济总体回升向好', me: false),
      TranscriptLine(day: '2026-12-15', time: '20:02', text: '这个我明天跟导师聊一下', me: true),
    ]);
    expect(text, contains('导师'));
    expect(text, isNot(contains('国民经济')));
  });

  test('deleteClip removes the original and its denoised copy', () async {
    final dir = await Directory.systemTemp.createTemp('clip');
    final raw = File('${dir.path}/200101-001.wav')..writeAsBytesSync([1, 2, 3]);
    final clean = File(cleanWavPathFor(raw.path))..writeAsBytesSync([4]);
    await deleteClip(raw.path);
    expect(raw.existsSync(), isFalse);
    expect(clean.existsSync(), isFalse);
    await deleteClip(raw.path); // already gone: no error
    await dir.delete(recursive: true);
  });

  test('enrollment: chest is the only required step and each passage fits its time', () {
    expect([for (final s in kEnrollSteps) s.required], [true, false, false]);
    expect(kEnrollSteps.first.title, '挂在胸前');
    for (final s in kEnrollSteps) {
      final chars = s.passage.replaceAll(RegExp(r'[，。、]'), '').length;
      // 正常朗读约每秒 4～6 个字：念得完，也不会早早念完干等
      expect(chars / s.seconds, inInclusiveRange(3.5, 6.5), reason: s.title);
    }
  });
}
