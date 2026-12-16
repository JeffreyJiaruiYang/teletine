import 'package:flutter/material.dart';

import '../ble/pendant_controller.dart';
import '../theme/paper_theme.dart';
import 'common.dart';

/// 一步声纹录入：在哪个位置、念哪段文字、录几秒。
class EnrollStep {
  const EnrollStep({
    required this.title,
    required this.how,
    required this.passage,
    required this.seconds,
    required this.required,
  });

  final String title;
  final String how;
  final String passage;
  final int seconds;
  final bool required;
}

/// 三段参考文字都是自己写的日常句子，照顾到四个声调、平翘舌（z c s / zh ch sh）、
/// n 和 l、前后鼻音、r 和 ü。念的内容不影响识别，主要是让人连续出声、不卡壳。
const kEnrollSteps = [
  EnrollStep(
    title: '挂在胸前',
    how: '像平时一样把饼干挂在胸前，用正常音量念。',
    passage: '今天早上我出门买早餐，路过菜市场，看见阿姨在卖新鲜的蔬菜和水果。'
        '我挑了三根黄瓜、两斤西红柿，又买了一盒牛奶，顺手带了一束花，准备回家插在窗台上。',
    seconds: 15,
    required: true,
  ),
  EnrollStep(
    title: '拿在手里',
    how: '把饼干拿在手里把玩，离嘴巴一臂左右，正常说话。',
    passage: '周末和朋友去公园散步，湖边有人钓鱼，草地上有小孩追着风筝跑。'
        '我们聊起最近读的书，又约好下个月一起去爬山看日出。',
    seconds: 12,
    required: false,
  ),
  EnrollStep(
    title: '放远一点',
    how: '把饼干放在桌上或稍远的地方，用平时聊天的音量念。',
    passage: '下雨天我喜欢泡一壶热茶，坐在沙发上听音乐。窗外的雨声很轻，'
        '楼下偶尔传来自行车的铃声，整个下午都安安静静的。',
    seconds: 12,
    required: false,
  ),
];

/// 声纹录入页（二级页面）：胸前必录，另外两步可选；每步给一段参考文字照着念。
class VoiceEnrollPage extends StatefulWidget {
  const VoiceEnrollPage({super.key, required this.controller});

  final PendantController controller;

  @override
  State<VoiceEnrollPage> createState() => _VoiceEnrollPageState();
}

