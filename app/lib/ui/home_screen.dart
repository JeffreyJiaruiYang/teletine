import 'dart:async';
import 'companion.dart';
import 'search_page.dart';
import 'journal.dart';

import 'dart:io';

import '../audio/clip_player.dart';
import 'package:flutter/material.dart';

import '../audio/playback_denoiser.dart';

import 'package:flutter/services.dart';

import '../ble/pendant_controller.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';
import 'blobmoji.dart';
import 'device_page.dart';
import 'item_editor_sheet.dart';
import 'mascot.dart';
import 'ring_calendar.dart';
import 'settings_sheet.dart';

/// 搭档与实时声波、随手记和五个内容页。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});

  final PendantController controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _openMusic = <Object>{};
  bool _slideDrawerOpen = false;
  int _completions = 0;
  int? _expandedItem;
  bool _showArchived = false;
  final _actionsKey = GlobalKey();

  void _closeActions() {
    if (_expandedItem != null) setState(() => _expandedItem = null);
  }

  Future<void> _deleteWithUndo(RingItem item) async {
    final controller = widget.controller;
    await controller.deleteItem(item.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('已删除，30 天内可在回收站找回'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () => controller.restoreItem(item),
          ),
        ),
      );
  }

  final _quickCtrl = TextEditingController();
  // 转写页听录音：同一时间只放一句；默认启用 GTCRN 清晰人声，可切回原声对照
  late final _player = ClipPlayer(widget.controller.replayGate);
  int _playRequest = 0;
  String? _playing;
  bool _denoisePlayback = true;
  bool _preparingPlayback = false;
  bool _compliancePromptShown = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeShowComplianceNotice());
  }

  void _maybeShowComplianceNotice() {
    if (!mounted || _compliancePromptShown) return;
    final c = widget.controller;
    if (c.settings.complianceAck) return;
    _compliancePromptShown = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('隐私与合法使用告知'),
        content: const Text(
          'Teletine 是您的个人随身语音备忘与灵感助手：\n\n'
          '1. 声音与转写全部在本机离线处理与存储，原始音频永不上传云端；外接公网模型接口强制使用 HTTPS (TLS) 加密传输。\n'
          '2. 录入声纹后，系统默认仅保留符合您声纹的机主原声片段。\n'
          '3. 请尊重他人隐私：在与他人交谈、会议或受限场所使用时，请遵守当地法律法规并提前告知对方，或随时通过吊坠按键一键关机。',
          style: TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              c.updateSettings(c.settings.copyWith(complianceAck: true));
            },
            child: const Text('我已了解并遵守', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }

  Future<void> _togglePlay(String rawPath) async {
    final request = ++_playRequest;
    final stop = _playing == rawPath;
    setState(() {
      _playing = stop ? null : rawPath;
      _preparingPlayback = !stop && _denoisePlayback;
    });
    try {
      await _player.stop();
      if (!mounted || request != _playRequest || stop) return;
      var target = rawPath;
      if (_denoisePlayback) {
        // 只用按清单校验过的降噪模型；没有就直接播原声
        final modelPath = widget.controller.modelPaths?.denoiserModel;
        target = await ensureCleanPlaybackWav(rawPath, modelPath);
      }
      if (!mounted || request != _playRequest) return;
      setState(() => _preparingPlayback = false);
      await _player.play(target, (_) {
        if (mounted && request == _playRequest) setState(() => _playing = null);
      });
    } catch (_) {
      if (mounted && request == _playRequest) {
        setState(() {
          _playing = null;
          _preparingPlayback = false;
        });
      }
    }
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    _maybeShowComplianceNotice();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    _quickCtrl.dispose();
    _playRequest++;
    _player.stop();
    super.dispose();
  }

  String _fmtDuration(int secs) {
    final h = (secs ~/ 3600).toString().padLeft(2, '0');
    final m = ((secs % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (secs % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  void _openSettings(PaperPalette pal) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) =>
          SettingsSheet(controller: widget.controller, palette: pal),
    );
  }

  void _openEditor(RingItem item, PaperPalette pal) {
    final c = widget.controller;
    final linkedLog = c.linkedCompletionLogFor(item);
    final linkedTask = c.linkedTaskFor(item);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ItemEditorSheet(
        item: item,
        palette: pal,
        linkedLog: linkedLog,
        linkedTaskTitle: linkedTask?.text,
        onUndoDone: (item.kind == 'task' && item.doneNow())
            ? () => c.undoTaskCompletion(item)
            : (linkedTask != null && linkedTask.doneNow())
                ? () => c.undoTaskCompletion(linkedTask)
                : null,
        onSaveLinkedLog: linkedLog == null
            ? null
            : (txt) => c.updateLinkedLogText(linkedLog, txt),
        onSave: (text, kind, when, repeat) => c.editItem(
          item,
          text: text,
          kind: kind,
          when: when,
          repeat: repeat,
        ),
      ),
    );
  }

  Future<void> _openQuickCapture(PaperPalette pal) async {
    final txt = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pal.paper,
      builder: (sheet) {
        void save() {
          final text = _quickCtrl.text.trim();
          if (text.isNotEmpty) Navigator.pop(sheet, text);
        }

        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheet).bottom,
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _quickCtrl,
                      autofocus: true,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => save(),
                      style: pal.serifStyle(size: 15),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: pal.card,
                        hintText: '记个想法或任务…',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: save, child: const Text('记下')),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (!mounted || txt == null) return;
    _quickCtrl.clear();
    await widget.controller.captureManualText(txt);
  }

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final c = widget.controller;

    return Scaffold(
      backgroundColor: pal.paper,
      bottomNavigationBar: MediaQuery.viewInsetsOf(context).bottom == 0
          ? AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle(
                systemNavigationBarColor: pal.paper,
                systemNavigationBarDividerColor: Colors.transparent,
                systemNavigationBarContrastEnforced: false,
                systemNavigationBarIconBrightness: pal.isDark
                    ? Brightness.light
                    : Brightness.dark,
              ),
              // Paint behind the gesture handle, keeping the controls above it.
              child: Material(
                color: pal.paper,
                child: SafeArea(top: false, child: _captureDock(c, pal)),
              ),
            )
          : null,
      body: ColoredBox(
        color: pal.sky,
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: ColoredBox(
                color: pal.paper,
                child: NestedScrollView(
                  headerSliverBuilder: (context, scrolled) => [
                    SliverToBoxAdapter(
                      child: Column(
                        children: [
                          ColoredBox(
                            color: pal.sky,
                            child: _buildHeader(c, pal),
                          ),
                          if (MediaQuery.viewInsetsOf(context).bottom == 0)
                            ValueListenableBuilder<FriendStyle>(
                              valueListenable: companion,
                              builder: (_, style, _) => CompanionScene(
                                style: style,
                                history: c.waveHistory,
                                palette: pal,
                                builder: (shown) => Padding(
                                  padding: const EdgeInsets.only(bottom: 19),
                                  child: MascotFriend(

                                    style: shown,
                                    completions: _completions,
                                    controller: c,
                                    size: 154,
                                    onTap: () => editFriend(context),
                                  ),
                                ),
                              ),
                            ),

                          if (c.pendingCompletions.isNotEmpty)
                            _buildPendingReviewBanner(c, pal),
                          if (c.downloadingModels ||
                              c.modelError != null ||
                              (c.modelPaths != null && !c.modelPaths!.asrReady))
                            _buildModelNoticeStrip(c, pal),
                          _buildTabs(c, pal),
                        ],
                      ),
                    ),
                  ],
                  body: ClipRRect(
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(30),
                    ),
                    child: ColoredBox(
                      color: c.activeTab == 'task' || c.activeTab == 'cal' ? pal.paper : pal.card,
                      child: companion.value.preset == bingbingIndex
                          ? CustomPaint(
                              painter: JournalGrid(pal.ink),
                              child: _buildTabBody(c, pal),
                            )
                          : _buildTabBody(c, pal),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 设备相关的东西都在设备页（二级页面），不再弹窗。
  void _openDevice(PendantController c) => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => DevicePage(controller: c)),
      );

  void _openHeard(PendantController c, PaperPalette pal) =>
      showModalBottomSheet<void>(
        context: context,
        backgroundColor: pal.card,
        showDragHandle: true,
        builder: (_) => SafeArea(
          child: ListenableBuilder(
            listenable: c,
            builder: (context, _) => SingleChildScrollView(
              child: _heardDetails(c, pal),
            ),
          ),
        ),
      );

  static IconData _batteryIcon(int? pct) {
    if (pct == null) return Icons.bluetooth_connected_rounded;
    if (pct <= 15) return Icons.battery_1_bar_rounded;
    if (pct <= 40) return Icons.battery_3_bar_rounded;
    if (pct <= 75) return Icons.battery_5_bar_rounded;
    return Icons.battery_full_rounded;
  }

  Widget _buildHeader(PendantController c, PaperPalette pal) {
    final linked = c.linkState == 'connected';
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 6, 4),
      child: Row(
        children: [
          Icon(Icons.graphic_eq_rounded, size: 28, color: pal.accent),
          const SizedBox(width: 6),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                'Teletine',
                style: pal.headStyle(size: 23),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          Tooltip(
            message: '设备',
            child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(30),
            child: InkWell(
              borderRadius: BorderRadius.circular(30),
              onTap: () => _openDevice(c),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Icon(
                      !linked
                          ? Icons.bluetooth_searching_rounded
                          : c.batteryCharging
                          ? Icons.battery_charging_full_rounded
                          : _batteryIcon(c.battery),
                      color: pal.accent,
                      size: 16,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      linked
                          ? (c.battery == null ? '已连接' : '${c.battery}%')
                          : '未连接',
                      style: pal.serifStyle(
                        size: 12,
                        color: pal.accent,
                        weight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          ),
          IconButton(
            tooltip: '搜索与 AI 对话',
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => SearchPage(
                store: c.db,
                palette: pal,
                controller: c,
                speaker: c.settings.trSpeaker,
              ),
            )),
            icon: Icon(Icons.search_rounded, color: pal.ink, size: 25),
          ),
          IconButton(
            tooltip: '设置',
            padding: EdgeInsets.zero,
            onPressed: () => _openSettings(pal),
            icon: Icon(Icons.settings_rounded, color: pal.ink, size: 23),
          ),
        ],
      ),
    );
  }

  Widget _buildPendingReviewBanner(PendantController c, PaperPalette pal) {
    final p = c.pendingCompletions.first;
    final task = c.items.where((i) => i.id == p.taskId).firstOrNull;
    if (task == null) return const SizedBox.shrink();
    final extra = c.pendingCompletions.length > 1
        ? '（共 ${c.pendingCompletions.length} 条待确认）'
        : '';
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.fromLTRB(13, 10, 11, 10),
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: pal.accent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${p.hhmm} 你提到「${p.logText}」，是把「${task.text}」搞定了吗？$extra',
            style: pal.serifStyle(size: 13.5, height: 1.45),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              GestureDetector(
                onTap: () async {
                  await c.confirmPendingCompletion(p);
                  if (mounted) setState(() => _completions++);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: pal.accent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '✓ 是的，完成了',
                    style: pal.serifStyle(size: 12, color: pal.card, weight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () => c.dismissPendingCompletion(p.id),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                  decoration: BoxDecoration(
                    color: pal.paper,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: pal.line),
                  ),
                  child: Text(
                    '不是这件',
                    style: pal.serifStyle(size: 12, color: pal.muted),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _heardDetails(PendantController c, PaperPalette pal) {
    final h = c.heard;
    Widget content;
    if (h.isDefault) {
      content = Text(h.text, style: pal.serifStyle(size: 13, color: pal.muted));
    } else if (h.rejected) {
      content = Text.rich(
        TextSpan(
          style: pal.serifStyle(size: 13, color: pal.muted),
          children: [
            TextSpan(
              text: '✗ ${h.time ?? ''}  ',
              style: pal.typeStyle(size: 12, color: pal.accent),
            ),
            TextSpan(
              text: h.text,
              style: const TextStyle(decoration: TextDecoration.lineThrough),
            ),
            TextSpan(
              text:
                  ' · 不是你的声音${h.score != null ? ' (${h.score!.toStringAsFixed(2)})' : ''}',
            ),
          ],
        ),
      );
    } else {
      content = Text.rich(
        TextSpan(
          style: pal.serifStyle(size: 13, color: pal.ink),
          children: [
            if (h.time != null)
              TextSpan(
                text: '★ ${h.time}  ',
                style: pal.typeStyle(size: 12, color: pal.accent),
              ),
            TextSpan(text: h.text),
            if (h.busy)
              TextSpan(
                text: '  · 整理中…',
                style: pal.typeStyle(size: 11, color: pal.muted),
              ),
            if (h.score != null)
              TextSpan(
                text: ' · 声纹 ${h.score!.toStringAsFixed(2)}',
                style: pal.typeStyle(size: 10.5, color: pal.muted),
              ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 16, 8),
      child: content,
    );
  }

  Widget _captureDock(PendantController c, PaperPalette pal) {
    final cat = companion.value.preset == bingbingIndex;
    final h = c.heard;
    final label = h.isDefault
        ? '说「${c.settings.primaryWakeWord}」'
        : h.rejected
        ? '声纹未匹配'
        : h.text;
    const outer = Radius.circular(28);
    final inner = cat ? outer : const Radius.circular(8);
    final left = BorderRadius.horizontal(left: outer, right: inner);
    return Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Material(
            color: cat ? pal.card : Colors.transparent,
            borderRadius: BorderRadius.circular(32),
            child: Padding(
              padding: EdgeInsets.all(cat ? 4 : 0),
              child: Row(
                children: [
                  Expanded(
                    child: Material(
                      color: cat ? pal.card : pal.accentSoft,
                      borderRadius: left,
                      child: InkWell(
                        borderRadius: left,
                        onTap: () => _openHeard(c, pal),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 52),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 5,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                h.rejected
                                    ? Icons.voice_over_off_rounded
                                    : Icons.graphic_eq_rounded,
                                color: pal.accent,
                                size: 23,
                              ),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text(
                                  label,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: pal.serifStyle(
                                    size: 14,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(100, 52),
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.horizontal(
                          left: inner,
                          right: outer,
                        ),
                      ),
                      backgroundColor: cat
                          ? const Color(0xffffc45e)
                          : pal.accent,
                      foregroundColor: cat
                          ? const Color(0xff482812)
                          : Theme.of(context).colorScheme.onPrimary,
                    ),
                    onPressed: () => _openQuickCapture(pal),
                    child: const Text(
                      '+ 随手记',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModelNoticeStrip(PendantController c, PaperPalette pal) {
    final prog = c.downloadProgress;
    return GestureDetector(
      onTap: () => _openSettings(pal),
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(
          color: pal.accentSoft,
          border: Border(bottom: BorderSide(color: pal.line, width: 1)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                c.downloadingModels && prog != null
                    ? '正在下载离线模型：${prog.stage} (${((prog.fraction ?? 0) * 100).round()}%)'
                    : networkEnabled ? (c.modelError ?? '离线转写模型未安装 · 点此一键下载或通过 USB 导入') : '离线转写模型未安装 · 通过 USB 导入后点此重新扫描',
                style: pal.typeStyle(
                  size: 11,
                  color: pal.ink,
                  letterSpacing: 0.2,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Text('→', style: pal.typeStyle(size: 12, color: pal.accent)),
          ],
        ),
      ),
    );
  }

  // ---------------- 5 Tabs: 任务 / 记录 / 备忘 / 日历 / 转写 ----------------
  Widget _buildTabs(PendantController c, PaperPalette pal) {
    final today = todayYmd();
    final openTasks = c.items
        .where((i) => i.kind == 'task' && !i.doneNow())
        .length;
    final logsToday = c.items
        .where((i) => i.kind == 'log' && i.time.startsWith(today))
        .length;
    final memos = c.items
        .where((i) => (i.kind == 'memo' && !i.done) || i.kind == 'pending')
        .length;

    final tabs = [
      ('task', '任务', openTasks),
      ('log', '记录', logsToday),
      ('memo', '备忘', memos),
      ('cal', '日历', 0),
      ('said', '转写', 0),
    ];

    const icons = {
      'task': Icons.check_rounded,
      'log': Icons.menu_book_rounded,
      'memo': Icons.push_pin_rounded,
      'cal': Icons.calendar_month_rounded,
      'said': Icons.graphic_eq_rounded,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 15),
      child: Row(
        children: [
          for (final t in tabs)
            Expanded(
              child: Builder(
                builder: (_) {
                  final active = c.activeTab == t.$1;
                  final icon = icons[t.$1]!;
                  return Semantics(
                    selected: active,
                    button: true,
                    child: GestureDetector(
                      onTap: () => c.setTab(t.$1),
                      behavior: HitTestBehavior.opaque,
                      child: Column(
                        children: [
                          Badge.count(
                            count: t.$3,
                            isLabelVisible: t.$3 > 0,
                            backgroundColor: pal.ink,
                            textColor: pal.card,
                            child: companion.value.preset == bingbingIndex
                                ? JournalTab(
                                    index: tabs.indexOf(t),
                                    selected: active,
                                    pal: pal,
                                  )
                                : Container(
                                    alignment: Alignment.center,
                                    width: 48,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: active
                                          ? const Color(0xffffce69)
                                          : Colors.transparent,
                                      borderRadius:
                                          const BorderRadius.all(
                                            Radius.circular(8),
                                          ).copyWith(
                                            topLeft: const Radius.circular(20),
                                            bottomRight: const Radius.circular(
                                              20,
                                            ),
                                          ),
                                    ),
                                    child: Icon(
                                      icon,
                                      color: active
                                          ? const Color(0xff382b15)
                                          : pal.muted,
                                      size: 25,
                                    ),
                                  ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            t.$2,
                            style: pal.serifStyle(
                              size: 14,
                              weight: active
                                  ? FontWeight.w900
                                  : FontWeight.w600,
                              color: active ? pal.accent : pal.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTabBody(PendantController c, PaperPalette pal) {
    switch (c.activeTab) {
      case 'task':
        return _buildTaskList(c, pal);
      case 'log':
        return _buildLogList(c, pal);
      case 'memo':
        return _buildMemoList(c, pal);
      case 'cal':
        return RingCalendarView(
          controller: c,
          palette: pal,
          journal: companion.value.preset == bingbingIndex,
          onOpenSounds: () {
            if (_playing != null) _togglePlay(_playing!);
          },
          onEditItem: (i) => _openEditor(i, pal),
          onDeleteItem: (i) => c.deleteItem(i.id),
        );
      case 'said':
        return _buildTranscriptList(c, pal);
      default:
        return _buildTaskList(c, pal);
    }
  }

  Widget _buildTaskList(PendantController c, PaperPalette pal) {
    final tasks = sortTasks(
      c.items.where(
        (i) =>
            i.kind == 'task' &&
            !(i.done && (i.repeat == null || i.repeat!.isEmpty)),
      ),
      c.taskOrder,
    );
    final open = [for (final t in tasks) if (!t.doneNow()) t];
    final finished = [for (final t in tasks) if (t.doneNow()) t];
    final archived = c.items
        .where(
          (i) =>
              i.kind == 'task' &&
              i.done &&
              (i.repeat == null || i.repeat!.isEmpty),
        )
        .length;

    if (tasks.isEmpty && archived == 0) {
      return _emptyState('还没有任务', pal);
    }

    final cat = companion.value.look.id == 'bingbing';

    // 非饼饼外观：同一组（未完成/已完成）首尾两行圆角大，中间小
    Widget card(List<RingItem> group, int index) {
      final i = group[index];
      final row = _buildTaskRow(i, c, pal);
      if (cat) return row;
      return Padding(
        padding: const EdgeInsets.only(bottom: 3),
        child: ClipRRect(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(index == 0 ? 26 : 6),
            bottom: Radius.circular(index == group.length - 1 ? 26 : 6),
          ),
          child: row,
        ),
      );
    }

    // 长按未完成的任务拖动排序；完成的固定在下面
    final reorderable = ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: open.length,
      onReorderStart: (_) => HapticFeedback.mediumImpact(),
      proxyDecorator: (child, _, anim) => AnimatedBuilder(
        animation: anim,
        builder: (_, child) => Material(
          color: Colors.transparent,
          elevation: 6 * Curves.easeOut.transform(anim.value),
          shadowColor: pal.ink.withValues(alpha: 0.25),
          borderRadius: BorderRadius.circular(cat ? 4 : 26),
          child: child,
        ),
        child: child,
      ),
      onReorder: (from, to) {
        final ids = [for (final t in open) t.id];
        if (to > from) to -= 1;
        ids.insert(to, ids.removeAt(from));
        c.reorderTasks(ids);
      },
      itemBuilder: (_, index) => ReorderableDelayedDragStartListener(
        key: ValueKey('task-${open[index].id}'),
        index: index,
        child: card(open, index),
      ),
    );

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      children: [
        if (cat && tasks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: JournalPage(
              pal: pal,
              child: Column(
                children: [
                  if (open.isNotEmpty) reorderable,
                  for (var k = 0; k < finished.length; k++) card(finished, k),
                ],
              ),
            ),
          )
        else ...[
          if (open.isNotEmpty) reorderable,
          for (var k = 0; k < finished.length; k++) card(finished, k),
        ],
        if (open.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              '长按任务可以拖动排序',
              style: pal.typeStyle(size: 11, color: pal.muted, letterSpacing: 0.4),
            ),
          ),
        if (archived > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: Text(
              '已完成归档 $archived 条（在「记录」里）',
              style: pal.typeStyle(size: 11, letterSpacing: 0.6),
            ),
          ),
      ],
    );
  }

  Widget _buildTaskRow(RingItem i, PendantController c, PaperPalette pal) {
    final fin = i.doneNow();
    final streak = (i.repeat == 'daily' || i.repeat == 'weekdays')
        ? i.streak()
        : 0;
    final metaParts = <String>[];
    if (i.when != null && i.when!.isNotEmpty) {
      metaParts.add(
        i.when!
            .replaceFirst(RegExp(r'T00:00(:00)?$'), '')
            .replaceFirst('T', ' '),
      );
    }
    if (streak > 0) metaParts.add('已坚持 $streak 天');

    return _editorialRow(
      item: i,
      fresh: i.id == c.freshItemId,
      pal: pal,
      leadWidth: 42,
      lead: Semantics(
        checked: fin,
        label: '完成任务',
        child: GestureDetector(
          onTap: () async {
            final wasDone = i.doneNow();
            await c.toggleItemDone(i);
            if (mounted &&
                !wasDone &&
                c.items.any((task) => task.id == i.id && task.doneNow())) {
              setState(() => _completions++);
            }
          },
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            height: 48,
            child: Center(
              child: Container(
                width: 29,
                height: 29,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: fin ? pal.accent : Colors.transparent,
                  border: Border.all(width: 2, color: pal.accent),
                ),
                child: fin
                    ? Icon(Icons.check_rounded, size: 20, color: pal.card)
                    : null,
              ),
            ),
          ),
        ),
      ),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (metaParts.isNotEmpty)
            Text(
              metaParts.join(' · '),
              style: pal.typeStyle(
                size: 11,
                color: pal.accent,
                letterSpacing: 0.4,
              ),
            ),
          Text.rich(
            TextSpan(
              style: pal.serifStyle(
                size: 16,
                weight: FontWeight.w600,
                color: fin ? pal.muted : pal.ink,
                decoration: fin ? TextDecoration.lineThrough : null,
              ),
              children: [
                TextSpan(text: i.text),
                if (i.repeat != null && kRepeatLabels.containsKey(i.repeat))
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Container(
                      margin: const EdgeInsets.only(left: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 0.5,
                      ),
                      decoration: BoxDecoration(
                        color: pal.accentSoft,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Text(
                        kRepeatLabels[i.repeat]!,
                        style: pal.typeStyle(
                          size: 10,
                          color: pal.accent,
                          letterSpacing: 0.2,
                        ),
                      ),
                    ),
                  ),
                ..._provenanceBadges(i, pal),
              ],
            ),
          ),
          if (!fin)
            for (final p in c.pendingCompletions.where((x) => x.taskId == i.id).take(1))
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: pal.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: pal.accent.withValues(alpha: 0.35)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '💬 ${p.hhmm} 提到「${p.logText}」，标为完成？',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: pal.serifStyle(size: 12, color: pal.ink),
                      ),
                    ),
                    const SizedBox(width: 6),
                    GestureDetector(
                      onTap: () async {
                        await c.confirmPendingCompletion(p);
                        if (mounted) setState(() => _completions++);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: pal.accent,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text('确认', style: pal.serifStyle(size: 11.5, color: pal.card, weight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 6),
                    GestureDetector(
                      onTap: () => c.dismissPendingCompletion(p.id),
                      child: Text('忽略', style: pal.serifStyle(size: 11.5, color: pal.muted)),
                    ),
                  ],
                ),
              ),
        ],
      ),
      onEdit: () => _openEditor(i, pal),
      onDelete: () => _deleteWithUndo(i),
    );
  }

  Widget _buildLogList(PendantController c, PaperPalette pal) {
    final logs = c.items
        .where((i) => i.kind == 'log')
        .toList()
        .reversed
        .toList();
    if (logs.isEmpty) return _emptyState('还没有记录', pal);

    final today = todayYmd();
    final widgets = <Widget>[];
    String lastDay = '';
    for (final i in logs) {
      final day = i.time.length >= 10 ? i.time.substring(0, 10) : i.time;
      if (day != lastDay) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
            child: Text(
              day == today ? '今天' : day,
              style: pal.typeStyle(size: 11, letterSpacing: 0.8),
            ),
          ),
        );
        lastDay = day;
      }
      RingItem? task;
      if (i.completes != null) {
        final idx = c.items.indexWhere((t) => t.id == i.completes);
        if (idx >= 0) task = c.items[idx];
      }
      final hhmm = i.time.length >= 16 ? i.time.substring(11, 16) : i.time;
      widgets.add(
        _editorialRow(
          item: i,
          fresh: i.id == c.freshItemId,
          pal: pal,
          leadWidth: 44,
          lead: Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(hhmm, style: pal.typeStyle(size: 11)),
          ),
          body: Text.rich(
            TextSpan(
              style: pal.serifStyle(size: 14),
              children: [
                TextSpan(text: i.text),
                if (task != null)
                  TextSpan(
                    text: ' ✓ ${task.text}',
                    style: pal.serifStyle(size: 13.5, color: pal.accent),
                  ),
                ..._provenanceBadges(i, pal),
              ],
            ),
          ),
          onEdit: () => _openEditor(i, pal),
          onDelete: () => _deleteWithUndo(i),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 4),
      children: widgets,
    );
  }

  Widget _buildMemoList(PendantController c, PaperPalette pal) {
    final pending = c.items.where((i) => i.kind == 'pending').toList();
    final memos = c.items
        .where((i) => i.kind == 'memo' && !i.done)
        .toList()
        .reversed
        .toList();
    final archived = c.items
        .where((i) => i.kind == 'memo' && i.done)
        .toList()
        .reversed
        .toList();
    if (pending.isEmpty && memos.isEmpty && archived.isEmpty) {
      return _emptyState('还没有备忘', pal);
    }

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 6),
      children: [
        for (final i in pending)
          _editorialRow(
            item: i,
            fresh: i.id == c.freshItemId,
            pal: pal,
            lead: Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.only(top: 8, left: 4),
              decoration: BoxDecoration(
                color: pal.accent,
                shape: BoxShape.circle,
              ),
            ),
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${i.time} · 待整理',
                  style: pal.typeStyle(size: 11, color: pal.accent),
                ),
                Text(i.text, style: pal.serifStyle(size: 14)),
              ],
            ),
            onEdit: () => _openEditor(i, pal),
            onDelete: () => _deleteWithUndo(i),
          ),
        for (final i in memos)
          _editorialRow(
            item: i,
            fresh: i.id == c.freshItemId,
            pal: pal,
            lead: Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.only(top: 8, left: 4),
              decoration: BoxDecoration(
                color: pal.accent,
                shape: BoxShape.circle,
              ),
            ),
            body: Text.rich(
              TextSpan(
                style: pal.serifStyle(size: 14),
                children: [
                  TextSpan(text: i.text),
                  ..._provenanceBadges(i, pal),
                ],
              ),
            ),
            onEdit: () => _openEditor(i, pal),
            onDelete: () => _deleteWithUndo(i),
            onArchive: () => _archiveWithUndo(i),
          ),
        if (archived.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: pal.muted),
              onPressed: () => setState(() => _showArchived = !_showArchived),
              icon: Icon(
                _showArchived ? Icons.expand_less_rounded : Icons.inventory_2_outlined,
                size: 18,
              ),
              label: Text('已归档 ${archived.length} 条'),
            ),
          ),
        if (_showArchived)
          for (final i in archived)
            _editorialRow(
              item: i,
              fresh: false,
              pal: pal,
              lead: const SizedBox(),
              body: Text(
                i.text,
                style: pal.serifStyle(size: 14, color: pal.muted),
              ),
              onEdit: () => _openEditor(i, pal),
              onDelete: () => _deleteWithUndo(i),
              onArchive: () => widget.controller.setMemoArchived(i, false),
              archiveLabel: '取消归档',
            ),
      ],
    );
  }

  Future<void> _archiveWithUndo(RingItem item) async {
    final controller = widget.controller;
    await controller.setMemoArchived(item, true);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('已归档，在备忘最下面能找到'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () => controller.setMemoArchived(item, false),
          ),
        ),
      );
  }

  Widget _buildTranscriptList(PendantController c, PaperPalette pal) {
    c.ensureTranscriptView();
    final lite = c.settings.trLite;
    final spk = c.settings.trSpeaker;
    // 按过滤条件从库里分页取来的（音乐、背景声不占「自己」的额度），新的在上
    final shown = c.trView
        .where((t) => transcriptVisible(t, speaker: spk, lite: lite))
        .toList()
        .reversed
        .toList();
    // 连着的音乐 / 唱歌句子并成一行，点开再看每一句
    bool isMusic(TranscriptLine t) => t.event == 'BGM' || t.event == 'Singing';
    final entries = <List<TranscriptLine>>[];
    for (final t in shown) {
      final last = entries.isEmpty ? null : entries.last;
      if (last != null && isMusic(t) && isMusic(last.first) && last.first.day == t.day) {
        last.add(t);
      } else {
        entries.add([t]);
      }
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _miniCheck(
                      label: '省流版',
                      value: lite,
                      pal: pal,
                      onTap: () =>
                          c.updateSettings(c.settings.copyWith(trLite: !lite)),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final opt in const [
                          ('all', '全部'),
                          ('me', '自己'),
                          ('others', '别人'),
                        ])
                          GestureDetector(
                            onTap: () => c.updateSettings(
                              c.settings.copyWith(trSpeaker: opt.$1),
                            ),
                            behavior: HitTestBehavior.opaque,
                            child: Container(
                              margin: const EdgeInsets.only(right: 4),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: spk == opt.$1 ? pal.accentSoft : pal.card,
                                border: Border.all(
                                  color: spk == opt.$1 ? pal.accent : pal.line,
                                ),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                opt.$2,
                                style: pal.typeStyle(
                                  size: 10.5,
                                  color: spk == opt.$1 ? pal.accent : pal.muted,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    _miniCheck(
                      label: '保存录音',
                      value: c.settings.keepAudio,
                      pal: pal,
                      onTap: () async {
                        if (c.settings.keepAudio) {
                          await c.updateSettings(c.settings.copyWith(keepAudio: false));
                          return;
                        }
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('开启本机录音保留？'),
                            content: Text(
                              '开启后仅在本机私有目录保留符合您声纹的机主原声片段（他人语音不保存原声），默认 ${c.settings.keepAudioDays} 天后自动删除，绝不上传云端。\n\n'
                              '${c.voiceEnrolled ? '' : '提示：您尚未录入声纹，建议先录入声纹以便自动过滤旁人声音。\n\n'}'
                              '请遵守当地法律法规，在与他人交谈或私密场所提前告知或随时关闭录音。',
                              style: const TextStyle(fontSize: 13.5, height: 1.5),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('暂不开启'),
                              ),
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: Text(
                                  '已知晓并开启',
                                  style: TextStyle(color: pal.accent, fontWeight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ),
                        );
                        if (ok == true) {
                          await c.updateSettings(c.settings.copyWith(keepAudio: true));
                        }
                      },
                    ),
                    if (c.settings.keepAudio)
                      GestureDetector(
                        // 点一下在 1 / 3 / 7 / 30 天之间切换
                        onTap: () {
                          const opts = [1, 3, 7, 30];
                          final i = opts.indexOf(c.settings.keepAudioDays);
                          c.updateSettings(
                            c.settings.copyWith(
                              keepAudioDays: opts[(i + 1) % opts.length],
                            ),
                          );
                        },
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 4,
                          ),
                          child: Text(
                            '留 ${c.settings.keepAudioDays} 天',
                            style: pal.typeStyle(size: 11, color: pal.accent),
                          ),
                        ),
                      ),
                    if (c.settings.keepAudio ||
                        c.transcripts.any((t) => t.audioPath != null))
                      GestureDetector(
                        // 点一下在「清晰人声 (GTCRN)」与「原声」之间切换，原声文件始终保留
                        onTap: () async {
                          final request = ++_playRequest;
                          await _player.stop();
                          if (mounted && request == _playRequest) {
                            setState(() {
                              _playing = null;
                              _preparingPlayback = false;
                              _denoisePlayback = !_denoisePlayback;
                            });
                          }
                        },
                        behavior: HitTestBehavior.opaque,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: _denoisePlayback ? pal.accentSoft : pal.card,
                            border: Border.all(
                              color: _denoisePlayback ? pal.accent : pal.line,
                            ),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _denoisePlayback ? '清晰人声' : '原声',
                            style: pal.typeStyle(
                              size: 10.5,
                              color: _denoisePlayback ? pal.accent : pal.muted,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${shown.length}${c.trViewEnd ? '' : '+'} 句',
                style: pal.typeStyle(size: 11),
              ),
            ],
          ),
        ),
        Expanded(
          child: shown.isEmpty && !c.trViewLoading && c.trViewEnd
              ? _emptyState('还没有转写', pal)
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 10),
                  itemCount: entries.length + 1,
                  itemBuilder: (context, idx) {
                    if (idx == entries.length) return _transcriptFooter(c, pal);
                    final group = entries[idx];
                    final t = group.first;
                    final prevDay = idx == 0 ? todayYmd() : entries[idx - 1].first.day;
                    final dayHeader = t.day == prevDay ? null : _transcriptDayHeader(t.day, pal);
                    Widget lineRow(TranscriptLine t) {
                    final isOther = !t.me || t.dropReason != null;
                    final why = t.dropReason != null
                        ? '⊘ ${t.dropReason}，已丢弃'
                        : t.ptt
                        ? '◉ 按键 ${t.secs}s'
                        : t.wake
                        ? '★ 指令'
                        : t.cont
                        ? '+ 接上指令'
                        : t.me
                        ? ''
                        : '不是你';
                    final sc = t.score == null
                        ? ''
                        : ' ${t.score!.toStringAsFixed(2)}';

                    final row = Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 5,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 60,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Text(
                                t.time,
                                style: pal.typeStyle(size: 11),
                              ),
                            ),
                          ),
                          Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: t.dropReason == null
                                  ? () => _showSpeakerCorrectionSheet(t, pal)
                                  : null,
                              child: Text.rich(
                                TextSpan(
                                  style: pal.serifStyle(
                                    size: 14,
                                    color: isOther ? pal.muted : pal.ink,
                                  ),
                                  children: [
                                    if (primaryBlobForLine(t) case final blob?)
                                      WidgetSpan(
                                        alignment: PlaceholderAlignment.middle,
                                        child: Padding(
                                          padding: const EdgeInsets.only(
                                            right: 5,
                                          ),
                                          child: BlobmojiIcon(blob, size: 17),
                                        ),
                                      ),
                                    TextSpan(text: t.text),
                                    if (why.isNotEmpty || sc.isNotEmpty)
                                      TextSpan(
                                        text: '  $why$sc',
                                        style: pal.typeStyle(size: 10.5),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (t.audioPath != null &&
                              File(t.audioPath!).existsSync())
                            IconButton(
                              tooltip: _playing == t.audioPath
                                  ? '停止'
                                  : (_denoisePlayback ? '听清晰人声' : '听原声'),
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 40,
                                minHeight: 40,
                              ),
                              onPressed: () => _togglePlay(t.audioPath!),
                              icon:
                                  _playing == t.audioPath && _preparingPlayback
                                  ? SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: pal.accent,
                                      ),
                                    )
                                  : Icon(
                                      _playing == t.audioPath
                                          ? Icons.stop_circle_outlined
                                          : Icons.play_circle_outline,
                                      size: 24,
                                      color: pal.accent,
                                    ),
                            ),
                        ],
                      ),
                    );
                    return row;
                    }

                    final Widget content;
                    if (group.length == 1) {
                      content = lineRow(t);
                    } else {
                      final key = t.id ?? t.hashCode;
                      final open = _openMusic.contains(key);
                      // shown 是新→旧，所以组里最后一句最早
                      final from = group.last.time.substring(0, 5);
                      final to = group.first.time.substring(0, 5);
                      content = Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          InkWell(
                            onTap: () => setState(() {
                              if (!_openMusic.remove(key)) _openMusic.add(key);
                            }),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 60,
                                    child: Text(to, style: pal.typeStyle(size: 11)),
                                  ),
                                  if (primaryBlobForLine(t) case final blob?)
                                    Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: BlobmojiIcon(blob, size: 17),
                                    ),
                                  Expanded(
                                    child: Text(
                                      '音乐 $from–$to · ${group.length} 句',
                                      style: pal.serifStyle(size: 14, color: pal.muted),
                                    ),
                                  ),
                                  Icon(
                                    open ? Icons.expand_less : Icons.expand_more,
                                    size: 20,
                                    color: pal.muted,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (open) ...group.map(lineRow),
                        ],
                      );
                    }
                    if (dayHeader == null) return content;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [dayHeader, content],
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _transcriptDayHeader(String day, PaperPalette pal) {
    final now = DateTime.now();
    final label = day == todayYmd(now)
        ? '今天'
        : day == todayYmd(now.subtract(const Duration(days: 1)))
        ? '昨天'
        : '${int.parse(day.substring(5, 7))}月${int.parse(day.substring(8, 10))}日';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Row(
        children: [
          Text(label, style: pal.typeStyle(size: 12, color: pal.accent)),
          const SizedBox(width: 8),
          Expanded(child: Divider(color: pal.line, height: 1)),
        ],
      ),
    );
  }

  /// 列表最底下：滑到这里就自动往前再取一页；到头了就说一声。
  Widget _transcriptFooter(PendantController c, PaperPalette pal) {
    if (!c.trViewEnd && !c.trViewLoading) {
      scheduleMicrotask(c.loadOlderTranscripts);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: c.trViewEnd
            ? Text('再往前就没有了', style: pal.typeStyle(size: 11))
            : SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: pal.accent),
              ),
      ),
    );
  }

  List<InlineSpan> _provenanceBadges(RingItem i, PaperPalette pal) {
    final out = <InlineSpan>[];
    if (i.source == 'passive') {
      out.add(TextSpan(text: ' 自动', style: pal.typeStyle(size: 10)));
    }
    if (i.history.isNotEmpty) {
      final edited = i.history.any((h) => h['by'] == '手动');
      out.add(
        TextSpan(
          text: edited ? ' 已编辑' : ' 已合并',
          style: pal.typeStyle(size: 10),
        ),
      );
    }
    return out;
  }

  Widget _editorialRow({
    required RingItem item,
    required bool fresh,
    required PaperPalette pal,
    required Widget lead,
    required Widget body,
    required VoidCallback onEdit,
    required VoidCallback onDelete,
    VoidCallback? onArchive,
    String archiveLabel = '归档',
    double leadWidth = 22,
  }) {
    final expanded = _expandedItem == item.id;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    void edit() {
      _closeActions();
      onEdit();
    }

    return TapRegion(
      enabled: expanded,
      onTapOutside: (_) => _closeActions(),
      child: Container(
        color: fresh ? pal.accentSoft : pal.card,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: item.kind == 'task' && companion.value.look.id != 'bingbing'
                ? null
                : Border(bottom: BorderSide(color: pal.line)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    SizedBox(width: leadWidth, child: lead),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Tooltip(
                        message: '编辑',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: edit,
                          child: Container(
                            alignment: Alignment.centerLeft,
                            constraints: const BoxConstraints(minHeight: 48),
                            child: body,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: expanded ? '收起操作' : '更多操作',
                      color: expanded ? pal.accent : pal.muted,
                      onPressed: () => setState(
                        () => _expandedItem = expanded ? null : item.id,
                      ),
                      icon: Icon(
                        expanded
                            ? Icons.close_rounded
                            : Icons.more_horiz_rounded,
                        size: 24,
                      ),
                    ),
                  ],
                ),
                AnimatedSize(
                  alignment: Alignment.topCenter,
                  duration: duration,
                  curve: Curves.easeOutCubic,
                  onEnd: () {
                    final target = _actionsKey.currentContext;
                    if (expanded &&
                        target != null &&
                        _expandedItem == item.id) {
                      Scrollable.ensureVisible(
                        target,
                        duration: duration,
                        alignmentPolicy:
                            ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                      );
                    }
                  },
                  child: expanded
                      ? Padding(
                          key: _actionsKey,
                          padding: const EdgeInsets.only(top: 6, bottom: 2),
                          child: Row(
                            children: [
                              _actionButton(delete: false, onPressed: edit),
                              const SizedBox(width: 4),
                              if (onArchive != null) ...[
                                _actionButton(
                                  delete: false,
                                  label: archiveLabel,
                                  icon: Icons.inventory_2_outlined,
                                  middle: true,
                                  onPressed: () {
                                    _closeActions();
                                    onArchive();
                                  },
                                ),
                                const SizedBox(width: 4),
                              ],
                              _actionButton(
                                delete: true,
                                onPressed: () {
                                  _closeActions();
                                  onDelete();
                                },
                              ),
                            ],
                          ),
                        )
                      : const SizedBox(width: double.infinity),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _actionButton({
    required bool delete,
    required VoidCallback onPressed,
    String? label,
    IconData? icon,
    bool middle = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    const outer = Radius.circular(24);
    const inner = Radius.circular(8);
    return Expanded(
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 48),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          backgroundColor: delete
              ? colors.errorContainer
              : colors.secondaryContainer,
          foregroundColor: delete
              ? colors.onErrorContainer
              : colors.onSecondaryContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.horizontal(
              left: delete || middle ? inner : outer,
              right: delete ? outer : inner,
            ),
          ),
        ),
        onPressed: onPressed,
        icon: Icon(
          icon ?? (delete ? Icons.delete_rounded : Icons.edit_rounded),
          size: 20,
        ),
        label: Text(
          label ?? (delete ? '删除' : '编辑'),
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
        ),
      ),
    );
  }

  Widget _miniCheck({
    required String label,
    required bool value,
    required PaperPalette pal,
    required VoidCallback onTap,
  }) => GestureDetector(
    onTap: onTap,
    behavior: HitTestBehavior.opaque,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 14,
          height: 14,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: value ? pal.accent : Colors.transparent,
            border: Border.all(
              color: value ? pal.accent : pal.muted,
              width: 1.1,
            ),
            borderRadius: BorderRadius.circular(16),
          ),
          child: value
              ? Text(
                  '✓',
                  style: TextStyle(fontSize: 9.5, height: 1.0, color: pal.card),
                )
              : null,
        ),
        const SizedBox(width: 6),
        Text(label, style: pal.serifStyle(size: 12.5, color: pal.muted)),
      ],
    ),
  );

  Widget _emptyState(String msg, PaperPalette pal) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.local_florist_rounded, size: 32, color: pal.accent),
          const SizedBox(height: 8),
          Text(
            msg,
            textAlign: TextAlign.center,
            style: pal.serifStyle(size: 15, color: pal.muted),
          ),
        ],
      ),
    ),
  );

  void _showSpeakerCorrectionSheet(TranscriptLine t, PaperPalette pal) {
    final c = widget.controller;
    final hasWav = t.audioPath != null && File(t.audioPath!).existsSync();
    final scoreText = t.score == null
        ? '未打分（短句/按键）'
        : '声纹得分 ${t.score!.toStringAsFixed(2)} · 当前门槛 ${c.settings.speakerThreshold.toStringAsFixed(2)}';
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: pal.paper,
      showDragHandle: true,
      // 超长段落也要能看到下面的按钮：面板可以变高、整体可滚动，原文框限高
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '说话人标记：${t.me ? '我' : '别人'}',
                style: pal.headStyle(size: 17),
              ),
              const SizedBox(height: 4),
              Text(scoreText, style: pal.typeStyle(size: 11.5, color: pal.muted)),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: pal.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: pal.line),
                ),
                constraints: const BoxConstraints(maxHeight: 150),
                child: SingleChildScrollView(
                  child: Text(t.text, style: pal.serifStyle(size: 14)),
                ),
              ),
              const SizedBox(height: 14),
              Text('语气（自动识别，认错了可以改）', style: pal.typeStyle(size: 11.5, color: pal.muted)),
              const SizedBox(height: 6),
              ToneChoices(
                current: t.emotion,
                singing: t.event == 'Singing' || t.event == 'BGM',
                onPick: (emo) async {
                  Navigator.pop(ctx);
                  await c.correctTranscriptEmotion(t, emo);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(emo == kSingingChoice
                            ? '已标成在唱歌，不再算语气'
                            : emo == 'NEUTRAL'
                            ? '已去掉语气标记'
                            : '语气已改为「${kEmotionBlobs[emo]!.label}」'),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  }
                },
              ),
              const SizedBox(height: 14),
              Text('说话人', style: pal.typeStyle(size: 11.5, color: pal.muted)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!t.me) ...[
                    HairlineButton(
                      label: hasWav ? '其实是我（并强化声纹）' : '其实是我',
                      palette: pal,
                      filled: true,
                      compact: true,
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await c.correctTranscriptSpeaker(
                          t,
                          isMe: true,
                          reinforceVoiceprint: hasWav,
                        );
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(hasWav ? '已改标为「我」并加入声纹模板' : '已改标为「我」'),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        }
                      },
                    ),
                    if (hasWav)
                      HairlineButton(
                        label: '仅改标为「我」',
                        palette: pal,
                        secondary: true,
                        compact: true,
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await c.correctTranscriptSpeaker(
                            t,
                            isMe: true,
                            reinforceVoiceprint: false,
                          );
                        },
                      ),
                  ] else ...[
                    HairlineButton(
                      label: '其实不是我（改为别人）',
                      palette: pal,
                      secondary: true,
                      compact: true,
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await c.correctTranscriptSpeaker(t, isMe: false);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(hasWav ? '已改标为「别人」，这句的原声已删除' : '已改标为「别人」'),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        }
                      },
                    ),
                    if (hasWav && c.speakerModelAvailable)
                      HairlineButton(
                        label: '把这句原声加入声纹模板',
                        palette: pal,
                        compact: true,
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await c.correctTranscriptSpeaker(
                            t,
                            isMe: true,
                            reinforceVoiceprint: true,
                          );
                        },
                      ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
