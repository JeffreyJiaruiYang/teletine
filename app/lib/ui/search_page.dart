import 'dart:async';

import 'package:flutter/material.dart';

import '../ble/pendant_controller.dart';
import '../search/local_search.dart';
import '../storage/local_db.dart';
import '../theme/paper_theme.dart';
import 'companion.dart';
import 'review_chat_page.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.store,
    required this.palette,
    this.controller,
    this.mine = false,
    this.speaker,
    this.moment,
    this.expander = const CoreExpander(),
  });
  final LocalDb store;
  final PaperPalette palette;
  /// Optional controller enabling the embedded "AI 对话" retrieval mode.
  final PendantController? controller;
  final bool mine;
  /// 'all' | 'me' | 'others'
  final String? speaker;
  final Moment? moment;
  final QueryExpander expander;
  @override
  State<SearchPage> createState() => _SearchState();
}

class _SearchState extends State<SearchPage> {
  final input = TextEditingController();
  late final search = LocalSearch(widget.store);
  PaperPalette get p => widget.palette;
  Timer? timer;
  int revision = 0, limit = 40, aiRevision = 0;
  bool loading = false, thinking = false, failed = false;
  bool aiChatMode = false;
  late String speaker; // 'all' | 'me' | 'others'
  String? period, notice;
  List<String> extra = [];
  List<RecallHit> hits = [];
  RecallQuery get query => RecallQuery.parse(input.text, period: period);

