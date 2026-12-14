import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/paper_theme.dart';
import 'waveform_painter.dart';

part 'companion_tide.dart';
part 'search_friend.dart';
part 'about_teletine.dart';

/// Preset indexes are persisted. Keep the original four in order.
class CompanionPreset {
  const CompanionPreset(this.id, this.name, this.skin, this.shirt);
  final String id, name;
  final Color skin, shirt;
}

const companionPresets = [
  CompanionPreset('wheat', '小麦', Color(0xffffbb28), Color(0xff195557)),
  CompanionPreset('taro', '芋圆', Color(0xffb3a0ff), Color(0xff195557)),
  CompanionPreset('blueberry', '蓝莓', Color(0xff80caff), Color(0xff2d436d)),
  CompanionPreset('bun', '小面包', Color(0xfff47d5b), Color(0xff383351)),
  CompanionPreset('bingbing', '饼饼', Color(0xffffae24), Color(0xff805028)),
];

const _key = 'teletine.friend.v2';
const _oldKey = 'teletine.friend.v1';
final bingbingIndex = companionPresets.indexWhere((p) => p.id == 'bingbing');
final companion = ValueNotifier(const FriendStyle());

class FriendStyle {
  const FriendStyle({this.preset = 0, this.name = '小麦'});
  final int preset;
  final String name;

  CompanionPreset get look =>
      companionPresets[preset.clamp(0, companionPresets.length - 1)];

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getStringList(_key);
    if (v != null && v.length == 2) {
      final index = int.tryParse(v[0]) ?? 0;
      final valid = index >= 0 && index < companionPresets.length ? index : 0;
      // The earlier preview exposed the cat to everyone. Preserve active cats.

      companion.value = FriendStyle(
        preset: valid,
        name: v[1].trim().isEmpty ? companionPresets[valid].name : v[1],
      );
      return;
    }
    // 旧版「捏形象」存的数据：只保留名字
    final old = prefs.getStringList(_oldKey);
    companion.value = old != null && old.length == 5 && old[4].trim().isNotEmpty
        ? FriendStyle(name: old[4])
        : const FriendStyle();
  }

  Future<bool> save({bool publish = true}) async {
    if (preset == bingbingIndex && companion.value.preset != bingbingIndex)
      return false;
    return _persist(publish: publish);
  }

  Future<bool> _persist({bool publish = true}) async {
    final ok = await (await SharedPreferences.getInstance()).setStringList(
      _key,
      ['$preset', name],
    );
    if (ok && publish) companion.value = this;
    return ok;
  }
}

/// 搭档本体。pose：idle / listen / think / done / sleep / stretch。
class Friend extends StatefulWidget {
  const Friend({super.key, this.pose = 'idle', this.size = 130, this.style});
  final String pose;
  final double size;
  final FriendStyle? style;
  @override
  State<Friend> createState() => _FriendState();
}

