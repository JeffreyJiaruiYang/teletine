import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../models/app_models.dart';

class LocalDb {
  Database? _db;

  Future<Database> get db async {
    if (_db != null) return _db!;
    final root = await getDatabasesPath();
    final path = p.join(root, 'otolith_ring.sqlite3');
    _db = await openDatabase(
      path,
      version: 4,
      onUpgrade: (db, oldV, newV) async {
        if (oldV < 4) await _createTrash(db);
        if (oldV < 2) {
          await db.execute('ALTER TABLE transcripts ADD COLUMN audio_path TEXT');
        }
        if (oldV < 3) {
          await db.execute('ALTER TABLE transcripts ADD COLUMN emotion TEXT');
          await db.execute('ALTER TABLE transcripts ADD COLUMN event TEXT');
        }
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE items (
            id INTEGER PRIMARY KEY,
            kind TEXT NOT NULL,
            text TEXT NOT NULL,
            time TEXT NOT NULL,
            when_at TEXT,
            repeat_rule TEXT,
            done INTEGER NOT NULL DEFAULT 0,
            done_at TEXT,
            done_dates TEXT NOT NULL DEFAULT '[]',
            completes INTEGER,
            source TEXT NOT NULL DEFAULT 'wake',
            passive INTEGER NOT NULL DEFAULT 0,
            said TEXT NOT NULL DEFAULT '[]',
            history TEXT NOT NULL DEFAULT '[]',
            updated TEXT
          )
        ''');
        await db.execute('''
          CREATE TABLE transcripts (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            day TEXT NOT NULL,
            time TEXT NOT NULL,
            text TEXT NOT NULL,
            score REAL,
            me INTEGER NOT NULL DEFAULT 1,
            drop_reason TEXT,
            wake INTEGER NOT NULL DEFAULT 0,
            cont INTEGER NOT NULL DEFAULT 0,
            ptt INTEGER NOT NULL DEFAULT 0,
            secs REAL NOT NULL DEFAULT 0,
            audio_path TEXT,
            emotion TEXT,
            event TEXT
          )
        ''');
        await db.execute('CREATE INDEX idx_tr_day ON transcripts(day)');
        await db.execute('''
          CREATE TABLE slide_hits (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts_ms INTEGER NOT NULL,
            day TEXT NOT NULL,
            kind TEXT NOT NULL,
            conf REAL NOT NULL,
            jerk REAL NOT NULL,
            gyro REAL NOT NULL
          )
        ''');
        await db.execute('CREATE INDEX idx_slide_day ON slide_hits(day)');
        await db.execute('''
          CREATE TABLE battery_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts_ms INTEGER NOT NULL,
            percent INTEGER NOT NULL,
            charging INTEGER NOT NULL DEFAULT 0
          )
        ''');
        await db.execute('''
          CREATE TABLE day_cache (
            day TEXT PRIMARY KEY,
            payload TEXT NOT NULL
          )
        ''');
        await _createTrash(db);
      },
    );
    return _db!;
  }

  /// 回收站：删除的条目整行存成 JSON，30 天后清掉。主表的查询完全不用管它。
  static Future<void> _createTrash(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS trash (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        item_id INTEGER NOT NULL,
        payload TEXT NOT NULL,
        deleted_at TEXT NOT NULL
      )
    ''');
  }

