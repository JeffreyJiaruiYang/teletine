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
      version: 3,
      onUpgrade: (db, oldV, newV) async {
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
      },
    );
    return _db!;
  }

  // ---------------- Settings ----------------
  Future<AppSettings> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    return AppSettings(
      apiBaseUrl:
          prefs.getString('api_base_url') ?? 'https://api.deepseek.com/v1',
      apiKey: prefs.getString('api_key') ?? '',
      apiModel: prefs.getString('api_model') ?? 'deepseek-chat',
      passiveEnabled: prefs.getBool('passive_enabled') ?? true,
      notifyEnabled: prefs.getBool('notify_enabled') ?? true,
      voiceCheckEnabled: prefs.getBool('voice_check_enabled') ?? true,
      trLite: prefs.getBool('tr_lite') ?? false,
      trMine: prefs.getBool('tr_mine') ?? false,
      keepAudio: prefs.getBool('keep_audio') ?? false,
      keepAudioDays: prefs.getInt('keep_audio_days') ?? 3,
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
    await prefs.setBool('tr_lite', s.trLite);
    await prefs.setBool('tr_mine', s.trMine);
    await prefs.setBool('keep_audio', s.keepAudio);
    await prefs.setInt('keep_audio_days', s.keepAudioDays);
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

  Future<void> restoreItem(RingItem item) async {
    final d = await db;
    await d.transaction((txn) async {
      final row = item.toRow();
      // A new voice entry can reuse the deleted maximum id during undo.
      final existing = await txn.query('items', columns: ['id'],
          where: 'id = ?', whereArgs: [item.id]);
      if (existing.isNotEmpty) row.remove('id');
      await txn.insert('items', row);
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
