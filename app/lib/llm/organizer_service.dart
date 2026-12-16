import 'dart:convert';


import '../models/app_models.dart';
import '../storage/local_db.dart';
import 'local_llm.dart';

/// Direct port of `client/organizer.py` and `client/days.py`.
/// Talks directly to any OpenAI-compatible API (DeepSeek / Qwen / OpenAI / LM Studio).
/// Only sends transcribed text — raw audio NEVER leaves the phone.
class CommandOutcome {
  CommandOutcome(this.action, this.item, {this.log});

  /// add | merge | complete | archive | delete
  final String action;
  final RingItem item;
  final RingItem? log;
}

class OrganizerService {
  OrganizerService(this.db);

  final LocalDb db;

  static const _wd = ['一', '二', '三', '四', '五', '六', '日'];

  String _dateTable(DateTime now) {
    final d0 = DateTime(now.year, now.month, now.day);
    const names = ['今天', '明天', '后天', '大后天'];
    final out = <String>[];
    for (var i = 0; i < names.length; i++) {
      final d = d0.add(Duration(days: i));
      out.add('${names[i]}=${todayYmd(d)}（星期${_wd[d.weekday - 1]}）');
    }
    final monday = d0.subtract(Duration(days: d0.weekday - 1));
    for (var i = 0; i < 7; i++) {
      final d = monday.add(Duration(days: i));
      if (d.isAfter(d0)) {
        out.add('本周${_wd[i]}=${todayYmd(d)}');
      }
    }
    for (var i = 0; i < 7; i++) {
      final d = monday.add(Duration(days: 7 + i));
      out.add('下周${_wd[i]}=${todayYmd(d)}');
    }
    return '星期${_wd[d0.weekday - 1]}。日期对照表（直接查，不要自己算）：${out.join('，')}';
  }

  String _describe(RingItem i) {
    final extra = <String>[];
    if (i.repeat != null && kRepeatLabels.containsKey(i.repeat)) {
      extra.add(kRepeatLabels[i.repeat]!);
    }
    if (i.when != null && i.when!.isNotEmpty) extra.add(i.when!);
    if (i.repeat != null && i.doneNow()) extra.add('本期已完成');
    final suffix = extra.isEmpty ? '' : '（${extra.join('，')}）';
    return '- id=${i.id} [${i.kind}] ${i.text}$suffix';
  }

  String _contextItems(List<RingItem> items, String at) {
    final ref = DateTime.tryParse(at.replaceFirst(' ', 'T')) ?? DateTime.now();
    final cut = nowStamp(ref.subtract(const Duration(minutes: 15)));
    bool isFresh(RingItem i) {
      final latest = [i.time, i.updated ?? ''].reduce((a, b) => a.compareTo(b) >= 0 ? a : b);
      return latest.compareTo(cut) >= 0;
    }

    final pick = items
        .where((i) =>
            (i.kind == 'task' || i.kind == 'log' || i.kind == 'memo') &&
            (((i.kind == 'task' || i.kind == 'memo') && !i.done) || isFresh(i)))
        .toList();
    final tail = pick.length > 40 ? pick.sublist(pick.length - 40) : pick;
    if (tail.isEmpty) return '（无）';
    return tail
        .map((i) => '${_describe(i)}${isFresh(i) ? '（刚记的）' : ''}')
        .join('\n');
  }

  /// 语音命令要能指到「刚才那条」，所以再列最近记下的几条（任何类型）。
  String _recentItems(List<RingItem> items, {int n = 8}) {
    final pick = items
        .where((i) => i.kind == 'task' || i.kind == 'log' || i.kind == 'memo')
        .toList();
    final tail = pick.length > n ? pick.sublist(pick.length - n) : pick;
    if (tail.isEmpty) return '（无）';
    return tail.map((i) {
      final state = i.kind == 'memo' && i.done
          ? '（已归档）'
          : i.kind == 'task' && i.doneNow()
              ? '（已完成）'
              : '';
      return '${_describe(i)}$state';
    }).join('\n');
  }

  Future<Map<String, dynamic>> _askJson({
    required AppSettings settings,
    required String prompt,
    double temperature = 0.2,
  }) async {
    final llm = llmFor(settings);
    if (llm == null) {
      throw Exception('未配置大模型 API');
    }
    if (llm.onDevice) {
      final st = await llm.ensure();
      if (st != 'available') throw Exception('${llm.label} 不可用：$st');
    }
    final content = await llm.generate(
      prompt,
      temperature: temperature,
      json: true,
      timeout: const Duration(minutes: 3),
    );
    final start = content.indexOf('{');
    final end = content.lastIndexOf('}');
    if (start < 0 || end <= start) {
      throw Exception('${llm.label} 未返回有效 JSON');
    }
    return Map<String, dynamic>.from(
      jsonDecode(content.substring(start, end + 1)) as Map,
    );
  }

  Future<bool> testConnection(AppSettings settings) async {
    final llm = llmFor(settings);
    if (llm == null) return false;
    try {
      return await llm.ensure() == 'available';
    } catch (_) {
      return false;
    }
  }

