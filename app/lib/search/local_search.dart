import 'dart:convert';

import '../llm/local_llm.dart';
import '../models/app_models.dart';
import '../storage/local_db.dart';

part 'moments.dart';

class RecallQuery {
  RecallQuery(this.words, this.period, this.start, this.end);
  final String words, period;
  final String? start, end;
  static const periods = [
    '全部时间',
    '今天',
    '昨天',
    '前天',
    '本周',
    '上周',
    '本月',
    '上个月',
    '近七天',
    '近三十天',
  ];

  factory RecallQuery.parse(String input, {String? period, DateTime? now}) {
    final n = now ?? DateTime.now();
    DateTime day(int offset) => DateTime(n.year, n.month, n.day + offset);
    final monday = 1 - n.weekday;
    var words = input.trim();
    final prefix = RegExp(
      r'^(今天|昨天|前天|本周|上周|这周|上星期|本月|上个月|上月|近七天|近三十天)(?:的|[，, ]+)?',
    ).firstMatch(words);
    if (prefix != null) words = words.substring(prefix.end).trim();
    final p =
        period ??
        const {'这周': '本周', '上星期': '上周', '上月': '上个月'}[prefix?[1]] ??
        prefix?[1] ??
        periods.first;
    final (a, b) = switch (p) {
      '今天' => (day(0), day(1)),
      '昨天' => (day(-1), day(0)),
      '前天' => (day(-2), day(-1)),
      '上周' => (day(monday - 7), day(monday)),
      '本周' => (day(monday), day(1)),
      '本月' => (DateTime(n.year, n.month), day(1)),
      '上个月' => (DateTime(n.year, n.month - 1), DateTime(n.year, n.month)),
      '近七天' => (day(-6), day(1)),
      '近三十天' => (day(-29), day(1)),
      _ => (null, null),
    };
    if (period != null && RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(period)) {
      final d = DateTime.parse(period);
      return RecallQuery(
        words,
        period,
        period,
        todayYmd(DateTime(d.year, d.month, d.day + 1)),
      );
    }
    return RecallQuery(
      words,
      p,
      a == null ? null : todayYmd(a),
      b == null ? null : todayYmd(b),
    );
  }

  List<String> get tokens => words
      .toLowerCase()
      .split(RegExp(r'[\s，、,]+'))
      .where((t) => t.isNotEmpty)
      .toSet()
      .toList();
  List<String> terms(List<String> extra) =>
      {...tokens, ...extra.map((t) => t.toLowerCase())}.toList();
  int rank(String body, List<String> extra) {
    final s = body.toLowerCase();
    if (words.isEmpty) return 1;
    if (s.contains(words.toLowerCase())) return 4;
    final parts = tokens;
    if (parts.isNotEmpty && parts.every(s.contains)) return 3;
    if (parts.any(s.contains)) return 2;
    return extra.any((t) => s.contains(t.toLowerCase())) ? 1 : 0;
  }
}

abstract interface class QueryExpander {
  Future<List<String>> expand(String query);
}

/// 用端侧小模型扩展搜索词。默认 AI Core，将来可换成 Qwen / 苹果本地模型。
class CoreExpander implements QueryExpander {
  const CoreExpander({this.llm = const AiCoreLlm()});
  final LocalLlm llm;

  static List<String> parse(String output, String original) {
    final a = output.indexOf('['), b = output.lastIndexOf(']');
    if (a < 0 || b <= a) return [];
    try {
      final list = jsonDecode(output.substring(a, b + 1));
      if (list is! List) return [];
      final seen = {
        original.toLowerCase(),
        ...original.toLowerCase().split(RegExp(r'\s+')),
      };
      return list
          .whereType<String>()
          .map((s) => s.trim())
          .where(
            (s) =>
                RegExp(r'^[\u3400-\u9fffA-Za-z0-9+#-]{2,16}$').hasMatch(s) &&
                seen.add(s.toLowerCase()),
          )
          .take(5)
          .toList();
    } on FormatException {
      return [];
    }
  }

