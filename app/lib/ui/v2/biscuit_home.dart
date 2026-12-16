import 'package:flutter/material.dart';

import '../../ble/pendant_controller.dart';
import '../../models/app_models.dart';
import '../../theme/paper_theme.dart';
import '../device_page.dart';
import '../item_editor_sheet.dart';
import '../mascot.dart';
import 'recall_page.dart';
import 'settings_menu.dart';

/// 极简主页：饼饼 + 用户留下的所有东西（任务 / 备忘 / 记录 / 饼饼挑的🐾）。
/// 情绪、声音事件等只作为饼饼说话的素材，不进这个列表。
class BiscuitHome extends StatefulWidget {
  const BiscuitHome({super.key, required this.controller});
  final PendantController controller;

  @override
  State<BiscuitHome> createState() => _BiscuitHomeState();
}

class _BiscuitHomeState extends State<BiscuitHome> {
  PendantController get c => widget.controller;
  final _captureCtrl = TextEditingController();
  int _completions = 0;
  bool _complianceShown = false;

  static const _wd = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeCompliance());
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

  void _maybeCompliance() {
    if (!mounted || _complianceShown || c.settings.complianceAck) return;
    _complianceShown = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('隐私与合法使用告知'),
        content: const Text(
          '声音与转写全部在本机离线处理与存储，原始音频永不上传云端。\n\n'
          '请尊重他人隐私：与他人交谈、会议或受限场所使用时，请遵守当地法律法规并提前告知对方。',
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

  bool _pickedByFriend(RingItem i) => i.passive || i.source == 'passive';

  Future<void> _submit() async {
    final t = _captureCtrl.text.trim();
    if (t.isEmpty) return;
    _captureCtrl.clear();
    FocusScope.of(context).unfocus();
    await c.captureManualText(t);
  }

  Future<void> _toggle(RingItem i) async {
    final wasDone = i.doneNow();
    await c.toggleItemDone(i);
    if (!wasDone && mounted) setState(() => _completions++);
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

  Future<void> _delete(RingItem item) async {
    await c.deleteItem(item.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: const Text('已删除'),
        action: SnackBarAction(label: '撤销', onPressed: () => c.restoreItem(item)),
      ));
  }

  void _itemActions(RingItem item, PaperPalette pal) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('修改（文字 / 类型 / 时间）'),
              onTap: () {
                Navigator.pop(ctx);
                _edit(item, pal);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: const Text('删除'),
              onTap: () {
                Navigator.pop(ctx);
                _delete(item);
              },
            ),
          ]),
        ),
      );

  void _paw() {
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(const SnackBar(
        content: Text('🐾 饼饼：我很喜欢这条嘛'),
        duration: Duration(milliseconds: 1800),
      ));
  }

  /// 未完成任务置顶；其余按天倒序，已完成任务沉到当天底部。
  (List<RingItem>, List<(String, List<RingItem>)>) _arrange() {
    final visible = c.items
        .where((i) => i.kind == 'task' || (i.kind == 'memo' && !i.done) || i.kind == 'log')
        .toList();
    final open = visible.where((i) => i.kind == 'task' && !i.doneNow()).toList()
      ..sort((a, b) => (a.when ?? a.time).compareTo(b.when ?? b.time));
    final rest = visible.where((i) => !(i.kind == 'task' && !i.doneNow())).toList();
    final byDay = <String, List<RingItem>>{};
    for (final i in rest) {
      final day = i.time.length >= 10 ? i.time.substring(0, 10) : i.time;
      byDay.putIfAbsent(day, () => []).add(i);
    }
    final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
    return (
      open,
      [
        for (final d in days)
          (
            d,
            byDay[d]!
              ..sort((a, b) {
                final ad = a.kind == 'task' ? 1 : 0, bd = b.kind == 'task' ? 1 : 0;
                return ad != bd ? ad.compareTo(bd) : b.time.compareTo(a.time);
              }),
          ),
      ],
    );
  }

  String _dayLabel(String ymd) {
    final now = DateTime.now();
    final today = todayYmd(now);
    final yest = todayYmd(DateTime(now.year, now.month, now.day - 1));
    if (ymd == today) return '今天';
    if (ymd == yest) return '昨天';
    final d = DateTime.tryParse(ymd);
    return d == null ? ymd : '${d.month} 月 ${d.day} 日 · 周${_wd[d.weekday - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final now = DateTime.now();
    final (open, groups) = _arrange();
    final empty = open.isEmpty && groups.isEmpty;

    return Scaffold(
      backgroundColor: pal.paper,
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _header(pal, now)),
            SliverToBoxAdapter(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.only(top: 4, bottom: 6),
                  child: MascotFriend(controller: c, size: 128, completions: _completions),
                ),
              ),
            ),
            SliverToBoxAdapter(child: _capture(pal)),
            if (empty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(28, 28, 28, 0),
                  child: Text(
                    '还没有留下什么。\n对饼饼说「${c.settings.wakeWords.split(RegExp(r'[,，]')).first.trim()}」，或者在上面写一句。',
                    textAlign: TextAlign.center,
                    style: pal.serifStyle(size: 13.5, color: pal.muted, height: 1.7),
                  ),
                ),
              ),
            if (open.isNotEmpty) ...[
              SliverToBoxAdapter(child: _groupTitle('待完成', pal)),
              SliverList.list(children: [for (final i in open) _row(i, pal)]),
            ],
            for (final (day, list) in groups) ...[
              SliverToBoxAdapter(child: _groupTitle(_dayLabel(day), pal)),
              SliverList.list(children: [for (final i in list) _row(i, pal)]),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ],
        ),
      ),
    );
  }

  Widget _header(PaperPalette pal, DateTime now) {
    final connected = c.linkState == 'connected';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 8, 0),
      child: Row(children: [
        Text('${now.month} 月 ${now.day} 日  周${_wd[now.weekday - 1]}', style: pal.headStyle(size: 20)),
        const Spacer(),
        InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => DevicePage(controller: c)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: connected ? const Color(0xFF6DBE6D) : pal.line,
                ),
              ),
              if (connected && c.battery != null) ...[
                const SizedBox(width: 6),
                if (c.batteryCharging)
                  Icon(Icons.battery_charging_full_rounded, size: 14, color: pal.ink),
                Text(
                  '${c.battery}%',
                  style: pal.typeStyle(size: 12, color: pal.ink),
                ),
              ],
            ]),
          ),
        ),
        IconButton(
          tooltip: '搜索原话',
          icon: Icon(Icons.search_rounded, color: pal.ink),
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => RecallPage(controller: c)),
          ),
        ),
        IconButton(
          tooltip: '设置',
          icon: Icon(Icons.settings_outlined, color: pal.ink),
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => SettingsMenuPage(controller: c)),
          ),
        ),
      ]),
    );
  }

  Widget _capture(PaperPalette pal) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 6),
        child: Container(
          padding: const EdgeInsets.only(left: 14, right: 4),
          decoration: BoxDecoration(
            color: pal.card,
            border: Border.all(color: pal.line),
            borderRadius: BorderRadius.circular(22),
          ),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _captureCtrl,
                onSubmitted: (_) => _submit(),
                textInputAction: TextInputAction.done,
                style: pal.serifStyle(size: 14),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  hintText: '记一笔…',
                  hintStyle: pal.serifStyle(size: 14, color: pal.muted),
                ),
              ),
            ),
            IconButton(
              icon: Icon(Icons.arrow_upward_rounded, color: pal.accent),
              onPressed: _submit,
            ),
          ]),
        ),
      );

  Widget _groupTitle(String t, PaperPalette pal) => Padding(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 6),
        child: Text(t, style: pal.typeStyle(size: 12, weight: FontWeight.w700)),
      );

  Widget _row(RingItem i, PaperPalette pal) {
    final done = i.kind == 'task' && i.doneNow();
    final picked = _pickedByFriend(i);
    final Widget lead = switch (i.kind) {
      'task' => GestureDetector(
          onTap: () => _toggle(i),
          child: Icon(
            done ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
            size: 22,
            color: done ? pal.muted : pal.ink,
          ),
        ),
      'memo' => Icon(Icons.star_rounded, size: 21, color: pal.accent),
      _ => const SizedBox(width: 22),
    };
    final sub = <String>[
      if (i.time.length >= 16) i.time.substring(11, 16),
      if (i.kind == 'task' && i.when != null && i.when!.isNotEmpty) '⏰ ${i.when}',
      if (i.repeat != null && kRepeatLabels.containsKey(i.repeat)) kRepeatLabels[i.repeat]!,
    ];
    return InkWell(
      onTap: () => _edit(i, pal),
      onLongPress: () => _itemActions(i, pal),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 16, 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: lead),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                i.text,
                style: pal.serifStyle(
                  size: 14.5,
                  color: done ? pal.muted : pal.ink,
                  decoration: done ? TextDecoration.lineThrough : null,
                ),
              ),
              if (sub.isNotEmpty)
                Text(sub.join('  ·  '), style: pal.typeStyle(size: 11)),
            ]),
          ),
          if (picked)
            GestureDetector(
              onTap: _paw,
              child: const Padding(
                padding: EdgeInsets.only(left: 8, top: 1),
                child: Text('🐾', style: TextStyle(fontSize: 17)),
              ),
            ),
        ]),
      ),
    );
  }
}