  Future<({int id, bool high})?> _matchTask(
    String logText,
    String said,
    List<RingItem> items,
    AppSettings settings,
  ) async {
    final openTasks =
        items.where((i) => i.kind == 'task' && !i.doneNow()).toList();
    if (openTasks.isEmpty) return null;
    final prompt = '''用户刚才说了：「$said」（整理为：「$logText」）。
下面是尚未完成的任务列表：
${openTasks.map(_describe).join('\n')}
这句话是否明确表示已经完成了其中某一条任务？不确定就返回 null。
只输出 JSON：{"id": 任务整数id或null, "confidence": "high"或"low"}。/no_think''';
    try {
      final r = await _askJson(settings: settings, prompt: prompt, temperature: 0.1);
      final id = (r['id'] as num?)?.toInt();
      if (id != null && openTasks.any((t) => t.id == id)) {
        final conf = (r['confidence'] as String? ?? 'low').toLowerCase();
        return (id: id, high: conf == 'high');
      }
    } catch (_) {}
    return null;
  }

  Future<RingItem> _applyProposal({
    required List<RingItem> items,
    required Map<String, dynamic> r,
    required String said,
    required String at,
    required AppSettings settings,
    required String source,
  }) async {
    final rawKind = r['kind'] as String?;
    final kind =
        (rawKind == 'task' || rawKind == 'log' || rawKind == 'memo')
            ? rawKind!
            : 'memo';
    final rawRepeat = r['repeat'] as String?;
    final repeat = kRepeatLabels.containsKey(rawRepeat) ? rawRepeat : null;
    final text = (r['text'] as String? ?? said).trim();
    final mergeId = (r['merge_into'] as num?)?.toInt();

    if (mergeId != null) {
      final idx = items.indexWhere((i) => i.id == mergeId && i.kind == kind);
      if (idx >= 0) {
        final target = items[idx];
        target.history.add({
          'text': target.text,
          if (target.when != null) 'when': target.when,
          if (target.repeat != null) 'repeat': target.repeat,
          'at': nowStamp(),
        });
        var newWhen = (r['when'] as String?) ?? target.when;
        final oldWhen = target.when;
        if (newWhen != null &&
            oldWhen != null &&
            newWhen.length >= 10 &&
            oldWhen.length >= 10 &&
            newWhen.substring(0, 10).compareTo(oldWhen.substring(0, 10)) < 0 &&
            newWhen.substring(0, 10).compareTo(at.substring(0, 10)) < 0) {
          newWhen = oldWhen.substring(0, 10) + newWhen.substring(10);
        }
        target.text = text;
        target.when = newWhen;
        target.updated = nowStamp();
        if (kind == 'task') {
          target.repeat = repeat ?? target.repeat;
        }
        target.said.add(said);
        await db.upsertItem(target);
        return target;
      }
    }

    if (kind == 'log') {
      var compId = (r['completes'] as num?)?.toInt();
      var highConf = compId != null;
      if (compId == null) {
        final m = await _matchTask(text, said, items, settings);
        if (m != null) {
          compId = m.id;
          highConf = m.high;
        }
      }
      RingItem? task;
      if (compId != null) {
        final ti = items.indexWhere((i) => i.id == compId && i.kind == 'task' && !i.doneNow());
        if (ti >= 0) task = items[ti];
      }
      // Tiered autonomy: strong external model with high confidence auto-completes;
      // small on-device AI Core (2B) or low-confidence match saves a normal log + pending confirmation!
      if (task != null && llmFor(settings)?.tier == LlmTier.strong && highConf) {
        return completeTask(
          task: task,
          logText: text,
          said: said,
          at: at,
          source: 'ai_auto',
        );
      }
      final log = RingItem(
        id: await db.nextItemId(),
        kind: 'log',
        text: text,
        time: at,
        source: source,
        said: [said],
      );
      await db.upsertItem(log);
      items.add(log);
      if (task != null) {
        final pending = await db.loadPendingCompletions();
        pending.removeWhere((p) => p.taskId == task!.id);
        pending.add(PendingCompletion(
          id: '${task.id}_${log.id}_${DateTime.now().millisecondsSinceEpoch}',
          taskId: task.id,
          logId: log.id,
          said: said,
          logText: text,
          at: at,
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
        ));
        await db.savePendingCompletions(pending);
      }
      return log;
    }

    final item = RingItem(
      id: await db.nextItemId(),
      kind: kind,
      text: text,
      time: at,
      when: kind == 'task' ? (r['when'] as String?) : null,
      repeat: kind == 'task' ? repeat : null,
      source: source,
      said: [said],
    );
    await db.upsertItem(item);
    items.add(item);
    return item;
  }

  Future<RingItem> completeTask({
    required RingItem task,
    String? logText,
    String? said,
    String? at,
    String source = 'wake',
  }) async {
    final stamp = at ?? nowStamp();
    final day = stamp.substring(0, 10);
    if (task.repeat != null && task.repeat!.isNotEmpty) {
      if (!task.doneDates.contains(day)) task.doneDates.add(day);
    } else {
      task.done = true;
      task.doneAt = stamp;
    }
    await db.upsertItem(task);

    final log = RingItem(
      id: await db.nextItemId(),
      kind: 'log',
      text: logText ?? '完成：${task.text}',
      time: stamp,
      completes: task.id,
      source: source,
      said: said != null ? [said] : [],
    );
    await db.upsertItem(log);
    return log;
  }

  Future<void> toggleDone(RingItem task, List<RingItem> allItems) async {
    if (!task.doneNow()) {
      await completeTask(task: task, source: 'manual');
      return;
    }
    if (task.repeat != null && task.repeat!.isNotEmpty) {
      for (final d in task.periodDates()) {
        task.doneDates.remove(d);
      }
    } else {
      task.done = false;
      task.doneAt = null;
    }
    await db.upsertItem(task);
    final tStr = todayYmd();
    for (final i in allItems) {
      if (i.kind == 'log' &&
          i.completes == task.id &&
          i.time.startsWith(tStr) &&
          i.said.isEmpty) {
        await db.deleteItem(i.id);
      }
    }
  }

