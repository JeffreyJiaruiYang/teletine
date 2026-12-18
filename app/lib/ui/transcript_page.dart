import 'package:flutter/material.dart';

import '../ble/pendant_controller.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';

/// 原始转写（从「回顾」进来）：默认藏在二级页面，带「省流版」「只看自己」两个开关。
class TranscriptPage extends StatefulWidget {
  const TranscriptPage({super.key, required this.controller});

  final PendantController controller;

  @override
  State<TranscriptPage> createState() => _TranscriptPageState();
}

class _TranscriptPageState extends State<TranscriptPage> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  static bool _meaningful(TranscriptLine t) {
    if (t.dropReason != null && t.dropReason!.isNotEmpty) return false;
    return t.text.replaceAll(RegExp(r'[\s，。！？、,.!?…~嗯啊哦呃额哈呀吧呢嘛唉诶欸]'), '').length >= 3;
  }

  Widget _toggle(String label, bool on, PaperPalette pal, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? pal.accentSoft : pal.card,
            border: Border.all(color: on ? pal.accent : pal.line),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text(label, style: pal.serifStyle(size: 13, color: on ? pal.accent : pal.muted)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final c = widget.controller;
    final lite = c.settings.trLite;
    final spk = c.settings.trSpeaker;
    final shown = c.transcripts
        .where((t) {
          if (lite && !_meaningful(t)) return false;
          if (spk == 'me') return t.me && t.dropReason == null;
          if (spk == 'others') return !t.me && t.dropReason == null;
          return true;
        })
        .toList()
        .reversed
        .toList();

    return Scaffold(
      backgroundColor: pal.paper,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
              child: GestureDetector(
                onTap: () => Navigator.pop(context),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text('‹ 回顾', style: pal.serifStyle(size: 14.5, color: pal.accent)),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
              child: Text('原始转写', style: pal.headStyle(size: 26)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
              child: Row(children: [
                _toggle('省流版', lite, pal, () => c.updateSettings(c.settings.copyWith(trLite: !lite))),
                const SizedBox(width: 6),
                for (final opt in const [('all', '全部'), ('me', '自己'), ('others', '别人')]) ...[
                  _toggle(opt.$2, spk == opt.$1, pal,
                      () => c.updateSettings(c.settings.copyWith(trSpeaker: opt.$1))),
                  const SizedBox(width: 5),
                ],
                const Spacer(),
                Text('${shown.length}/${c.transcripts.length}', style: pal.typeStyle(size: 11.5)),
              ]),
            ),
            Expanded(
              child: shown.isEmpty
                  ? Center(child: Text('还没有转写', style: pal.serifStyle(size: 14, color: pal.muted)))
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
                      itemCount: shown.length,
                      itemBuilder: (_, k) {
                        final t = shown[k];
                        final other = !t.me || t.dropReason != null;
                        final why = t.dropReason != null
                            ? '⊘ ${t.dropReason}'
                            : t.ptt
                                ? '◉ 按键'
                                : t.wake
                                    ? '★ 指令'
                                    : (t.me ? '' : '不是你');
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 52,
                                child: Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Text(t.time.length >= 5 ? t.time.substring(0, 5) : t.time, style: pal.typeStyle(size: 11.5)),
                                ),
                              ),
                              Expanded(
                                child: Text.rich(TextSpan(
                                  style: pal.serifStyle(size: 14.5, color: other ? pal.muted : pal.ink),
                                  children: [
                                    TextSpan(text: t.text),
                                    if (why.isNotEmpty) TextSpan(text: '  $why', style: pal.typeStyle(size: 10.5)),
                                  ],
                                )),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
