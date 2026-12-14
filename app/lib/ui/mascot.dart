import 'companion.dart';
import 'journal_ink.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/paper_theme.dart';
import '../ble/pendant_controller.dart';
import '../audio/clip_player.dart';
import '../audio/companion_voice.dart';
import '../search/local_search.dart';
import 'search_page.dart';
import 'friend_personality.dart';

part 'friend_chat.dart';

/// 搭档根据连接、语音和任务状态切换动作。
///   吊坠断开 → 睡觉；正在听 → 竖耳朵；正在整理 → 思考；刚记下一条 → 蹦起来（几秒后回去）；
///   刚连上或安静了好几分钟 → 伸一次懒腰；其他 → 待机。
class MascotFriend extends StatefulWidget {
  const MascotFriend({
    super.key,
    required this.controller,
    this.style,
    this.size = 132,
    this.completions = 0,
    this.onTap,
  });

  final PendantController controller;
  final FriendStyle? style;
  final double size;
  final int completions;
  final VoidCallback? onTap;

  @override
  State<MascotFriend> createState() => _MascotFriendState();
}

class _MascotFriendState extends State<MascotFriend> {
  static const _doneFor = Duration(milliseconds: 3200);
  static const _stretchFor = Duration(milliseconds: 2800);

  int? _lastFreshId;
  String? _lastLink;
  String? _oneShot; // done / stretch：只播一段
  String? _bubble;
  Timer? _bubbleTimer;
  int? _lastBatteryWarn;
  Timer? _oneShotTimer;
  Timer? _idleTimer;
  final _rnd = math.Random();

