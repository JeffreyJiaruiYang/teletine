import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/app_models.dart';
import '../theme/paper_theme.dart';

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
                  charging ? '检测到电量回升，正在充电' : '最近 48 小时记录（每 5 分钟采样一次）',
                  style: palette.typeStyle(size: 11),
                ),
                const SizedBox(height: 14),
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

    final path = Path();
    final fillPath = Path();
    final offsets = <Offset>[];
    for (var i = 0; i < points.length; i++) {
      final pt = points[i];
      final x = leftPad + chartW * ((pt.tsMs - minT) / (maxT - minT));
      final y = topPad + chartH * (1.0 - pt.percent.clamp(0, 100) / 100.0);
      offsets.add(Offset(x, y));
      if (i == 0) {
        path.moveTo(x, y);
        fillPath.moveTo(x, topPad + chartH);
        fillPath.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
    }
    fillPath.lineTo(offsets.last.dx, topPad + chartH);
    fillPath.close();

    canvas.drawPath(
      fillPath,
      Paint()
        ..color = palette.accent.withValues(alpha: 0.12)
        ..style = PaintingStyle.fill,
    );

    canvas.drawPath(
      path,
      Paint()
        ..color = palette.accent
        ..strokeWidth = 1.6
        ..style = PaintingStyle.stroke,
    );

    // Highlight latest point
    final last = offsets.last;
    canvas.drawCircle(last, 3.2, Paint()..color = palette.accent);

    // Start & end time labels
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

  @override
  bool shouldRepaint(covariant _BatteryLinePainter old) =>
      old.points.length != points.length;
}