  /// Confirm an AI completion suggestion: marks task done at the ORIGINAL utterance timestamp/day
  /// and links the existing log to the task without losing the user's spoken words.
  Future<void> confirmPendingCompletion(
    PendingCompletion p,
    List<RingItem> allItems,
  ) async {
    final taskIdx = allItems.indexWhere((i) => i.id == p.taskId && i.kind == 'task');
    if (taskIdx >= 0) {
      final task = allItems[taskIdx];
      final day = p.day;
      if (task.repeat != null && task.repeat!.isNotEmpty) {
        if (!task.doneDates.contains(day)) task.doneDates.add(day);
      } else {
        task.done = true;
        task.doneAt = p.at;
      }
      await db.upsertItem(task);
    }
    final logIdx = allItems.indexWhere((i) => i.id == p.logId && i.kind == 'log');
    if (logIdx >= 0) {
      final log = allItems[logIdx];
      log.completes = p.taskId;
      await db.upsertItem(log);
    }
    await dismissPendingCompletion(p.id);
  }

  Future<void> dismissPendingCompletion(String id) async {
    final list = await db.loadPendingCompletions();
    list.removeWhere((e) => e.id == id);
    await db.savePendingCompletions(list);
  }

  /// Lossless undo: restores a completed task back to open AND unlinks any associated
  /// completion log back into a regular log (preserving user edits and spoken words).
  Future<void> undoTaskCompletion(
    RingItem task,
    List<RingItem> allItems,
  ) async {
    if (task.repeat != null && task.repeat!.isNotEmpty) {
      for (final d in task.periodDates()) {
        task.doneDates.remove(d);
      }
    } else {
      task.done = false;
      task.doneAt = null;
    }
    await db.upsertItem(task);
    for (final i in allItems) {
      if (i.kind == 'log' && i.completes == task.id) {
        if (i.said.isEmpty && i.source == 'manual') {
          await db.deleteItem(i.id);
        } else {
          i.completes = null;
          await db.upsertItem(i);
        }
      }
    }
  }

  Future<void> editItem(
    RingItem item, {
    required String text,
    required String kind,
    String? when,
    String? repeat,
  }) async {
    final cleanText = text.trim();
    if (cleanText.isEmpty) return;
    final cleanWhen = (kind == 'task' && when != null && when.trim().isNotEmpty)
        ? when.trim()
        : null;
    final cleanRepeat =
        (kind == 'task' && repeat != null && kRepeatLabels.containsKey(repeat))
            ? repeat
            : null;
    if (item.text == cleanText &&
        item.kind == kind &&
        item.when == cleanWhen &&
        item.repeat == cleanRepeat) {
      return;
    }
    item.history.add({
      'kind': item.kind,
      'text': item.text,
      if (item.when != null) 'when': item.when,
      if (item.repeat != null) 'repeat': item.repeat,
      'at': nowStamp(),
      'by': '手动',
    });
    item.text = cleanText;
    item.kind = kind;
    item.when = cleanWhen;
    item.repeat = cleanRepeat;
    item.updated = nowStamp();
    await db.upsertItem(item);
  }

  Future<RingItem> queuePending(String text, String at,
      {bool passive = false}) async {
    final item = RingItem(
      id: await db.nextItemId(),
      kind: 'pending',
      text: text,
      time: at,
      passive: passive,
      source: passive ? 'passive' : 'wake',
      said: [text],
    );
    await db.upsertItem(item);
    return item;
  }

  /// Active command (wake word / PTT / manual quick capture): always saved!
  /// Falls back to offline `pending` queue if API isn't configured or network fails.
  Future<RingItem> handleCommand({
    required String said,
    required AppSettings settings,
    String? at,
    String context = '',
    String source = 'wake',
  }) async =>
      (await runCommand(
        said: said,
        settings: settings,
        at: at,
        context: context,
        source: source,
      ))
          .item;

