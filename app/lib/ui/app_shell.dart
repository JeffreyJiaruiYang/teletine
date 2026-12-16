import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ble/pendant_controller.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';
import 'common.dart';
import 'device_page.dart';
import 'item_editor_sheet.dart';
import 'onboarding.dart';
import 'ring_calendar.dart';
import 'transcript_page.dart';

/// 新版主框架：今天 / 回顾 / 收集箱 三个标签 + 顶部状态胶囊（进设备页）+ 底部随手记。
/// 第一次打开先走 3 步引导。旧版界面在 home_screen.dart，保留未删。
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.controller});

  final PendantController controller;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  static const _onboardKey = 'onboarded_v1';
  bool? _onboarded;
  String _tab = 'today';
  String _inboxFilter = 'memo';
  int? _dismissedId;
  bool _capturing = false;
  final _captureCtrl = TextEditingController();

  PendantController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _onboarded = p.getBool(_onboardKey) ?? false);
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    _captureCtrl.dispose();
    super.dispose();
  }

  Future<void> _finishOnboarding() async {
    (await SharedPreferences.getInstance()).setBool(_onboardKey, true);
    if (mounted) setState(() => _onboarded = true);
  }

  void _edit(RingItem item, PaperPalette pal) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => ItemEditorSheet(
          item: item,
          palette: pal,
          onSave: (text, kind, when, repeat) =>
              c.editItem(item, text: text, kind: kind, when: when, repeat: repeat),
        ),
      );

  Future<void> _confirmDelete(RingItem item, PaperPalette pal) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.card,
        content: Text('删掉「${item.text}」？', style: pal.serifStyle(size: 15)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('取消', style: pal.serifStyle(color: pal.muted))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text('删除', style: pal.serifStyle(color: pal.accent))),
        ],
      ),
    );
    if (ok == true) await c.deleteItem(item.id);
  }

  Future<void> _submitCapture() async {
    final t = _captureCtrl.text.trim();
    if (t.isEmpty) return;
    _captureCtrl.clear();
    FocusScope.of(context).unfocus();
    setState(() => _capturing = false);
    await c.captureManualText(t);
  }

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    if (_onboarded == null) return Scaffold(backgroundColor: pal.paper);
    if (_onboarded == false) return OnboardingFlow(controller: c, onDone: _finishOnboarding);

    final titles = {'today': '今天', 'review': '回顾', 'inbox': '收集箱'};
    return Scaffold(
      backgroundColor: pal.paper,
      body: SafeArea(
        child: Column(
          children: [
            _header(pal, titles[_tab]!),
            Expanded(
              child: switch (_tab) {
                'review' => _review(pal),
                'inbox' => _inbox(pal),
                _ => _today(pal),
              },
            ),
            _captureBar(pal),
            _tabBar(pal),
          ],
        ),
      ),
    );
  }

  // ---------------- 顶栏 ----------------
  Widget _header(PaperPalette pal, String title) {
    final connected = c.linkState == 'connected';
    final problem = !connected || !c.asrReady;
    final label = !connected
        ? (c.linkState == 'disconnected' ? '重连中…' : '找吊坠…')
        : !c.asrReady
            ? '转写未就绪'
            : '在听${c.battery != null ? ' · ${c.battery}%' : ''}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 14, 8),
      child: Row(
        children: [
          Expanded(child: Text(title, style: pal.headStyle(size: 26))),
          GestureDetector(
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(controller: c))),
            behavior: HitTestBehavior.opaque,
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: problem ? pal.accentSoft : pal.card,
                border: Border.all(color: problem ? pal.accent : pal.line),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: problem ? pal.accent : const Color(0xFF3E9B6B)),
                  ),
                  const SizedBox(width: 6),
                  Text(label, style: pal.typeStyle(size: 12, color: pal.ink, letterSpacing: 0.2)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------- 今天 ----------------
  Widget _today(PaperPalette pal) {
    final now = DateTime.now();
    final today = todayYmd(now);
    final items = c.items;

    // 刚记下：最近 30 分钟内新建的那条，没被点过「对的」
    RingItem? recent;
    for (final i in items.reversed) {
      if (i.kind == 'pending') continue;
      final t = DateTime.tryParse(i.time.replaceFirst(' ', 'T'));
      if (t != null && now.difference(t).inMinutes <= 30) {
        recent = i;
      }
      break;
    }
    if (recent != null && recent.id == _dismissedId) recent = null;

    final oneOff = items.where((i) {
      if (i.kind != 'task' || (i.repeat != null && i.repeat!.isNotEmpty)) return false;
      final w = i.when;
      if (w == null || w.length < 10) return false;
      final d = w.substring(0, 10);
      if (i.done) return (i.doneAt ?? '').startsWith(today);
      return d.compareTo(today) <= 0;
    }).toList()
      ..sort((a, b) {
        final x = (a.doneNow() ? 1 : 0) - (b.doneNow() ? 1 : 0);
        return x != 0 ? x : (a.when ?? '').compareTo(b.when ?? '');
      });
    final habits = items.where((i) => i.kind == 'task' && i.repeat != null && i.repeat!.isNotEmpty).toList();
    final logs = items.where((i) => i.kind == 'log' && i.time.startsWith(today)).toList().reversed.toList();
    final h = c.heard;
    final empty = recent == null && oneOff.isEmpty && habits.isEmpty && logs.isEmpty;

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
      children: [
        Text(dateHeadline(now), style: pal.typeStyle(size: 12)),
        const SizedBox(height: 14),
        if (h.busy && !h.isDefault) ...[
          PaperCard(
            pal: pal,
            highlight: true,
            child: Text('听到了：${h.text}  · 整理中…', style: pal.serifStyle(size: 14, color: pal.muted)),
          ),
          const SizedBox(height: 14),
        ],
        if (recent != null) ...[_recentCard(recent, pal), const SizedBox(height: 22)],
        if (empty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Text(
              '今天还没有东西。\n试着对吊坠说「${c.settings.primaryWakeWord}，提醒我……」',
              textAlign: TextAlign.center,
              style: pal.serifStyle(size: 14.5, color: pal.muted, height: 1.8),
            ),
          ),
        if (oneOff.isNotEmpty) ...[
          SectionTitle('今天要做', pal: pal, count: oneOff.where((i) => !i.doneNow()).length),
          PaperCard(
            pal: pal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(children: [
              for (var k = 0; k < oneOff.length; k++) _taskRow(oneOff[k], pal, last: k == oneOff.length - 1),
            ]),
          ),
          const SizedBox(height: 22),
        ],
        if (habits.isNotEmpty) ...[
          SectionTitle('习惯', pal: pal),
          PaperCard(
            pal: pal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(children: [
              for (var k = 0; k < habits.length; k++) _habitRow(habits[k], pal, now, last: k == habits.length - 1),
            ]),
          ),
          const SizedBox(height: 22),
        ],
        if (logs.isNotEmpty) ...[
          SectionTitle('今天的记录', pal: pal, count: logs.length),
          PaperCard(
            pal: pal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(children: [
              for (var k = 0; k < logs.length; k++) _logRow(logs[k], pal, last: k == logs.length - 1),
            ]),
          ),
        ],
      ],
    );
  }

  Widget _recentCard(RingItem i, PaperPalette pal) {
    final said = i.said.isNotEmpty ? i.said.first : '';
    final wl = whenLabel(i);
    return PaperCard(
      pal: pal,
      highlight: true,
      grain: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('刚记下 · ${hhmmOf(i.time)}', style: pal.typeStyle(size: 11.5, color: pal.accent)),
          const SizedBox(height: 8),
          Row(children: [
            KindChip(i.kind, pal: pal),
            if (wl.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(wl, style: pal.typeStyle(size: 12, color: pal.ink)),
            ],
          ]),
          const SizedBox(height: 6),
          Text(i.text, style: pal.serifStyle(size: 19, weight: FontWeight.w600, height: 1.35)),
          if (said.isNotEmpty && said != i.text) ...[
            const SizedBox(height: 6),
            Text('原话：「$said」', style: pal.serifStyle(size: 12.5, color: pal.muted)),
          ],
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: HairlineButton(label: '改一下', palette: pal, secondary: true, onPressed: () => _edit(i, pal))),
            const SizedBox(width: 8),
            Expanded(child: HairlineButton(label: '对的', palette: pal, filled: true, onPressed: () => setState(() => _dismissedId = i.id))),
          ]),
        ],
      ),
    );
  }

  Widget _check(bool on, PaperPalette pal, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? pal.accent : Colors.transparent,
              border: Border.all(color: on ? pal.accent : pal.muted.withValues(alpha: 0.7), width: 1.3),
              borderRadius: BorderRadius.circular(10),
            ),
            child: on ? Icon(Icons.check, size: 13, color: pal.card) : null,
          ),
        ),
      );

  Widget _rowShell({required PaperPalette pal, required bool last, required List<Widget> children, VoidCallback? onTap, VoidCallback? onLong}) =>
      GestureDetector(
        onTap: onTap,
        onLongPress: onLong,
        behavior: HitTestBehavior.opaque,
        child: Container(
          constraints: const BoxConstraints(minHeight: 50),
          decoration: BoxDecoration(border: last ? null : Border(bottom: BorderSide(color: pal.line))),
          child: Row(children: children),
        ),
      );

  Widget _taskRow(RingItem i, PaperPalette pal, {bool last = false}) {
    final done = i.doneNow();
    return _rowShell(
      pal: pal,
      last: last,
      onTap: () => _edit(i, pal),
      onLong: () => _confirmDelete(i, pal),
      children: [
        _check(done, pal, () => c.toggleItemDone(i)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(i.text,
              style: pal.serifStyle(size: 15, color: done ? pal.muted : pal.ink, decoration: done ? TextDecoration.lineThrough : null)),
        ),
        const SizedBox(width: 8),
        Text(whenLabel(i), style: pal.typeStyle(size: 12, color: isOverdue(i) ? pal.accent : pal.muted)),
      ],
    );
  }

  Widget _habitRow(RingItem i, PaperPalette pal, DateTime now, {bool last = false}) {
    final done = i.doneNow();
    String sub;
    if (done) {
      final s = i.streak();
      sub = s > 1 ? '今天已完成 · 连续 $s 天' : '今天已完成';
    } else if (i.doneDates.isEmpty) {
      sub = '还没开始';
    } else {
      final lastDone = (List.of(i.doneDates)..sort()).last;
      final gap = DateTime(now.year, now.month, now.day).difference(DateTime.parse(lastDone)).inDays;
      sub = gap <= 1 ? '昨天做过' : '已经 $gap 天没做了';
    }
    return _rowShell(
      pal: pal,
      last: last,
      onTap: () => _edit(i, pal),
      onLong: () => _confirmDelete(i, pal),
      children: [
        _check(done, pal, () => c.toggleItemDone(i)),
        const SizedBox(width: 6),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(i.text, style: pal.serifStyle(size: 15)),
              Text(sub, style: pal.typeStyle(size: 11, color: sub.startsWith('已经') ? pal.accent : pal.muted)),
            ],
          ),
        ),
        Text(kRepeatLabels[i.repeat] ?? '', style: pal.typeStyle(size: 11.5)),
      ],
    );
  }

  Widget _logRow(RingItem i, PaperPalette pal, {bool last = false}) {
    RingItem? task;
    if (i.completes != null) {
      for (final t in c.items) {
        if (t.id == i.completes) task = t;
      }
    }
    return _rowShell(
      pal: pal,
      last: last,
      onTap: () => _edit(i, pal),
      onLong: () => _confirmDelete(i, pal),
      children: [
        SizedBox(width: 46, child: Text(hhmmOf(i.time), style: pal.typeStyle(size: 12))),
        Expanded(
          child: Text.rich(TextSpan(style: pal.serifStyle(size: 14.5), children: [
            TextSpan(text: i.text),
            if (task != null) TextSpan(text: '  ✓ ${task.text}', style: pal.serifStyle(size: 12.5, color: pal.accent)),
          ])),
        ),
      ],
    );
  }

  // ---------------- 回顾 ----------------
  Widget _review(PaperPalette pal) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
          child: Row(
            children: [
              Text('一天一圈 · 点任意一天看当天', style: pal.typeStyle(size: 11.5)),
              const Spacer(),
              GestureDetector(
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => TranscriptPage(controller: c))),
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                  child: Text('今天的原始转写 ›', style: pal.serifStyle(size: 13, color: pal.accent)),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: RingCalendarView(
            controller: c,
            palette: pal,
            onEditItem: (i) => _edit(i, pal),
            onDeleteItem: (i) => _confirmDelete(i, pal),
          ),
        ),
      ],
    );
  }

  // ---------------- 收集箱 ----------------
  Widget _inbox(PaperPalette pal) {
    final items = c.items;
    final pending = items.where((i) => i.kind == 'pending').toList().reversed.toList();
    final memos = items.where((i) => i.kind == 'memo' && !i.done).toList().reversed.toList();
    final tasks = items.where((i) => i.kind == 'task' && !i.doneNow()).toList()
      ..sort((a, b) => (a.when ?? '9').compareTo(b.when ?? '9'));
    final filters = [
      ('memo', '备忘 ${memos.length}'),
      ('task', '全部任务 ${tasks.length}'),
      ('pending', '待整理 ${pending.length}'),
    ];
    final list = switch (_inboxFilter) { 'task' => tasks, 'pending' => pending, _ => memos };

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
      children: [
        if (pending.isNotEmpty) ...[
          PaperCard(
            pal: pal,
            highlight: true,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    c.settings.apiConfigured
                        ? '${pending.length} 条还没整理，会自动补上'
                        : '${pending.length} 条还没整理：当时没有可用的整理方式',
                    style: pal.serifStyle(size: 13.5),
                  ),
                ),
                const SizedBox(width: 8),
                HairlineButton(
                  label: c.settings.apiConfigured ? '现在整理' : '去设置',
                  palette: pal,
                  compact: true,
                  onPressed: c.settings.apiConfigured
                      ? c.flushPending
                      : () => Navigator.push(context, MaterialPageRoute(builder: (_) => DevicePage(controller: c))),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        Wrap(
          spacing: 8,
          children: [
            for (final f in filters)
              GestureDetector(
                onTap: () => setState(() => _inboxFilter = f.$1),
                behavior: HitTestBehavior.opaque,
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _inboxFilter == f.$1 ? pal.ink : pal.card,
                    border: Border.all(color: _inboxFilter == f.$1 ? pal.ink : pal.line),
                    borderRadius: BorderRadius.circular(17),
                  ),
                  child: Text(f.$2, style: pal.serifStyle(size: 13, color: _inboxFilter == f.$1 ? pal.paper : pal.muted)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Text('这里还是空的', textAlign: TextAlign.center, style: pal.serifStyle(size: 14, color: pal.muted)),
          )
        else
          PaperCard(
            pal: pal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(children: [
              for (var k = 0; k < list.length; k++)
                _inboxFilter == 'task' ? _taskRow(list[k], pal, last: k == list.length - 1) : _noteRow(list[k], pal, last: k == list.length - 1),
            ]),
          ),
        const SizedBox(height: 10),
        Text('点一条可以修改，长按删除', textAlign: TextAlign.center, style: pal.typeStyle(size: 11)),
      ],
    );
  }

  Widget _noteRow(RingItem i, PaperPalette pal, {bool last = false}) => _rowShell(
        pal: pal,
        last: last,
        onTap: () => _edit(i, pal),
        onLong: () => _confirmDelete(i, pal),
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(i.text, style: pal.serifStyle(size: 14.5)),
                  const SizedBox(height: 2),
                  Text('${i.kind == 'pending' ? '原话 · ' : ''}${i.time}', style: pal.typeStyle(size: 11)),
                ],
              ),
            ),
          ),
        ],
      );

  // ---------------- 底部：随手记 + 标签 ----------------
  Widget _captureBar(PaperPalette pal) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
      child: _capturing
          ? Row(children: [
              Expanded(
                child: TextField(
                  controller: _captureCtrl,
                  autofocus: true,
                  style: pal.serifStyle(size: 14.5),
                  onSubmitted: (_) => _submitCapture(),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: pal.card,
                    hintText: '记一句闪念 / 任务 / 刚做完的事',
                    hintStyle: pal.serifStyle(size: 13.5, color: pal.muted),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide(color: pal.line)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide(color: pal.line)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide(color: pal.accent)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              HairlineButton(label: '记下', palette: pal, filled: true, onPressed: _submitCapture),
            ])
          : GestureDetector(
              onTap: () => setState(() => _capturing = true),
              behavior: HitTestBehavior.opaque,
              child: Container(
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(color: pal.card, border: Border.all(color: pal.line), borderRadius: BorderRadius.circular(22)),
                child: Row(children: [
                  Text('+', style: pal.typeStyle(size: 16, color: pal.accent)),
                  const SizedBox(width: 8),
                  Text('随手记一条…', style: pal.serifStyle(size: 14, color: pal.muted)),
                ]),
              ),
            ),
    );
  }

  Widget _tabBar(PaperPalette pal) {
    final tabs = [('today', '今天'), ('review', '回顾'), ('inbox', '收集箱')];
    final pendingDot = c.pendingCount > 0;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
      child: Row(
        children: [
          for (final t in tabs)
            Expanded(
              child: GestureDetector(
                onTap: () => setState(() {
                  _tab = t.$1;
                  _capturing = false;
                }),
                behavior: HitTestBehavior.opaque,
                child: SizedBox(
                  height: 48,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(width: 22, height: 2.5, color: _tab == t.$1 ? pal.accent : Colors.transparent),
                      const SizedBox(height: 6),
                      Text(
                        '${t.$2}${t.$1 == 'inbox' && pendingDot ? ' ·' : ''}',
                        style: pal.serifStyle(
                          size: 13.5,
                          weight: _tab == t.$1 ? FontWeight.w700 : FontWeight.w400,
                          color: _tab == t.$1 ? pal.accent : pal.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