  @override
  Future<List<String>> expand(String query) async {
    final status = await llm.status();
    if (status != 'available') throw StateError('unavailable');
    final answer = await llm.generate(
      '为本地全文检索提取关键词。仅输出 JSON 字符串数组，包含原句中的核心名词、同义词或口语别称，最多5个词。不要回答问题。示例：上次说要买的手套呢 → ["手套","手套子","护手套"]。查询：' +
          jsonEncode(query),
      temperature: 0.0,
      json: true,
      timeout: const Duration(seconds: 20),
    );
    return parse(answer, query);
  }
}

class RecallHit {
  const RecallHit(
    this.kind,
    this.stamp,
    this.body,
    this.rank, {
    this.id,
    this.isMe,
  });
  final String kind, stamp, body;
  final int rank;
  final int? id;
  /// For transcript/sound hits: true = 我, false = 别人, null = structured item/diary
  final bool? isMe;
  String get source => kKindLabels[kind] ?? kind;
}

Iterable<String> diaryTexts(String payload) sync* {
  final data = jsonDecode(payload);
  if (data is! Map) return;
  final today = data['today'];
  if (today is Map) {
    final text = today['text'];
    if (text is String && text.isNotEmpty) {
      yield text;
    } else {
      for (final v in [today['headline'], today['highlights'], today['note']]) {
        if (v is String) yield v;
        if (v is List) yield* v.whereType<String>();
      }
    }
  }
  final parts = data['segments'];
  if (parts is Map) {
    for (final p in parts.values.whereType<Map>()) {
      yield [p['title'], p['summary']].whereType<String>().join('\n');
    }
  }
}

class LocalSearch {
  LocalSearch(this.store);
  final LocalDb store;
  static const visible = "(drop_reason IS NULL OR drop_reason = '')";