  /// 语音命令：新记一条，或者操作已有的一条（完成任务 / 归档备忘 / 删除）。
  /// 删除是软删除，进回收站。
  Future<CommandOutcome> runCommand({
    required String said,
    required AppSettings settings,
    String? at,
    String context = '',
    String source = 'wake',
  }) async {
    final items = await db.loadItems();
    final stamp = at ?? nowStamp();
    final now = DateTime.tryParse(stamp.replaceFirst(' ', 'T')) ?? DateTime.now();

    if (!settings.apiConfigured) {
      return CommandOutcome('add', await queuePending(said, stamp));
    }

    final prompt = '''你是一个随身语音助手的整理员，帮用户自动记日记。用户对吊坠说了一句话（语音转写，可能有错别字）。
先判断这句话是新记一条，还是在操作已有的某一条。只输出一个 JSON 对象，包含字段：action, target, kind, text, when, repeat, merge_into, completes。
- action：
    "add"      = 新记一条（或补充、修改刚记的，见 merge_into）。拿不准就用 add
    "complete" = 把下面某条任务标成完成，比如「银行那件事办完了」「把买牛奶勾掉」
    "archive"  = 把下面某条备忘归档收起来，比如「Wi-Fi 密码那条备忘可以归档了」
    "delete"   = 删掉下面某条，比如「删掉刚才那条」「把买牛奶那条删了」
- target：action 不是 add 时，填被操作那条的整数 id；对不上任何一条就把 action 改成 add
- kind：
    "task" = 任务：还没做、要去做的事（含有时间的安排）
    "log"  = 记录：已经做了 / 发生了的事，比如「我今天运动啦」「刚开完会」「把手套买了」
    "memo" = 备忘：要记住的信息、想法，不是要做的事
- text：整理后的简洁中文，改正明显的转写错字，去掉口头语，不加原话没有的信息
- when：任务的时间，ISO 格式（如 2026-12-10T15:00），只有日期写 YYYY-MM-DD；没有时间或不是任务写 null。现在是 $stamp（${_dateTable(now)}）
- repeat：任务的周期："daily" 每天 / "weekdays" 工作日 / "weekly" 每周 / "monthly" 每月；一次性任务、记录、备忘都写 null
- completes：kind="log" 时，如果这件事完成了下面某条未完成任务，填那条任务的整数 id；否则 null
- merge_into：如果是在补充、修改、改期、纠正下面某条同类记录（尤其是「刚记的」），填它的整数 id，并在 text/when/repeat 里写合并后的完整最新内容；新的事填 null
action 不是 add 时，kind/text 等字段照常填，但会被忽略。

未完成的任务和备忘，以及最近 15 分钟刚记下的（标「刚记的」，可以被补充或改正）：
${_contextItems(items, stamp)}

最近记下的几条（「刚才那条」通常指最后一条）：
${_recentItems(items)}

最近的对话（只用来理解前后文，不要从里面另外提取条目）：
${context.isEmpty ? '（无）' : context}

用户说的话：「$said」
/no_think''';

    try {
      final r = await _askJson(settings: settings, prompt: prompt);
      final acted = await _applyAction(items: items, r: r, said: said, at: stamp, source: source);
      if (acted != null) return acted;
      final existed = items.map((i) => i.id).toSet();
      final item = await _applyProposal(
        items: items,
        r: r,
        said: said,
        at: stamp,
        settings: settings,
        source: source,
      );
      return CommandOutcome(existed.contains(item.id) ? 'merge' : 'add', item);
    } catch (_) {
      return CommandOutcome('add', await queuePending(said, stamp));
    }
  }

  Future<CommandOutcome?> _applyAction({
    required List<RingItem> items,
    required Map<String, dynamic> r,
    required String said,
    required String at,
    required String source,
  }) async {
    final action = (r['action'] as String? ?? 'add').toLowerCase();
    final id = (r['target'] as num?)?.toInt();
    if (action == 'add' || id == null) return null;
    final idx = items.indexWhere((i) => i.id == id);
    if (idx < 0) return null;
    final target = items[idx];
    switch (action) {
      case 'complete':
        if (target.kind != 'task' || target.doneNow()) return null;
        final log = await completeTask(task: target, said: said, at: at, source: source);
        return CommandOutcome('complete', target, log: log);
      case 'archive':
        if (target.kind != 'memo' || target.done) return null;
        await setArchived(target, true);
        return CommandOutcome('archive', target);
      case 'delete':
        await db.trashItem(target);
        return CommandOutcome('delete', target);
    }
    return null;
  }

  /// 备忘归档沿用 done 字段：归档的备忘不进主列表，也不进整理时的上下文。
  Future<void> setArchived(RingItem memo, bool archived) async {
    memo.done = archived;
    memo.doneAt = archived ? nowStamp() : null;
    memo.updated = nowStamp();
    await db.upsertItem(memo);
  }

