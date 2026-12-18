import '../dev_mode.dart';
import 'companion.dart';

import 'package:flutter/material.dart';

import '../audio/model_manager.dart';
import '../ble/pendant_controller.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';
import 'voice_enroll_page.dart';
import 'trash_page.dart';

/// Editorial paper-and-ink Settings Sheet:
/// - Bring-your-own OpenAI-compatible API (DeepSeek / Qwen / OpenAI / LM Studio)
/// - Offline Speech Model Manager (Silero VAD + SenseVoice-Small int8 + CAM++)
/// - Privacy-first toggles (passive capture, notifications, voiceprint gating)
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.controller,
    required this.palette,
    this.section,
  });

  final PendantController controller;
  final PaperPalette palette;

  /// null = 全部（旧版一页式）；models | organize | wake | data = 多级设置里的单个分区。
  final String? section;

  static const sectionTitles = {
    'models': '离线语音模型',
    'organize': '本机整理',
    'wake': '唤醒词与声纹',
    'data': '数据与重新开始',
  };

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _keyCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _wakeCtrl;
  late bool _passive;
  late bool _notify;
  late bool _voiceCheck;
  late double _speakerThr;

  bool _testing = false;
  String? _testResult;

  @override
  void initState() {
    super.initState();
    final s = widget.controller.settings;
    _urlCtrl = TextEditingController(text: s.apiBaseUrl);
    _keyCtrl = TextEditingController(text: s.apiKey);
    _modelCtrl = TextEditingController(text: s.apiModel);
    _wakeCtrl = TextEditingController(text: s.wakeWords);
    _passive = s.passiveEnabled;
    _notify = s.notifyEnabled;
    _voiceCheck = s.voiceCheckEnabled;
    _speakerThr = s.speakerThreshold;
    widget.controller.addListener(_onCtrl);
  }

  bool _show(String s) => widget.section == null || widget.section == s;

  void _onCtrl() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onCtrl);
    _urlCtrl.dispose();
    _keyCtrl.dispose();
    _modelCtrl.dispose();
    _wakeCtrl.dispose();
    super.dispose();
  }

  AppSettings _currentDraft() => widget.controller.settings.copyWith(
    apiBaseUrl: _urlCtrl.text.trim(),
    apiKey: _keyCtrl.text.trim(),
    apiModel: _modelCtrl.text.trim(),
    wakeWords: _wakeCtrl.text.trim().isEmpty
        ? kDefaultWakeWords
        : _wakeCtrl.text.trim(),
    passiveEnabled: _passive,
    notifyEnabled: _notify,
    voiceCheckEnabled: _voiceCheck,
    speakerThreshold: _speakerThr,
  );

  Future<void> _save() async {
    final draft = _currentDraft();
    if (!isSafeApiUrl(draft.apiBaseUrl)) {
      setState(() {
        _testResult = '✗ 公网 API 必须使用 https://（TLS 加密），仅本机/局域网允许 http://';
      });
      return;
    }
    await widget.controller.updateSettings(draft);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _testApi() async {
    final draft = _currentDraft();
    if (!isSafeApiUrl(draft.apiBaseUrl)) {
      setState(() {
        _testing = false;
        _testResult = '✗ 公网 API 必须使用 https://（TLS 加密），仅本机/局域网允许 http://';
      });
      return;
    }
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final ok = await widget.controller.organizer.testConnection(draft);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testResult = ok ? '✓ 连接成功' : '✗ 无法连上接口（请检查地址与 Key）';
    });
  }

  Future<void> _confirmResetData(PaperPalette pal) async {
    var clearSlides = false;
    var clearVoice = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('清空历史记录，重新开始？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '会清空全部任务、记录、备忘、历史转写、日历摘要与本地原声录音。\n\n已下载的离线模型、API 配置、唤醒词与搭档样式都会保留。',
                style: TextStyle(fontSize: 13.5, height: 1.45),
              ),
              const SizedBox(height: 12),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: clearSlides,
                onChanged: (v) => setDlg(() => clearSlides = v ?? false),
                title: const Text('同时清空推牌次数记录', style: TextStyle(fontSize: 13)),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: clearVoice,
                onChanged: (v) => setDlg(() => clearVoice = v ?? false),
                title: const Text('同时清除旧声纹（方便重新录入）', style: TextStyle(fontSize: 13)),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('确认清空', style: TextStyle(color: pal.accent, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    await widget.controller.resetAllRecords(
      clearSlides: clearSlides,
      clearVoiceprintToo: clearVoice,
    );
    if (!mounted) return;
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已清空全部历史记录，开启全新开始')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final c = widget.controller;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
      child: PaperGrainSurface(
        palette: pal,
        child: SafeArea(
          top: false,
          child: Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.88,
            ),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: pal.line, width: 1)),
            ),
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(18, 14, 18, 20 + bottomInset),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        SettingsSheet.sectionTitles[widget.section] ?? '设置',
                        style: pal.headStyle(size: 21),
                      ),
                      GestureDetector(
                        onTap: () => Navigator.pop(context),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Text('×', style: pal.typeStyle(size: 18)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '隐私原则：声音永不离开手机，发给大模型的只有转写文字。',
                    style: pal.typeStyle(
                      size: 11,
                      color: pal.accent,
                      letterSpacing: 0.2,
                    ),
                  ),

                  if (widget.section == null)
                  Material(
                    type: MaterialType.transparency,
                    child: Column(
                      children: [
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Friend(size: 52),
                          title: const Text('我的搭档'),
                          subtitle: ValueListenableBuilder(
                            valueListenable: companion,
                            builder: (_, style, _) =>
                                Text('${style.name} · 配色跟随搭档'),
                          ),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => editFriend(context),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const SizedBox(
                            width: 52,
                            child: Icon(Icons.info_outline_rounded),
                          ),
                          title: const Text('关于 Teletine'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: () => showModalBottomSheet<void>(
                            context: context,
                            isScrollControlled: true,
                            useSafeArea: true,
                            showDragHandle: true,
                            builder: (_) => const AboutTeletine(),
                          ),
                        ),
                        ValueListenableBuilder<bool>(
                          valueListenable: devMode,
                          builder: (context, on, _) => !on
                              ? const SizedBox.shrink()
                              : ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const SizedBox(
                                    width: 52,
                                    child: Icon(Icons.developer_mode_rounded),
                                  ),
                                  title: const Text('开发者模式已打开'),
                                  subtitle: const Text('电脑可以用 adb 导出本机数据，点这里关闭'),
                                  onTap: () async {
                                    final off = await showDialog<bool>(
                                      context: context,
                                      builder: (ctx) => AlertDialog(
                                        title: const Text('关闭开发者模式？'),
                                        content: const Text(devModeWarning),
                                        actions: [
                                          TextButton(
                                            onPressed: () => Navigator.pop(ctx, false),
                                            child: const Text('保持打开'),
                                          ),
                                          FilledButton(
                                            onPressed: () => Navigator.pop(ctx, true),
                                            child: const Text('关闭'),
                                          ),
                                        ],
                                      ),
                                    );
                                    if (off == true) await setDevMode(false);
                                  },
                                ),
                        ),
                      ],
                    ),
                  ),
                  // ---------------- Section 1: Offline Speech Models ----------------
                  if (_show('models')) ...[
                  _sectionTitle('01 · 手机本地离线语音模型（VAD + SenseVoice + 声纹）', pal),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: pal.paper.withValues(alpha: 0.65),
                      border: Border.all(color: pal.line),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.asrReady
                              ? '状态：已就绪 ✓（离线转写${c.speakerModelAvailable ? ' · ${c.speakerModelLabel}' : ''}${c.diarizationAvailable ? ' · 对话切割' : ''}）'
                              : networkEnabled ? '状态：未安装（约 274 MB，仅首次下载）' : '离线版请通过 USB 导入转写模型',
                          style: pal.typeStyle(
                            size: 11.5,
                            color: c.asrReady ? pal.ink : pal.muted,
                            letterSpacing: 0.2,
                          ),
                        ),
                        if (c.downloadingModels &&
                            c.downloadProgress != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _formatProgress(c.downloadProgress!),
                            style: pal.typeStyle(size: 11, color: pal.accent),
                          ),
                          const SizedBox(height: 6),
                          Container(
                            height: 4,
                            width: double.infinity,
                            color: pal.line,
                            child: FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: c.downloadProgress!.fraction ?? 0.15,
                              child: Container(color: pal.accent),
                            ),
                          ),
                        ],
                        if (c.modelError != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            c.modelError!,
                            style: pal.typeStyle(size: 11, color: pal.accent),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (networkEnabled) HairlineButton(
                              label: c.downloadingModels
                                  ? '下载中…'
                                  : (c.asrReady ? '补全 / 校验模型' : '一键下载离线模型'),
                              palette: pal,
                              filled: !c.asrReady,
                              compact: true,
                              onPressed: c.downloadingModels
                                  ? null
                                  : () => c.downloadOfflineModels(),
                            ),
                            HairlineButton(
                              label: '重新扫描本地目录',
                              palette: pal,
                              secondary: true,
                              compact: true,
                              onPressed: c.downloadingModels
                                  ? null
                                  : () => c.refreshModelsAndStartSpeech(),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '音频诊断：收包 ${c.audioPackets} · Opus 解码 ${c.opusDecodedFrames} 帧'
                          '${c.opusDecodeErrors > 0 ? ' (错 ${c.opusDecodeErrors})' : ''}'
                          ' · 音量 ${c.lastRms.toStringAsFixed(3)} · 转写 ${c.transcripts.length} 句'
                          '${c.opusLastError != null ? '\n解码异常：${c.opusLastError}' : ''}',
                          style: pal.typeStyle(
                            size: 10.5,
                            height: 1.4,
                            letterSpacing: 0.1,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '也可在电脑运行 app\\push_models.bat 直接免下载推送至：\n${c.modelsDirHint}',
                          style: pal.typeStyle(
                            size: 10,
                            height: 1.4,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ],
                    ),
                  ),
                  ],

                  // ---------------- Section 2: LLM Organizer API ----------------
                  if (_show('organize')) ...[
                  if (!networkEnabled) ...[
                    _sectionTitle('02 · 本机整理', pal),
                    _toggleRow(
                      title: '使用 AICore 整理记录',
                      sub: '离线版已禁用远程接口。关闭整理后仍可搜索，也可单独用 AICore 扩展搜索词。',
                      value: _urlCtrl.text.trim().toLowerCase() == 'aicore',
                      onChanged: (v) => setState(() {
                        _urlCtrl.text = v ? 'aicore' : '';
                        _testResult = null;
                      }),
                      pal: pal,
                    ),
                  ] else ...[
                  _sectionTitle(
                    '02 · 大模型整理接口（自带 API Key / 局域网 LM Studio）',
                    pal,
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: kLlmPresets
                        .map(
                          (preset) => GestureDetector(
                            onTap: () {
                              setState(() {
                                _urlCtrl.text = preset.baseUrl;
                                _modelCtrl.text = preset.model;
                                _testResult = null;
                              });
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: _urlCtrl.text.trim() == preset.baseUrl
                                    ? pal.accentSoft
                                    : pal.card,
                                border: Border.all(
                                  color: _urlCtrl.text.trim() == preset.baseUrl
                                      ? pal.accent
                                      : pal.line,
                                ),
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Text(
                                preset.name,
                                style: pal.typeStyle(
                                  size: 11.5,
                                  color: _urlCtrl.text.trim() == preset.baseUrl
                                      ? pal.ink
                                      : pal.muted,
                                ),
                              ),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                  const SizedBox(height: 10),
                  _fieldLabel('API Base URL', pal),
                  _textBox(_urlCtrl, 'https://api.deepseek.com/v1', pal),
                  const SizedBox(height: 8),
                  _fieldLabel('API Key（局域网 LM Studio 可留空）', pal),
                  _textBox(_keyCtrl, 'sk-...', pal, obscure: true),
                  const SizedBox(height: 8),
                  _fieldLabel('模型名称', pal),
                  _textBox(_modelCtrl, 'deepseek-chat / qwen-plus', pal),
                  ],
                  if (networkEnabled || _urlCtrl.text.trim().toLowerCase() == 'aicore') ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      HairlineButton(
                        label: _testing ? '测试中…' : '测试接口',
                        palette: pal,
                        secondary: true,
                        compact: true,
                        onPressed: _testing ? null : _testApi,
                      ),
                      if (c.pendingCount > 0) ...[
                        const SizedBox(width: 8),
                        HairlineButton(
                          label: '补整理待办 (${c.pendingCount})',
                          palette: pal,
                          compact: true,
                          onPressed: c.llmBusy ? null : () => c.flushPending(),
                        ),
                      ],
                      if (_testResult != null) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _testResult!,
                            style: pal.typeStyle(size: 11, color: pal.accent),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ],
                  ),

                  // ---------------- Section 3: Behavior Toggles ----------------
                  ],
                  ],
                  if (_show('wake')) ...[
                  _sectionTitle('03 · 唤醒词、声纹与提醒偏好', pal),
                  _fieldLabel('语音唤醒词（逗号分隔多个，默认「帮我记一下」）', pal),
                  _textBox(_wakeCtrl, '帮我记一下, 小鱼干', pal),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final preset in const [
                        '帮我记一下',
                        '小鱼干',
                        '小苏打',
                        '欧米欧米',
                      ])
                        GestureDetector(
                          onTap: () => setState(() => _wakeCtrl.text = preset),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: _wakeCtrl.text.trim() == preset
                                  ? pal.accentSoft
                                  : pal.card,
                              border: Border.all(
                                color: _wakeCtrl.text.trim() == preset
                                    ? pal.accent
                                    : pal.line,
                              ),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(
                              preset,
                              style: pal.typeStyle(
                                size: 11,
                                color: _wakeCtrl.text.trim() == preset
                                    ? pal.ink
                                    : pal.muted,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _toggleRow(
                    title: '日常自动记录',
                    sub: '除语音唤醒指令外，每分钟把你自言自语里值得记的事整理进日记',
                    value: _passive,
                    onChanged: (v) => setState(() => _passive = v),
                    pal: pal,
                  ),
                  _toggleRow(
                    title: '新条目与唤醒震动通知',
                    sub: '本地听到唤醒词立刻震动提醒，整理完后更新通知（手环可见）',
                    value: _notify,
                    onChanged: (v) => setState(() => _notify = v),
                    pal: pal,
                  ),
                  _toggleRow(
                    title: '声纹门控（录入后只认你）',
                    sub: '避免把旁人说话或视频声音误记为你的任务和日记',
                    value: _voiceCheck,
                    onChanged: (v) => setState(() => _voiceCheck = v),
                    pal: pal,
                  ),
                  if (_voiceCheck) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      decoration: BoxDecoration(
                        color: pal.paper.withValues(alpha: 0.65),
                        border: Border.all(color: pal.line),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                '声纹匹配门槛：${_speakerThr.toStringAsFixed(2)}',
                                style: pal.serifStyle(size: 13, weight: FontWeight.w600),
                              ),
                              const Spacer(),
                              Text(
                                _speakerThr <= 0.34
                                    ? '偏宽松'
                                    : (_speakerThr >= 0.44 ? '偏严格' : '推荐区间'),
                                style: pal.typeStyle(size: 11, color: pal.accent),
                              ),
                            ],
                          ),
                          Slider(
                            value: _speakerThr.clamp(0.24, 0.56),
                            min: 0.24,
                            max: 0.56,
                            divisions: 16,
                            activeColor: pal.accent,
                            inactiveColor: pal.line,
                            onChanged: (v) => setState(
                              () => _speakerThr = double.parse(v.toStringAsFixed(2)),
                            ),
                          ),
                          Text(
                            '经常把自己误判成「不是你」就往左调低（如 0.34）；偶尔混入旁人就往右调高。',
                            style: pal.typeStyle(size: 10.5, height: 1.4),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            c.enrollStatusText ??
                                (c.voiceEnrolled
                                    ? '当前声纹：${c.speakerModelLabel} · ${c.voiceSampleCount} 个模板样本'
                                    : '当前声纹：尚未录入（${c.speakerModelLabel}）'),
                            style: pal.typeStyle(
                              size: 11,
                              color: c.voiceprintMismatch ? pal.accent : pal.muted,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              HairlineButton(
                                label: c.voiceEnrolled ? '管理声纹' : '录入声纹',
                                palette: pal,
                                compact: true,
                                filled: !c.voiceEnrolled || c.voiceprintMismatch,
                                onPressed: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(builder: (_) => VoiceEnrollPage(controller: c)),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                  ],

                  if (_show('data')) ...[
                  _sectionTitle('04 · 数据与重新开始', pal),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: pal.paper.withValues(alpha: 0.65),
                      border: Border.all(color: pal.line),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '转写文字永久留在本机用于搜索（1 年仅约 15 MB）；原声录音默认保留 3 天自动清理。',
                          style: pal.typeStyle(size: 10.5, height: 1.45),
                        ),
                        const SizedBox(height: 8),
                        HairlineButton(
                          label: '清空历史记录，重新开始…',
                          palette: pal,
                          secondary: true,
                          compact: true,
                          onPressed: () => _confirmResetData(pal),
                        ),
                      ],
                    ),
                  ),
                  ],

                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      HairlineButton(
                        label: '可以这样跟饼饼说',
                        palette: pal,
                        secondary: true,
                        compact: true,
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => VoiceCommandsPage(controller: c),
                        )),
                      ),
                      HairlineButton(
                        label: '回收站',
                        palette: pal,
                        secondary: true,
                        compact: true,
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => TrashPage(controller: c),
                        )),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: HairlineButton(
                          label: '重新扫描蓝牙吊坠',
                          palette: pal,
                          secondary: true,
                          onPressed: () {
                            c.manualReconnect();
                            Navigator.pop(context);
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      HairlineButton(
                        label: '保存设置',
                        palette: pal,
                        filled: true,
                        onPressed: _save,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _formatProgress(ModelDownloadProgress p) {
    final mb = (p.receivedBytes / (1024 * 1024)).toStringAsFixed(1);
    if (p.totalBytes > 0) {
      final totMb = (p.totalBytes / (1024 * 1024)).toStringAsFixed(1);
      final pct = ((p.receivedBytes / p.totalBytes) * 100).round();
      return '${p.stage}  $mb / $totMb MB ($pct%)';
    }
    return '${p.stage}  $mb MB';
  }

  Widget _sectionTitle(String text, PaperPalette pal) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 8),
    child: Text(
      text,
      style: pal.typeStyle(size: 11, color: pal.muted, letterSpacing: 0.7),
    ),
  );

  Widget _fieldLabel(String text, PaperPalette pal) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(text, style: pal.typeStyle(size: 11, color: pal.muted)),
  );

  Widget _textBox(
    TextEditingController ctrl,
    String hint,
    PaperPalette pal, {
    bool obscure = false,
  }) => TextField(
    controller: ctrl,
    obscureText: obscure,
    style: pal.typeStyle(size: 12.5, color: pal.ink, letterSpacing: 0.2),
    decoration: InputDecoration(
      isDense: true,
      filled: true,
      fillColor: pal.card,
      hintText: hint,
      hintStyle: pal.typeStyle(
        size: 11.5,
        color: pal.muted.withValues(alpha: 0.6),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: pal.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: pal.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: pal.accent),
      ),
    ),
  );

  Widget _toggleRow({
    required String title,
    required String sub,
    required bool value,
    required ValueChanged<bool> onChanged,
    required PaperPalette pal,
  }) => GestureDetector(
    onTap: () => onChanged(!value),
    behavior: HitTestBehavior.opaque,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 17,
            height: 17,
            margin: const EdgeInsets.only(top: 2, right: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: value ? pal.accent : Colors.transparent,
              border: Border.all(
                color: value ? pal.accent : pal.muted,
                width: 1.2,
              ),
              borderRadius: BorderRadius.circular(2),
            ),
            child: value
                ? Text(
                    '✓',
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.0,
                      color: pal.card,
                      fontWeight: FontWeight.w700,
                    ),
                  )
                : null,
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: pal.serifStyle(size: 13.5)),
                Text(sub, style: pal.typeStyle(size: 10.5, letterSpacing: 0.2)),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