  // ---------------- Settings ----------------
  Future<AppSettings> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final savedSpeaker = prefs.getString('tr_speaker');
    final trSpeaker = (savedSpeaker == 'all' || savedSpeaker == 'me' || savedSpeaker == 'others')
        ? savedSpeaker!
        : ((prefs.getBool('tr_mine') ?? false) ? 'me' : 'all');
    final savedWake = prefs.getString('wake_words');
    return AppSettings(
      apiBaseUrl:
          prefs.getString('api_base_url') ?? 'https://api.deepseek.com/v1',
      apiKey: prefs.getString('api_key') ?? '',
      apiModel: prefs.getString('api_model') ?? 'deepseek-chat',
      passiveEnabled: prefs.getBool('passive_enabled') ?? true,
      notifyEnabled: prefs.getBool('notify_enabled') ?? true,
      voiceCheckEnabled: prefs.getBool('voice_check_enabled') ?? true,
      speakerThreshold:
          (prefs.getDouble('speaker_threshold') ?? kDefaultSpeakerThreshold)
              .clamp(0.22, 0.62)
              .toDouble(),
      wakeWords: (savedWake == null || savedWake.trim().isEmpty)
          ? kDefaultWakeWords
          : savedWake.trim(),
      trLite: prefs.getBool('tr_lite') ?? false,
      trSpeaker: trSpeaker,
      keepAudio: prefs.getBool('keep_audio') ?? false,
      keepAudioDays: prefs.getInt('keep_audio_days') ?? 3,
      complianceAck: prefs.getBool('compliance_ack_v1') ?? false,
      imuCounting: prefs.getBool('imu_counting') ?? false,
    );
  }

  Future<void> saveSettings(AppSettings s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('api_base_url', s.apiBaseUrl.trim());
    await prefs.setString('api_key', s.apiKey.trim());
    await prefs.setString('api_model', s.apiModel.trim());
    await prefs.setBool('passive_enabled', s.passiveEnabled);
    await prefs.setBool('notify_enabled', s.notifyEnabled);
    await prefs.setBool('voice_check_enabled', s.voiceCheckEnabled);
    await prefs.setDouble('speaker_threshold', s.speakerThreshold);
    await prefs.setString(
      'wake_words',
      s.wakeWords.trim().isEmpty ? kDefaultWakeWords : s.wakeWords.trim(),
    );
    await prefs.setBool('tr_lite', s.trLite);
    await prefs.setString('tr_speaker', s.trSpeaker);
    await prefs.setBool('tr_mine', s.trMine);
    await prefs.setBool('keep_audio', s.keepAudio);
    await prefs.setInt('keep_audio_days', s.keepAudioDays);
    await prefs.setBool('compliance_ack_v1', s.complianceAck);
    await prefs.setBool('imu_counting', s.imuCounting);
  }

  // ---------------- Pending Completion Suggestions (48h TTL) ----------------
  Future<List<PendingCompletion>> loadPendingCompletions() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('pending_completions_v1');
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List;
      final cutoff = DateTime.now()
          .subtract(const Duration(hours: 48))
          .millisecondsSinceEpoch;
      final valid = list
          .whereType<Map>()
          .map((m) => PendingCompletion.fromJson(Map<String, dynamic>.from(m)))
          .where((p) => p.id.isNotEmpty && p.createdAtMs >= cutoff)
          .toList();
      if (valid.length != list.length) {
        await savePendingCompletions(valid);
      }
      return valid;
    } catch (_) {
      return [];
    }
  }

  Future<void> savePendingCompletions(List<PendingCompletion> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'pending_completions_v1',
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );
  }

  // ---------------- Items ----------------
  Future<List<RingItem>> loadItems() async {
    final d = await db;
    final rows = await d.query('items', orderBy: 'id ASC');
    return rows.map(RingItem.fromRow).toList();
  }

  Future<int> nextItemId() async {
    final d = await db;
    final r = await d.rawQuery('SELECT MAX(id) AS m FROM items');
    final m = (r.first['m'] as num?)?.toInt() ?? 0;
    return m + 1;
  }

  Future<void> upsertItem(RingItem item) async {
    final d = await db;
    await d.insert(
      'items',
      item.toRow(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteItem(int id) async {
    final d = await db;
    await d.delete('items', where: 'id = ?', whereArgs: [id]);
  }

  /// 软删除：先放进回收站，再从主表移走。
  Future<void> trashItem(RingItem item) async {
    final d = await db;
    await d.transaction((txn) async {
      await txn.insert('trash', {
        'item_id': item.id,
        'payload': jsonEncode(item.toRow()),
        'deleted_at': nowStamp(),
      });
      await txn.delete('items', where: 'id = ?', whereArgs: [item.id]);
    });
  }

  /// 回收站里的条目，新删的在前；顺手清掉 30 天前的。
  Future<List<TrashedItem>> loadTrash() async {
    final d = await db;
    final cut = nowStamp(DateTime.now().subtract(const Duration(days: 30)));
    await d.delete('trash', where: 'deleted_at < ?', whereArgs: [cut]);
    final rows = await d.query('trash', orderBy: 'id DESC');
    final out = <TrashedItem>[];
    for (final r in rows) {
      try {
        out.add(TrashedItem(
          trashId: (r['id'] as num).toInt(),
          deletedAt: r['deleted_at'] as String,
          item: RingItem.fromRow(
            Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map),
          ),
        ));
      } catch (_) {}
    }
    return out;
  }

  Future<void> purgeTrash({int? trashId}) async {
    final d = await db;
    if (trashId == null) {
      await d.delete('trash');
    } else {
      await d.delete('trash', where: 'id = ?', whereArgs: [trashId]);
    }
  }

  Future<void> restoreItem(RingItem item) async {
    final d = await db;
    await d.transaction((txn) async {
      final row = item.toRow();
      // A new voice entry can reuse the deleted maximum id during undo.
      final existing = await txn.query('items', columns: ['id'],
          where: 'id = ?', whereArgs: [item.id]);
      if (existing.isNotEmpty) row.remove('id');
      await txn.insert('items', row);
      await txn.delete('trash', where: 'item_id = ?', whereArgs: [item.id]);
    });
  }

  // ---------------- Transcripts ----------------
  Future<TranscriptLine> insertTranscript(TranscriptLine line) async {
    final d = await db;
    final id = await d.insert('transcripts', line.toRow());
    return TranscriptLine(
      id: id,
      day: line.day,
      time: line.time,
      text: line.text,
      score: line.score,
      me: line.me,
      dropReason: line.dropReason,
      wake: line.wake,
      cont: line.cont,
      ptt: line.ptt,
      secs: line.secs,
      audioPath: line.audioPath,
      emotion: line.emotion,
      event: line.event,
    );
  }

  Future<void> updateTranscriptText(int id, String text) async {
    final d = await db;
    await d.update('transcripts', {'text': text}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteTranscript(int id) async {
    final d = await db;
    await d.delete('transcripts', where: 'id = ?', whereArgs: [id]);
  }

  /// 用户手动改语气。'NEUTRAL' 表示不标语气（界面上不显示）。
  Future<void> updateTranscriptEmotion(int id, String emotion, {String? event, bool setEvent = false}) async {
    final d = await db;
    await d.update(
      'transcripts',
      {'emotion': emotion, if (setEvent) 'event': event},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> updateTranscriptSpeaker(int id, {required bool me, bool clearAudio = false}) async {
    final d = await db;
    await d.update(
      'transcripts',
      {'me': me ? 1 : 0, if (clearAudio) 'audio_path': null},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// 转写页分页：按过滤条件先在库里粗筛，取 id < beforeId 的最新 limit 条（新→旧）。
  Future<List<TranscriptLine>> loadTranscriptPage({
    int? beforeId,
    int limit = 300,
    String speaker = 'all',
    bool lite = false,
  }) async {
    final d = await db;
    final where = <String>[];
    final args = <Object?>[];
    if (beforeId != null) {
      where.add('id < ?');
      args.add(beforeId);
    }
    if (speaker == 'me') where.add('me = 1 AND drop_reason IS NULL');
    if (speaker == 'others') where.add('me = 0 AND drop_reason IS NULL');
    if (lite) where.add("(drop_reason IS NULL OR drop_reason = '') AND length(text) >= 3");
    final rows = await d.query(
      'transcripts',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.map(TranscriptLine.fromRow).toList();
  }

  Future<List<TranscriptLine>> loadRecentTranscripts({int limit = 300}) async {
    final d = await db;
    final rows = await d.query(
      'transcripts',
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.reversed.map(TranscriptLine.fromRow).toList();
  }

  Future<Map<String, String>> dailySoundEvents(String from, String until, Iterable<String> events) async {
    if (events.isEmpty) return {};
    final d = await db;
    final rows = await d.rawQuery('''
      SELECT day, event, COUNT(*) AS n FROM transcripts
      WHERE day >= ? AND day < ? AND (drop_reason IS NULL OR drop_reason != '幻听')
        AND event IN (${events.map((_) => '?').join(',')})
      GROUP BY day, event ORDER BY day, n DESC, event
    ''', [from, until, ...events]);
    final result = <String,String>{};
    for (final r in rows) {
      result.putIfAbsent(r['day'] as String, () => r['event'] as String);
    }
    return result;
  }

  Future<List<TranscriptLine>> loadDayTranscripts(String day) async {
    final d = await db;
    final rows = await d.query(
      'transcripts',
      where: 'day = ?',
      whereArgs: [day],
      orderBy: 'id ASC',
    );
    return rows.map(TranscriptLine.fromRow).toList();
  }

  // ---------------- Day Summary Cache ----------------
  Future<Map<String, dynamic>> loadDayCache(String day) async {
    final d = await db;
    final rows =
        await d.query('day_cache', where: 'day = ?', whereArgs: [day]);
    if (rows.isEmpty) {
      return {'segments': <String, dynamic>{}, 'today': null};
    }
    try {
      final map = jsonDecode(rows.first['payload'] as String) as Map;
      return Map<String, dynamic>.from(map);
    } catch (_) {
      return {'segments': <String, dynamic>{}, 'today': null};
    }
  }

  Future<void> saveDayCache(String day, Map<String, dynamic> cache) async {
    final d = await db;
    await d.insert(
      'day_cache',
      {'day': day, 'payload': jsonEncode(cache)},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // ---------------- Slide Hits ----------------
  Future<void> insertSlideHit({
    required String kind,
    required double conf,
    required double jerk,
    required double gyro,
  }) async {
    final d = await db;
    await d.insert('slide_hits', {
      'ts_ms': DateTime.now().millisecondsSinceEpoch,
      'day': todayYmd(),
      'kind': kind,
      'conf': conf,
      'jerk': jerk,
      'gyro': gyro,
    });
  }

  Future<SlideBreakdown> loadTodaySlideBreakdown() async {
    final d = await db;
    final rows = await d.rawQuery(
      'SELECT kind, COUNT(*) AS c FROM slide_hits WHERE day = ? GROUP BY kind',
      [todayYmd()],
    );
    var slide = 0;
    var spin = 0;
    var quiet = 0;
    for (final r in rows) {
      final k = r['kind'] as String? ?? 'slide';
      final c = (r['c'] as num?)?.toInt() ?? 0;
      if (k == 'spin') {
        spin += c;
      } else if (k == 'slide_quiet') {
        quiet += c;
      } else {
        slide += c;
      }
    }
    return SlideBreakdown(
      total: slide + spin + quiet,
      slide: slide,
      spin: spin,
      slideQuiet: quiet,
    );
  }

  Future<Map<String, int>> loadSlideDays({int limit = 14}) async {
    final d = await db;
    final rows = await d.rawQuery(
      'SELECT day, COUNT(*) AS c FROM slide_hits GROUP BY day ORDER BY day DESC LIMIT ?',
      [limit],
    );
    final out = <String, int>{};
    for (final r in rows) {
      out[r['day'] as String] = (r['c'] as num).toInt();
    }
    return out;
  }

  // ---------------- Reset / Fresh Start ----------------
  /// Clears recorded items, transcripts, daily diary cache, pending suggestions (and optionally slide hits).
  /// Preserves settings, API config, wake words, companion style, and downloaded offline models.
  Future<void> clearAllRecords({bool clearSlides = false}) async {
    final d = await db;
    await d.transaction((txn) async {
      await txn.delete('items');
      await txn.delete('transcripts');
      await txn.delete('day_cache');
      await txn.delete('trash');
      if (clearSlides) {
        await txn.delete('slide_hits');
      }
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('pending_completions_v1');
  }

  // ---------------- Battery Log ----------------
  Future<void> insertBattery(int percent, {required bool charging}) async {
    final d = await db;
    await d.insert('battery_log', {
      'ts_ms': DateTime.now().millisecondsSinceEpoch,
      'percent': percent,
      'charging': charging ? 1 : 0,
    });
    // Prune older than 7 days to stay lightweight
    final cut = DateTime.now()
        .subtract(const Duration(days: 7))
        .millisecondsSinceEpoch;
    await d.delete('battery_log', where: 'ts_ms < ?', whereArgs: [cut]);
  }

  Future<List<BatteryPoint>> loadBatteryHistory({int hours = 48}) async {
    final d = await db;
    final cut = DateTime.now()
        .subtract(Duration(hours: hours))
        .millisecondsSinceEpoch;
    final rows = await d.query(
      'battery_log',
      where: 'ts_ms >= ?',
      whereArgs: [cut],
      orderBy: 'ts_ms ASC',
    );
    return rows
        .map((r) => BatteryPoint(
              tsMs: (r['ts_ms'] as num).toInt(),
              percent: (r['percent'] as num).toInt(),
              charging: (r['charging'] as num? ?? 0) != 0,
            ))
        .toList();
  }
}
