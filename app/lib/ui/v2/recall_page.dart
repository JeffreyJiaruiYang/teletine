import 'package:flutter/material.dart';

import '../../ble/pendant_controller.dart';
import '../../models/app_models.dart';
import '../../search/local_search.dart';
import '../../theme/paper_theme.dart';

/// 搜索 = 转写页。不输入关键词时直接显示某一天的全部原文；
/// 输入关键词就在当前条件里搜索。条件可叠加：日期范围、谁说的、唤醒词。
class RecallPage extends StatefulWidget {
  const RecallPage({super.key, required this.controller});
  final PendantController controller;

  @override
  State<RecallPage> createState() => _RecallPageState();
}

enum _Range { day, week, all }

class _Line {
  _Line(this.id, this.day, this.time, this.text, this.me, this.wake, this.event);
  final int id;
  final String day, time;
  String text;
  final bool me, wake;
  final String? event;
}

class _RecallPageState extends State<RecallPage> {
  PendantController get c => widget.controller;
  final _queryCtrl = TextEditingController();
  _Range _range = _Range.day;
  DateTime _day = DateTime.now();
  String _speaker = 'all'; // all | me | others
  bool _wakeOnly = false;
  List<_Line> _lines = [];
  bool _loading = false;
  int _req = 0;

  static const _wd = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  DateTime get _d0 => DateTime(_day.year, _day.month, _day.day);

  Future<void> _load() async {
    final req = ++_req;
    setState(() => _loading = true);
    final words = _queryCtrl.text
        .trim()
        .toLowerCase()
        .split(RegExp(r'[\s，、,]+'))
        .where((t) => t.isNotEmpty)
        .toList();
    final where = <String>[LocalSearch.visible];
    final args = <Object>[];
    switch (_range) {
      case _Range.day:
        where.add('day = ?');
        args.add(todayYmd(_d0));
      case _Range.week:
        final now = DateTime.now();
        where.add('day >= ?');
        args.add(todayYmd(DateTime(now.year, now.month, now.day - 6)));
      case _Range.all:
        break;
    }
    if (_speaker == 'me') where.add('me = 1');
    if (_speaker == 'others') where.add('me = 0');
    if (_wakeOnly) where.add('wake = 1');
    for (final w in words) {
      where.add('instr(lower(text), ?) > 0');
      args.add(w);
    }
    final searching = words.isNotEmpty;
    final db = await c.db.db;
    final rows = await db.rawQuery(
      'SELECT id, day, time, text, me, wake, event FROM transcripts '
      'WHERE ${where.join(' AND ')} '
      'ORDER BY day ${searching || _range != _Range.day ? 'DESC' : 'ASC'}, time ${searching || _range != _Range.day ? 'DESC' : 'ASC'} '
      'LIMIT 800',
      args,
    );
    if (!mounted || req != _req) return;
    setState(() {
      _loading = false;
      _lines = [
        for (final r in rows)
          _Line(
            r['id'] as int,
            r['day'] as String,
            r['time'] as String,
            r['text'] as String,
            (r['me'] as num? ?? 1) != 0,
            (r['wake'] as num? ?? 0) != 0,
            r['event'] as String?,
          ),
      ];
    });
  }

