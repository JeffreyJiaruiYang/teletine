import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ble/pendant_controller.dart';
import '../llm/organizer_service.dart';
import '../theme/paper_theme.dart';
import 'settings_sheet.dart';

/// 和 AI 一起复盘：支持一键切换「端侧 AI Core (Gemini Nano)」与「外部/局域网 OpenAI API (如电脑 16B Qwen)」，
/// 自动载入所选天数内的真实转写、任务与推牌记录，方便直接对比端侧与大模型复盘效果。
class ReviewChatPage extends StatefulWidget {
  const ReviewChatPage({super.key, required this.controller});

  final PendantController controller;

  @override
  State<ReviewChatPage> createState() => _ReviewChatPageState();
}

class _ReviewChatPageState extends State<ReviewChatPage> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final List<ReviewMessage> _messages = [];

  bool _useAiCore = true;
  String _aiCoreState = 'checking'; // checking | available | downloadable | downloading | unavailable
  int _daysCount = 1; // 1 | 3 | 7
  bool _showContextPreview = false;
  bool _busy = false;
  ReviewContextBundle? _ctx;

  static const _quickPrompts = [
    '帮我复盘今天做了什么、有哪些卡点？',
    '挑出我今天随口提到但还没落地的想法',
    '对照未完成任务，明天最该先推进哪 2 件事？',
    '客观说说今天哪些做得好、哪些可以改进',
  ];

  PendantController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    // Default to AI Core so the user can test on-device capability right away;
    // they can 1-tap switch to their PC 16B Qwen API at any time.
    _useAiCore = true;
    _probeAiCore();
    _reloadContext();
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _probeAiCore() async {
    final st = await c.organizer.aiCoreStatus();
    if (!mounted) return;
    setState(() => _aiCoreState = st);
  }

  Future<void> _reloadContext() async {
    final bundle = await c.organizer.buildReviewContext(
      daysCount: _daysCount,
      compact: _useAiCore,
      mineOnly: c.settings.trMine,
    );
    if (!mounted) return;
    setState(() => _ctx = bundle);
  }

  void _openSettings(PaperPalette pal) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => SettingsSheet(controller: c, palette: pal),
    );
    if (mounted) {
      setState(() {});
      _reloadContext();
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send(String rawText) async {
    final q = rawText.trim();
    if (q.isEmpty || _busy) return;
    _inputCtrl.clear();
    FocusScope.of(context).unfocus();

    final historySnapshot = List<ReviewMessage>.from(
      _messages.where((m) => !m.isError),
    );
    setState(() {
      _messages.add(ReviewMessage(isUser: true, text: q));
      _busy = true;
    });
    _scrollToBottom();

    try {
      final ctx = await c.organizer.buildReviewContext(
        daysCount: _daysCount,
        compact: _useAiCore,
        mineOnly: c.settings.trMine,
      );
      if (mounted) setState(() => _ctx = ctx);

      final reply = await c.organizer.chatReview(
        settings: c.settings,
        useAiCore: _useAiCore,
        contextText: ctx.text,
        history: historySnapshot,
        question: q,
      );
      if (!mounted) return;
      setState(() {
        _messages.add(ReviewMessage(
          isUser: false,
          text: reply.text,
          engineLabel: reply.engineLabel,
          elapsedMs: reply.elapsedMs,
        ));
        _busy = false;
      });
      if (_useAiCore) _probeAiCore();
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _messages.add(ReviewMessage(
          isUser: false,
          text: '$e'.replaceFirst('Exception: ', ''),
          engineLabel: _useAiCore ? '端侧 AI Core' : 'API',
          isError: true,
        ));
        _busy = false;
      });
      _scrollToBottom();
    }
  }

  String _aiCoreBadge() => switch (_aiCoreState) {
        'available' => '就绪',
        'downloadable' => '可下载',
        'downloading' => '下载中',
        'checking' => '检测中',
        _ => '不支持',
      };

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final hasExtApi =
        c.settings.apiBaseUrl.trim().isNotEmpty && !c.settings.isAiCore && c.settings.apiModel.trim().isNotEmpty;
    final apiChipLabel = hasExtApi ? c.settings.shortModelLabel : '未配置 API';

    return Scaffold(
      backgroundColor: pal.paper,
      appBar: AppBar(
        backgroundColor: pal.paper,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: pal.ink, size: 19),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('和 AI 复盘', style: pal.headStyle(size: 20)),
        actions: [
          if (_messages.isNotEmpty)
            IconButton(
              tooltip: '清空当前对话',
              icon: Icon(Icons.refresh_rounded, color: pal.muted, size: 21),
              onPressed: _busy ? null : () => setState(() => _messages.clear()),
            ),
          IconButton(
            tooltip: 'API 设置',
            icon: Icon(Icons.tune_rounded, color: pal.ink, size: 21),
            onPressed: () => _openSettings(pal),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Engine & Day Range Controls
            Container(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: pal.line, width: 1)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _engineTab(
                          pal: pal,
                          active: _useAiCore,
                          title: '端侧 AI Core',
                          sub: _aiCoreBadge(),
                          icon: Icons.memory_rounded,
                          onTap: () {
                            if (_useAiCore) return;
                            setState(() => _useAiCore = true);
                            _reloadContext();
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _engineTab(
                          pal: pal,
                          active: !_useAiCore,
                          title: 'API 模型',
                          sub: apiChipLabel,
                          icon: Icons.hub_rounded,
                          onTap: () {
                            if (!hasExtApi) {
                              _openSettings(pal);
                            }
                            if (!_useAiCore) return;
                            setState(() => _useAiCore = false);
                            _reloadContext();
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      for (final d in const [1, 3, 7]) ...[
                        _dayChip(
                          pal: pal,
                          label: d == 1 ? '今天' : '近 $d 天',
                          active: _daysCount == d,
                          onTap: () {
                            if (_daysCount == d) return;
                            setState(() => _daysCount = d);
                            _reloadContext();
                          },
                        ),
                        const SizedBox(width: 6),
                      ],
                      const Spacer(),
                      GestureDetector(
                        onTap: () => setState(() => _showContextPreview = !_showContextPreview),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _ctx == null
                                  ? '载入记录…'
                                  : '${_ctx!.transcriptLines} 句 · ${_ctx!.text.length} 字',
                              style: pal.typeStyle(size: 11, color: pal.muted),
                            ),
                            Icon(
                              _showContextPreview
                                  ? Icons.keyboard_arrow_up_rounded
                                  : Icons.keyboard_arrow_down_rounded,
                              size: 16,
                              color: pal.muted,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (_showContextPreview && _ctx != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(maxHeight: 140),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: pal.card,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: pal.line),
                      ),
                      child: SingleChildScrollView(
                        child: Text(
                          _ctx!.text.isEmpty
                              ? '所选范围内暂无语音转写或记录。可以先录几句话，或切到「近 3 天 / 近 7 天」。'
                              : _ctx!.text,
                          style: pal.typeStyle(size: 11, color: pal.muted),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),

            // Chat Messages / Empty Starter Prompts
            Expanded(
              child: _messages.isEmpty
                  ? _buildEmptyStarter(pal)
                  : ListView.builder(
                      controller: _scrollCtrl,
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                      itemCount: _messages.length + (_busy ? 1 : 0),
                      itemBuilder: (_, idx) {
                        if (idx == _messages.length) {
                          return _buildTypingBubble(pal);
                        }
                        return _buildMessageBubble(_messages[idx], pal);
                      },
                    ),
            ),

            // Input Bar
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 10, 10),
              decoration: BoxDecoration(
                color: pal.card,
                border: Border(top: BorderSide(color: pal.line, width: 1)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _inputCtrl,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: _send,
                      style: pal.serifStyle(size: 14.5),
                      decoration: InputDecoration(
                        hintText: _useAiCore
                            ? '问端侧 AI Core（离线免费，上下文精简）…'
                            : '问 $apiChipLabel（完整记录，支持深度复盘）…',
                        hintStyle: pal.serifStyle(size: 14, color: pal.muted),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: pal.line),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: pal.line),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: pal.accent),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _busy ? null : () => _send(_inputCtrl.text),
                    style: IconButton.styleFrom(
                      backgroundColor: pal.accent,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: pal.line,
                    ),
                    icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _engineTab({
    required PaperPalette pal,
    required bool active,
    required String title,
    required String sub,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: active ? pal.accentSoft : pal.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: active ? pal.accent : pal.line, width: active ? 1.2 : 1),
        ),
        child: Row(
          children: [
            Icon(icon, size: 17, color: active ? pal.accent : pal.muted),
            const SizedBox(width: 7),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: pal.serifStyle(
                      size: 13,
                      weight: FontWeight.w700,
                      color: active ? pal.ink : pal.muted,
                    ),
                  ),
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: pal.typeStyle(size: 10.5, color: active ? pal.accent : pal.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dayChip({
    required PaperPalette pal,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: active ? pal.ink : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: active ? pal.ink : pal.line),
        ),
        child: Text(
          label,
          style: pal.serifStyle(
            size: 12,
            color: active ? pal.paper : pal.muted,
            weight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyStarter(PaperPalette pal) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
      children: [
        Text(
          '带着真实记录一起复盘',
          style: pal.headStyle(size: 18),
        ),
        const SizedBox(height: 6),
        Text(
          _useAiCore
              ? '当前使用手机端侧 AI Core（Gemini Nano，完全离线）。发送问题后可切到右上角「API 模型」直接对比电脑 16B Qwen 的深度复盘效果。'
              : '当前使用外部/局域网 API 模型，带入最多 12,000 字完整记录，仅发送纯文本，原始录音始终留在手机本地。',
          style: pal.serifStyle(size: 13.5, color: pal.muted),
        ),
        const SizedBox(height: 18),
        for (final prompt in _quickPrompts) ...[
          GestureDetector(
            onTap: () => _send(prompt),
            child: Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: pal.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: pal.line),
              ),
              child: Row(
                children: [
                  Expanded(child: Text(prompt, style: pal.serifStyle(size: 14))),
                  const SizedBox(width: 8),
                  Icon(Icons.north_east_rounded, size: 16, color: pal.accent),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTypingBubble(PaperPalette pal) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: pal.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: pal.line),
        ),
        child: Text(
          _useAiCore ? '端侧 AI Core 思考中…' : '等待模型回复…',
          style: pal.serifStyle(size: 13.5, color: pal.muted),
        ),
      ),
    );
  }

  Widget _buildMessageBubble(ReviewMessage m, PaperPalette pal) {
    if (m.isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(bottom: 12, left: 48),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: pal.accentSoft,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: pal.accent.withValues(alpha: 0.35)),
          ),
          child: SelectableText(m.text, style: pal.serifStyle(size: 14.5)),
        ),
      );
    }

    final sec = m.elapsedMs == null ? '' : ' · ${(m.elapsedMs! / 1000).toStringAsFixed(1)}s';
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 14, right: 24),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        decoration: BoxDecoration(
          color: pal.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: m.isError ? pal.accent : pal.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              m.text,
              style: pal.serifStyle(
                size: 14.5,
                color: m.isError ? pal.accent : pal.ink,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  '${m.engineLabel ?? 'AI'}$sec',
                  style: pal.typeStyle(size: 10.5, color: pal.muted),
                ),
                const Spacer(),
                if (!m.isError) ...[
                  GestureDetector(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: m.text));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('已复制回复'), duration: Duration(seconds: 1)),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      child: Text('复制', style: pal.serifStyle(size: 11.5, color: pal.muted)),
                    ),
                  ),
                  GestureDetector(
                    onTap: () async {
                      final snippet = m.text.length > 160 ? '${m.text.substring(0, 160)}…' : m.text;
                      await c.captureManualText('复盘：$snippet');
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已存入备忘/待整理'), duration: Duration(seconds: 1)),
                        );
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      child: Text('存为记录', style: pal.serifStyle(size: 11.5, color: pal.accent)),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