  Future<List<RecallHit>> find(
    RecallQuery q,
    List<String> extra, {
    required int limit,
    bool mine = false,
    String? speaker, // 'all' | 'me' | 'others'
    bool Function()? cancelled,
  }) async {
    if (q.tokens.isEmpty && (q.words.isNotEmpty || q.start == null)) return [];
    final effSpeaker = speaker ?? (mine ? 'me' : 'all');
    final spkSql = switch (effSpeaker) {
      'me' => 'me = 1',
      'others' => 'me = 0',
      _ => '1',
    };
    final db = await store.db;
    final hits = <RecallHit>[];
    final terms = q.terms(extra);
    String matches(String field, String op, int count) =>
        List.filled(count, 'instr(lower($field), ?) > 0').join(op);
    String range(String column) =>
        q.start == null ? '1' : '$column >= ? AND $column < ?';
    final dates = [
      if (q.start != null) ...[q.start, q.end],
    ];
    final parts = q.tokens;
    // Only expose the event label here. A suppressed transcript must never
    // become readable just because a sound was classified in the same clip.
    final soundKeys = soundLabels.keys
        .where(
          (key) =>
              terms.contains(soundLabels[key]) ||
              terms.contains(key.toLowerCase()),
        )
        .toList();
    if (soundKeys.isNotEmpty) {
      final keys = List.filled(soundKeys.length, '?').join(',');
      final sounds = await db.rawQuery(
        '''
        SELECT day,time,event,me FROM transcripts
        WHERE event IN ($keys) AND $soundVisible AND ${range("day")}
        AND $spkSql
        ORDER BY day DESC,time DESC,id DESC LIMIT ?''',
        [...soundKeys, ...dates, limit],
      );
      for (final sound in sounds) {
        final label = soundLabels[sound['event']]!;
        final exact =
            parts.contains(label) ||
            parts.contains((sound['event'] as String).toLowerCase());
        hits.add(
          RecallHit(
            '声音',
            '${sound["day"]} ${sound["time"]}',
            label,
            exact ? 4 : 1,
            isMe: (sound['me'] as num? ?? 1) != 0,
          ),
        );
      }
    }
    final order = terms.isEmpty
        ? '1'
        : '''
      CASE WHEN instr(lower(text), ?) > 0 THEN 4
      WHEN ${matches("text", " AND ", parts.length)} THEN 3
      WHEN ${matches("text", " OR ", parts.length)} THEN 2 ELSE 1 END''';
    final rows = await db.rawQuery(
      '''
      SELECT id,day,time,text,me,$order AS relevance FROM transcripts
      WHERE $visible AND $spkSql AND ${range("day")} AND text != ''
      AND (${terms.isEmpty ? "1" : matches("text", " OR ", terms.length)})
      ORDER BY relevance DESC,day DESC,time DESC,id DESC LIMIT ?''',
      [
        if (terms.isNotEmpty) ...[q.words.toLowerCase(), ...parts, ...parts],
        ...dates,
        ...terms,
        limit,
      ],
    );
    for (final r in rows) {
      hits.add(
        RecallHit(
          '转写',
          '${r["day"]} ${r["time"]}',
          r['text'] as String,
          r['relevance'] as int,
          id: r['id'] as int,
          isMe: (r['me'] as num? ?? 1) != 0,
        ),
      );
    }
    void collect(String kind, String stamp, String body) {
      if (body.trim().isEmpty) return;
      final score = q.rank(body, extra);
      if (score > 0) hits.add(RecallHit(kind, stamp, body, score));
    }

    // Personal structured items & diary are always the wearer's own records;
    // when filtering strictly for "others", search only transcripts/sounds.
    if (effSpeaker != 'others') {
      for (final diary in [false, true]) {
        final table = diary ? 'day_cache' : 'items';
        final fields = diary ? 'day,payload' : 'time,kind,text,said';
        final date = diary ? 'day' : 'substr(time,1,10)';
        final body = diary ? 'payload' : "(text || ' ' || said)";
        final where = terms.isEmpty ? '1' : matches(body, ' OR ', terms.length);
        int? cursor;
        while (true) {
          if (cancelled?.call() ?? false) return [];
          final page = await db.rawQuery(
            'SELECT rowid AS rid,$fields FROM $table WHERE ' +
                range(date) +
                ' AND ($where) ' +
                (cursor == null ? '' : 'AND rowid < ? ') +
                'ORDER BY rowid DESC LIMIT 100',
            [...dates, ...terms, ?cursor],
          );
          for (final r in page) {
            try {
              if (diary) {
                for (final s in diaryTexts(r['payload'] as String).toSet()) {
                  collect('日历摘要', r['day'] as String, s);
                }
              } else {
                final stamp = r['time'] as String;
                final text = r['text'] as String;
                collect(r['kind'] as String, stamp, text);
                final said = jsonDecode(r['said'] as String);
                if (said is List) {
                  for (final line in said.whereType<String>().toSet()) {
                    if (line != text) collect('记录原话', stamp, line);
                  }
                }
              }
            } on FormatException {
              continue;
            }
          }
          if (page.length < 100) break;
          cursor = page.last['rid'] as int;
        }
      }
    }
    hits.sort(
      (a, b) => a.rank == b.rank
          ? b.stamp.compareTo(a.stamp)
          : b.rank.compareTo(a.rank),
    );
    return hits.take(limit).toList();
  }

  Future<List<RecallHit>> context(
    RecallHit hit,
    bool mine, {
    String? speaker,
  }) async {
    final db = await store.db;
    final day = hit.stamp.split(' ').first;
    final effSpeaker = speaker ?? (mine ? 'me' : 'all');
    final spkFilter = switch (effSpeaker) {
      'me' => 'me=1 AND ',
      'others' => 'me=0 AND ',
      _ => '',
    };
    final rows = await db.rawQuery(
      "SELECT id,time,text,me FROM transcripts WHERE day=? AND $visible AND " +
          spkFilter +
          "id BETWEEN ? AND ? AND abs(strftime('%s',time)-strftime('%s',?))<=300 ORDER BY id",
      [day, hit.id! - 2, hit.id! + 2, hit.stamp.split(' ').last],
    );
    return rows
        .map(
          (r) => RecallHit(
            '转写',
            day + ' ' + (r['time'] as String),
            r['text'] as String,
            0,
            id: r['id'] as int,
            isMe: (r['me'] as num? ?? 1) != 0,
          ),
        )
        .toList();
  }
}