class _FriendState extends State<Friend> with SingleTickerProviderStateMixin {
  // 一个循环 4.8 秒：里面有两次呼吸起伏、一次眨眼
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 4800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock.stop();
      _clock.value = 0;
    } else if (!_clock.isAnimating) {
      _clock.repeat();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: companion,
    builder: (context, current, _) {
      final style = widget.style ?? current;
      final look = style.look;
      return Semantics(
        label:
            '${style.name} · ${const {'idle': '等待', 'done': '庆祝', 'think': '思考', 'listen': '倾听', 'sleep': '休息', 'stretch': '伸懒腰', 'search': '寻找线索'}[widget.pose] ?? ''}',
        child: RepaintBoundary(
          child: SizedBox.square(
            dimension: widget.size,
            child: AnimatedBuilder(
              animation: _clock,
              builder: (context, _) =>
                  _frame(look, widget.pose, _clock.value, widget.size),
            ),
          ),
        ),
      );
    },
  );

  Widget _frame(CompanionPreset look, String pose, double v, double size) {
    if (pose == 'search') {
      final cat = look.id == 'bingbing';
      return _searchFriend(
        look,
        v,
        Theme.brightnessOf(context) == Brightness.dark,
        cat ? const _ThinkingCat() : _frame(look, 'idle', v, size),
      );
    }
    if (look.id == 'bingbing') {
      return Image.asset(
        'assets/images/cat/$pose.webp',
        gaplessPlayback: true,
        width: size,
        height: size,
        excludeFromSemantics: true,
      );
    }
    final t = v * math.pi * 4; // 两次起伏
    final blinkNow = v > 0.80 && v < 0.83;
    final closed = pose == 'sleep' || blinkNow;
    double dy = math.sin(t) * size * 0.012, angle = 0, sx = 1, sy = 1;
    switch (pose) {
      case 'listen':
        angle = -0.10 + math.sin(t) * 0.015; // 往左歪头，朝着气泡那边听
        break;
      case 'think':
        angle = math.sin(t * 0.5) * 0.07;
        break;
      case 'done':
        final hop = math.pow(math.max(0.0, math.sin(t * 2)), 2).toDouble();
        dy = -hop * size * 0.10;
        sy = 1 + hop * 0.04;
        sx = 1 - hop * 0.03;
        break;
      case 'sleep':
        dy = 0;
        sy = 1 + math.sin(t * 0.5) * 0.015;
        break;
      case 'stretch':
        final s = math.max(0.0, math.sin(t * 0.5));
        sx = 1 + s * 0.08;
        sy = 1 - s * 0.06;
        break;
    }
    final svg = SvgPicture.asset(
      'assets/companions/${look.id}${closed ? '_blink' : ''}.svg',
      width: size,
      height: size,
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: Transform.translate(
            offset: Offset(0, dy),
            child: Transform(
              alignment: const Alignment(0, 0.8), // 以脚下为轴
              transform: Matrix4.identity()
                ..rotateZ(angle)
                ..scale(sx, sy),
              child: svg,
            ),
          ),
        ),
        Positioned.fill(
          child: CustomPaint(painter: _Extras(pose, v, look.shirt)),
        ),
      ],
    );
  }
}

/// 动作的小装饰：听 → 耳边的声波；想 → 问号；庆祝 → 星星；睡觉 → z。
class _Extras extends CustomPainter {
  _Extras(this.pose, this.v, this.shirt);
  final String pose;
  final double v;
  final Color shirt;
  static const ink = Color(0xff212331);

  @override
  void paint(Canvas c, Size size) {
    final u = size.width / 160; // 定稿 SVG 是 160 × 160
    final p = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 3.2 * u;
    final t = v * math.pi * 4;
    switch (pose) {
      case 'listen':
        for (var i = 0; i < 2; i++) {
          final r = (10 + i * 7 + math.sin(t) * 1.5) * u;
          c.drawArc(
            Rect.fromCircle(center: Offset(26 * u, 66 * u), radius: r),
            math.pi * 0.75,
            math.pi * 0.5,
            false,
            p,
          );
        }
        break;
      case 'think':
        _text(c, '?', Offset(122 * u, 18 * u + math.sin(t) * 2 * u), 26 * u);
        break;
      case 'done':
        final a = math.max(0.0, math.sin(t * 2));
        p.color = const Color(0xffffbb28);
        p.strokeWidth = 3.4 * u;
        for (final o in [
          Offset(22 * u, 34 * u),
          Offset(138 * u, 30 * u),
          Offset(132 * u, 92 * u),
        ]) {
          final r = (4 + a * 4) * u;
          c.drawLine(o - Offset(r, 0), o + Offset(r, 0), p);
          c.drawLine(o - Offset(0, r), o + Offset(0, r), p);
        }
        break;
      case 'sleep':
        for (var i = 0; i < 2; i++) {
          final k = (v * 2 + i * 0.5) % 1.0;
          final paint = TextStyle(
            color: ink.withValues(alpha: 1 - k),
            fontSize: (12 + i * 5) * u,
            fontWeight: FontWeight.w900,
          );
          final tp = TextPainter(
            text: TextSpan(text: 'z', style: paint),
            textDirection: TextDirection.ltr,
          )..layout();
          tp.paint(c, Offset((118 + i * 12) * u, (40 - k * 22 - i * 10) * u));
        }
        break;
    }
  }

