import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../theme/paper_theme.dart';

/// Gap threshold above which the pendant is treated as powered off / disconnected.
const int kBatteryGapMs = 35 * 60 * 1000;

class BatteryDrainStats {
  const BatteryDrainStats({
    required this.drainPerHour,
    required this.activeHours,
    required this.fullLifeHours,
    required this.remainingHours,
  });

  final double drainPerHour; // % per hour
  final double activeHours;
  final double fullLifeHours;
  final double remainingHours;
}

/// Estimates active discharge rate and remaining runtime from recorded battery points:
/// - Automatically excludes powered-off / disconnected gaps (> 35 min)
/// - Automatically excludes charging climbs (>= +4%) and brief USB plug-in 100% spikes
/// - Uses robust run-level medians so ±1–3% ADC jitter does not make ETA jump wildly
BatteryDrainStats? estimateBatteryDrain(
  List<BatteryPoint> history,
  int? currentPercent,
) {
  if (history.length < 4) return null;

  // 1. Split into contiguous active runs separated by gaps > 35 min
  final runs = <List<BatteryPoint>>[];
  var cur = <BatteryPoint>[history.first];
  for (var i = 1; i < history.length; i++) {
    if (history[i].tsMs - history[i - 1].tsMs > kBatteryGapMs) {
      if (cur.length >= 3) runs.add(cur);
      cur = [history[i]];
    } else {
      cur.add(history[i]);
    }
  }
  if (cur.length >= 3) runs.add(cur);

  double edgeMedian(List<BatteryPoint> pts, {required bool start}) {
    final k = math.min(5, math.max(3, pts.length ~/ 4));
    final slice = pts.length <= k
        ? pts
        : (start ? pts.sublist(0, k) : pts.sublist(pts.length - k));
    final vals = [for (final p in slice) p.percent]..sort();
    return vals[vals.length ~/ 2].toDouble();
  }

  double totalDrop = 0.0;
  double totalHours = 0.0;

  for (final run in runs) {
    // 2. Break run at genuine charging climbs (>= +4%) OR sudden USB-unplug drops
    //    (dropping >= 8% in <= 15 min is a USB VBUS unplug relaxation, not real drain!)
    final dischargeSegs = <List<BatteryPoint>>[];
    var seg = <BatteryPoint>[run.first];
    var valley = run.first.percent;
    for (var i = 1; i < run.length; i++) {
      final prev = run[i - 1];
      final pt = run[i];
      final dtMin = (pt.tsMs - prev.tsMs) / 60000.0;
      final isChargeRise = pt.percent - valley >= 4;
      final isUnplugDrop = dtMin <= 15.0 && (prev.percent - pt.percent) >= 8;
      if (isChargeRise || isUnplugDrop) {
        if (seg.length >= 3) dischargeSegs.add(seg);
        seg = [pt];
        valley = pt.percent;
      } else {
        seg.add(pt);
        if (pt.percent < valley) valley = pt.percent;
      }
    }
    if (seg.length >= 3) dischargeSegs.add(seg);

    // 3. Accumulate valid active discharge duration & net drop
    for (final s in dischargeSegs) {
      // Trim 1 settling sample at the start if preceded by a jump, keeping >= 3 points
      final trimmed = s.length >= 5 ? s.sublist(1) : s;
      final hrs = (trimmed.last.tsMs - trimmed.first.tsMs) / 3600000.0;
      if (hrs < 0.4) continue;
      final startPct = edgeMedian(trimmed, start: true);
      final endPct = edgeMedian(trimmed, start: false);
      final drop = startPct - endPct;
      final segRate = drop / hrs;
      // Physical sanity bounds for 1S LiPo wearable (0.5%/h .. 25%/h)
      if (drop >= 1.5 && segRate >= 0.5 && segRate <= 25.0) {
        totalDrop += drop;
        totalHours += hrs;
      }
    }
  }

  if (totalHours < 0.5 || totalDrop < 2.0) return null;
  final rate = totalDrop / totalHours;
  if (rate < 0.5 || rate > 25.0) return null;
  final curPct = (currentPercent ?? history.last.percent).clamp(0, 100);
  return BatteryDrainStats(
    drainPerHour: rate,
    activeHours: totalHours,
    fullLifeHours: 100.0 / rate,
    remainingHours: curPct / rate,
  );
}

