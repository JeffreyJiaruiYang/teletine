import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../audio/clip_player.dart';
import '../audio/playback_denoiser.dart';
import '../ble/pendant_controller.dart';
import '../llm/organizer_service.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';
import 'item_editor_sheet.dart';
import 'search_page.dart';
import 'settings_sheet.dart';

/// AI 增强搜索与复盘页：
/// - 端侧 AI Core (Gemini Nano) 与 电脑/云端 API (如 16B Qwen) 一键切换对比
/// - 本地检索 + 编号引用（T/M/V）：AI 只给简短人话结论，下方附可点击跳转的原生证据卡
/// - 内置轻量富文本渲染，彻底消灭原始 Markdown 符号乱码
class ReviewChatPage extends StatefulWidget {
  const ReviewChatPage({
    super.key,
    required this.controller,
    this.embedded = false,
    this.initialSpeaker,
    this.initialQuery,
  });

  final PendantController controller;
  final bool embedded;
  final String? initialSpeaker;
  final String? initialQuery;

  @override
  State<ReviewChatPage> createState() => _ReviewChatPageState();
}

class _ReviewChatPageState extends State<ReviewChatPage> {
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final List<ReviewMessage> _messages = [];

  bool _useAiCore = true;
  String _aiCoreState = 'checking';
  int _daysCount = 1; // 1 | 3 | 7
  String _speakerFilter = 'all'; // 'all' | 'me' | 'others'
  bool _showContextPreview = false;
  bool _busy = false;
  ReviewContextBundle? _ctx;

  static const _quickPrompts = [
    '帮我复盘今天做了什么、有哪些卡点？',
    '挑出我随口提到但还没落地的想法',
    '别人今天都跟我聊了什么重点？',
    '我今天提到过哪些待买或要找的东西？',
  ];

