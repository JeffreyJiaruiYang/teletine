import 'dart:convert';

const networkEnabled = bool.fromEnvironment('TELETINE_NETWORK');

const Map<String, String> kKindLabels = {
  'task': '任务',
  'log': '记录',
  'memo': '备忘',
  'pending': '待整理',
};

const Map<String, String> kRepeatLabels = {
  'daily': '每天',
  'weekdays': '工作日',
  'weekly': '每周',
  'monthly': '每月',
};

String todayYmd([DateTime? dt]) {
  final d = dt ?? DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

String nowStamp([DateTime? dt]) {
  final d = dt ?? DateTime.now();
  return '${todayYmd(d)} '
      '${d.hour.toString().padLeft(2, '0')}:'
      '${d.minute.toString().padLeft(2, '0')}';
}

String nowHms([DateTime? dt]) {
  final d = dt ?? DateTime.now();
  return '${d.hour.toString().padLeft(2, '0')}:'
      '${d.minute.toString().padLeft(2, '0')}:'
      '${d.second.toString().padLeft(2, '0')}';
}

class TrashedItem {
  const TrashedItem({required this.trashId, required this.deletedAt, required this.item});
  final int trashId;
  final String deletedAt;
  final RingItem item;
}

class RingItem {
  RingItem({
    required this.id,
    required this.kind,
    required this.text,
    required this.time,
    this.when,
    this.repeat,
    this.done = false,
    this.doneAt,
    List<String>? doneDates,
    this.completes,
    this.source = 'wake',
    this.passive = false,
    List<String>? said,
    List<Map<String, dynamic>>? history,
    this.updated,
  })  : doneDates = doneDates ?? [],
        said = said ?? [],
        history = history ?? [];

  int id;
  String kind; // task | log | memo | pending
  String text;
  String time; // YYYY-MM-DD HH:MM (log/pending time or task/memo created time)
  String? when; // ISO date or datetime for task
  String? repeat; // daily | weekdays | weekly | monthly
  bool done;
  String? doneAt;
  List<String> doneDates;
  int? completes;
  String source; // wake | passive | ptt | manual
  bool passive;
  List<String> said;
  List<Map<String, dynamic>> history;
  String? updated;

  List<String> periodDates([DateTime? ref]) {
    final now = ref ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tStr = todayYmd(today);
    if (repeat == 'weekly') {
      return doneDates.where((d) {
        final parsed = DateTime.tryParse(d);
        if (parsed == null) return false;
        return today.difference(parsed).inDays < 7 &&
            today.difference(parsed).inDays >= 0;
      }).toList();
    }
    if (repeat == 'monthly') {
      final ym = tStr.substring(0, 7);
      return doneDates.where((d) => d.startsWith(ym)).toList();
    }
    return doneDates.where((d) => d == tStr).toList();
  }

  bool doneNow([DateTime? ref]) {
    if (repeat != null && repeat!.isNotEmpty) {
      return periodDates(ref).isNotEmpty;
    }
    return done;
  }

  int streak([DateTime? ref]) {
    final set = doneDates.toSet();
    final now = ref ?? DateTime.now();
    var day = DateTime(now.year, now.month, now.day);
    if (!set.contains(todayYmd(day))) {
      day = day.subtract(const Duration(days: 1));
    }
    var n = 0;
    while (set.contains(todayYmd(day))) {
      n++;
      day = day.subtract(const Duration(days: 1));
    }
    return n;
  }

  Map<String, dynamic> toRow() => {
        'id': id,
        'kind': kind,
        'text': text,
        'time': time,
        'when_at': when,
        'repeat_rule': repeat,
        'done': done ? 1 : 0,
        'done_at': doneAt,
        'done_dates': jsonEncode(doneDates),
        'completes': completes,
        'source': source,
        'passive': passive ? 1 : 0,
        'said': jsonEncode(said),
        'history': jsonEncode(history),
        'updated': updated,
      };

  factory RingItem.fromRow(Map<String, dynamic> r) => RingItem(
        id: (r['id'] as num).toInt(),
        kind: r['kind'] as String? ?? 'memo',
        text: r['text'] as String? ?? '',
        time: r['time'] as String? ?? nowStamp(),
        when: r['when_at'] as String?,
        repeat: r['repeat_rule'] as String?,
        done: (r['done'] as num? ?? 0) != 0,
        doneAt: r['done_at'] as String?,
        doneDates: _decodeStringList(r['done_dates']),
        completes: (r['completes'] as num?)?.toInt(),
        source: r['source'] as String? ?? 'wake',
        passive: (r['passive'] as num? ?? 0) != 0,
        said: _decodeStringList(r['said']),
        history: _decodeMapList(r['history']),
        updated: r['updated'] as String?,
      );

  static List<String> _decodeStringList(dynamic raw) {
    if (raw == null || raw is! String || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List).map((e) => '$e').toList();
    } catch (_) {
      return [];
    }
  }

  static List<Map<String, dynamic>> _decodeMapList(dynamic raw) {
    if (raw == null || raw is! String || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return [];
    }
  }
}

