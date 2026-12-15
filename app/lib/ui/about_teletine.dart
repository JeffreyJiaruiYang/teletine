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
            const SizedBox(height: 28),
            const _Credits(),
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

/// 开源致谢：Teletine 基于、使用的全部项目、模型与素材。
/// 完整许可文本见「查看全部许可全文」和仓库里的 THIRD_PARTY_NOTICES.md。
typedef _Credit = (String name, String by, String use, String license, String link);

const _creditGroups = <(String, List<_Credit>)>[
  ('我们基于的项目', [
    ('Omi', 'Based Hardware', '吊坠固件的基础架构', 'MIT', 'github.com/BasedHardware/omi'),
    ('Yuyin', 'Mingyang', '蓝牙加密、单主人绑定与软件解绑', 'MIT', 'github.com/leemingynng-create/yuyin'),
  ]),
  ('离线 AI 模型', [
    ('SenseVoiceSmall', 'FunASR / FunAudioLLM（阿里巴巴）', '离线语音转写（官方权重，经 sherpa-onnx 转为 int8）',
        'FunASR Model License v1.1', 'github.com/FunAudioLLM/SenseVoice'),
    ('Silero VAD', 'Silero Team', '检测是否有人说话', 'MIT', 'github.com/snakers4/silero-vad'),
    ('ERes2Net / CAM++', '3D-Speaker（阿里巴巴达摩院）', '声纹识别', 'Apache-2.0', 'github.com/modelscope/3D-Speaker'),
    ('Pyannote segmentation-3.0', 'CNRS / pyannote', '区分不同说话人', 'MIT', 'huggingface.co/pyannote/segmentation-3.0'),
    ('GTCRN', 'Xiaobin Rong', '回放降噪', 'MIT', 'github.com/Xiaobin-Rong/gtcrn'),
    ('CED-Tiny', '小米', '声音事件识别（猫叫、笑声……）', 'Apache-2.0', 'huggingface.co/mispeech/ced-tiny'),
    ('Gemini Nano（ML Kit GenAI）', 'Google', '手机端 AI Core 整理（可选）', 'Google 服务条款', 'developers.google.com/ml-kit/genai'),
  ]),
  ('软件与框架', [
    ('sherpa-onnx', 'k2-fsa', '离线语音推理与模型转换', 'Apache-2.0', 'github.com/k2-fsa/sherpa-onnx'),
    ('Flutter', 'Google', 'App 框架', 'BSD-3-Clause', 'flutter.dev'),
    ('Opus', 'Xiph.Org 等', '音频编解码', 'BSD-3-Clause', 'opus-codec.org'),
    ('Zephyr RTOS', 'Zephyr Project', '固件操作系统', 'Apache-2.0', 'zephyrproject.org'),
    ('nRF Connect SDK', 'Nordic Semiconductor', '蓝牙与芯片支持', 'Nordic 5-Clause', 'nordicsemi.com'),
    ('Battery driver', 'Marcus Alexander Tjomsaas', '电池电量读取', 'Apache-2.0', '固件源码中保留原作者版权声明'),
  ]),
  ('素材', [
    ('Blobmoji', 'Google', '声音与情绪小图标', 'Apache-2.0', 'Google Noto Emoji（Blobmoji 设计）'),
    ('Courier Prime · IM Fell English · Libre Caslon Text', 'Google Fonts', '字体', 'SIL OFL 1.1', 'fonts.google.com'),
  ]),
];

class _Credits extends StatelessWidget {
  const _Credits();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final small = TextStyle(color: colors.onSurfaceVariant, fontSize: 12, height: 1.4);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('开源致谢', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text('Teletine 站在这些项目的肩膀上。谢谢它们的作者。', style: small),
        for (final (title, items) in _creditGroups) ...[
          const SizedBox(height: 16),
          Text(title, style: TextStyle(color: colors.primary, fontWeight: FontWeight.w700, fontSize: 13)),
          for (final (name, by, use, license, link) in items)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('$name · $license', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                  Text('$by — $use', style: small),
                  SelectableText(link, style: small.copyWith(color: colors.primary)),
                ],
              ),
            ),
        ],
        const SizedBox(height: 20),
        OutlinedButton(
          onPressed: () => showLicensePage(
            context: context,
            applicationName: 'Teletine',
            applicationLegalese: '模型与第三方组件的许可见各自项目；FunASR 模型许可全文已随 App 附带。',
          ),
          child: const Text('查看全部许可全文'),
        ),
      ],
    );
  }
}
