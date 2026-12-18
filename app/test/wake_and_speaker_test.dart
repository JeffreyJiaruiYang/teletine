import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/audio/speech_pipeline.dart';
import 'package:otolith_ring/models/app_models.dart';
import 'package:otolith_ring/ui/battery_chart_sheet.dart';

void main() {
  test('WakeWordMatcher handles default 帮我记一下 and common ASR variants', () {
    final m = WakeWordMatcher('帮我记一下');
    expect(m.extractAfterWake('帮我记一下，明天买电池'), '明天买电池');
    expect(m.extractAfterWake('嗯，帮我记下周五开会'), '周五开会');
    expect(m.extractAfterWake('给我寄一下去拿快递'), '去拿快递');
    expect(m.extractAfterWake('帮我记录一下买牛奶'), '买牛奶');
    expect(m.extractAfterWake('今天天气不错'), isNull);
  });

  test('句子中间的「记下 / 记着」不再算唤醒（12-16、12-17 真实误唤醒）', () {
    final m = WakeWordMatcher('帮我记一下');
    expect(m.hasMatch('那推起来就是一共有三段，第一段的时候先记下。'), isFalse);
    expect(m.hasMatch('监督对他们说，你们都要跌倒了，因为经上记着说，我要击打牧人'), isFalse);
    expect(m.hasMatch('学生记着帮好进呀，等队长过来下。'), isFalse);
    // 你自己的说法照样能用
    expect(m.extractAfterWake('记一下，我今天又给小猫买了好多猫罐罐。'), '我今天又给小猫买了好多猫罐罐。');
    expect(m.extractAfterWake('嗯，记下明天交电费'), '明天交电费');
    expect(m.extractAfterWake('我记录一下，就是说以后'), '就是说以后');
    expect(m.extractAfterWake('那个帮我记着明天交电费'), '明天交电费');
    expect(m.extractAfterWake('冰冰帮我记录一下，以后检查一下'), '以后检查一下');
  });

  test('WakeWordMatcher supports multi custom wake words and homophones', () {
    final m = WakeWordMatcher('帮我记一下, 小鱼干, 欧米欧米');
    expect(m.extractAfterWake('小鱼干，提醒我喝水'), '提醒我喝水');
    expect(m.extractAfterWake('小余干买咖啡'), '买咖啡');
    expect(m.extractAfterWake('欧米欧米，买手套'), '买手套');
    expect(m.extractAfterWake('帮我记一下明天九点出门'), '明天九点出门');
  });

  test('mergeSpeakerTurns splits two speakers and ignores brief overlapped backchannel', () {
    // 1. Brief 0.5 s overlapped "嗯" by speaker 1 inside speaker 0's 5 s monologue -> no split!
    final monologueWithUm = mergeSpeakerTurns(
      const [
        DiarTurn(start: 0.0, end: 5.0, speaker: 0),
        DiarTurn(start: 2.0, end: 2.5, speaker: 1),
      ],
      5.0,
    );
    expect(monologueWithUm, isNull);

    // 2. Real alternating dialogue (A -> B -> A) with brief 0.3s gap inside A -> cleanly split!
    final dialogue = mergeSpeakerTurns(
      const [
        DiarTurn(start: 0.0, end: 1.5, speaker: 0),
        DiarTurn(start: 1.8, end: 3.0, speaker: 0), // merged into first A run (gap <= 0.7s)
        DiarTurn(start: 3.2, end: 6.0, speaker: 1),
        DiarTurn(start: 6.1, end: 8.5, speaker: 0),
      ],
      8.5,
    );
    expect(dialogue, isNotNull);
    expect(dialogue!.length, 3);
    expect(dialogue.map((t) => t.speaker).toList(), [0, 1, 0]);
    expect(dialogue.first.start, 0.0);
    expect(dialogue.last.end, 8.5);
  });

  test('estimateBatteryDrain ignores USB 100% spike, overnight power-off gap, and ADC jitter', () {
    const minMs = 60 * 1000;
    var t = 1700000000000;
    final pts = <BatteryPoint>[];
    // 4 hours draining 100% -> 80% (~5%/h) with ±1% jitter
    for (var i = 0; i <= 48; i++) {
      final base = 100 - (i * 20 ~/ 48);
      final jitter = (i % 3 == 0) ? 1 : (i % 3 == 1 ? -1 : 0);
      pts.add(BatteryPoint(tsMs: t + i * 5 * minMs, percent: (base + jitter).clamp(0, 100), charging: false));
    }
    t += 48 * 5 * minMs;
    // Brief 10 min USB flash spike to 100% and unplug drop back to 80%
    pts.add(BatteryPoint(tsMs: t + 5 * minMs, percent: 100, charging: true));
    pts.add(BatteryPoint(tsMs: t + 10 * minMs, percent: 100, charging: true));
    pts.add(BatteryPoint(tsMs: t + 15 * minMs, percent: 80, charging: false));
    t += 15 * minMs;
    // 2 more hours draining 80% -> 70% (~5%/h)
    for (var i = 1; i <= 24; i++) {
      pts.add(BatteryPoint(tsMs: t + i * 5 * minMs, percent: 80 - (i * 10 ~/ 24), charging: false));
    }
    t += 24 * 5 * minMs;
    // 8-hour overnight power-off gap (should be excluded!)
    t += 8 * 60 * minMs;
    pts.add(BatteryPoint(tsMs: t, percent: 68, charging: false));

    final stats = estimateBatteryDrain(pts, 68);
    expect(stats, isNotNull);
    expect(stats!.drainPerHour, inInclusiveRange(4.0, 6.2));
    expect(stats.fullLifeHours, inInclusiveRange(16.0, 25.0));
    expect(stats.remainingHours, inInclusiveRange(10.5, 17.0));
  });

  test('isSafeApiUrl enforces HTTPS on public hosts while allowing local/LAN HTTP', () {
    expect(isSafeApiUrl('aicore'), isTrue);
    expect(isSafeApiUrl('https://api.deepseek.com/v1'), isTrue);
    expect(isSafeApiUrl('http://127.0.0.1:1234/v1'), isTrue);
    expect(isSafeApiUrl('http://localhost:11434/v1'), isTrue);
    expect(isSafeApiUrl('http://192.168.1.100:1234/v1'), isTrue);
    expect(isSafeApiUrl('http://10.0.0.5:1234/v1'), isTrue);
    expect(isSafeApiUrl('http://172.16.0.2:1234/v1'), isTrue);
    expect(isSafeApiUrl('http://api.deepseek.com/v1'), isFalse);
    expect(isSafeApiUrl('http://example.com/v1'), isFalse);
    expect(isSafeApiUrl('http://172.32.0.1/v1'), isFalse);
  });
}