  PendantController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _useAiCore = true;
    _speakerFilter = widget.initialSpeaker ?? c.settings.trSpeaker;
    if (widget.initialQuery != null && widget.initialQuery!.trim().isNotEmpty) {
      _inputCtrl.text = widget.initialQuery!.trim();
    }
    _probeAiCore();
    _reloadContext(query: _inputCtrl.text.trim());
  }

  @override
  void didUpdateWidget(covariant ReviewChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialSpeaker != null &&
        widget.initialSpeaker != oldWidget.initialSpeaker &&
        widget.initialSpeaker != _speakerFilter) {
      _speakerFilter = widget.initialSpeaker!;
      _reloadContext(query: _inputCtrl.text.trim());
    }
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

  Future<void> _reloadContext({String query = ''}) async {
    final bundle = await c.organizer.buildReviewContext(
      daysCount: _daysCount,
      compact: _useAiCore,
      speakerFilter: _speakerFilter,
      query: query,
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
        speakerFilter: _speakerFilter,
        query: q,
      );
      if (mounted) setState(() => _ctx = ctx);

      final reply = await c.organizer.chatReview(
        settings: c.settings,
        useAiCore: _useAiCore,
        contextBundle: ctx,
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
          refs: reply.refs,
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

  void _openRef(ReviewRef ref, PaperPalette pal) {
    if (ref.item != null) {
      // Look up latest item state from controller
      final live = c.items.where((i) => i.id == ref.item!.id).firstOrNull ?? ref.item!;
      final linkedLog = c.linkedCompletionLogFor(live);
      final linkedTask = c.linkedTaskFor(live);
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => ItemEditorSheet(
          item: live,
          palette: pal,
          linkedLog: linkedLog,
          linkedTaskTitle: linkedTask?.text,
          onUndoDone: (live.kind == 'task' && live.doneNow())
              ? () => c.undoTaskCompletion(live)
              : (linkedTask != null && linkedTask.doneNow())
                  ? () => c.undoTaskCompletion(linkedTask)
                  : null,
          onSaveLinkedLog: linkedLog == null
              ? null
              : (txt) => c.updateLinkedLogText(linkedLog, txt),
          onSave: (text, kind, when, repeat) => c.editItem(
            live,
            text: text,
            kind: kind,
            when: when,
            repeat: repeat,
          ),
        ),
      );
      return;
    }
    if (ref.transcript != null) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => _VoiceRefSheet(
          controller: c,
          target: ref.transcript!,
          palette: pal,
        ),
      );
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

    final body = SafeArea(
      top: !widget.embedded,
      child: Column(
        children: [
          // Engine & Day Range Controls
          Container(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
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
                          if (!hasExtApi) _openSettings(pal);
                          if (!_useAiCore) return;
                          setState(() => _useAiCore = false);
                          _reloadContext();
                        },
                      ),
                    ),
                    if (widget.embedded && _messages.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: '清空对话',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                        icon: Icon(Icons.refresh_rounded, color: pal.muted, size: 19),
                        onPressed: _busy ? null : () => setState(() => _messages.clear()),
                      ),
                    ],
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
                                  ? '索引中…'
                                  : '${_ctx!.refs.length} 条索引 · ${_ctx!.text.length} 字',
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
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Text('说话人：', style: pal.typeStyle(size: 11, color: pal.muted)),
                      for (final spk in const [
                        ('all', '全部'),
                        ('me', '只看自己'),
                        ('others', '只看别人'),
                      ]) ...[
                        _dayChip(
                          pal: pal,
                          label: spk.$2,
                          active: _speakerFilter == spk.$1,
                          onTap: () {
                            if (_speakerFilter == spk.$1) return;
                            setState(() => _speakerFilter = spk.$1);
                            _reloadContext();
                          },
                        ),
                        const SizedBox(width: 6),
                      ],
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
                            ? '搜记忆 / 问端侧 AI Core（简短答复 + 可点引用）…'
                            : '搜记忆 / 问 $apiChipLabel（带完整证据跳转）…',
                        hintStyle: pal.serifStyle(size: 13.5, color: pal.muted),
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
      );
    if (widget.embedded) return body;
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
        title: Text('AI 搜索与复盘', style: pal.headStyle(size: 20)),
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
      body: body,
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
        Text('AI 增强检索与复盘', style: pal.headStyle(size: 18)),
        const SizedBox(height: 6),
        Text(
          '简短结论 + 可点击跳转的真实记录卡。点任务/备忘卡直接编辑，点语音卡可展开前后上下文并回听原声。',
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
          _useAiCore ? '端侧 AI Core 检索思考中…' : '等待模型检索回复…',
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
        margin: const EdgeInsets.only(bottom: 14, right: 18),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        decoration: BoxDecoration(
          color: pal.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: m.isError ? pal.accent : pal.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _RichReplyText(
              text: m.text,
              baseStyle: pal.serifStyle(
                size: 14.5,
                height: 1.55,
                color: m.isError ? pal.accent : pal.ink,
              ),
              pal: pal,
            ),
            if (m.refs.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('参考记录（点击查看）', style: pal.typeStyle(size: 10.5, color: pal.muted)),
              const SizedBox(height: 6),
              for (final r in m.refs) _buildRefCard(r, pal),
            ],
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

  Widget _buildRefCard(ReviewRef r, PaperPalette pal) {
    final (icon, tag) = switch (r.kind) {
      'task' => (Icons.check_circle_outline_rounded, '任务'),
      'log' => (Icons.history_edu_rounded, '记录'),
      'voice' => (Icons.graphic_eq_rounded, '语音'),
      _ => (Icons.bookmark_border_rounded, '备忘'),
    };
    return GestureDetector(
      onTap: () => _openRef(r, pal),
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: pal.paper,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: pal.line),
        ),
        child: Row(
          children: [
            Icon(icon, size: 15, color: pal.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: pal.serifStyle(size: 13, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    '$tag · ${r.subtitle}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: pal.typeStyle(size: 10.5, color: pal.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, size: 16, color: pal.muted),
          ],
        ),
      ),
    );
  }
}

/// Clean lightweight renderer: strips raw Markdown clutter (`**`, `*`, `` ` ``, `- `)
/// and renders true bold spans and clean bullet indents so AI Core / Qwen never looks messy.
class _RichReplyText extends StatelessWidget {
  const _RichReplyText({
    required this.text,
    required this.baseStyle,
    required this.pal,
  });

  final String text;
  final TextStyle baseStyle;
  final PaperPalette pal;