class TranscriptLine {
  TranscriptLine({
    this.id,
    required this.day,
    required this.time,
    required this.text,
    this.score,
    this.me = true,
    this.dropReason,
    this.wake = false,
    this.cont = false,
    this.ptt = false,
    this.secs = 0.0,
    this.audioPath,
    this.emotion,
    this.event,
  });

  final int? id;
  final String day; // YYYY-MM-DD
  final String time; // HH:MM:SS
  final String text;
  final double? score;
  final bool me;
  final String? dropReason;
  final bool wake;
  final bool cont;
  final bool ptt;
  final double secs;
  /// 这句话的原始录音（wav），没开「保存录音」或已过期时为 null / 文件不存在
  final String? audioPath;
  /// SenseVoice 情绪标签（HAPPY / SAD / ANGRY / SURPRISED / NEUTRAL）
  final String? emotion;
  /// SenseVoice 声音事件标签（Laughter / BGM / Applause / Crying / Cough / Sneeze）
  final String? event;

  Map<String, dynamic> toRow() => {
        'day': day,
        'time': time,
        'text': text,
        'score': score,
        'me': me ? 1 : 0,
        'drop_reason': dropReason,
        'wake': wake ? 1 : 0,
        'cont': cont ? 1 : 0,
        'ptt': ptt ? 1 : 0,
        'secs': secs,
        'audio_path': audioPath,
        'emotion': emotion,
        'event': event,
      };

  TranscriptLine copyWith({
    String? text,
    bool? me,
    String? audioPath,
    bool clearAudio = false,
    String? emotion,
    String? event,
    bool setEvent = false,
  }) =>
      TranscriptLine(
        id: id,
        day: day,
        time: time,
        text: text ?? this.text,
        score: score,
        me: me ?? this.me,
        dropReason: dropReason,
        wake: wake,
        cont: cont,
        ptt: ptt,
        secs: secs,
        audioPath: clearAudio ? null : (audioPath ?? this.audioPath),
        emotion: emotion ?? this.emotion,
        event: setEvent ? event : this.event,
      );

  factory TranscriptLine.fromRow(Map<String, dynamic> r) => TranscriptLine(
        id: (r['id'] as num?)?.toInt(),
        day: r['day'] as String? ?? todayYmd(),
        time: r['time'] as String? ?? '00:00:00',
        text: r['text'] as String? ?? '',
        score: (r['score'] as num?)?.toDouble(),
        me: (r['me'] as num? ?? 1) != 0,
        dropReason: r['drop_reason'] as String?,
        wake: (r['wake'] as num? ?? 0) != 0,
        cont: (r['cont'] as num? ?? 0) != 0,
        ptt: (r['ptt'] as num? ?? 0) != 0,
        secs: (r['secs'] as num?)?.toDouble() ?? 0.0,
        audioPath: r['audio_path'] as String?,
        emotion: r['emotion'] as String?,
        event: r['event'] as String?,
      );
}

/// 转写页的过滤：speaker 是 'all' | 'me' | 'others'；lite（省流版）去掉被丢弃的和只有语气词的。
bool transcriptVisible(TranscriptLine t, {required String speaker, required bool lite}) {
  if (lite) {
    if (t.dropReason != null && t.dropReason!.isNotEmpty) return false;
    final stripped = t.text.replaceAll(RegExp(r'[\s，。！？、,.!?…~嗯啊哦呃额哈呀吧呢嘛唉诶欸]'), '');
    if (stripped.length < 3) return false;
  }
  if (speaker == 'me') return t.me && t.dropReason == null;
  if (speaker == 'others') return !t.me && t.dropReason == null;
  return true;
}

class PendingCompletion {
  PendingCompletion({
    required this.id,
    required this.taskId,
    required this.logId,
    required this.said,
    required this.logText,
    required this.at,
    required this.createdAtMs,
  });

  final String id;
  final int taskId;
  final int logId;
  final String said;
  final String logText;
  final String at; // YYYY-MM-DD HH:MM (real utterance timestamp!)
  final int createdAtMs;

  String get day => at.length >= 10 ? at.substring(0, 10) : todayYmd();
  String get hhmm => at.length >= 16 ? at.substring(11, 16) : at;

  Map<String, dynamic> toJson() => {
        'id': id,
        'taskId': taskId,
        'logId': logId,
        'said': said,
        'logText': logText,
        'at': at,
        'createdAtMs': createdAtMs,
      };