class _VoiceEnrollPageState extends State<VoiceEnrollPage> {
  int? _active;
  final Map<int, ({bool ok, String text})> _results = {};

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final c = widget.controller;
    final i = _active;
    if (i != null && !c.enrollingVoice && c.lastEnrollOk != null) {
      _results[i] = (
        ok: c.lastEnrollOk!,
        text: c.lastEnrollOk!
            ? '已录好${c.lastEnrollSpeechSecs != null ? ' · 有效人声 ${c.lastEnrollSpeechSecs!.toStringAsFixed(1)} 秒' : ''}'
            : (c.enrollStatusText ?? '录入失败，再试一次'),
      );
      _active = null;
    }
    if (mounted) setState(() {});
  }

  void _start(int i) {
    final c = widget.controller;
    final step = kEnrollSteps[i];
    // 第一步（胸前）从头录：清掉旧声纹；其他两步是在它基础上追加
    c.startVoiceEnroll(append: !step.required, seconds: step.seconds);
    setState(() {
      _results.remove(i);
      _active = c.enrollingVoice ? i : null;
      if (!c.enrollingVoice) {
        _results[i] = (ok: false, text: c.enrollStatusText ?? '没能开始录音');
      }
    });
  }

  Future<void> _clear(PaperPalette pal) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清除声纹？'),
        content: const Text('清除后所有声音都会算成你说的，直到重新录入。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('清除')),
        ],
      ),
    );
    if (ok == true) {
      widget.controller.clearVoiceprint();
      setState(_results.clear);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final c = widget.controller;
    final enrolled = c.voiceEnrolled && !c.voiceprintMismatch;
    final String status;
    if (!c.speakerModelAvailable) {
      status = '还没有声纹模型，先在设置里下载离线模型。';
    } else if (c.voiceprintMismatch) {
      status = '声纹模型升级过（${c.speakerModelLabel}），需要重新录胸前这一步。';
    } else if (enrolled) {
      status = '已录入 · ${c.voiceSampleCount} 个样本 · ${c.speakerModelLabel}';
    } else {
      status = '还没录入。没有声纹时，所有声音都会算成你说的。';
    }

    return Scaffold(
      backgroundColor: pal.paper,
      appBar: AppBar(
        backgroundColor: pal.paper,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        foregroundColor: pal.ink,
        title: Text('声纹', style: pal.headStyle(size: 20)),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: [
            Text(status, style: pal.serifStyle(size: 13.5, color: enrolled ? pal.muted : pal.accent)),
            const SizedBox(height: 4),
            Text(
              '胸前这一步必录。拿在手里、放远一点是可选的，录了以后这些情况下也更容易认出是你。',
              style: pal.typeStyle(size: 11.5, color: pal.muted),
            ),
            if (!c.settings.voiceCheckEnabled) ...[
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: false,
                onChanged: (v) => c.updateSettings(c.settings.copyWith(voiceCheckEnabled: v)),
                title: Text('用声纹区分我和别人', style: pal.serifStyle(size: 14)),
                subtitle: Text('现在是关闭的：谁说话都算你。', style: pal.typeStyle(size: 11)),
              ),
            ],
            for (var i = 0; i < kEnrollSteps.length; i++) ...[
              const SizedBox(height: 14),
              _stepCard(i, c, pal, enrolled),
            ],
            if (c.voiceEnrolled) ...[
              const SizedBox(height: 22),
              Center(
                child: TextButton(
                  onPressed: c.enrollingVoice ? null : () => _clear(pal),
                  child: Text('清除声纹', style: pal.serifStyle(size: 13, color: pal.muted)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _stepCard(int i, PendantController c, PaperPalette pal, bool enrolled) {
    final step = kEnrollSteps[i];
    final running = _active == i && c.enrollingVoice;
    final result = _results[i];
    final locked = !step.required && !enrolled;
    final canStart = !c.enrollingVoice && !locked && c.speakerModelAvailable;
    final String label;
    if (step.required) {
      label = enrolled ? '重新录（会清掉旧声纹）' : '开始录 ${step.seconds} 秒';
    } else {
      label = result?.ok == true ? '再录一次' : '开始录 ${step.seconds} 秒';
    }

    return Opacity(
      opacity: locked ? 0.5 : 1,
      child: PaperCard(
        pal: pal,
        highlight: running,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('${i + 1}. ${step.title}', style: pal.serifStyle(size: 16, weight: FontWeight.w600)),
                const SizedBox(width: 8),
                Text(step.required ? '必录' : '可选',
                    style: pal.typeStyle(size: 11, color: step.required ? pal.accent : pal.muted)),
                const Spacer(),
                if (result != null)
                  Icon(result.ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                      size: 18, color: result.ok ? pal.ink : pal.accent),
              ],
            ),
            const SizedBox(height: 4),
            Text(locked ? '先录完胸前这一步。' : step.how, style: pal.typeStyle(size: 11.5, color: pal.muted)),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: pal.paper,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: running ? pal.accent : pal.line),
              ),
              child: Text(step.passage, style: pal.serifStyle(size: 15, height: 1.7)),
            ),
            const SizedBox(height: 10),
            if (running)
              Text(
                c.enrollCountdown > 0 ? '正在录音，照着上面念… ${c.enrollCountdown} 秒' : '正在计算声纹…',
                style: pal.serifStyle(size: 13, color: pal.accent),
              )
            else ...[
              if (result != null) ...[
                Text(result.text, style: pal.typeStyle(size: 11.5, color: result.ok ? pal.muted : pal.accent)),
                const SizedBox(height: 8),
              ],
              HairlineButton(
                label: label,
                palette: pal,
                compact: true,
                filled: step.required && !enrolled,
                secondary: !step.required,
                onPressed: canStart ? () => _start(i) : null,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