  List<InlineSpan> _parseInline(String line) {
    final spans = <InlineSpan>[];
    final pat = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`|\*([^*\n]+)\*');
    var last = 0;
    for (final m in pat.allMatches(line)) {
      if (m.start > last) {
        spans.add(TextSpan(text: line.substring(last, m.start)));
      }
      if (m.group(1) != null) {
        spans.add(TextSpan(
          text: m.group(1),
          style: baseStyle.copyWith(fontWeight: FontWeight.w700),
        ));
      } else if (m.group(2) != null) {
        spans.add(TextSpan(
          text: m.group(2),
          style: pal.typeStyle(size: 13, color: pal.accent),
        ));
      } else if (m.group(3) != null) {
        spans.add(TextSpan(
          text: m.group(3),
          style: baseStyle.copyWith(fontWeight: FontWeight.w600),
        ));
      }
      last = m.end;
    }
    if (last < line.length) {
      spans.add(TextSpan(text: line.substring(last)));
    }
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final lines = text.split('\n');
    final children = <Widget>[];
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].trimRight();
      if (line.trim().isEmpty) {
        children.add(const SizedBox(height: 6));
        continue;
      }
      final bullet = RegExp(r'^\s*[-*•]\s+(.*)$').firstMatch(line);
      if (bullet != null) {
        children.add(Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('·  ', style: baseStyle.copyWith(color: pal.accent, fontWeight: FontWeight.w700)),
              Expanded(
                child: SelectableText.rich(
                  TextSpan(style: baseStyle, children: _parseInline(bullet.group(1)!)),
                ),
              ),
            ],
          ),
        ));
      } else {
        children.add(Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: SelectableText.rich(
            TextSpan(style: baseStyle, children: _parseInline(line)),
          ),
        ));
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }
}

/// In-place context & audio preview sheet when tapping a `[V#]` voice reference card.
class _VoiceRefSheet extends StatefulWidget {
  const _VoiceRefSheet({
    required this.controller,
    required this.target,
    required this.palette,
  });

  final PendantController controller;
  final TranscriptLine target;
  final PaperPalette palette;

  @override
  State<_VoiceRefSheet> createState() => _VoiceRefSheetState();
}

class _VoiceRefSheetState extends State<_VoiceRefSheet> {
  late final _player = ClipPlayer(widget.controller.replayGate);
  List<TranscriptLine>? _around;
  String? _playingPath;

  @override
  void initState() {
    super.initState();
    _loadSurrounding();
  }

  @override
  void dispose() {
    _player.stop();
    super.dispose();
  }

  Future<void> _loadSurrounding() async {
    final all = await widget.controller.db.loadDayTranscripts(widget.target.day);
    final valid = all.where((r) => r.dropReason == null || r.dropReason!.isEmpty).toList();
    var idx = valid.indexWhere(
      (r) =>
          (widget.target.id != null && r.id == widget.target.id) ||
          (r.time == widget.target.time && r.text == widget.target.text),
    );
    if (idx < 0) idx = 0;
    final start = (idx - 3).clamp(0, valid.length);
    final end = (idx + 4).clamp(0, valid.length);
    if (!mounted) return;
    setState(() => _around = valid.sublist(start, end));
  }

  Future<void> _play(String rawPath) async {
    if (_playingPath == rawPath) {
      await _player.stop();
      if (mounted) setState(() => _playingPath = null);
      return;
    }
    if (!File(rawPath).existsSync()) return;
    setState(() => _playingPath = rawPath);
    try {
      await _player.stop();
      final modelPath = widget.controller.modelPaths?.denoiserModel ??
          await ensureGtcrnModelFile(widget.controller.modelsDirHint);
      final clean = await ensureCleanPlaybackWav(rawPath, modelPath);
      await _player.play(clean, (_) {
        if (mounted) setState(() => _playingPath = null);
      });
    } catch (_) {
      if (mounted) setState(() => _playingPath = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.palette;
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
      child: Container(
        color: pal.paper,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.graphic_eq_rounded, size: 18, color: pal.accent),
                    const SizedBox(width: 6),
                    Text('${widget.target.day} 语音上下文', style: pal.headStyle(size: 17)),
                    const Spacer(),
                    TextButton(
                      onPressed: () {
                        Navigator.pop(context);
                        Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => SearchPage(
                            store: widget.controller.db,
                            palette: pal,
                            controller: widget.controller,
                            speaker: widget.controller.settings.trSpeaker,
                          ),
                        ));
                      },
                      child: Text('去搜索页', style: pal.serifStyle(size: 12.5, color: pal.accent)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (_around == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 20),
                    child: Text('加载上下文中…', style: pal.serifStyle(size: 13.5, color: pal.muted)),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 340),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final r in _around!) ...[
                          Builder(builder: (_) {
                            final isHit = (widget.target.id != null && r.id == widget.target.id) ||
                                (r.time == widget.target.time && r.text == widget.target.text);
                            final hasAudio = r.audioPath != null && File(r.audioPath!).existsSync();
                            final playing = hasAudio && _playingPath == r.audioPath;
                            return Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                              decoration: BoxDecoration(
                                color: isHit ? pal.accentSoft : pal.card,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: isHit ? pal.accent : pal.line),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${r.time.substring(0, r.time.length >= 5 ? 5 : r.time.length)}${!r.me ? ' · 别人' : ''}',
                                          style: pal.typeStyle(size: 10.5, color: isHit ? pal.accent : pal.muted),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          r.text,
                                          style: pal.serifStyle(
                                            size: 14,
                                            weight: isHit ? FontWeight.w600 : FontWeight.w400,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (hasAudio)
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () => _play(r.audioPath!),
                                      icon: Icon(
                                        playing ? Icons.stop_circle_rounded : Icons.play_circle_outline_rounded,
                                        color: pal.accent,
                                        size: 24,
                                      ),
                                    ),
                                ],
                              ),
                            );
                          }),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
