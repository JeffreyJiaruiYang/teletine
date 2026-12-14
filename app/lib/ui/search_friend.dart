part of 'companion.dart';

class _ThinkingCat extends StatelessWidget {
  const _ThinkingCat();

  @override
  Widget build(BuildContext context) => ClipPath(
    clipper: const _HideQuestion(),
    child: Image.asset(
      'assets/images/cat/think.webp',
      fit: BoxFit.fill,
      excludeFromSemantics: true,
      gaplessPlayback: true,
    ),
  );
}

// The question mark occupies x=195..229, y=50..112 in the 320px sprite.
// Clip just that corner, so the transparent fur edge works on any theme.
class _HideQuestion extends CustomClipper<Path> {
  const _HideQuestion();
  @override
  Path getClip(Size size) => Path()
    ..moveTo(0, 0)
    ..lineTo(size.width * .6, 0)
    ..lineTo(size.width * .6, size.height * .36)
    ..lineTo(size.width, size.height * .36)
    ..lineTo(size.width, size.height)
    ..lineTo(0, size.height)
    ..close();
  @override
  bool shouldReclip(_HideQuestion oldClipper) => false;
}

Widget _searchFriend(CompanionPreset look, double v, bool dark, Widget friend) {
  final cat = look.id == 'bingbing';
  final ink = dark
      ? look.skin
      : cat
      ? const Color(0xff211910)
      : look.shirt;
  final anchor = switch (look.id) {
    'bingbing' => const Offset(110, 36),
    'bun' => const Offset(117, 33),
    _ => const Offset(130, 21),
  };
  final phase = math.pi * 4 * v;
  final glance = math.sin(phase);
  return Stack(
    fit: StackFit.expand,
    children: [
      if (cat)
        friend
      else
        Transform.rotate(
          alignment: const Alignment(0, .8),
          angle: -.037 * glance,
          child: friend,
        ),
      CustomPaint(painter: _SearchSymbol(cat, phase, ink, anchor)),
    ],
  );
}

class _SearchSymbol extends CustomPainter {
  const _SearchSymbol(this.cat, this.phase, this.ink, this.anchor);
  final bool cat;
  final double phase;
  final Color ink;
  final Offset anchor;
  @override
  void paint(Canvas c, Size size) {
    c.scale(size.width / 160);
    final x = math.sin(phase);
    c.translate(anchor.dx + 3 * x, anchor.dy - 2.4 * math.sin(phase * 2));
    c.rotate(.14 * x);
    final pen = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..color = ink
      ..strokeWidth = cat ? 3.2 : 4.4;
    if (cat) {
      final ring = Path();
      for (int i = 0; i < 64; i++) {
        final a = i * math.pi / 32;
        final r = 8.2 + .22 * math.sin(7 * a) + .15 * math.cos(13 * a);
        final pt = Offset.fromDirection(a, r);
        if (i == 0) {
          ring.moveTo(pt.dx, pt.dy);
        } else {
          ring.lineTo(pt.dx, pt.dy);
        }
      }
      ring.close();
      c.drawPath(ring, pen);
      c.drawPath(
        Path()
          ..moveTo(5.8, 5.9)
          ..quadraticBezierTo(8.3, 9, 12.5, 12.1),
        pen..strokeWidth = 4,
      );
    } else {
      c.drawCircle(Offset.zero, 8.5, pen);
      c.drawLine(const Offset(6, 6), const Offset(12, 12), pen);
    }
  }

  @override
  bool shouldRepaint(_SearchSymbol old) =>
      old.phase != phase ||
      old.cat != cat ||
      old.ink != ink ||
      old.anchor != anchor;
}