  void _shiftDay(int delta) {
    final next = _d0.add(Duration(days: delta));
    final today = DateTime.now();
    if (next.isAfter(DateTime(today.year, today.month, today.day))) return;
    setState(() {
      _range = _Range.day;
      _day = next;
    });
    _load();
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _d0,
      firstDate: DateTime(2024),
      lastDate: now,
    );
    if (d == null) return;
    setState(() {
      _range = _Range.day;
      _day = d;
    });
    _load();
  }

  String _dayLabel(String ymd) {
    final now = DateTime.now();
    if (ymd == todayYmd(now)) return '今天';
    if (ymd == todayYmd(DateTime(now.year, now.month, now.day - 1))) return '昨天';
    final d = DateTime.tryParse(ymd);
    return d == null ? ymd : '${d.month} 月 ${d.day} 日 · 周${_wd[d.weekday - 1]}';
  }

  Future<void> _keep(_Line l) async {
    final id = await c.db.nextItemId();
    await c.db.upsertItem(RingItem(
      id: id,
      kind: 'log',
      text: l.text,
      time: '${l.day} ${l.time.length >= 5 ? l.time.substring(0, 5) : l.time}',
      source: 'manual',
      said: [l.text],
    ));
    await c.reloadAllData();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已留到主页')));
  }

  Future<void> _editText(_Line l) async {
    final ctrl = TextEditingController(text: l.text);
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('改一下原话'),
        content: TextField(controller: ctrl, maxLines: null, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    ctrl.dispose();
    if (next == null || next.isEmpty || next == l.text) return;
    await c.db.updateTranscriptText(l.id, next);
    if (mounted) setState(() => l.text = next);
  }

  Future<void> _delete(_Line l) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这句原话？'),
        content: const Text('删除后无法恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    await c.db.deleteTranscript(l.id);
    if (mounted) setState(() => _lines.remove(l));
  }

  void _actions(_Line l) => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              leading: const Icon(Icons.push_pin_outlined),
              title: const Text('留到主页'),
              onTap: () {
                Navigator.pop(ctx);
                _keep(l);
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('改错字'),
              onTap: () {
                Navigator.pop(ctx);
                _editText(l);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: const Text('删除'),
              onTap: () {
                Navigator.pop(ctx);
                _delete(l);
              },
            ),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final pal = PaperPalette.of(context);
    final grouped = _range != _Range.day || _queryCtrl.text.trim().isNotEmpty;
    final children = <Widget>[];
    String? lastDay;
    for (final l in _lines) {
      if (grouped && l.day != lastDay) {
        lastDay = l.day;
        children.add(Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
          child: Text(_dayLabel(l.day), style: pal.typeStyle(size: 12, weight: FontWeight.w700)),
        ));
      }
      children.add(_lineTile(l, pal));
    }

    return Scaffold(
      backgroundColor: pal.paper,
      appBar: AppBar(
        backgroundColor: pal.paper,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextField(
            controller: _queryCtrl,
            textInputAction: TextInputAction.search,
            onChanged: (_) => _load(),
            style: pal.serifStyle(size: 15),
            decoration: InputDecoration(
              hintText: '搜索原话…',
              hintStyle: pal.serifStyle(size: 15, color: pal.muted),
              border: InputBorder.none,
              suffixIcon: _queryCtrl.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      onPressed: () {
                        _queryCtrl.clear();
                        _load();
                      },
                    ),
            ),
          ),
        ),
      ),
      body: Column(children: [
        _filters(pal),
        Expanded(
          child: _lines.isEmpty
              ? Center(
                  child: Text(
                    _loading ? '' : (grouped ? '没有找到' : '这一天很安静'),
                    style: pal.serifStyle(size: 13.5, color: pal.muted),
                  ),
                )
              : ListView(padding: const EdgeInsets.only(bottom: 32), children: children),
        ),
      ]),
    );
  }

  Widget _filters(PaperPalette pal) {
    Widget chip(String label, bool on, VoidCallback tap) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ChoiceChip(
            label: Text(label),
            selected: on,
            onSelected: (_) => tap(),
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
          ),
        );
    final dayText = _range == _Range.day ? _dayLabel(todayYmd(_d0)) : '某天';
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
      child: Row(children: [
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.chevron_left_rounded),
          onPressed: () => _shiftDay(-1),
        ),
        chip(dayText, _range == _Range.day, _pickDay),
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.chevron_right_rounded),
          onPressed: () => _shiftDay(1),
        ),
        chip('近七天', _range == _Range.week, () {
          setState(() => _range = _Range.week);
          _load();
        }),
        chip('全部', _range == _Range.all, () {
          setState(() => _range = _Range.all);
          _load();
        }),
        const SizedBox(width: 8),
        chip('我', _speaker == 'me', () {
          setState(() => _speaker = _speaker == 'me' ? 'all' : 'me');
          _load();
        }),
        chip('别人', _speaker == 'others', () {
          setState(() => _speaker = _speaker == 'others' ? 'all' : 'others');
          _load();
        }),
        chip('唤醒词', _wakeOnly, () {
          setState(() => _wakeOnly = !_wakeOnly);
          _load();
        }),
      ]),
    );
  }

  Widget _lineTile(_Line l, PaperPalette pal) {
    final ev = l.event == null ? null : soundLabels[l.event];
    return InkWell(
      onLongPress: () => _actions(l),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 7, 20, 7),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: 44,
            child: Text(
              l.time.length >= 5 ? l.time.substring(0, 5) : l.time,
              style: pal.typeStyle(size: 11),
            ),
          ),
          Expanded(
            child: Text.rich(
              TextSpan(children: [
                if (!l.me)
                  TextSpan(text: '别人  ', style: pal.typeStyle(size: 11, color: pal.accent)),
                if (l.wake)
                  TextSpan(text: '唤醒  ', style: pal.typeStyle(size: 11, color: pal.accent)),
                if (ev != null)
                  TextSpan(text: '$ev  ', style: pal.typeStyle(size: 11, color: pal.accent)),
                TextSpan(
                  text: l.text,
                  style: pal.serifStyle(size: 14, color: l.me ? pal.ink : pal.muted),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
