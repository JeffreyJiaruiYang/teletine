import 'dart:math' as math;
import 'dart:ui';

/// Each outline has a fixed shape for a given size. Reuse its strokes while
/// the waveform animates, keeping only the most recent size per shape.
enum JournalInk {
  page,
  bubble,
  tab;

  static final _cache = <JournalInk, (Size, Color, Picture)>{};

  void draw(Canvas canvas, Size size, Path path, Color ink) {
    final color = ink.computeLuminance() > .5
        ? const Color(0xffe4cfaf)
        : const Color(0xff604e40);
    final cached = _cache[this];
    if (cached != null && cached.$1 == size && cached.$2 == color) {
      canvas.drawPicture(cached.$3);
      return;
    }
    final recorder = PictureRecorder();
    _stroke(Canvas(recorder), path, color);
    final picture = recorder.endRecording();
    cached?.$3.dispose();
    _cache[this] = (size, color, picture);
    canvas.drawPicture(picture);
  }

  void _stroke(Canvas canvas, Path path, Color color) {
    final scale = this == tab ? .82 : 1.0;
    final width = 1.9 * math.sqrt(scale);
    final pen = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round;
    for (final metric in path.computeMetrics()) {
      final random = math.Random(metric.length.round());
      // Interpolate around a loop so the pen returns to its starting point.
      double Function(double) noise(double gap) {
        final n = math.max(3, (metric.length / gap).round());
        final knots = List.generate(n, (_) => random.nextDouble() * 2 - 1);
        return (t) {
          final x = t * n, i = x.floor(), f = x - i;
          return knots[i % n] * (1 - f) + knots[(i + 1) % n] * f;
        };
      }

      final fine = noise(2.6), medium = noise(5.5), broad = noise(14);
      final pressure = noise(8);
      final steps = metric.length.ceil();
      Offset? last;
      for (int i = 0; i <= steps; i++) {
        final t = i / steps;
        final tangent = metric.getTangentForOffset(t * metric.length)!;
        final normal = Offset(-tangent.vector.dy, tangent.vector.dx);
        final jitter = fine(t) * .44 + medium(t) * .56 + broad(t) * .56;
        final point = tangent.position + normal * (jitter * .85 * scale);
        pen.strokeWidth = width * (.94 + .19 * pressure(t) + .085 * fine(t));
        if (last != null) canvas.drawLine(last, point, pen);
        last = point;
      }
    }
  }
}