  factory PendingCompletion.fromJson(Map<String, dynamic> m) => PendingCompletion(
        id: m['id'] as String? ?? '',
        taskId: (m['taskId'] as num?)?.toInt() ?? 0,
        logId: (m['logId'] as num?)?.toInt() ?? 0,
        said: m['said'] as String? ?? '',
        logText: m['logText'] as String? ?? '',
        at: m['at'] as String? ?? nowStamp(),
        createdAtMs: (m['createdAtMs'] as num?)?.toInt() ?? 0,
      );
}

class VoiceSegment {
  VoiceSegment({
    required this.id,
    required this.start,
    required this.end,
    required this.lines,
    this.title,
    this.summary,
  });

  final String id;
  final String start;
  final String end;
  final List<TranscriptLine> lines;
  String? title;
  String? summary;
}

class DayVoiceData {
  DayVoiceData({
    required this.day,
    required this.segments,
    this.taggedLines = const [],
    this.diaryHeadline,
    this.diaryHighlights = const [],
    this.diaryNote,
    this.diaryText,
    this.diaryAt,
    required this.stale,
  });

  final String day;
  final List<VoiceSegment> segments;
  /// Includes sound-only detections excluded from dialogue and AI summaries.
  final List<TranscriptLine> taggedLines;
  final String? diaryHeadline;
  final List<String> diaryHighlights;
  final String? diaryNote;
  final String? diaryText;
  final String? diaryAt;
  final bool stale;

  bool get hasDiary =>
      (diaryHeadline != null && diaryHeadline!.isNotEmpty) ||
      diaryHighlights.isNotEmpty ||
      (diaryText != null && diaryText!.isNotEmpty);
}

class SlideBreakdown {
  const SlideBreakdown({
    this.total = 0,
    this.slide = 0,
    this.spin = 0,
    this.slideQuiet = 0,
  });

  final int total;
  final int slide;
  final int spin;
  final int slideQuiet;
}

/// 任务列表排序：没完成的在前；没完成的里，不在手动顺序里的（新加的）排最上面、按时间，
/// 其余按拖动排出的顺序；完成的按时间排在后面。
List<RingItem> sortTasks(Iterable<RingItem> tasks, List<int> order) {
  final rank = {for (final (i, id) in order.indexed) id: i};
  final list = tasks.toList();
  list.sort((a, b) {
    final d = (a.doneNow() ? 1 : 0) - (b.doneNow() ? 1 : 0);
    if (d != 0) return d;
    if (!a.doneNow()) {
      final ra = rank[a.id] ?? -1, rb = rank[b.id] ?? -1;
      if (ra != rb) return ra.compareTo(rb);
    }
    return (a.when ?? '9').compareTo(b.when ?? '9');
  });
  return list;
}

class BatteryPoint {
  const BatteryPoint({
    required this.tsMs,
    required this.percent,
    required this.charging,
  });

  final int tsMs;
  final int percent;
  final bool charging;
}

class LlmPreset {
  const LlmPreset({
    required this.name,
    required this.baseUrl,
    required this.model,
    required this.hint,
  });

  final String name;
  final String baseUrl;
  final String model;
  final String hint;
}

const List<LlmPreset> kLlmPresets = [
  LlmPreset(
    name: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    model: 'deepseek-chat',
    hint: '国内直连、便宜好用（推荐）',
  ),
  LlmPreset(
    name: '通义千问',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    model: 'qwen-plus',
    hint: '阿里云百炼 OpenAI 兼容接口',
  ),
  LlmPreset(
    name: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    model: 'gpt-4o-mini',
    hint: '官方 API 或中转地址',
  ),
  LlmPreset(
    name: 'LM Studio',
    baseUrl: 'http://192.168.1.100:1234/v1',
    model: 'qwen/qwen3-4b',
    hint: '局域网本地大模型（无需 API Key）',
  ),
];

const String kDefaultWakeWords = '帮我记一下';
const double kDefaultSpeakerThreshold = 0.38;

/// Validates API endpoint transport security:
/// - `'aicore'` (on-device) and empty string are always allowed
/// - `https://` (TLS) is always allowed
/// - `http://` is allowed ONLY for loopback or private LAN hosts (127.0.0.1 / localhost / 10.* / 192.168.* / 172.16-31.*)
bool isSafeApiUrl(String rawUrl) {
  final s = rawUrl.trim();
  if (s.isEmpty || s.toLowerCase() == 'aicore') return true;
  final uri = Uri.tryParse(s);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'https') return true;
  if (scheme != 'http') return false;
  return isPrivateOrLocalHost(uri.host);
}