  void _text(Canvas c, String s, Offset o, double size) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
          color: ink,
          fontSize: size,
          fontWeight: FontWeight.w900,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, o);
  }

  @override
  bool shouldRepaint(_Extras old) => old.pose != pose || old.v != v;
}

Future<void> editFriend(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => const _Studio(),
);

/// 预览主题与搭档，确认后才切换。
class _Studio extends StatefulWidget {
  const _Studio();
  @override
  State<_Studio> createState() => _StudioState();
}

class _StudioState extends State<_Studio> {
  final initial = companion.value;
  late int preset = initial.preset;
  late final name = TextEditingController(text: initial.name);
  bool saving = false;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  FriendStyle get draft => FriendStyle(
    preset: preset,
    name: name.text.trim().isEmpty
        ? companionPresets[preset].name
        : name.text.trim(),
  );

  void _pick(int i) {
    setState(() {
      // 名字还是默认的（没改过）就跟着换成新搭档的名字
      final cur = name.text.trim();
      if (cur.isEmpty || companionPresets.any((p) => p.name == cur)) {
        name.text = companionPresets[i].name;
      }
      preset = i;
    });
  }

  @override
  Widget build(BuildContext context) {
    final choices = companionPresets.indexed
        .where((entry) => entry.$1 != bingbingIndex)
        .toList();
    final scheme = PaperPalette.scheme(
      Theme.of(context).brightness,
      draft.look.id,
    );
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          18,
          0,
          18,
          18 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('我的搭档', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(28),
              child: CompanionScene(
                style: draft,
                palette: PaperPalette.fromScheme(scheme),
                history: const [],
                builder: (style) => Center(
                  child: Friend(style: style, size: 152, pose: 'idle'),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '配色跟随搭档 · ${const ['青麦绿', '香芋紫', '雾霭蓝', '杏桃橙', '奶油黄'][preset]}',
              textAlign: TextAlign.center,
            ),
            if (initial.preset == bingbingIndex)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('换走饼饼后，要回到彩蛋里才能再遇见她。', textAlign: TextAlign.center),
              ),
            const SizedBox(height: 14),
            Row(
              children: [
                for (final (i, p) in choices)
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: i == choices.last.$1 ? 0 : 8,
                      ),
                      child: Semantics(
                        selected: preset == i,
                        button: true,
                        label: p.name,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: saving ? null : () => _pick(i),
                          child: Container(
                            padding: const EdgeInsets.only(bottom: 8),
                            decoration: BoxDecoration(
                              color: preset == i
                                  ? scheme.primaryContainer
                                  : scheme.surfaceContainerHighest,
                              border: Border.all(
                                color: preset == i
                                    ? scheme.primary
                                    : Colors.transparent,
                                width: 2,
                              ),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Column(
                              children: [
                                AspectRatio(
                                  aspectRatio: 1,
                                  child: p.id == 'bingbing'
                                      ? Image.asset(
                                          'assets/images/cat/idle.webp',
                                        )
                                      : SvgPicture.asset(
                                          'assets/companions/${p.id}.svg',
                                        ),
                                ),
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    p.name,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: name,
              enabled: !saving,
              maxLength: 6,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: '名字',
                filled: true,
                border: OutlineInputBorder(
                  borderSide: BorderSide.none,
                  borderRadius: BorderRadius.all(Radius.circular(20)),
                ),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
              onPressed: saving
                  ? null
                  : () async {
                      setState(() => saving = true);
                      final chosen = draft;
                      final route = ModalRoute.of(context);
                      var ok = false;
                      try {
                        ok = await chosen.save(publish: false);
                      } catch (_) {
                        ok = false;
                      }
                      if (ok) {
                        if (context.mounted) Navigator.pop(context);
                        await route?.completed;
                        companion.value = chosen;
                      } else if (context.mounted) {
                        setState(() => saving = false);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('保存失败，请再试一次')),
                        );
                      }
                    },
              child: const Text('就它了'),
            ),
          ],
        ),
      ),
    );
  }
}
