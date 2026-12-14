import 'companion.dart';

import 'package:flutter/material.dart';

import '../audio/model_manager.dart';
import '../ble/pendant_controller.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';

/// Editorial paper-and-ink Settings Sheet:
/// - Bring-your-own OpenAI-compatible API (DeepSeek / Qwen / OpenAI / LM Studio)
/// - Offline Speech Model Manager (Silero VAD + SenseVoice-Small int8 + CAM++)
/// - Privacy-first toggles (passive capture, notifications, voiceprint gating)
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.controller,
    required this.palette,
  });

  final PendantController controller;
  final PaperPalette palette;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _keyCtrl;
  late final TextEditingController _modelCtrl;
  late bool _passive;
  late bool _notify;
  late bool _voiceCheck;

  bool _testing = false;
  String? _testResult;

  @override
  void initState() {
    super.initState();
    final s = widget.controller.settings;
    _urlCtrl = TextEditingController(text: s.apiBaseUrl);
    _keyCtrl = TextEditingController(text: s.apiKey);
    _modelCtrl = TextEditingController(text: s.apiModel);
    _passive = s.passiveEnabled;
    _notify = s.notifyEnabled;
    _voiceCheck = s.voiceCheckEnabled;
    widget.controller.addListener(_onCtrl);
  }

  void _onCtrl() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onCtrl);
    _urlCtrl.dispose();
    _keyCtrl.dispose();
    _modelCtrl.dispose();
    super.dispose();
  }

  AppSettings _currentDraft() => widget.controller.settings.copyWith(
    apiBaseUrl: _urlCtrl.text.trim(),
    apiKey: _keyCtrl.text.trim(),
    apiModel: _modelCtrl.text.trim(),
    passiveEnabled: _passive,
    notifyEnabled: _notify,
    voiceCheckEnabled: _voiceCheck,
  );

  Future<void> _save() async {
    await widget.controller.updateSettings(_currentDraft());
    if (mounted) Navigator.pop(context);
  }

  Future<void> _testApi() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final draft = _currentDraft();
    final ok = await widget.controller.organizer.testConnection(draft);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testResult = ok ? '✓ 连接成功' : '✗ 无法连上接口（请检查地址与 Key）';
    });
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
                      Text('设置', style: pal.headStyle(size: 21)),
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
                      ],
                    ),
                  ),
                  // ---------------- Section 1: Offline Speech Models ----------------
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
                              ? '状态：已就绪 ✓（离线转写运行中${c.speakerModelAvailable ? ' · 声纹可用' : ''}）'
                              : networkEnabled ? '状态：未安装（约 258 MB，仅首次下载）' : '离线版请通过 USB 导入转写模型',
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

                  // ---------------- Section 2: LLM Organizer API ----------------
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
                  _sectionTitle('03 · 捕获与提醒偏好', pal),
                  _toggleRow(
                    title: '日常自动记录',
                    sub: '除「欧米欧米」指令外，每分钟把你自言自语里值得记的事整理进日记',
                    value: _passive,
                    onChanged: (v) => setState(() => _passive = v),
                    pal: pal,
                  ),
                  _toggleRow(
                    title: '新条目与唤醒震动通知',
                    sub: '本地听到「欧米」立刻震动提醒，整理完后更新通知（手环可见）',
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

                  const SizedBox(height: 16),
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