bool isPrivateOrLocalHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' || h == '127.0.0.1' || h == '::1') return true;
  if (h.startsWith('10.') || h.startsWith('192.168.')) return true;
  final m172 = RegExp(r'^172\.(\d+)\.').firstMatch(h);
  if (m172 != null) {
    final second = int.tryParse(m172.group(1)!) ?? -1;
    if (second >= 16 && second <= 31) return true;
  }
  return false;
}

class AppSettings {
  const AppSettings({
    this.apiBaseUrl = 'https://api.deepseek.com/v1',
    this.apiKey = '',
    this.apiModel = 'deepseek-chat',
    this.passiveEnabled = true,
    this.notifyEnabled = true,
    this.voiceCheckEnabled = true,
    this.speakerThreshold = kDefaultSpeakerThreshold,
    this.wakeWords = kDefaultWakeWords,
    this.trLite = false,
    this.trSpeaker = 'all', // 'all' | 'me' | 'others'
    this.keepAudio = false,
    this.keepAudioDays = 3,
    this.complianceAck = true,
    this.imuCounting = false,
  });

  final String apiBaseUrl;
  final String apiKey;
  final String apiModel;
  final bool passiveEnabled;
  final bool notifyEnabled;
  final bool voiceCheckEnabled;
  /// 声纹相似度门槛（0.24 ~ 0.58，ERes2Net 推荐 0.38）
  final double speakerThreshold;
  /// 逗号分隔的唤醒词列表（如「帮我记一下, 小鱼干」）
  final String wakeWords;
  final bool trLite;
  /// 转写/搜索默认说话人过滤：'all' | 'me' | 'others'
  final String trSpeaker;
  /// 把每句符合声纹的机主原始录音存成 wav，转写页可以点开听；超过 keepAudioDays 天自动删
  final bool keepAudio;
  final int keepAudioDays;
  /// 用户是否已阅读并确认一次性的隐私与合法使用告知
  final bool complianceAck;
  /// 推牌计数用六轴（实验，费电）。默认关：吊坠里六轴休眠，只用声音计数。
  final bool imuCounting;

  bool get trMine => trSpeaker == 'me';

  List<String> get wakeWordList => wakeWords
      .split(RegExp(r'[,，、;\n；]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  String get primaryWakeWord {
    final list = wakeWordList;
    return list.isEmpty ? kDefaultWakeWords : list.first;
  }

  bool get isLocalUrl {
    final uri = Uri.tryParse(apiBaseUrl.trim());
    return uri != null && uri.host.isNotEmpty && isPrivateOrLocalHost(uri.host);
  }

  /// API 地址填 "aicore" = 用手机自带的 AI Core（Gemini Nano），不要 Key 和模型名
  bool get isAiCore => apiBaseUrl.trim().toLowerCase() == 'aicore';

  bool get apiConfigured =>
      isAiCore ||
      networkEnabled &&
      apiBaseUrl.trim().isNotEmpty &&
      isSafeApiUrl(apiBaseUrl) &&
      apiModel.trim().isNotEmpty &&
      (isLocalUrl || apiKey.trim().isNotEmpty);

  String get shortModelLabel {
    final m = apiModel.trim();
    if (m.isEmpty) return 'API';
    final part = m.contains('/') ? m.split('/').last : m;
    if (part.length <= 10) return part.toUpperCase();
    return part.substring(0, 10).toUpperCase();
  }

  AppSettings copyWith({
    String? apiBaseUrl,
    String? apiKey,
    String? apiModel,
    bool? passiveEnabled,
    bool? notifyEnabled,
    bool? voiceCheckEnabled,
    double? speakerThreshold,
    String? wakeWords,
    bool? trLite,
    String? trSpeaker,
    bool? trMine,
    bool? keepAudio,
    int? keepAudioDays,
    bool? complianceAck,
    bool? imuCounting,
  }) =>
      AppSettings(
        apiBaseUrl: apiBaseUrl ?? this.apiBaseUrl,
        apiKey: apiKey ?? this.apiKey,
        apiModel: apiModel ?? this.apiModel,
        passiveEnabled: passiveEnabled ?? this.passiveEnabled,
        notifyEnabled: notifyEnabled ?? this.notifyEnabled,
        voiceCheckEnabled: voiceCheckEnabled ?? this.voiceCheckEnabled,
        speakerThreshold: (speakerThreshold ?? this.speakerThreshold).clamp(0.22, 0.62).toDouble(),
        wakeWords: wakeWords ?? this.wakeWords,
        trLite: trLite ?? this.trLite,
        trSpeaker: trSpeaker ?? (trMine != null ? (trMine ? 'me' : 'all') : this.trSpeaker),
        keepAudio: keepAudio ?? this.keepAudio,
        keepAudioDays: keepAudioDays ?? this.keepAudioDays,
        complianceAck: complianceAck ?? this.complianceAck,
        imuCounting: imuCounting ?? this.imuCounting,
      );
}