  /// Passive everyday speech digest: picks only truly worthy items (0..3).
  Future<List<RingItem>> handlePassive({
    required String text,
    required AppSettings settings,
    String? at,
    String context = '',
  }) async {
    if (!settings.apiConfigured) return const [];
    final items = await db.loadItems();
    final stamp = at ?? nowStamp();
    final now = DateTime.tryParse(stamp.replaceFirst(' ', 'T')) ?? DateTime.now();

    final prompt = '''你是一个随身语音助手的整理员，帮用户自动记日记。下面是用户最近自己说的话（语音转写，可能有错别字）。
这些话不是对你下的指令，是用户日常说话、聊天、自言自语。只挑出真正值得记下来的，大多数时候应该一条都不挑：
- task：用户明确说要去做的事（「我明天得去趟银行」「周五前要交报告」）
- log：值得写进日记的、用户已经做了或发生的事（「刚跑完五公里」「今天把外壳打印出来了」）
- memo：值得记住的具体信息（地址、某人的生日、一个想法）
寒暄、闲聊、语气词、看视频时跟着念、和别人的普通对话、意思不完整或听不清的，一律不要。
只输出 JSON：{"items": [ ... ]}，每项含 kind, text, when, repeat, merge_into, completes。没有值得记的就返回 {"items": []}。
现在是 $stamp（${_dateTable(now)}）。

未完成的任务和备忘，以及最近 15 分钟刚记下的：
${_contextItems(items, stamp)}

最近的对话（只用来理解前后文）：
${context.isEmpty ? '（无）' : context}

用户说的话：
$text
/no_think''';

    try {
      final r = await _askJson(settings: settings, prompt: prompt, temperature: 0.1);
      final rawList = (r['items'] as List? ?? const []).take(3);
      final out = <RingItem>[];
      for (final x in rawList) {
        if (x is Map) {
          out.add(await _applyProposal(
            items: items,
            r: Map<String, dynamic>.from(x),
            said: text,
            at: stamp,
            settings: settings,
            source: 'passive',
          ));
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<RingItem>> processPending(AppSettings settings) async {
    if (!settings.apiConfigured) return const [];
    final items = await db.loadItems();
    final pending = items.where((i) => i.kind == 'pending').toList();
    if (pending.isEmpty) return const [];

    final processed = <RingItem>[];
    for (final p in pending) {
      await db.deleteItem(p.id);
      if (p.passive) {
        final got = await handlePassive(
          text: p.text,
          settings: settings,
          at: p.time,
        );
        processed.addAll(got);
      } else {
        final item = await handleCommand(
          said: p.text,
          settings: settings,
          at: p.time,
        );
        processed.add(item);
        if (item.kind == 'pending') break; // Still offline
      }
    }
    return processed;
  }

  // ---------------- Daily Voice Segments & Diary (days.py) ----------------
  int _hmsToSec(String hms) {
    final parts = hms.split(':').map((e) => int.tryParse(e) ?? 0).toList();
    if (parts.length < 2) return 0;
    return parts[0] * 3600 + parts[1] * 60 + (parts.length > 2 ? parts[2] : 0);
  }

  Future<DayVoiceData> loadDayVoice(String day) async {
    final rows = await db.loadDayTranscripts(day);
    final cache = await db.loadDayCache(day);
    final segCache = Map<String, dynamic>.from(
        cache['segments'] as Map? ?? const <String, dynamic>{});
    final todayObj = cache['today'] as Map?;

    final rawSegs = <List<TranscriptLine>>[];
    var cur = <TranscriptLine>[];
    int? lastSec;
    for (final r in rows) {
      if (r.dropReason != null && r.dropReason!.isNotEmpty) continue;
      final t = _hmsToSec(r.time);
      if (cur.isNotEmpty &&
          lastSec != null &&
          (t - lastSec > 5 * 60 || t - _hmsToSec(cur.first.time) > 30 * 60)) {
        rawSegs.add(cur);
        cur = [];
      }
      cur.add(r);
      lastSec = t;
    }
    if (cur.isNotEmpty) rawSegs.add(cur);

    final segments = <VoiceSegment>[];
    var stale = false;
    for (final s in rawSegs) {
      final id = s.first.time;
      final cached = segCache[id] as Map?;
      final valid = cached != null &&
          (cached['n'] as num?)?.toInt() == s.length &&
          (cached['m'] as num?)?.toInt() == _meCount(s);
      if (!valid) stale = true;
      segments.add(VoiceSegment(
        id: id,
        start: s.first.time,
        end: s.last.time,
        lines: s,
        title: valid ? cached['title'] as String? : null,
        summary: valid ? cached['summary'] as String? : null,
      ));
    }

    final hlRaw = todayObj?['highlights'];
    final highlights = hlRaw is List
        ? hlRaw.map((e) => '$e'.trim()).where((e) => e.isNotEmpty).take(3).toList()
        : const <String>[];

    return DayVoiceData(
      day: day,
      segments: segments,
      taggedLines: [
        for (final r in rows)
          if (r.dropReason != '幻听' && (r.event != null || r.emotion != null)) r,
      ],
      diaryHeadline: todayObj?['headline'] as String?,
      diaryHighlights: highlights,
      diaryNote: todayObj?['note'] as String?,
      diaryText: todayObj?['text'] as String?,
      diaryAt: todayObj?['at'] as String?,
      stale: stale && segments.isNotEmpty,
    );
  }

  static int _meCount(List<TranscriptLine> lines) => lines.where((r) => r.me).length;

  /// 交给 AI 总结的文本：只有「我」说的话（唱歌/音乐、笑声附上标记）。
  static String segmentPromptText(List<TranscriptLine> lines) => lines
      .where((r) => r.me)
      .map((r) {
        final tags = <String>[];
        if (r.event == 'BGM' || r.event == 'Singing') tags.add('音乐/唱歌');
        if (r.event == 'Laughter') tags.add('笑声');
        return '${r.time}${tags.isEmpty ? '' : ' [${tags.join('·')}]'} ${r.text.trim()}';
      })
      .join('\n');

  static int _meaningfulChars(String text) => text
      .replaceAll(RegExp(r'[\s，。！？、,.!?…~嗯啊哦呃额哈呀吧呢嘛唉诶欸]+'), '')
      .length;

  /// Filters out pure video / podcast / bystander segments where the wearer didn't really participate.
  static bool _hasWearerParticipation(List<TranscriptLine> lines) {
    var meChars = 0;
    var otherChars = 0;
    var meTurns = 0;
    for (final r in lines) {
      final n = _meaningfulChars(r.text);
      if (r.me) {
        meChars += n;
        if (n >= 2) meTurns++;
      } else {
        otherChars += n;
      }
    }
    if (meTurns == 0 || meChars < 4) return false;
    // Watching a video or overhearing a conversation while only uttering 1 short filler ("哈哈"/"真的吗")
    if (meChars < 10 && otherChars > meChars * 3) return false;
    return true;
  }

  Future<DayVoiceData> summarizeDay(String day, AppSettings settings) async {
    final data = await loadDayVoice(day);
    final cache = await db.loadDayCache(day);
    final segCache = Map<String, dynamic>.from(
        cache['segments'] as Map? ?? const <String, dynamic>{});

    for (final s in data.segments) {
      final old = segCache[s.id] as Map?;
      // 句数和「我」的句数都没变才用缓存：改过说话人后会重新总结
      if (old != null &&
          (old['n'] as num?)?.toInt() == s.lines.length &&
          (old['m'] as num?)?.toInt() == _meCount(s.lines)) {
        continue;
      }
      // Hard gate: skip pure bystander / video segments without calling the LLM at all
      if (!_hasWearerParticipation(s.lines)) {
        segCache[s.id] = {
          'title': '零碎对话',
          'summary': '',
          'n': s.lines.length,
          'm': _meCount(s.lines),
        };
        cache['segments'] = segCache;
        await db.saveDayCache(day, cache);
        continue;
      }

      // 只把「我」说的话交给 AI。以前会附上别人的话当上下文，
      // 结果小模型常把视频、旁人讲的内容写进总结。
      var text = segmentPromptText(s.lines);
      if (text.length > 5000) text = text.substring(text.length - 5000);
      final segPrompt = '''下面是用户本人在一段时间里说的话。只根据这些话做客观提炼，不要猜测周围在播放或别人在说什么。
只输出 JSON：{"title": "不超过12字的事实标题", "summary": "一句简短事实概括"}。
如果这些话没有实质信息，title 和 summary 都输出空字符串 ""，不要猜测或编造。
/no_think

$text''';
      final r = await _askJson(settings: settings, prompt: segPrompt, temperature: 0.15);
      final title = (r['title'] as String? ?? '').trim();
      final summary = (r['summary'] as String? ?? '').trim();
      segCache[s.id] = {
        'title': title.isEmpty ? '零碎对话' : title,
        'summary': title.isEmpty ? '' : summary,
        'n': s.lines.length,
        'm': _meCount(s.lines),
      };
      cache['segments'] = segCache;
      await db.saveDayCache(day, cache);
    }

    final allItems = await db.loadItems();
    final dayItems = allItems.where((i) =>
        i.time.startsWith(day) ||
        (i.doneAt ?? '').startsWith(day) ||
        i.doneDates.contains(day));

    final segTxt = data.segments
        .map((s) {
          final c = segCache[s.id] as Map?;
          final title = (c?['title'] as String? ?? '').trim();
          if (title.isEmpty || title == '零碎对话') return '';
          final summary = (c?['summary'] as String? ?? '').trim();
          return '${s.start}–${s.end} $title${summary.isEmpty ? '' : '：$summary'}';
        })
        .where((e) => e.isNotEmpty)
        .join('\n');
    final itemTxt = dayItems.map((i) => '- ${i.text}').join('\n');

    if (segTxt.isEmpty && itemTxt.isEmpty) {
      cache['today'] = {
        'headline': '',
        'highlights': const <String>[],
        'note': '',
        'text': '',
        'at': nowStamp(),
      };
      await db.saveDayCache(day, cache);
      return loadDayVoice(day);
    }

    final dayPrompt = '''只根据下面给出的事实记录，客观压缩成 $day 的简短记录。没有提到的事绝不补充、不猜测、不延展。
只输出一个 JSON 对象：
{
  "headline": "不超过12字的简短标题，概括下面最主要的事；没有实质内容写空字符串",
  "highlights": ["最多3条事实要点，每条不超过20字，每条必须直接来自下面的记录；没有就返回 []"]
}
/no_think

对话要点：
${segTxt.isEmpty ? '（无）' : segTxt}

任务与记录：
${itemTxt.isEmpty ? '（无）' : itemTxt}''';

    final r = await _askJson(settings: settings, prompt: dayPrompt, temperature: 0.15);
    final headline = (r['headline'] as String? ?? '').trim();
    final highlights = (r['highlights'] is List)
        ? (r['highlights'] as List)
            .map((e) => '$e'.trim())
            .where((e) => e.isNotEmpty)
            .take(3)
            .toList()
        : <String>[];
    final flatText = [
      if (headline.isNotEmpty) headline,
      ...highlights.map((h) => '· $h'),
    ].join('\n');

    cache['today'] = {
      'headline': headline,
      'highlights': highlights,
      'note': '',
      'text': flatText,
      'at': nowStamp(),
    };
    await db.saveDayCache(day, cache);
    return loadDayVoice(day);
  }

  // ---------------- AI-Augmented Search & Review (RAG over local transcripts + items) ----------------
  Future<String> aiCoreStatus() => const AiCoreLlm().status();


  Set<String> _bigrams(String s) {
    final clean = s.toLowerCase().replaceAll(RegExp(r'[^\u4e00-\u9fa5a-z0-9]+'), '');
    final out = <String>{};
    for (var i = 0; i < clean.length; i++) {
      out.add(clean[i]);
      if (i + 1 < clean.length) out.add(clean.substring(i, i + 2));
    }
    return out;
  }

  double _matchScore(Set<String> qTokens, String candidate) {
    if (qTokens.isEmpty) return 0;
    final cTokens = _bigrams(candidate);
    if (cTokens.isEmpty) return 0;
    var hits = 0.0;
    for (final t in qTokens) {
      if (cTokens.contains(t)) hits += t.length >= 2 ? 2.0 : 0.4;
    }
    return hits;
  }

  Future<ReviewContextBundle> buildReviewContext({
    required int daysCount,
    required bool compact,
    bool mineOnly = false,
    String? speakerFilter, // 'all' | 'me' | 'others'
    String query = '',
  }) async {
    final effSpeaker = speakerFilter ?? (mineOnly ? 'me' : 'all');
    final now = DateTime.now();
    final dayKeys = <String>[
      for (var i = daysCount - 1; i >= 0; i--)
        todayYmd(now.subtract(Duration(days: i))),
    ];
    final allItems = await db.loadItems();
    final slideDays = await db.loadSlideDays();
    final qTokens = query.trim().isEmpty ? const <String>{} : _bigrams(query);

    final refs = <String, ReviewRef>{};
    final rankedRefs = <({String id, double score})>[];

    // 1. Collect valid transcripts across selected days
    final allVoice = <TranscriptLine>[];
    var slideCount = 0;
    for (final day in dayKeys) {
      slideCount += slideDays[day] ?? 0;
      final rows = await db.loadDayTranscripts(day);
      for (final r in rows) {
        if (r.dropReason != null && r.dropReason!.isNotEmpty) continue;
        if (effSpeaker == 'me' && !r.me) continue;
        if (effSpeaker == 'others' && r.me) continue;
        if (r.text.trim().isEmpty) continue;
        allVoice.add(r);
      }
    }

    // Select voice lines: if user asked a specific query, prioritize matching lines + most recent context
    final maxVoice = compact ? 14 : 60;
    List<TranscriptLine> chosenVoice;
    if (allVoice.length <= maxVoice) {
      chosenVoice = allVoice;
    } else if (qTokens.isNotEmpty) {
      final scored = <({int idx, double score})>[
        for (var i = 0; i < allVoice.length; i++)
          (idx: i, score: _matchScore(qTokens, allVoice[i].text)),
      ]..sort((a, b) => b.score.compareTo(a.score));
      final pickedIdx = <int>{};
      for (final s in scored.take((maxVoice * 0.65).round())) {
        if (s.score > 0.8) pickedIdx.add(s.idx);
      }
      for (var i = allVoice.length - 1; i >= 0 && pickedIdx.length < maxVoice; i--) {
        pickedIdx.add(i);
      }
      final sortedIdx = pickedIdx.toList()..sort();
      chosenVoice = [for (final i in sortedIdx) allVoice[i]];
    } else {
      chosenVoice = allVoice.sublist(allVoice.length - maxVoice);
    }

    // 2. Collect relevant tasks & memos/logs (skip personal tasks/memos when focusing solely on others' speech)
    final daySet = dayKeys.toSet();
    final relItems = effSpeaker == 'others'
        ? const <RingItem>[]
        : allItems.where((i) {
            final inDay = daySet.any((d) =>
                i.time.startsWith(d) ||
                (i.doneAt ?? '').startsWith(d) ||
                i.doneDates.contains(d));
            final openTask = i.kind == 'task' && !i.doneNow();
            final queryHit = qTokens.isNotEmpty &&
                _matchScore(qTokens, '${i.text} ${i.said.join(' ')}') >= 2.0;
            return inDay || openTask || queryHit;
          }).toList();

    final tasks = relItems.where((i) => i.kind == 'task').toList();
    final notes = relItems.where((i) => i.kind != 'task').toList();

    final maxTasks = compact ? 10 : 25;
    final maxNotes = compact ? 8 : 25;
    final shownTasks = tasks.length > maxTasks ? tasks.sublist(tasks.length - maxTasks) : tasks;
    final shownNotes = notes.length > maxNotes ? notes.sublist(notes.length - maxNotes) : notes;

    final buf = StringBuffer();

    if (shownTasks.isNotEmpty) {
      buf.writeln('【任务】');
      for (var i = 0; i < shownTasks.length; i++) {
        final item = shownTasks[i];
        final refId = 'T${i + 1}';
        final st = item.doneNow() ? '已完成' : '未完成';
        final whenStr = (item.when != null && item.when!.isNotEmpty) ? ' · ${item.when}' : '';
        buf.writeln('[$refId] ($st) ${item.text}$whenStr');
        refs[refId] = ReviewRef(
          id: refId,
          kind: 'task',
          title: item.text,
          subtitle: '$st$whenStr',
          item: item,
        );
        if (qTokens.isNotEmpty) {
          rankedRefs.add((id: refId, score: _matchScore(qTokens, '${item.text} ${item.said.join(' ')}')));
        }
      }
    }

    if (shownNotes.isNotEmpty) {
      buf.writeln('【备忘/记录】');
      for (var i = 0; i < shownNotes.length; i++) {
        final item = shownNotes[i];
        final refId = 'M${i + 1}';
        final lbl = kKindLabels[item.kind] ?? item.kind;
        final hhmm = item.time.length >= 16 ? item.time.substring(5, 16) : item.time;
        buf.writeln('[$refId] ($lbl $hhmm) ${item.text}');
        refs[refId] = ReviewRef(
          id: refId,
          kind: item.kind == 'log' ? 'log' : 'memo',
          title: item.text,
          subtitle: '$lbl · $hhmm',
          item: item,
        );
        if (qTokens.isNotEmpty) {
          rankedRefs.add((id: refId, score: _matchScore(qTokens, '${item.text} ${item.said.join(' ')}')));
        }
      }
    }

    if (chosenVoice.isNotEmpty) {
      buf.writeln('【语音转写】');
      for (var i = 0; i < chosenVoice.length; i++) {
        final v = chosenVoice[i];
        final refId = 'V${i + 1}';
        final hhmm = v.time.length >= 5 ? v.time.substring(0, 5) : v.time;
        final shortDay = v.day.length >= 10 ? v.day.substring(5) : v.day;
        final tag = v.me ? '[我] ' : '[别人] ';
        final clean = v.text.trim();
        final clip = clean.length > (compact ? 75 : 160) ? '${clean.substring(0, compact ? 75 : 160)}…' : clean;
        buf.writeln('[$refId] ($shortDay $hhmm) $tag$clip');
        refs[refId] = ReviewRef(
          id: refId,
          kind: 'voice',
          title: clean,
          subtitle: '$shortDay $hhmm · ${v.me ? '我' : '别人'}${v.audioPath != null ? ' · 有原声' : ''}',
          transcript: v,
        );
        if (qTokens.isNotEmpty) {
          rankedRefs.add((id: refId, score: _matchScore(qTokens, clean)));
        }
      }
    }

    rankedRefs.sort((a, b) => b.score.compareTo(a.score));
    final fallbackTop = [
      for (final r in rankedRefs.take(3))
        if (r.score >= 2.0 && refs[r.id] != null) refs[r.id]!,
    ];

    var text = buf.toString().trim();
    final maxChars = compact ? 2300 : 12000;
    if (text.length > maxChars) {
      text = text.substring(text.length - maxChars);
    }

    return ReviewContextBundle(
      text: text,
      daysCount: daysCount,
      transcriptLines: allVoice.length,
      itemCount: relItems.length,
      slideCount: slideCount,
      refs: refs,
      fallbackRefs: fallbackTop,
    );
  }

  Future<ReviewReply> chatReview({
    required AppSettings settings,
    required bool useAiCore,
    required ReviewContextBundle contextBundle,
    required List<ReviewMessage> history,
    required String question,
  }) async {
    final sw = Stopwatch()..start();
    final sysPrompt = '''你是用户的记忆检索与复盘助手（Teletine）。请根据下面带编号的真实记录，给用户**简短、直接、人话**的回答。
输出要求：
1. 控制在 2～4 句内，直接给结论或提炼，**绝对不要大段照抄原句**（App 会在下方自动展示你引用的原卡片）。
2. **禁止使用任何 Markdown 符号**（不要用 **、###、*、表格），分段或用「1. 2.」即可。
3. 忠于记录，没提到的不要编造。
4. 最后单独另起一行，列出你参考的编号，格式严格如：参考：T1, V3, M2（没参考到就写 参考：无）。

--- 带编号的真实记录 ---
${contextBundle.text.isEmpty ? '（暂无记录）' : contextBundle.text}''';

    final LocalLlm llm;
    if (useAiCore) {
      llm = const AiCoreLlm();
      final st = await llm.ensure();
      if (st != 'available') {
        throw Exception('端侧 AI Core 不可用（当前状态：$st）。请确认设备支持 Gemini Nano 且系统 AI Core 已更新。');
      }
    } else {
      if (settings.apiBaseUrl.trim().isEmpty || settings.isAiCore || settings.apiModel.trim().isEmpty) {
        throw Exception('请先在设置里配置电脑或云端 API 地址与模型名（例如 http://127.0.0.1:1234/v1）');
      }
      llm = OpenAiCompatLlm(settings);
    }
    final rawReply = await llm.chat(
      system: sysPrompt,
      history: [for (final m in history) LlmTurn(m.isUser, m.text)],
      user: question,
    );
    final engineLabel = llm.label;

    sw.stop();
    var cleaned = rawReply
        .replaceAll(RegExp(r'<think>[\s\S]*?</think>', multiLine: true), '')
        .trim();
    if (cleaned.isEmpty) {
      throw Exception('模型返回为空');
    }

    // Extract verified [T#] / [M#] / [V#] citation IDs from trailing `参考：...` or inline tags
    final citedIds = <String>[];
    final idPat = RegExp(r'\b([TMV]\d{1,3})\b', caseSensitive: false);
    for (final m in idPat.allMatches(cleaned)) {
      final id = m.group(1)!.toUpperCase();
      if (contextBundle.refs.containsKey(id) && !citedIds.contains(id)) {
        citedIds.add(id);
      }
    }

    // Strip raw trailing `参考：...` line & raw bracketed IDs `[T1]` from display text
    cleaned = cleaned
        .replaceAll(RegExp(r'\n?\s*参考\s*[：:].*$', multiLine: true), '')
        .replaceAll(RegExp(r'\s*\[[TMV]\d{1,3}(?:\s*[,，、]\s*[TMV]\d{1,3})*\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
        .trim();

    var refs = [
      for (final id in citedIds.take(5)) contextBundle.refs[id]!,
    ];
    // Local search fallback if 2B model forgot to emit IDs
    if (refs.isEmpty && contextBundle.fallbackRefs.isNotEmpty) {
      refs = contextBundle.fallbackRefs.take(3).toList();
    }

    return ReviewReply(
      text: cleaned,
      engineLabel: engineLabel,
      elapsedMs: sw.elapsedMilliseconds,
      refs: refs,
    );
  }
}

class ReviewRef {
  const ReviewRef({
    required this.id,
    required this.kind, // task | memo | log | voice
    required this.title,
    required this.subtitle,
    this.item,
    this.transcript,
  });

  final String id;
  final String kind;
  final String title;
  final String subtitle;
  final RingItem? item;
  final TranscriptLine? transcript;
}

class ReviewContextBundle {
  const ReviewContextBundle({
    required this.text,
    required this.daysCount,
    required this.transcriptLines,
    required this.itemCount,
    required this.slideCount,
    this.refs = const {},
    this.fallbackRefs = const [],
  });

  final String text;
  final int daysCount;
  final int transcriptLines;
  final int itemCount;
  final int slideCount;
  final Map<String, ReviewRef> refs;
  final List<ReviewRef> fallbackRefs;
}

class ReviewMessage {
  const ReviewMessage({
    required this.isUser,
    required this.text,
    this.engineLabel,
    this.elapsedMs,
    this.isError = false,
    this.refs = const [],
  });

  final bool isUser;
  final String text;
  final String? engineLabel;
  final int? elapsedMs;
  final bool isError;
  final List<ReviewRef> refs;
}

class ReviewReply {
  const ReviewReply({
    required this.text,
    required this.engineLabel,
    required this.elapsedMs,
    this.refs = const [],
  });

  final String text;
  final String engineLabel;
  final int elapsedMs;
  final List<ReviewRef> refs;
}
