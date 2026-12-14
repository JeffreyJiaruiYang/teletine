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

class AppSettings {
  const AppSettings({
    this.apiBaseUrl = 'https://api.deepseek.com/v1',
    this.apiKey = '',
    this.apiModel = 'deepseek-chat',
    this.passiveEnabled = true,
    this.notifyEnabled = true,
    this.voiceCheckEnabled = true,
    this.trLite = false,
    this.trMine = false,
    this.keepAudio = false,
    this.keepAudioDays = 3,
  });

  final String apiBaseUrl;
  final String apiKey;
  final String apiModel;
  final bool passiveEnabled;
  final bool notifyEnabled;
  final bool voiceCheckEnabled;
  final bool trLite;
  final bool trMine;
  /// 把每句转写对应的原始录音存成 wav，转写页可以点开听；超过 keepAudioDays 天自动删
  final bool keepAudio;
  final int keepAudioDays;

  bool get isLocalUrl =>
      apiBaseUrl.contains('localhost') ||
      apiBaseUrl.contains('127.0.0.1') ||
      apiBaseUrl.contains('192.168.') ||
      apiBaseUrl.contains('10.0.') ||
      apiBaseUrl.contains('172.16.');

  /// API 地址填 "aicore" = 用手机自带的 AI Core（Gemini Nano），不要 Key 和模型名
  bool get isAiCore => apiBaseUrl.trim().toLowerCase() == 'aicore';

  bool get apiConfigured =>
      isAiCore ||
      networkEnabled &&
      apiBaseUrl.trim().isNotEmpty &&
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
    bool? trLite,
    bool? trMine,
    bool? keepAudio,
    int? keepAudioDays,
  }) =>
      AppSettings(
        apiBaseUrl: apiBaseUrl ?? this.apiBaseUrl,
        apiKey: apiKey ?? this.apiKey,
        apiModel: apiModel ?? this.apiModel,
        passiveEnabled: passiveEnabled ?? this.passiveEnabled,
        notifyEnabled: notifyEnabled ?? this.notifyEnabled,
        voiceCheckEnabled: voiceCheckEnabled ?? this.voiceCheckEnabled,
        trLite: trLite ?? this.trLite,
        trMine: trMine ?? this.trMine,
        keepAudio: keepAudio ?? this.keepAudio,
        keepAudioDays: keepAudioDays ?? this.keepAudioDays,
      );
}
