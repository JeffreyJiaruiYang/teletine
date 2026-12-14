part of 'companion.dart';

class AboutTeletine extends StatefulWidget {
  const AboutTeletine({super.key});

  @override
  State<AboutTeletine> createState() => _AboutTeletineState();
}

class _AboutTeletineState extends State<AboutTeletine> {
  int taps = 0;
  bool busy = false;
  bool get found => taps == 5;

  void _failed() {
    if (!mounted) return;
    setState(() => busy = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('保存失败，请再试一次')));
  }

  void _tap() {
    if (!busy && !found) setState(() => taps++);
  }

  Future<void> _choose() async {
    if (busy) return;
    setState(() => busy = true);
    final current = companion.value;
    final custom = !companionPresets.any((p) => p.name == current.name);
    final cat = FriendStyle(
      preset: bingbingIndex,
      name: custom ? current.name : '饼饼',
    );
    try {
      if (!found || !await cat._persist()) return _failed();
    } catch (_) {
      return _failed();
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 280);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 0, 22, 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '关于 Teletine',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const CloseButton(),
              ],
            ),
            const SizedBox(height: 12),
            Center(
              child: Semantics(
                button: true,
                label: 'Teletine 标志',
                child: InkWell(
                  key: const Key('teletine-logo'),
                  onTap: _tap,
                  borderRadius: BorderRadius.circular(30),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.graphic_eq_rounded,
                          size: 38,
                          color: colors.primary,
                        ),
                        const SizedBox(width: 6),
                        const Text(
                          'Teletine',
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const Text('说过的小事，慢慢记得。', textAlign: TextAlign.center),
            SizedBox(
              height: 76,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  for (int i = 0; i < 4; i++)
                    Align(
                      alignment: Alignment(
                        -.75 + i * .37,
                        i.isEven ? .28 : -.13,
                      ),
                      child: AnimatedScale(
                        scale: taps > i ? 1 : 0,
                        curve: Curves.easeOutBack,
                        duration: duration,
                        child: Transform.rotate(
                          angle: i.isEven ? 1.05 : 1.45,
                          child: Icon(
                            Icons.pets_rounded,
                            size: 21,
                            color: colors.primary,
                          ),
                        ),
                      ),
                    ),
                  if (taps == 4)
                    Align(
                      alignment: Alignment.centerRight,
                      child: ClipRect(
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(begin: 1, end: 0),
                          duration: duration,
                          curve: Curves.easeOut,
                          builder: (_, v, child) => Transform.translate(
                            offset: Offset(68 * v, 0),
                            child: child,
                          ),
                          child: Transform.rotate(
                            angle: -.24,
                            child: Image.asset(
                              'assets/images/cat/think.webp',
                              width: 76,
                              excludeFromSemantics: true,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (found)
              _discovery(context)
            else
              Text(
                '语音在手机上转写，整理时只发送文字。',
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
              ),
          ],
        ),
      ),
    );
  }

  Widget _discovery(BuildContext context) {
    final active = companion.value.preset == bingbingIndex;
    final pal = PaperPalette.fromSeed(Theme.of(context).brightness, 'bingbing');
    return Material(
      color: pal.paper,
      borderRadius: BorderRadius.circular(26),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          CompanionScene(
            meadow: true,
            style: companion.value,
            palette: pal,
            history: const [],
            builder: (style) => Center(
              child: Image.asset(
                'assets/images/cat/${style.preset == bingbingIndex ? 'done' : 'idle'}.webp',
                width: 124,
                height: 124,
                excludeFromSemantics: true,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    active ? '饼饼留下来啦！' : '你发现了饼饼！',
                    textAlign: TextAlign.center,
                    style: pal.headStyle(size: 21),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  active
                      ? '换回小人后，还可以来这里找她。'
                      : '她是 Teletine 最初的搭档。\n大部分时间都在睡觉，偶尔也会认真听你说话。',
                  textAlign: TextAlign.center,
                  style: pal.serifStyle(),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xffffbf4b),
                    foregroundColor: const Color(0xff402c17),
                    minimumSize: const Size(0, 48),
                  ),
                  onPressed: busy
                      ? null
                      : active
                      ? () => Navigator.pop(context)
                      : _choose,
                  child: Text(active ? '好' : '让她留下来'),
                ),
                if (!active)
                  TextButton(
                    onPressed: busy ? null : () => Navigator.pop(context),
                    child: Text('下次再见', style: TextStyle(color: pal.muted)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