String _formatHours(double h) {
  if (h < 1.0) return '${(h * 60).round()} 分钟';
  if (h >= 10.0) return '${h.toStringAsFixed(0)} 小时';
  return '${h.toStringAsFixed(1)} 小时';
}

/// Editorial paper-and-ink Battery Curve Modal Sheet (triggered by tapping `%` in telemetry strip).
class BatteryChartSheet extends StatelessWidget {
  const BatteryChartSheet({
    super.key,
    required this.palette,
    required this.currentPercent,
    required this.charging,
    required this.history,
  });

  final PaperPalette palette;
  final int? currentPercent;
  final bool charging;
  final List<BatteryPoint> history;

  @override
  Widget build(BuildContext context) {
    final stats = estimateBatteryDrain(history, currentPercent);
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
      child: PaperGrainSurface(
        palette: palette,
        child: SafeArea(
          top: false,
          child: Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: palette.line, width: 1)),
            ),
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '吊坠电量轨迹',
                      style: palette.serifStyle(
                        size: 16,
                        weight: FontWeight.w600,
                      ),
                    ),
                    Row(
                      children: [
                        Text(
                          currentPercent == null
                              ? '— %'
                              : '${charging ? '⚡ ' : ''}$currentPercent %',
                          style: palette.typeStyle(
                            size: 13,
                            color: charging ? palette.accent : palette.ink,
                            weight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 12),
                        GestureDetector(
                          onTap: () => Navigator.pop(context),
                          child: Text('×', style: palette.typeStyle(size: 18)),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  charging
                      ? '检测到电量持续回升，正在充电'
                      : '最近 48 小时记录（每 2 分钟采样 · 虚线为关机/断开）',
                  style: palette.typeStyle(size: 11),
                ),
                if (stats != null && !charging) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                    decoration: BoxDecoration(
                      color: palette.accentSoft,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '按当前走势（约 ${stats.drainPerHour.toStringAsFixed(1)}%/h），剩余电量预计还可用约 ${_formatHours(stats.remainingHours)}（满电约 ${_formatHours(stats.fullLifeHours)}）',
                      style: palette.typeStyle(size: 11, color: palette.ink),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Container(
                  height: 160,
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(8, 10, 10, 8),
                  decoration: BoxDecoration(
                    color: palette.paper.withValues(alpha: 0.6),
                    border: Border.all(color: palette.line, width: 1),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: history.length < 2
                      ? Center(
                          child: Text(
                            history.isEmpty
                                ? '连接吊坠后开始记录电量曲线'
                                : '已有 1 个采样点（${history.first.percent}%），稍后生成曲线',
                            style: palette.typeStyle(size: 11.5),
                          ),
                        )
                      : CustomPaint(
                          painter: _BatteryLinePainter(
                            points: history,
                            palette: palette,
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BatteryLinePainter extends CustomPainter {
  _BatteryLinePainter({required this.points, required this.palette});

  final List<BatteryPoint> points;
  final PaperPalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    const leftPad = 28.0;
    const bottomPad = 18.0;
    const topPad = 6.0;
    const rightPad = 6.0;
    final chartW = size.width - leftPad - rightPad;
    final chartH = size.height - topPad - bottomPad;
    if (chartW <= 0 || chartH <= 0) return;

    final gridPaint = Paint()
      ..color = palette.line
      ..strokeWidth = 0.7;

    // 0%, 50%, 100% horizontal hairlines
    for (final pct in [0, 50, 100]) {
      final y = topPad + chartH * (1.0 - pct / 100.0);
      canvas.drawLine(
        Offset(leftPad, y),
        Offset(size.width - rightPad, y),
        gridPaint,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: '$pct',
          style: palette.typeStyle(size: 9.5, letterSpacing: 0),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(leftPad - tp.width - 5, y - tp.height / 2));
    }

    final minT = points.first.tsMs;
    final maxT = math.max(minT + 1, points.last.tsMs);

    // 3-point moving average within contiguous runs to visually damp ADC ripple
    final smoothPct = List<double>.filled(points.length, 0.0);
    for (var i = 0; i < points.length; i++) {
      var sum = points[i].percent.toDouble();
      var cnt = 1;
      if (i > 0 && points[i].tsMs - points[i - 1].tsMs <= kBatteryGapMs) {
        sum += points[i - 1].percent;
        cnt++;
      }
      if (i + 1 < points.length && points[i + 1].tsMs - points[i].tsMs <= kBatteryGapMs) {
        sum += points[i + 1].percent;
        cnt++;
      }
      smoothPct[i] = (sum / cnt).clamp(0.0, 100.0);
    }

    final offsets = <Offset>[
      for (var i = 0; i < points.length; i++)
        Offset(
          leftPad + chartW * ((points[i].tsMs - minT) / (maxT - minT)),
          topPad + chartH * (1.0 - smoothPct[i] / 100.0),
        ),
    ];

    final solidPaint = Paint()
      ..color = palette.accent
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final fillPaint = Paint()
      ..color = palette.accent.withValues(alpha: 0.12)
      ..style = PaintingStyle.fill;

    final gapPaint = Paint()
      ..color = palette.muted.withValues(alpha: 0.45)
      ..strokeWidth = 1.1
      ..style = PaintingStyle.stroke;

    // Draw contiguous active segments with fill, and powered-off gaps as dashed lines
    var segStart = 0;
    void flushSeg(int a, int b) {
      if (b < a) return;
      final path = Path()..moveTo(offsets[a].dx, offsets[a].dy);
      final fill = Path()
        ..moveTo(offsets[a].dx, topPad + chartH)
        ..lineTo(offsets[a].dx, offsets[a].dy);
      for (var k = a + 1; k <= b; k++) {
        path.lineTo(offsets[k].dx, offsets[k].dy);
        fill.lineTo(offsets[k].dx, offsets[k].dy);
      }
      fill.lineTo(offsets[b].dx, topPad + chartH);
      fill.close();
      if (b > a) {
        canvas.drawPath(fill, fillPaint);
        canvas.drawPath(path, solidPaint);
      } else {
        canvas.drawCircle(offsets[a], 2.2, Paint()..color = palette.accent);
      }
    }

    for (var i = 1; i < points.length; i++) {
      if (points[i].tsMs - points[i - 1].tsMs > kBatteryGapMs) {
        flushSeg(segStart, i - 1);
        _drawDashed(canvas, offsets[i - 1], offsets[i], gapPaint);
        segStart = i;
      }
    }
    flushSeg(segStart, points.length - 1);

    // Highlight latest point
    canvas.drawCircle(offsets.last, 3.2, Paint()..color = palette.accent);

    String fmt(int ms) {
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    }

    final startTp = TextPainter(
      text: TextSpan(text: fmt(minT), style: palette.typeStyle(size: 9.5)),
      textDirection: TextDirection.ltr,
    )..layout();
    startTp.paint(canvas, Offset(leftPad, size.height - startTp.height));

    final endTp = TextPainter(
      text: TextSpan(text: fmt(maxT), style: palette.typeStyle(size: 9.5)),
      textDirection: TextDirection.ltr,
    )..layout();
    endTp.paint(
      canvas,
      Offset(size.width - rightPad - endTp.width, size.height - endTp.height),
    );
  }

  void _drawDashed(Canvas canvas, Offset a, Offset b, Paint paint) {
    final dx = b.dx - a.dx;
    final dy = b.dy - a.dy;
    final dist = math.sqrt(dx * dx + dy * dy);
    if (dist < 1) return;
    const dash = 4.0;
    const gap = 3.5;
    var d = 0.0;
    while (d < dist) {
      final end = math.min(d + dash, dist);
      canvas.drawLine(
        Offset(a.dx + dx * (d / dist), a.dy + dy * (d / dist)),
        Offset(a.dx + dx * (end / dist), a.dy + dy * (end / dist)),
        paint,
      );
      d += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _BatteryLinePainter old) =>
      old.points.length != points.length;
}
