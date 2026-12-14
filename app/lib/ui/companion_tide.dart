part of 'companion.dart';

/// Only the hero is covered. Keep the outgoing friend until the crest
/// spans the whole stage, including the centered picker preview.
class CompanionScene extends StatefulWidget {
  const CompanionScene({
    super.key,
    required this.style,
    required this.palette,
    required this.history,
    required this.builder,
    this.meadow = false,
  });
  final FriendStyle style;
  final bool meadow;
  final PaperPalette palette;
  final List<double> history;
  final Widget Function(FriendStyle) builder;
  @override
  State<CompanionScene> createState() => _CompanionSceneState();
}

class _CompanionSceneState extends State<CompanionScene>
    with SingleTickerProviderStateMixin {
  late FriendStyle shown = widget.style;
  late final tide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1080),
  )..addListener(_swap);
  void _swap() {
    if (tide.value >= .43 && shown != widget.style) {
      setState(() => shown = widget.style);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      tide.stop();
      tide.value = 0;
      shown = widget.style;
    }
  }

  @override
  void didUpdateWidget(CompanionScene oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style.preset == widget.style.preset) {
      if (shown.preset == widget.style.preset) shown = widget.style;
      return;
    }
    if (MediaQuery.disableAnimationsOf(context) ||
        shown.preset == widget.style.preset) {
      shown = widget.style;
      return;
    }
    // A new tap during the rising wave simply changes the pending choice.
    if (!tide.isAnimating || tide.value >= .43) tide.forward(from: 0);
  }

  @override
  void dispose() {
    tide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      foregroundPainter: _Tide(
        tide,
        widget.palette,
        widget.meadow || widget.style.look.id == 'bingbing',
      ),
      child: MountainWaveform(
        history: widget.history,
        palette: widget.palette,
        cat: widget.meadow || shown.look.id == 'bingbing',
        child: widget.builder(shown),
      ),
    ),
  );
}

class _Tide extends CustomPainter {
  _Tide(this.clock, this.palette, this.meadow) : super(repaint: clock);
  final bool meadow;
  final Animation<double> clock;
  final PaperPalette palette;
  double smooth(double x) {
    final t = x.clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = clock.value;
    if (t <= 0 || t >= 1) return;
    final brush = Paint();
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (var i = 0; i < 3; i++) {
      final path = Path()..moveTo(0, size.height);
      for (var j = 0; j <= 72; j++) {
        final x = j / 72;
        final rise = smooth((t - .105 * (1 - x) - .022 * i) / .307);
        final retreat = smooth((t - .432 - .10 * x - .018 * i) / .432);
        final phase = x * 6.4 + t * 7 + i * .92;
        final swell =
            .084 * math.sin(phase) + .027 * math.sin(phase * 1.83 + .6);
        final height = (1.11 - .16 * i + swell) * rise * (1 - retreat);
        path.lineTo(size.width * x, size.height * (1 - height));
      }
      path
        ..lineTo(size.width, size.height)
        ..close();
      brush.color = Color.lerp(
        palette.paper,
        meadow ? const Color(0xff86a852) : palette.accent,
        [.53, .27, 0.0][i],
      )!;
      canvas.drawPath(path, brush);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Tide old) =>
      old.clock != clock ||
      old.meadow != meadow ||
      old.palette.paper != palette.paper ||
      old.palette.accent != palette.accent;
}
