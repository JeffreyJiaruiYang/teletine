import 'dart:io';
import 'dart:math' as math;

import '../audio/clip_player.dart';
import '../audio/replay_gate.dart';
import 'package:flutter/material.dart';

import '../ble/pendant_controller.dart';
import '../models/app_models.dart';
import '../theme/paper_theme.dart';
import 'blobmoji.dart';
import 'journal.dart';

class RingCalendarView extends StatefulWidget {
  const RingCalendarView({
    super.key,
    required this.controller,
    required this.palette,
    required this.onEditItem,
    required this.onDeleteItem,
    this.journal = false,
    this.onOpenSounds,
  });

  final bool journal;
  final VoidCallback? onOpenSounds;
  final PendantController controller;
  final PaperPalette palette;
  final void Function(RingItem item) onEditItem;
  final void Function(RingItem item) onDeleteItem;

  @override
  State<RingCalendarView> createState() => _RingCalendarViewState();
}

class _RingCalendarViewState extends State<RingCalendarView> {
  late DateTime _month;
  late String _selectedDay;
  DayVoiceData? _dayVoice;
  bool _loadingVoice = false;
  String? _summarizingDay;
  String? _sumError;
  final Set<String> _autoTriedDays = {};

  List<VoiceTagGroup> _tags = const [];
  int _loadId = 0;
  Map<String, String> _daySounds = {};
  int _soundRequest = 0;
  TranscriptLine? _latest;

  Future<void> _loadSounds() async {
    final id = ++_soundRequest;
    // Include adjacent days of weeks that cross the month boundary.
    final y = _month.year, m = _month.month;
    try {
      final events = await widget.controller.organizer.db.dailySoundEvents(
        todayYmd(DateTime(y, m, 1 - 6)),
        todayYmd(DateTime(y, m + 1, 7)),
        kEventBlobs.keys,
      );
      if (mounted && id == _soundRequest) setState(() => _daySounds = events);
    } catch (e) {
      debugPrint('Calendar sound markers unavailable: $e');
    }
  }

  @override
  void didUpdateWidget(RingCalendarView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final latest = widget.controller.transcripts.lastOrNull;
    if (latest != null && latest != _latest) {
      _latest = latest;
      if (latest.day == _selectedDay &&
          !_loadingVoice &&
          _summarizingDay != _selectedDay) {
        _loadDayVoice(refresh: true);
      }
      if (kEventBlobs.containsKey(latest.event)) _loadSounds();
    }
  }

  void _setDay(DayVoiceData? data) {
    _dayVoice = data;
    _tags = groupVoiceTags(data?.taggedLines ?? const []);
  }

