import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/paper_theme.dart';
import 'journal_ink.dart';

/// Fixed pen strokes keep the paper still while the audio landscape moves.
class JournalGrid extends CustomPainter {
  const JournalGrid(this.ink);
  final Color ink;
  @override
  void paint(Canvas c, Size s) {
    final pen = Paint()
      ..color = ink.withValues(alpha: .075)
      ..strokeWidth = .75;
    for (double y = 8; y < s.height; y += 19) {
      c.drawLine(Offset(0, y), Offset(s.width, y), pen);
    }
    for (double x = 6; x < s.width; x += 19) {
      c.drawLine(Offset(x, 0), Offset(x, s.height), pen);
    }
  }

  @override
  bool shouldRepaint(JournalGrid old) => ink != old.ink;
}

class JournalPage extends StatelessWidget {
  const JournalPage({
    super.key,
    required this.pal,
    required this.child,
    this.title = '今天要做的',
  });
  final String? title;
  final PaperPalette pal;
  final Widget child;
  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: _Binding(pal),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(17),
      child: ColoredBox(
        color: pal.card,
        child: Column(
          children: [
            if (title != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 18, 0),
                child: Row(
                  children: [
                    Transform.rotate(
                      angle: -.04,
                      child: Text(title!, style: pal.headStyle(size: 19)),
                    ),
                    const Spacer(),
                    for (final a in [.45, .15])
                      Transform.translate(
                        offset: Offset(0, a > .3 ? 4 : -4),
                        child: Transform.rotate(
                          angle: a,
                          child: Icon(
                            Icons.pets_rounded,
                            color: pal.accent.withValues(alpha: .31),
                            size: 19,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            child,
            const SizedBox(height: 6),
          ],
        ),
      ),
    ),
  );
}

class _Binding extends CustomPainter {
  const _Binding(this.pal);
  final PaperPalette pal;
  @override
  void paint(Canvas c, Size size) {
    final w = size.width, h = size.height;
    JournalInk.page.draw(
      c,
      size,
      Path()
        ..moveTo(17, 1)
        ..quadraticBezierTo(w * .52, -2, w - 15, 1)
        ..quadraticBezierTo(w, 2, w - 1, 18)
        ..quadraticBezierTo(w + 1, h * .42, w - 1, h - 18)
        ..quadraticBezierTo(w, h - 1, w - 16, h - 1)
        ..quadraticBezierTo(w * .49, h + 1, 16, h - 1)
        ..quadraticBezierTo(-1, h - 3, 1, h - 16)
        ..quadraticBezierTo(-1, h * .55, 1, 16)
        ..quadraticBezierTo(2, 0, 17, 1),
      pal.ink,
    );
    c.drawPath(
      Path()
        ..moveTo(20, 48)
        ..quadraticBezierTo(60, 44, 116, 46),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round
        ..color = const Color(0xbaffbc42),
    );
    c.save();
    c.translate(w * .52, 1);
    c.rotate(.065);
    final tape = Path()
      ..moveTo(-45, -10)
      ..lineTo(45, -10);
    for (int i = 1; i <= 8; i++) {
      tape.lineTo(i.isOdd ? 42 : 45, -10 + i * 2.5);
    }
    tape.lineTo(-45, 10);
    for (int i = 1; i <= 8; i++) {
      tape.lineTo(i.isOdd ? -42 : -45, 10 - i * 2.5);
    }
    c.clipPath(tape..close());
    c.drawPaint(Paint()..color = const Color(0xf5ffce61));
    final line = Paint()
      ..strokeCap = StrokeCap.round
      ..color = const Color(0x77fff9da)
      ..strokeWidth = 6;
    for (double x = -66; x < 50; x += 14) {
      c.drawLine(Offset(x, -11), Offset(x + 20, 11), line);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_Binding old) => pal.ink != old.pal.ink;
}

class JournalTab extends StatelessWidget {
  const JournalTab({
    super.key,
    required this.index,
    required this.selected,
    required this.pal,
  });
  final int index;
  final bool selected;
  final PaperPalette pal;
  @override
  Widget build(BuildContext context) => Transform.rotate(
    angle: const [-.085, .065, -.09, .06, -.04][index],
    child: CustomPaint(
      size: const Size(48, 40),
      painter: _Sticker(
        index,
        selected ? const Color(0xffffc453) : pal.card,
        selected ? const Color(0xff453122) : pal.ink,
        selected,
      ),
    ),
  );
}

class _Sticker extends CustomPainter {
  const _Sticker(this.index, this.fill, this.ink, this.selected);
  final int index;
  final Color fill, ink;
  final bool selected;
  @override
  void paint(Canvas c, Size size) {
    final edge = Path()
      ..moveTo(23, 1)
      ..cubicTo(38, -1, 47, 8, 46, 20)
      ..cubicTo(45, 32, 36, 39, 22, 39)
      ..cubicTo(9, 39, 1, 32, 2, 19)
      ..cubicTo(3, 8, 12, 0, 23, 1)
      ..close();
    c.drawPath(edge, Paint()..color = fill);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..color = ink
      ..strokeWidth = 1.9
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (selected) JournalInk.tab.draw(c, size, edge, ink);
    c.translate(12, 8);
    final p = Path();
    switch (index) {
      case 0:
        p
          ..moveTo(3, 13)
          ..lineTo(9, 19)
          ..quadraticBezierTo(14, 11, 22, 5);
      case 1:
        p
          ..moveTo(12, 6)
          ..quadraticBezierTo(7, 3, 2, 5)
          ..lineTo(2, 20)
          ..quadraticBezierTo(7, 18, 12, 21)
          ..quadraticBezierTo(18, 18, 22, 20)
          ..lineTo(22, 4)
          ..quadraticBezierTo(17, 3, 12, 6)
          ..lineTo(12, 21)
          ..moveTo(5, 9)
          ..lineTo(8, 10)
          ..moveTo(15, 10)
          ..lineTo(19, 9);
      case 2:
        p
          ..moveTo(6, 4)
          ..lineTo(19, 4)
          ..lineTo(18, 10)
          ..lineTo(22, 14)
          ..lineTo(3, 15)
          ..lineTo(7, 10)
          ..close()
          ..moveTo(12, 15)
          ..lineTo(12, 22);
      case 3:
        p
          ..addRRect(RRect.fromLTRBR(2, 5, 22, 21, const Radius.circular(4)))
          ..moveTo(3, 10)
          ..lineTo(21, 10)
          ..moveTo(7, 3)
          ..lineTo(7, 7)
          ..moveTo(16, 3)
          ..lineTo(16, 7);
        for (int i = 0; i < 3; i++) {
          c.drawCircle(Offset(7 + 5.0 * i, 15), 1.25, Paint()..color = ink);
        }
      default:
        for (int i = 0; i < 5; i++) {
          final dy = 10.0 - 3.4 * (i - 2).abs();
          p
            ..moveTo(2 + 5.0 * i, 12 - dy)
            ..relativeLineTo(math.sin(i) * .7, 2 * dy);
        }
    }
    c.drawPath(p, pen);
  }

  @override
  bool shouldRepaint(_Sticker old) =>
      old.fill != fill ||
      old.index != index ||
      old.ink != ink ||
      old.selected != selected;
}