  PendantController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _lastFreshId = c.freshItemId;
    _lastLink = c.linkState;
    c.addListener(_changed);
    _scheduleIdleStretch();
  }

  @override
  void didUpdateWidget(MascotFriend oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style?.preset != widget.style?.preset &&
        widget.style != null &&
        _bubble == null &&
        !c.heard.busy) {
      _say('已切换到${widget.style!.name}', d: const Duration(milliseconds: 2100));
    }
    if (widget.completions != oldWidget.completions &&
        _base() == 'idle' &&
        _bubble == null) {
      _play('done', const Duration(milliseconds: 2400));
      _say(
        _remaining == 0 ? '全做完啦，歇一会儿吧！' : '又完成一件，击个掌！',
        d: const Duration(milliseconds: 2400),
      );
    }
  }

  int get _remaining =>
      c.items.where((i) => i.kind == 'task' && !i.doneNow()).length;
  String _prompt() => switch (c.activeTab) {
    'log' => '今天有什么新鲜事？',
    'memo' => '怕忘的事，交给我吧。',
    'cal' => '挑一天，翻翻旧日子。',
    'said' => '想找哪一句原话？',
    _ => _remaining > 0 ? '还有 $_remaining 件事，先做哪件？' : '今天想记点什么？',
  };

  void _play(String name, Duration d) {
    _oneShotTimer?.cancel();
    setState(() => _oneShot = name);
    _oneShotTimer = Timer(d, () {
      if (mounted) setState(() => _oneShot = null);
    });
  }

  void _say(String text, {Duration d = const Duration(milliseconds: 2600)}) {
    _bubbleTimer?.cancel();
    setState(() => _bubble = text);
    _bubbleTimer = Timer(d, () {
      if (mounted) setState(() => _bubble = null);
    });
  }

  String _itemBubble(int id) {
    for (final i in c.items) {
      if (i.id == id) {
        return const {
              'task': '任务记好啦！',
              'log': '今天又多了一条记录。',
              'memo': '放进备忘啦。',
              'pending': '先存着 +1',
            }[i.kind] ??
            '+1';
      }
    }
    return '+1';
  }

  void _scheduleIdleStretch() {
    _idleTimer?.cancel();
    // 安静 3～6 分钟伸一次懒腰
    _idleTimer = Timer(Duration(seconds: 180 + _rnd.nextInt(180)), () {
      if (!mounted) return;
      if (_oneShot == null && _base() == 'idle') _play('stretch', _stretchFor);
      _scheduleIdleStretch();
    });
  }

  void _changed() {
    if (!mounted) return;

    if (c.freshItemId != null && c.freshItemId != _lastFreshId) {
      _lastFreshId = c.freshItemId;
      _play('done', _doneFor);
      _say(_itemBubble(c.freshItemId!));
      _scheduleIdleStretch();
    } else if (c.linkState == 'connected' && _lastLink != 'connected') {
      _play('stretch', _stretchFor);
      _say(c.battery != null ? '连上啦 · ${c.battery}%' : '连上啦');
    } else if (c.linkState != 'connected' && _lastLink == 'connected') {
      _say('吊坠断开了', d: const Duration(seconds: 4));
    }
    final b = c.battery;
    if (b != null &&
        b <= 15 &&
        !c.batteryCharging &&
        (_lastBatteryWarn == null || b <= _lastBatteryWarn! - 5)) {
      _lastBatteryWarn = b;
      _say('电量 $b%，该充电了', d: const Duration(seconds: 4));
    }
    if (b != null && b > 20) _lastBatteryWarn = null;
    _lastLink = c.linkState;
    setState(() {});
  }

  String _base() {
    if (c.linkState != 'connected') return 'sleep';
    final h = c.heard;
    if (h.busy && !h.isDefault) {
      // 「整理中」= 已经听完在等大模型；否则是正在听（唤醒词 / 按住说话）
      return (c.llmBusy || h.text.contains('整理')) ? 'think' : 'listen';
    }
    if (c.llmBusy) return 'think';
    return 'idle';
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    _oneShotTimer?.cancel();
    _idleTimer?.cancel();
    _bubbleTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = _base();
    final name = _oneShot ?? base;
    final pal = PaperPalette.of(context);
    final message =
        _bubble ??
        switch (base) {
          'listen' => '我在听，慢慢说。',
          'think' => '等一下，我理一理…',
          'sleep' => '等吊坠连上，我就醒啦。',
          _ => _prompt(),
        };
    return LayoutBuilder(
      builder: (context, box) {
        final side = math.min(widget.size, box.maxWidth * .39);
        final now = DateTime.now();
        final weekday = '一二三四五六日'[now.weekday - 1];
        final showDate =
            box.maxWidth >= 360 &&
            MediaQuery.sizeOf(context).height >= 680 &&
            MediaQuery.textScalerOf(context).scale(14) <= 17;
        return Row(
          crossAxisAlignment: showDate
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (showDate)
                    Padding(
                      padding: const EdgeInsets.only(left: 6, bottom: 5),
                      child: Transform.rotate(
                        angle: widget.style?.preset == bingbingIndex
                            ? -.045
                            : 0,
                        child: TextButton(
                          style: TextButton.styleFrom(
                            backgroundColor: pal.card,
                            foregroundColor: pal.ink,
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          onPressed: () => c.setTab('cal'),
                          child: Text(
                            '${now.month} 月 ${now.day} 日　周$weekday',
                            style: pal.serifStyle(
                              size: 14,
                              weight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  AnimatedSwitcher(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 220),
                    switchInCurve: Curves.easeOutCubic,
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: ScaleTransition(
                        scale: Tween(begin: .94, end: 1.0).animate(anim),
                        alignment: Alignment.centerRight,
                        child: child,
                      ),
                    ),
                    child: _Bubble(
                      key: ValueKey(message),
                      onChat: () => _chat(
                        context,
                        c,
                        widget.style ?? companion.value,
                        pal,
                      ),
                      text: message,
                      pal: pal,
                      style: widget.style,
                    ),
                  ),
                ],
              ),
            ),
            Semantics(
              button: true,
              label: '定制搭档',
              child: GestureDetector(
                onTap: widget.onTap,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Friend(size: side, pose: name, style: widget.style),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Bubble extends StatelessWidget {
  final FriendStyle? style;
  const _Bubble({
    super.key,
    this.style,
    required this.text,
    required this.pal,
    this.onChat,
  });
  final VoidCallback? onChat;
  final String text;
  final PaperPalette pal;
  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    button: onChat != null,
    onTapHint: onChat == null ? null : '和搭档聊两句',
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onChat,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: CustomPaint(
              painter: _Cloud(
                pal.card,
                style?.preset == bingbingIndex ? pal.ink : null,
              ),
              child: Container(
                width: double.infinity,
                padding: EdgeInsets.fromLTRB(
                  17,
                  21,
                  onChat == null ? 20 : 30,
                  16,
                ),
                child: Text(
                  text,
                  style: pal.serifStyle(
                    size: 15,
                    weight: FontWeight.w700,
                    height: 1.4,
                  ),
                ),
              ),
            ),
          ),
          if (onChat != null)
            Positioned(
              right: 10,
              top: 13,
              bottom: 0,
              child: Icon(
                Icons.chevron_right_rounded,
                color: pal.muted,
                size: 17,
              ),
            ),
          Positioned(
            left: 13,
            top: 0,
            child: Transform.rotate(
              angle: -.055,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: const Color(0xffffce69),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 4,
                  ),
                  child: ValueListenableBuilder(
                    valueListenable: companion,
                    builder: (context, current, _) => ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * .29,
                      ),
                      child: Text(
                        (style ?? current).name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xff533918),
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Cloud extends CustomPainter {
  const _Cloud(this.color, this.outline);
  final Color? outline;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width - 10, h = size.height;
    final p = Path()
      ..moveTo(26, 1)
      ..quadraticBezierTo(w * .6, -2, w - 23, 1)
      ..quadraticBezierTo(w, 2, w, h * .5)
      ..quadraticBezierTo(w, h * .6, w + 10, h * .69)
      ..quadraticBezierTo(w + 11, h * .74, w - 3, h * .74)
      ..quadraticBezierTo(w - 8, h, w - 28, h)
      ..quadraticBezierTo(w * .5, h + 2, 23, h)
      ..quadraticBezierTo(0, h, 0, h * .5)
      ..quadraticBezierTo(0, 2, 26, 1)
      ..close();
    canvas.drawPath(p, Paint()..color = color);
    if (outline != null) {
      JournalInk.bubble.draw(canvas, size, p, outline!);
    }
  }

  @override
  bool shouldRepaint(_Cloud old) =>
      old.color != color || old.outline != outline;
}