  @override
  void initState() {
    super.initState();
    speaker = widget.speaker ?? (widget.mine ? 'me' : 'all');
    final moment = widget.moment;
    if (moment != null) {
      input.text = moment.word;
      period = moment.day;
      refresh();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    input.dispose();
    super.dispose();
  }

  void refresh({bool edited = false, bool more = false}) {
    timer?.cancel();
    final key = ++revision;
    if (edited) {
      aiRevision++;
      thinking = false;
      period = null;
      extra = [];
      notice = null;
    }
    final q = query;
    if (!more) {
      limit = 40;
      hits = [];
    } else {
      limit += 40;
    }
    setState(() {
      failed = false;
      loading = q.words.isNotEmpty || q.start != null;
    });
    if (!loading) return;
    bool stale() => !mounted || key != revision;
    timer = Timer(Duration(milliseconds: edited ? 280 : 0), () async {
      try {
        final result = await search.find(
          q,
          extra,
          limit: limit + 1,
          speaker: speaker,
          cancelled: stale,
        );
        if (!stale())
          setState(() {
            hits = result;
            loading = false;
          });
      } catch (_) {
        if (!stale())
          setState(() {
            failed = true;
            loading = false;
          });
      }
    });
  }

  Future<void> expand() async {
    FocusScope.of(context).unfocus();
    final id = ++aiRevision;
    setState(() {
      thinking = true;
      notice = null;
    });
    try {
      final terms = await widget.expander.expand(query.words);
      if (!mounted || id != aiRevision) return;
      extra = terms;
      if (terms.isEmpty) notice = '没找到合适的扩展词，保留原词结果';
      refresh();
    } catch (_) {
      if (mounted && id == aiRevision)
        setState(() => notice = '本机 AICore 暂不可用，仍可按原词搜索');
    } finally {
      if (mounted && id == aiRevision) setState(() => thinking = false);
    }
  }

  Widget body(String s, {bool full = false}) {
    final words = query.terms(extra)
      ..sort((a, b) => b.length.compareTo(a.length));
    final pattern = words.isEmpty
        ? null
        : RegExp(words.map(RegExp.escape).join('|'), caseSensitive: false);
    final at = pattern?.firstMatch(s)?.start ?? 0;
    if (!full && at > 32) s = '…' + s.substring(at - 26);
    final spans = <TextSpan>[];
    int pos = 0;
    if (pattern != null) {
      for (final m in pattern.allMatches(s)) {
        spans.add(TextSpan(text: s.substring(pos, m.start)));
        spans.add(
          TextSpan(
            text: m.group(0),
            style: TextStyle(
              backgroundColor: p.accentSoft,
              color: p.ink,
              fontWeight: FontWeight.bold,
            ),
          ),
        );
        pos = m.end;
      }
    }
    spans.add(TextSpan(text: s.substring(pos)));
    return Text.rich(
      TextSpan(children: spans),
      style: TextStyle(color: p.ink, fontSize: 16, height: 1.5),
      maxLines: full ? null : 3,
      overflow: full ? null : TextOverflow.ellipsis,
    );
  }

  Future<void> open(RecallHit hit) async {
    FocusScope.of(context).unfocus();
    var rows = [hit];
    if (hit.id != null) {
      try {
        final contextRows = await search.context(
          hit,
          speaker == 'me',
          speaker: speaker == 'me' ? 'me' : 'all',
        );
        if (contextRows.any((r) => r.id == hit.id)) rows = contextRows;
      } catch (_) {
        /* The saved excerpt is still available. */
      }
    }
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.paper,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .74,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              Text(
                rows.length > 1 ? '转写上下文' : hit.source,
                style: TextStyle(
                  color: p.ink,
                  fontWeight: FontWeight.bold,
                  fontSize: 20,
                ),
              ),
              for (final r in rows)
                Container(
                  margin: const EdgeInsets.only(top: 12),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: r.id == hit.id ? p.card : null,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${r.stamp}${r.isMe == null ? '' : (r.isMe! ? '  ·  我' : '  ·  别人')}',
                        style: TextStyle(color: p.muted),
                      ),
                      const SizedBox(height: 6),
                      body(r.body, full: true),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = query;
    final idle = q.words.isEmpty && q.start == null;
    return Scaffold(
      backgroundColor: p.paper,
      appBar: AppBar(
        backgroundColor: p.paper,
        foregroundColor: p.ink,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        title: aiChatMode
            ? Text('AI 对话检索', style: p.headStyle(size: 19))
            : TextField(
                controller: input,
                autofocus: widget.moment == null,
                autocorrect: false,
                // Android 输入法需要候选词来完成拼音组字，单独禁用个性化学习。
                keyboardType: TextInputType.text,
                enableSuggestions: true,
                enableIMEPersonalizedLearning: false,
                maxLength: 96,
                textInputAction: TextInputAction.search,
                onChanged: (_) => refresh(edited: true),
                onSubmitted: (_) => FocusScope.of(context).unfocus(),
                style: TextStyle(fontSize: 18, color: p.ink),
                decoration: InputDecoration(
                  hintText: '想找哪件事？',
                  hintStyle: TextStyle(color: p.muted),
                  counterText: '',
                  border: InputBorder.none,
                ),
              ),
        actions: [
          if (!aiChatMode && input.text.isNotEmpty)
            IconButton(
              tooltip: '清空',
              onPressed: () {
                input.clear();
                refresh(edited: true);
              },
              icon: const Icon(Icons.close_rounded),
            ),
          if (widget.controller != null)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: GestureDetector(
                onTap: () {
                  FocusScope.of(context).unfocus();
                  setState(() => aiChatMode = !aiChatMode);
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: aiChatMode ? p.ink : p.accentSoft,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: aiChatMode ? p.ink : p.accent.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        aiChatMode ? Icons.search_rounded : Icons.auto_awesome_rounded,
                        size: 15,
                        color: aiChatMode ? p.paper : p.accent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        aiChatMode ? '关键词搜' : 'AI 对话',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: aiChatMode ? p.paper : p.ink,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
      body: aiChatMode && widget.controller != null
          ? ReviewChatPage(
              controller: widget.controller!,
              embedded: true,
              initialSpeaker: speaker,
              initialQuery: input.text.trim().isEmpty ? null : input.text.trim(),
            )
          : SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  PopupMenuButton<String>(
                    initialValue: q.period,
                    color: p.card,
                    onSelected: (v) {
                      period = v;
                      refresh();
                    },
                    itemBuilder: (_) => [
                      if (widget.moment case final m?)
                        PopupMenuItem(value: m.day, child: Text(m.day)),
                      for (final v in RecallQuery.periods)
                        PopupMenuItem(value: v, child: Text(v)),
                    ],
                    child: Chip(
                      backgroundColor: p.accentSoft,
                      side: BorderSide.none,
                      label: Text(q.period, style: TextStyle(color: p.ink)),
                      avatar: Icon(
                        Icons.date_range_rounded,
                        size: 18,
                        color: p.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ActionChip(
                    avatar: Icon(Icons.manage_search_rounded, color: p.accent),
                    label: Text(thinking ? '正在扩展…' : 'AICore 扩展词'),
                    onPressed: q.words.isEmpty || thinking ? null : expand,
                  ),
                  for (final t in extra)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: InputChip(
                        label: Text(t),
                        onDeleted: () {
                          extra = extra.where((s) => s != t).toList();
                          refresh();
                        },
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('说话人：', style: TextStyle(color: p.muted, fontSize: 12.5)),
                  for (final opt in const [
                    ('all', '全部'),
                    ('me', '自己'),
                    ('others', '别人'),
                  ])
                    ChoiceChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(opt.$2),
                      selected: speaker == opt.$1,
                      selectedColor: p.accentSoft,
                      side: BorderSide(
                        color: speaker == opt.$1 ? p.accent : p.line,
                      ),
                      labelStyle: TextStyle(
                        fontSize: 12.5,
                        color: speaker == opt.$1 ? p.ink : p.muted,
                        fontWeight: speaker == opt.$1
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                      onSelected: (_) {
                        if (speaker == opt.$1) return;
                        setState(() => speaker = opt.$1);
                        refresh();
                      },
                    ),
                ],
              ),
            ),
            if (notice != null || speaker != 'all')
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 4,
                ),
                child: Text(
                  notice ??
                      (speaker == 'me'
                          ? '当前仅查「自己」的声音与记录'
                          : '当前仅查「别人」说的语音转写'),
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
              ),
            if (loading)
              LinearProgressIndicator(
                minHeight: 2,
                color: p.accent,
                backgroundColor: p.paper,
              ),
            Expanded(
              child: idle || hits.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
                      children: [
                        if (!loading) ...[
                          Center(
                            child: Friend(
                              pose: idle ? 'search' : 'think',
                              size:
                                  (MediaQuery.sizeOf(context).height -
                                          MediaQuery.viewInsetsOf(context)
                                              .bottom)
                                      .clamp(300.0, 580.0) *
                                  .27,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            idle
                                ? '跨天查找本机记录'
                                : failed
                                ? '读取失败，请重新搜索'
                                : '没有找到匹配的内容',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: p.ink,
                              fontWeight: FontWeight.w600,
                              fontSize: 18,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            idle
                                ? '试试「上周 手套」或「昨天 音乐」\n搜索转写、声音、任务、记录、备忘和日历摘要'
                                : '试试缩短关键词、放宽时间或扩展词',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: p.muted, height: 1.65),
                          ),
                          const SizedBox(height: 24),
                          Text(
                            '不保存搜索历史。点扩展词时，只把搜索词交给本机 AICore。',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: p.muted, fontSize: 13),
                          ),
                        ],
                      ],
                    )
                  : ListView.builder(
                      key: ValueKey((input.text, period, speaker, extra)),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 20),
                      itemCount: hits.length,
                      itemBuilder: (_, i) {
                        if (i == limit)
                          return TextButton(
                            onPressed: loading
                                ? null
                                : () => refresh(more: true),
                            child: const Text('查看更多'),
                          );
                        final h = hits[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Material(
                            color: p.card,
                            borderRadius: BorderRadius.circular(22),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => open(h),
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      [
                                        h.source,
                                        if (h.isMe != null)
                                          h.isMe! ? '我' : '别人',
                                        h.stamp,
                                        if (h.rank == 1 && extra.isNotEmpty)
                                          '扩展匹配',
                                      ].join('  ·  '),
                                      style: TextStyle(
                                        color: p.accent,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    body(h.body),
                                  ],
                                ),
                              ),
                            ),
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
