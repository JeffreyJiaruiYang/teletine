import 'package:flutter/foundation.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/paper_theme.dart';

/// Two envelopes of the same rolling audio samples. Silence leaves low, still folds.
class MountainWaveform extends StatelessWidget {
  const MountainWaveform({
    super.key,
    required this.history,
    required this.palette,
    required this.child,
    this.cat = false,
  });
  final List<double> history;
  final PaperPalette palette;
  final Widget child;
  final bool cat;
  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _Ridges(List<double>.of(history), palette, cat),
    child: child,
  );
}

class _Ridges extends CustomPainter {
  const _Ridges(this.samples, this.palette, this.cat);
  final List<double> samples;
  final PaperPalette palette;
  final bool cat;

  double level(int index, int radius) {
    var sum = 0.0, weight = 0;
    for (
      var j = math.max(0, index - radius);
      j <= math.min(samples.length - 1, index + radius);
      j++
    ) {
      final k = radius + 1 - (j - index).abs();
      sum += samples[j].clamp(0.0, 1.0) * k;
      weight += k;
    }
    return weight == 0 ? 0 : math.min(1, math.sqrt(sum / weight) * 2.4);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final paint = Paint()..color = palette.sky;
    canvas.drawRect(Offset.zero & size, paint);
    if (cat) {
      paint.color = palette.card.withValues(alpha: .42);
      for (double y = 10; y < h; y += 19) {
        for (double x = 10; x < w; x += 19) {
          canvas.drawCircle(Offset(x, y), 1.2, paint);
        }
      }
    }
    final n = math.max(48, samples.length);
    for (final near in [false, true]) {
      Offset point(int i) {
        final x = i / (n - 1);
        final fold = math.sin(
          (x * (near ? 1.2 : 1.55) + (near ? .42 : .02)) * math.pi * 2,
        );
        final height =
            (cat ? (near ? .21 : .35) : (near ? .16 : .33)) +
            (cat ? .048 : .07) * fold +
            (near ? .28 : .47) *
                level((x * (samples.length - 1)).round(), near ? 2 : 6);
        // Leave room for the date and greeting on the left.
        final t = ((x - .29) / .41).clamp(0.0, 1.0);
        final scale = .58 + .42 * t * t * (3 - 2 * t);
        return Offset(x * w, h * (1 - scale * height));
      }

      var prev = point(0);
      final path = Path()
        ..moveTo(0, h)
        ..lineTo(0, prev.dy);
      for (var i = 1; i < n; i++) {
        final current = point(i);
        final mid = (prev + current) * .5;
        path.quadraticBezierTo(prev.dx, prev.dy, mid.dx, mid.dy);
        prev = current;
      }
      path
        ..lineTo(w, prev.dy)
        ..lineTo(w, h)
        ..close();
      paint.color = near
          ? palette.paper
          : cat
          ? Color(palette.isDark ? 0xff47613c : 0xffc5d897)
          : Color.lerp(palette.paper, palette.accent, .28)!;
      canvas.drawPath(path, paint);
    }
    if (cat) {
      final blade = Paint()
        ..color = Color(palette.isDark ? 0xff859e6b : 0xff8faa65)
        ..strokeWidth = 2.3
        ..strokeCap = StrokeCap.round;
      for (final x in [.16, .36, .83]) {
        final at = Offset(w * x, h * (x == .36 ? .91 : .95));
        canvas.drawLine(at, at + const Offset(-3, -5), blade);
        canvas.drawLine(
          at + const Offset(6, 0),
          at + const Offset(8, -4),
          blade,
        );
      }
      for (final x in [.07, .56, .94]) {
        final center = Offset(w * x, h * (x == .56 ? .89 : .94));
        paint.color = palette.isDark ? const Color(0xffbebfa3) : Colors.white;
        for (int i = 0; i < 5; i++) {
          canvas.drawCircle(
            center + Offset.fromDirection(i * 2 * math.pi / 5, 3.6),
            2.7,
            paint,
          );
        }
        paint.color = const Color(0xffefa92c);
        canvas.drawCircle(center, 2.2, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Ridges old) =>
      old.cat != cat ||
      old.palette.sky != palette.sky ||
      old.palette.paper != palette.paper ||
      old.palette.accent != palette.accent ||
      !listEquals(samples, old.samples);
}
