import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/audio/speech_pipeline.dart';
import 'package:otolith_ring/llm/quick_commands.dart';
import 'package:otolith_ring/search/local_search.dart';
import 'package:otolith_ring/ui/friend_personality.dart';

void main() {
  test('quick commands understand undo and delete-last without an LLM', () {
    for (final t in ['撤销', '撤销一下', '撤回刚才的', '取消上一步。']) {
      expect(parseQuickCommand(t), QuickCommand.undo, reason: t);
    }
    for (final t in ['把刚才那条删了', '删掉刚才那条', '刚刚记的删掉', '删除刚才那条吧']) {
      expect(parseQuickCommand(t), QuickCommand.deleteLast, reason: t);
    }
    for (final t in ['明天去银行', '把银行那件事删了', '撤销订单的事记一下']) {
      expect(parseQuickCommand(t), isNull, reason: t);
    }
  });

  test('饼饼帮我 wakes up, plain mention of 饼饼 does not', () {
    final m = WakeWordMatcher('帮我记一下');
    expect(m.extractAfterWake('饼饼帮我把刚才那条删了'), '把刚才那条删了');
    expect(m.extractAfterWake('饼饼，撤销'), '撤销');
    expect(m.extractAfterWake('并并帮我明天三点去银行'), '明天三点去银行');
    expect(m.extractAfterWake('饼饼帮我记一下买牛奶'), '买牛奶');
    expect(m.hasMatch('饼饼好可爱'), isFalse);
    expect(m.hasMatch('今天给饼饼换了个颜色'), isFalse);
  });

  test('饼饼 has her own life, and says 今天 for today', () {
    final morning = lifeLine('bingbing', DateTime(2026, 12, 15, 8)).question;
    final night = lifeLine('bingbing', DateTime(2026, 12, 15, 23, 30)).question;
    expect(morning, isNot(night));
    final lines = {
      for (var d = 1; d <= 6; d++) lifeLine('bingbing', DateTime(2026, 12, d, 15)).question,
    };
    expect(lines.length, greaterThan(2));
    expect(commandTip(DateTime(2026, 12, 15, 9)).question, contains('饼饼'));
    expect(commandTip(DateTime(2026, 12, 15, 9)).question, isNot(contains('（')));

    final now = DateTime(2026, 12, 15, 16);
    expect(const Moment('BGM', '2026-12-15 10:00:00', 1).dayRef(now), '今天');
    expect(const Moment('BGM', '2026-12-14 10:00:00', 1).dayRef(now), '昨天');
    expect(const Moment('BGM', '2026-12-10 10:00:00', 1).dayRef(now), '那天');
    final song = personalityLine('blueberry', const Moment('听歌', '2026-12-15 10:00:00', 1), now)!;
    expect(song.question, isNot(contains('那天')));
  });
}