  bool _monthExpanded = false;
  bool _logsExpanded = false;
  bool _segsExpanded = false;
  bool _showTrivialSegs = false;
  final Set<String> _expandedSegs = {};

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month, 1);
    _selectedDay = todayYmd(now);
    _latest = widget.controller.transcripts.lastOrNull;
    _loadSounds();
    _loadDayVoice();
    _autoFinalizeYesterday(now);
  }

  /// Automatically finalizes yesterday's diary once if it has unsummarized voice/logs.
  Future<void> _autoFinalizeYesterday(DateTime now) async {
    if (!widget.controller.settings.apiConfigured) return;
    final yDay = todayYmd(DateTime(now.year, now.month, now.day - 1));
    final data = await widget.controller.organizer.loadDayVoice(yDay);
    if (!mounted) return;
    final (yLogs, _) = _dayInfo(yDay);
    final hasContent = data.segments.isNotEmpty || yLogs.isNotEmpty;
    if (!hasContent || (!data.stale && data.hasDiary)) return;
    if (_summarizingDay != null || _autoTriedDays.contains(yDay)) return;
    _autoTriedDays.add(yDay);
    await _summarizeDay(yDay, silent: true);
  }

  Future<void> _loadDayVoice({bool refresh = false, bool auto = true}) async {
    final target = _selectedDay;
    final loadId = ++_loadId;
    setState(() {
      if (!refresh) {
        _loadingVoice = true;
        _sumError = null;
      }
    });
    DayVoiceData data;
    try {
      data = await widget.controller.organizer.loadDayVoice(target);
    } catch (_) {
      if (mounted && loadId == _loadId) {
        setState(() {
          _loadingVoice = false;
          _sumError = '内容加载失败，点日期重试';
        });
      }
      return;
    }
    if (!mounted || loadId != _loadId) return;
    setState(() {
      _setDay(data);
      _loadingVoice = false;
    });

    if (refresh || !auto) return;
    // Auto-summarize lazily when opening a day that has content but no diary yet
    // (or a past day with new un-summarized segments), at most once per session.
    final today = todayYmd();
    final (logs, _) = _dayInfo(target);
    final hasContent = data.segments.isNotEmpty || logs.isNotEmpty;
    final shouldAuto =
        hasContent &&
        widget.controller.settings.apiConfigured &&
        !_autoTriedDays.contains(target) &&
        (!data.hasDiary || (target != today && data.stale));
    if (shouldAuto && _summarizingDay == null) {
      _autoTriedDays.add(target);
      await _summarizeDay(target, silent: true);
    }
  }

  Future<void> _summarizeSelectedDay() => _summarizeDay(_selectedDay);

  Future<void> _summarizeDay(String target, {bool silent = false}) async {
    if (_summarizingDay != null) return;
    if (!widget.controller.settings.apiConfigured) {
      if (!silent && _selectedDay == target) {
        setState(() => _sumError = '请先在右上角「设置」中配置大模型或 AI Core');
      }
      return;
    }
    setState(() {
      _summarizingDay = target;
      if (_selectedDay == target) _sumError = null;
    });
    try {
      final data = await widget.controller.organizer.summarizeDay(
        target,
        widget.controller.settings,
      );
      if (!mounted) return;
      if (_selectedDay == target) {
        setState(() => _setDay(data));
      }
    } catch (e) {
      if (!mounted) return;
      if (!silent && _selectedDay == target) {
        setState(() => _sumError = '提炼失败：$e');
      }
    } finally {
      if (mounted && _summarizingDay == target) {
        setState(() => _summarizingDay = null);
      }
    }
  }

  (List<RingItem> logs, List<RingItem> done) _dayInfo(String day) {
    final items = widget.controller.items;
    final logs = items
        .where((i) => i.kind == 'log' && i.time.startsWith(day))
        .toList();
    final done = items.where((i) {
      if (i.kind != 'task') return false;
      if (i.repeat != null && i.repeat!.isNotEmpty) {
        return i.doneDates.contains(day);
      }
      return (i.doneAt ?? '').startsWith(day);
    }).toList();
    return (logs, done);
  }

  DateTime _parseYmd(String ymd) {
    return DateTime.tryParse(ymd) ?? DateTime.now();
  }

  String _prettySelectedDate(String ymd, String today) {
    final d = _parseYmd(ymd);
    const wds = ['一', '二', '三', '四', '五', '六', '日'];
    final wd = wds[d.weekday - 1];
    if (ymd == today) {
      return '今天 · ${d.month}月${d.day}日 周$wd';
    }
    return '${d.month}月${d.day}日 · 周$wd';
  }

  void _selectDay(String dayStr, {bool auto = true}) {
    final d = _parseYmd(dayStr);
    final newMonth = DateTime(d.year, d.month);
    final changed = _month != newMonth;
    setState(() {
      if (auto) _monthExpanded = false;
      if (dayStr != _selectedDay) _setDay(null);
      _showTrivialSegs = false;
      _selectedDay = dayStr;
      _month = newMonth;
      _logsExpanded = false;
      _segsExpanded = false;
      _expandedSegs.clear();
    });
    if (changed) _loadSounds();
    _loadDayVoice(auto: auto);
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.palette;
    final today = todayYmd();
    final (selLogs, selDone) = _dayInfo(_selectedDay);
    final goals = widget.controller.items
        .where(
          (i) => i.kind == 'task' && i.repeat != null && i.repeat!.isNotEmpty,
        )
        .toList();

    final allSegs = _dayVoice?.segments ?? const <VoiceSegment>[];
    final meaningfulSegs = allSegs
        .where((s) => (s.title ?? '').trim() != '零碎对话')
        .toList();
    final trivialCount = allSegs.length - meaningfulSegs.length;
    final visibleSegs = _showTrivialSegs ? allSegs : meaningfulSegs;

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
      children: [
        // 1. Compact collapsible Ring Calendar header (week strip by default, 1 tap -> full month)
        _buildCalendarHeader(pal, today),
        const SizedBox(height: 4),
        if (_monthExpanded)
          _buildMonthGrid(pal, today)
        else
          _buildWeekStrip(pal, today),

        SizedBox(height: widget.journal ? 23 : 12),

        // 2. Hero Editorial Diary Card ("今日一页" — low density, high signal)
        _buildDiaryHeroCard(
          pal: pal,
          today: today,
          logCount: selLogs.length,
          doneCount: selDone.length,
          segCount: allSegs.length,
        ),

        if (_sumError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8, left: 4),
            child: Text(
              _sumError!,
              style: pal.typeStyle(size: 11, color: pal.accent),
            ),
          ),

        const SizedBox(height: 14),

        // 3. Collapsible drawer: Records & completed tasks (kept tidy & out of the way)
        _buildDrawerSection(
          pal: pal,
          title: '当天记录',
          badge: '${selLogs.length} 条',
          expanded: _logsExpanded,
          emptyHint: '这天还没有记录',
          isEmpty: selLogs.isEmpty,
          onToggle: () => setState(() => _logsExpanded = !_logsExpanded),
          children: [
            for (final item in selLogs.reversed) _buildLogRow(item, pal),
          ],
        ),

        const SizedBox(height: 10),

        // 4. Collapsible drawer: Voice segments (hides trivial chatter by default)
        _buildDrawerSection(
          pal: pal,
          title: '对话片段',
          badge: _loadingVoice
              ? '加载中…'
              : trivialCount > 0 && !_showTrivialSegs
              ? '${meaningfulSegs.length} 段 · 零碎 $trivialCount 段'
              : '${allSegs.length} 段',
          expanded: _segsExpanded,
          emptyHint: '这天还没有语音片段',
          isEmpty: !_loadingVoice && allSegs.isEmpty,
          onToggle: () => setState(() => _segsExpanded = !_segsExpanded),
          children: [
            if (trivialCount > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: GestureDetector(
                    onTap: () =>
                        setState(() => _showTrivialSegs = !_showTrivialSegs),
                    behavior: HitTestBehavior.opaque,
                    child: Text(
                      _showTrivialSegs ? '隐藏零碎对话' : '显示 $trivialCount 段零碎对话',
                      style: pal.typeStyle(size: 11, color: pal.accent),
                    ),
                  ),
                ),
              ),
            if (visibleSegs.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                child: Text(
                  '只有零碎对话，点右上角可展开查看',
                  style: pal.serifStyle(size: 12.5, color: pal.muted),
                ),
              )
            else
              for (final seg in visibleSegs.reversed) _buildSegment(seg, pal),
          ],
        ),

        // 5. 28-day habit goals (only when user has recurring habits)
        if (goals.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            '习惯年轮 · 近 28 天',
            style: pal.typeStyle(size: 11, letterSpacing: 0.8),
          ),
          const SizedBox(height: 6),
          for (final g in goals) _buildGoalBar(g, pal),
        ],
      ],
    );
  }

  void _step(int delta) {
    final d = _parseYmd(_selectedDay);
    if (_monthExpanded) {
      final last = DateTime(d.year, d.month + delta + 1, 0);
      _selectDay(
        todayYmd(DateTime(last.year, last.month, math.min(d.day, last.day))),
        auto: false,
      );
    } else {
      _selectDay(
        todayYmd(DateTime(d.year, d.month, d.day + 7 * delta)),
        auto: false,
      );
    }
  }

  Widget _buildCalendarHeader(PaperPalette pal, String today) {
    final period = _monthExpanded ? '月' : '周';
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                foregroundColor: pal.ink,
              ),
              onPressed: () => setState(() => _monthExpanded = !_monthExpanded),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${_month.year} 年 ${_month.month} 月',
                        style: pal.headStyle(size: 18),
                      ),
                    ),
                  ),
                  Icon(
                    _monthExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    semanticLabel: _monthExpanded ? '收起月历' : '展开整月',
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_selectedDay != today)
          TextButton(
            onPressed: () => _selectDay(today),
            style: TextButton.styleFrom(
              minimumSize: const Size(48, 40),
              padding: const EdgeInsets.symmetric(horizontal: 7),
              backgroundColor: pal.card,
            ),
            child: const Text('今天'),
          ),
        IconButton(
          tooltip: '上一$period',
          onPressed: () => _step(-1),
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        IconButton(
          tooltip: '下一$period',
          onPressed: () => _step(1),
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  Widget _buildWeekStrip(PaperPalette pal, String today) {
    final sel = _parseYmd(_selectedDay);
    final monday = DateTime(sel.year, sel.month, sel.day - sel.weekday + 1);
    const wds = ['一', '二', '三', '四', '五', '六', '日'];

    return Row(
      children: [
        for (var i = 0; i < 7; i++)
          Expanded(
            child: Builder(
              builder: (_) {
                final d = DateTime(monday.year, monday.month, monday.day + i);
                final dayStr = todayYmd(d);
                final (logs, done) = _dayInfo(dayStr);
                final isToday = dayStr == today;
                final isSelected = dayStr == _selectedDay;
                return _dayButton(
                  pal,
                  dayStr,
                  isSelected,
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        wds[i],
                        style: pal.serifStyle(
                          size: 12,
                          color: isSelected ? pal.ink : pal.muted,
                        ),
                      ),
                      const SizedBox(height: 2),
                      _ringCell(
                        dayNum: d.day,
                        doneCount: done.length,
                        logCount: logs.length,
                        isToday: isToday,
                        pal: pal,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildMonthGrid(PaperPalette pal, String today) {
    final y = _month.year;
    final m = _month.month;
    final firstWeekday = DateTime(y, m, 1).weekday;
    final lead = firstWeekday - 1;
    final daysInMonth = DateTime(y, m + 1, 0).day;
    final totalCells = ((lead + daysInMonth + 6) ~/ 7) * 7;

    return Column(
      children: [
        Row(
          children: '一二三四五六日'
              .split('')
              .map(
                (w) => Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(w, style: pal.typeStyle(size: 12)),
                    ),
                  ),
                ),
              )
              .toList(),
        ),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            mainAxisExtent: 48,
            mainAxisSpacing: 2,
            crossAxisSpacing: 2,
          ),
          itemCount: totalCells,
          itemBuilder: (context, idx) {
            final dayNum = idx - lead + 1;
            if (dayNum < 1 || dayNum > daysInMonth) {
              return const SizedBox.shrink();
            }
            final dayStr = todayYmd(DateTime(y, m, dayNum));
            final (logs, done) = _dayInfo(dayStr);
            final isToday = dayStr == today;
            final isSelected = dayStr == _selectedDay;

            return _dayButton(
              pal,
              dayStr,
              isSelected,
              Center(
                child: _ringCell(
                  dayNum: dayNum,
                  doneCount: done.length,
                  logCount: logs.length,
                  isToday: isToday,
                  pal: pal,
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _dayButton(
    PaperPalette pal,
    String date,
    bool selected,
    Widget child,
  ) {
    final sound = kEventBlobs[_daySounds[date]];
    final shape = widget.journal
        ? const BorderRadius.only(
            topLeft: Radius.circular(15),
            bottomRight: Radius.circular(16),
            topRight: Radius.circular(7),
            bottomLeft: Radius.circular(6),
          )
        : BorderRadius.circular(20);
    return Semantics(
      button: true,
      selected: selected,
      label: sound == null ? date : '$date，${sound.label}',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: Material(
          color: selected
              ? (widget.journal ? pal.sky : pal.accentSoft)
              : Colors.transparent,
          borderRadius: shape,
          child: InkWell(
            borderRadius: shape,
            onTap: () => _selectDay(date),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: _monthExpanded ? 0 : 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  child,
                  if (_daySounds.isNotEmpty)
                    SizedBox(
                      height: 16,
                      child: sound == null
                          ? null
                          : ExcludeSemantics(
                              child: BlobmojiIcon(sound, size: 16),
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

  Widget _ringCell({
    required int dayNum,
    required int doneCount,
    required int logCount,
    required bool isToday,
    required PaperPalette pal,
  }) {
    return CustomPaint(
      size: const Size(32, 32),
      painter: _DayRingPainter(
        ringCount: math.min(3, doneCount),
        fillOpacity: math.min(0.55, logCount * 0.12),
        accent: pal.accent,
        cardColor: pal.card,
      ),
      child: SizedBox(
        width: 32,
        height: 32,
        child: Center(
          child: Text(
            '$dayNum',
            style: pal.typeStyle(
              size: 14,
              color: pal.ink,
              weight: isToday ? FontWeight.w700 : FontWeight.w400,
              letterSpacing: 0,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDiaryHeroCard({
    required PaperPalette pal,
    required String today,
    required int logCount,
    required int doneCount,
    required int segCount,
  }) {
    final dv = _dayVoice;
    final hasStructured =
        dv != null &&
        ((dv.diaryHeadline != null && dv.diaryHeadline!.isNotEmpty) ||
            dv.diaryHighlights.isNotEmpty);
    final hasLegacyText =
        !hasStructured && dv?.diaryText != null && dv!.diaryText!.isNotEmpty;
    final canGenerate = segCount > 0 || logCount > 0;
    final busy = _summarizingDay == _selectedDay;
    final tone = _tags.where((g) => g.tone).firstOrNull;
    final sounds = _tags.where((g) => !g.tone).toList();
    final featured = [
      ?tone,
      ...sounds,
      ..._tags.where((g) => g.tone && g != tone),
    ].take(3);
    final content = Padding(
      padding: EdgeInsets.fromLTRB(16, widget.journal ? 14 : 8, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (widget.journal) ...[
                Transform.rotate(
                  angle: -.24,
                  child: Icon(Icons.pets_rounded, size: 18, color: pal.accent),
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  _prettySelectedDate(_selectedDay, today),
                  style: pal.serifStyle(
                    size: 14,
                    weight: FontWeight.w700,
                    color: pal.accent,
                  ),
                ),
              ),
              if (canGenerate)
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(48, 44),
                  ),
                  onPressed: _summarizingDay != null
                      ? null
                      : _summarizeSelectedDay,
                  child: Text(
                    busy
                        ? '整理中…'
                        : (dv?.hasDiary ?? false)
                        ? (dv!.stale ? '更新日记' : '重新整理')
                        : '生成日记',
                  ),
                )
              else
                const SizedBox(height: 42),
            ],
          ),
          if (_tags.isNotEmpty) ...[
            LayoutBuilder(
              builder: (_, box) {
                final n =
                    box.maxWidth < 270 ||
                        MediaQuery.textScalerOf(context).scale(13) > 15
                    ? 2
                    : 3;
                final shown = featured.take(n).toList();
                return Wrap(
                  spacing: 6,
                  runSpacing: 5,
                  children: [
                    for (final g in shown) _tagButton(g, pal),
                    if (_tags.length > shown.length)
                      TextButton(
                        onPressed: () => _openTags(null, pal),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(42, 44),
                          padding: EdgeInsets.zero,
                        ),
                        child: Text(
                          '+${_tags.length - shown.length}',
                          semanticsLabel: '全部声音与语气',
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
          ],
          if (doneCount > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '完成了 $doneCount 件事',
                style: pal.serifStyle(size: 13, color: pal.accent),
              ),
            ),
          // Main Diary Content: 1 headline + max 3 crisp highlights
          if (hasStructured) ...[
            if (dv.diaryHeadline != null && dv.diaryHeadline!.isNotEmpty)
              Text(dv.diaryHeadline!, style: pal.headStyle(size: 19)),
            if (dv.diaryHighlights.isNotEmpty) ...[
              const SizedBox(height: 12),
              for (final h in dv.diaryHighlights)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 5,
                        height: 5,
                        margin: const EdgeInsets.only(top: 8, right: 10),
                        decoration: BoxDecoration(
                          color: pal.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          h,
                          style: pal.serifStyle(size: 14.5, height: 1.55),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            if (dv.diaryNote != null && dv.diaryNote!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                dv.diaryNote!,
                style: pal.serifStyle(size: 13, color: pal.muted, height: 1.55),
              ),
            ],
          ] else if (hasLegacyText) ...[
            Text(dv.diaryText!, style: pal.serifStyle(size: 14.5, height: 1.7)),
          ] else ...[
            Text(
              _loadingVoice
                  ? '正在翻看这一天…'
                  : canGenerate
                  ? '$segCount 段对话 · $logCount 条记录'
                  : _tags.isNotEmpty
                  ? '点一下贴纸，回看这一刻。'
                  : doneCount > 0
                  ? '这天还没有写日记。'
                  : '这一天还没有记录。',
              style: pal.serifStyle(size: 13.5, color: pal.muted, height: 1.6),
            ),
          ],
        ],
      ),
    );
    if (widget.journal) {
      return JournalPage(pal: pal, title: null, child: content);
    }
    return Material(
      color: pal.card,
      borderRadius: BorderRadius.circular(26),
      child: content,
    );
  }

  Widget _tagButton(VoiceTagGroup group, PaperPalette pal) {
    final bg = group.tone
        ? pal.sky
        : Color.lerp(pal.card, pal.accentSoft, .85)!;
    return Transform.rotate(
      angle: widget.journal ? (group.tone ? -.045 : .025) : 0,
      child: TextButton(
        style: TextButton.styleFrom(
          shape: widget.journal
              ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(11))
              : const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 9),
          minimumSize: const Size(44, 44),
          backgroundColor: bg,
          foregroundColor: pal.ink,
        ),
        onPressed: () => _openTags(group, pal),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            BlobmojiIcon(group.badge, size: 21),
            const SizedBox(width: 5),
            Text(
              group.tone
                  ? group.badge.label
                  : '${group.badge.label} ${group.lines.length}',
              style: pal.serifStyle(size: 13, weight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }

  void _openTags(VoiceTagGroup? group, PaperPalette pal) {
    widget.onOpenSounds?.call();
    showModalBottomSheet<void>(
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      context: context,
      backgroundColor: pal.card,
      builder: (_) => _DaySounds(
        groups: _tags,
        initial: group,
        pal: pal,
        gate: widget.controller.replayGate,
        onRetone: (line, emo) async {
          await widget.controller.correctTranscriptEmotion(line, emo);
          if (mounted) await _loadDayVoice(refresh: true, auto: false);
        },
      ),
    );
  }

  Widget _buildDrawerSection({
    required PaperPalette pal,
    required String title,
    required String badge,
    required bool expanded,
    required bool isEmpty,
    required String emptyHint,
    required VoidCallback onToggle,
    required List<Widget> children,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(widget.journal ? 15 : 22),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: onToggle,
            behavior: HitTestBehavior.opaque,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              child: Row(
                children: [
                  Text(
                    title,
                    style: pal.serifStyle(size: 13.5, weight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      badge,
                      style: pal.typeStyle(size: 11, color: pal.muted),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Icon(
                    expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: pal.muted,
                  ),
                ],
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, color: pal.line),
            if (isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                child: Text(
                  emptyHint,
                  style: pal.serifStyle(size: 13, color: pal.muted),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: children,
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildLogRow(RingItem item, PaperPalette pal) {
    RingItem? completedTask;
    if (item.completes != null) {
      final idx = widget.controller.items.indexWhere(
        (t) => t.id == item.completes,
      );
      if (idx >= 0) completedTask = widget.controller.items[idx];
    }
    final hhmm = item.time.length >= 16
        ? item.time.substring(11, 16)
        : item.time;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 44,
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(hhmm, style: pal.typeStyle(size: 11)),
            ),
          ),
          Expanded(
            child: Text.rich(
              TextSpan(
                style: pal.serifStyle(size: 13.5),
                children: [
                  TextSpan(text: item.text),
                  if (completedTask != null)
                    TextSpan(
                      text: ' ✓ ${completedTask.text}',
                      style: pal.serifStyle(size: 13, color: pal.accent),
                    ),
                ],
              ),
            ),
          ),
          GestureDetector(
            onTap: () => widget.onEditItem(item),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                '✎',
                style: pal.typeStyle(
                  size: 13,
                  color: pal.muted.withValues(alpha: 0.55),
                ),
              ),
            ),
          ),
          GestureDetector(
            onTap: () => widget.onDeleteItem(item),
            child: Padding(
              padding: const EdgeInsets.only(left: 4, top: 2, bottom: 2),
              child: Text(
                '×',
                style: pal.typeStyle(
                  size: 14,
                  color: pal.muted.withValues(alpha: 0.55),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSegment(VoiceSegment seg, PaperPalette pal) {
    final open = _expandedSegs.contains(seg.id);
    final startShort = seg.start.length >= 5
        ? seg.start.substring(0, 5)
        : seg.start;
    final endShort = seg.end.length >= 5 ? seg.end.substring(0, 5) : seg.end;
    final title = seg.title ?? '${seg.lines.length} 句';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: () => setState(() {
              if (open) {
                _expandedSegs.remove(seg.id);
              } else {
                _expandedSegs.add(seg.id);
              }
            }),
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                Text(
                  '${open ? '▾' : '▸'} $startShort–$endShort',
                  style: pal.typeStyle(
                    size: 11,
                    color: pal.muted,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: pal.serifStyle(size: 13.5, weight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          if (seg.summary != null && seg.summary!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3, left: 12),
              child: Text(
                seg.summary!,
                style: pal.serifStyle(
                  size: 12.5,
                  color: pal.muted,
                  height: 1.5,
                ),
              ),
            ),
          if (open)
            ...seg.lines.map(
              (r) => Padding(
                padding: const EdgeInsets.only(top: 4, left: 12),
                child: Text.rich(
                  TextSpan(
                    style: pal.serifStyle(
                      size: 13,
                      color: r.me ? pal.ink : pal.muted,
                    ),
                    children: [
                      TextSpan(
                        text:
                            '${r.time.substring(0, math.min(5, r.time.length))}  ',
                        style: pal.typeStyle(size: 10.5),
                      ),
                      if (primaryBlobForLine(r) case final blob?)
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: BlobmojiIcon(blob, size: 15),
                          ),
                        ),
                      if (!r.me) const TextSpan(text: '[别人] '),
                      TextSpan(text: r.text),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildGoalBar(RingItem g, PaperPalette pal) {
    final set = g.doneDates.toSet();
    final now = DateTime.now();
    final hits = <bool>[];
    var count = 0;
    for (var k = 27; k >= 0; k--) {
      final on = set.contains(todayYmd(now.subtract(Duration(days: k))));
      hits.add(on);
      if (on) count++;
    }
    final s = (g.repeat == 'daily' || g.repeat == 'weekdays') ? g.streak() : 0;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            children: [
              Text(g.text, style: pal.serifStyle(size: 13.5)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  border: Border.all(color: pal.accent, width: 1),
                  borderRadius: BorderRadius.circular(2),
                ),
                child: Text(
                  kRepeatLabels[g.repeat] ?? '',
                  style: pal.typeStyle(
                    size: 10,
                    color: pal.accent,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
              Text(
                '28 天里 $count 次${s > 0 ? ' · 已坚持 $s 天' : ''}',
                style: pal.typeStyle(size: 11),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: hits
                .map(
                  (on) => Expanded(
                    child: Container(
                      height: 8,
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      decoration: BoxDecoration(
                        color: on ? pal.accent : pal.line,
                        borderRadius: BorderRadius.circular(1),
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }
}

class _DayRingPainter extends CustomPainter {
  _DayRingPainter({
    required this.ringCount,
    required this.fillOpacity,
    required this.accent,
    required this.cardColor,
  });

  final int ringCount;
  final double fillOpacity;
  final Color accent;
  final Color cardColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    const innerRadius = 11.0;

    if (fillOpacity > 0.0) {
      final fillPaint = Paint()
        ..color = accent.withValues(alpha: fillOpacity * .52)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(center, innerRadius, fillPaint);
    }

    for (var k = 0; k < ringCount; k++) {
      final r = innerRadius + 2.0 + k * 2.7;
      final ringPaint = Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15;
      canvas.drawCircle(center, r, ringPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _DayRingPainter old) =>
      old.ringCount != ringCount ||
      old.fillOpacity != fillOpacity ||
      old.accent != accent;
}

/// Replay the original clip: speech enhancement can suppress music and ambient sounds.
class _DaySounds extends StatefulWidget {
  const _DaySounds({
    required this.gate,
    required this.groups,
    required this.initial,
    required this.pal,
    required this.onRetone,
  });
  final ReplayGate gate;
  final Future<void> Function(TranscriptLine line, String emotion) onRetone;
  final List<VoiceTagGroup> groups;
  final VoiceTagGroup? initial;
  final PaperPalette pal;
  @override
  State<_DaySounds> createState() => _DaySoundsState();
}

class _DaySoundsState extends State<_DaySounds> {
  late VoiceTagGroup? selected = widget.initial;
  late final player = ClipPlayer(widget.gate);
  String? playing;
  String? errorPath;
  int request = 0;

  @override
  void dispose() {
    request++;
    player.stop();
    super.dispose();
  }

  /// 改一句的语气：改完它就不属于当前这一组了，直接从列表里拿掉。
  Future<void> retone(TranscriptLine line) async {
    final pal = widget.pal;
    final emo = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: pal.paper,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('这句是什么语气？', style: pal.headStyle(size: 17)),
              const SizedBox(height: 6),
              Text(line.text, style: pal.serifStyle(size: 13.5, color: pal.muted)),
              const SizedBox(height: 12),
              ToneChoices(
                current: line.emotion,
                singing: line.event == 'Singing' || line.event == 'BGM',
                onPick: (e) => Navigator.pop(ctx, e),
              ),
            ],
          ),
        ),
      ),
    );
    if (emo == null || !mounted) return;
    await widget.onRetone(line, emo);
    if (!mounted) return;
    final g = selected;
    if (g != null) {
      setState(() => selected = (badge: g.badge, lines: [...g.lines]..remove(line), tone: g.tone));
    }
  }

  Future<void> toggle(String? path) async {
    final id = ++request;
    final next = playing == path ? null : path;
    setState(() {
      playing = next;
      errorPath = null;
    });
    try {
      await player.stop();
      if (!mounted || request != id || next == null) return;
      await player.play(next, (failed) {
        if (mounted && request == id) {
          setState(() {
            playing = null;
            if (failed) errorPath = next;
          });
        }
      });
    } catch (_) {
      if (mounted && request == id) {
        setState(() {
          playing = null;
          errorPath = next;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    final tag = selected;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .68,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (tag != null)
                  IconButton(
                    tooltip: '全部声音与语气',
                    onPressed: () {
                      toggle(null);
                      setState(() => selected = null);
                    },
                    icon: const Icon(Icons.arrow_back_rounded),
                  )
                else
                  const SizedBox(width: 20),
                Expanded(
                  child: Text(
                    tag == null
                        ? '声音与语气'
                        : '${tag.badge.label} · ${tag.lines.length} 段',
                    style: pal.headStyle(size: 19),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            if (tag?.tone ?? false)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 6,
                ),
                child: Text(
                  '根据说话的语气自动识别，认错了点右边的笔改掉。',
                  style: pal.serifStyle(size: 13, color: pal.muted),
                ),
              ),
            Flexible(
              child: ListView.builder(
                key: ValueKey(tag?.badge.key),
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                itemCount: tag?.lines.length ?? widget.groups.length,
                itemBuilder: (_, i) {
                  if (tag == null) {
                    final g = widget.groups[i];
                    return ListTile(
                      leading: BlobmojiIcon(g.badge, size: 26),
                      title: Text(
                        g.tone ? '语气 · ${g.badge.label}' : g.badge.label,
                      ),
                      trailing: Text('${g.lines.length} 段  ›'),
                      onTap: () => setState(() => selected = g),
                    );
                  }
                  final line = tag.lines[i];
                  final path = line.audioPath;
                  final available = path != null && File(path).existsSync();
                  final active = available && playing == path;
                  final placeholder =
                      line.text == '（${line.event}）' ||
                      line.text == '（${tag.badge.label}）';
                  final label = placeholder
                      ? (line.secs > 0
                            ? '${tag.badge.label} · ${line.secs.toStringAsFixed(1)} 秒'
                            : tag.badge.label)
                      : line.text;
                  return ListTile(
                    leading: Text(
                      line.time,
                      style: pal.typeStyle(size: 12, color: pal.accent),
                    ),
                    title: Text(label, style: pal.serifStyle(size: 15)),
                    subtitle: available && path == errorPath
                        ? const Text('原声播放失败')
                        : null,
                    trailing: tag.tone
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '改语气',
                                onPressed: () => retone(line),
                                icon: Icon(Icons.edit_outlined, color: pal.muted, size: 20),
                              ),
                              if (available)
                                IconButton(
                                  tooltip: active ? '停止' : '听原声',
                                  onPressed: () => toggle(path),
                                  icon: Icon(
                                    active ? Icons.stop_circle_rounded : Icons.play_circle_fill_rounded,
                                    color: pal.accent,
                                    size: 30,
                                  ),
                                ),
                            ],
                          )
                        : available
                        ? IconButton(
                            tooltip: active ? '停止' : '听原声',
                            onPressed: () => toggle(path),
                            icon: Icon(
                              active
                                  ? Icons.stop_circle_rounded
                                  : Icons.play_circle_fill_rounded,
                              color: pal.accent,
                              size: 30,
                            ),
                          )
                        : Text(
                            '无原声',
                            style: pal.serifStyle(size: 12, color: pal.muted),
                          ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
