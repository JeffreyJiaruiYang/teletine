part of 'local_search.dart';

const soundLabels = {
  'BGM': '音乐',
  'Singing': '唱歌',
  'Cat': '猫叫',
  'Dog': '狗叫',
  'Laughter': '笑声',
  'Applause': '掌声',
  'Crying': '哭声',
  'Cough': '咳嗽',
  'Sneeze': '打喷嚏',
};

// The sound classifier stores its stand-alone events with a drop marker.
// Never turn a rejected speech segment into a conversation prompt.
final soundVisible =
    "(${LocalSearch.visible} OR (" +
    soundLabels.entries
        .map(
          (e) =>
              "(event='${e.key}' AND drop_reason='${e.value}' AND text='（${e.value}）')",
        )
        .join(' OR ') +
    '))';

const _sounds = ['Cat', 'Dog', 'Laughter', 'Applause', 'Singing', 'BGM'];
const _words = [
  '咖啡',
  '拿铁',
  '美式咖啡',
  '音乐',
  '听歌',
  '唱歌',
  '猫叫',
  '狗叫',
  '奶茶',
  '散步',
  '骑车',
  '自行车',
  '跑步',
  '健身',
  '电影',
  '拍照',
  '日落',
  '下雨',
  '画画',
  '面包',
  '火锅',
  '做饭',
  '手套',
  '磁铁',
  '3d打印',
  '传感器',
  '键盘',
  '吉他',
  '游戏',
  '公园',
  '耳机',
  '旅行',
  '小猫',
  '小狗',
  '蛋糕',
  '看书',
];

class Moment {
  const Moment(this.topic, this.stamp, this.days);
  final String topic, stamp;
  final int days;
  String get word => soundLabels[topic] ?? topic;
  String get day => stamp.substring(0, 10);
  String get time => stamp.substring(11, 16);
  bool get sound => soundLabels.containsKey(topic);

  /// 说「今天 / 昨天 / 那天」：今天的片段不该叫「那天」。
  String dayRef(DateTime now) => day == todayYmd(now)
      ? '今天'
      : day == todayYmd(DateTime(now.year, now.month, now.day - 1))
      ? '昨天'
      : '那天';

  String when(DateTime now) {
    final date = DateTime.parse(day);
    final prefix = day == todayYmd(now)
        ? '今天'
        : day == todayYmd(DateTime(now.year, now.month, now.day - 1))
        ? '昨天'
        : '${date.month} 月 ${date.day} 日';
    final hour = int.parse(time.substring(0, 2));
    return prefix +
        (hour < 5
            ? '凌晨'
            : hour < 11
            ? '早上'
            : hour < 14
            ? '中午'
            : hour < 18
            ? '下午'
            : '晚上');
  }
}

extension MomentSearch on LocalSearch {
  /// Only return allowlisted topics and timestamps to the companion.
  /// Group in SQLite so a whole song cannot monopolize the suggestions.
  Future<List<Moment>> moments({
    required DateTime now,
    required bool mine,
  }) async {
    final q = RecallQuery.parse('近三十天', now: now);
    final db = await store.db;
    final dates = [q.start, q.end];
    final labels = List.filled(_sounds.length, '?').join(',');
    final words = List.filled(_words.length, '(?)').join(',');
    final rows = await db.rawQuery(
      '''
      WITH words(word) AS (VALUES $words)
      SELECT topic, max(stamp) AS stamp, count(DISTINCT substr(stamp,1,10)) AS days
      FROM (
        SELECT event AS topic, day || ' ' || time AS stamp FROM transcripts
        WHERE day>=? AND day<? AND event IN ($labels) AND $soundVisible
          AND ${mine ? 'me=1' : '1'}
        UNION ALL
        SELECT word, day || ' ' || time FROM transcripts CROSS JOIN words
        WHERE day>=? AND day<? AND me=1 AND ${LocalSearch.visible} AND instr(lower(text),word)>0
        UNION ALL
        SELECT word, time FROM items CROSS JOIN words
        WHERE time>=? AND time<? AND kind IN ('task','log','memo') AND instr(lower(text),word)>0
      ) WHERE topic IS NOT NULL
      GROUP BY topic ORDER BY days DESC,stamp DESC
    ''',
      [..._words, ...dates, ..._sounds, ...dates, ...dates],
    );
    final found = <Moment>[];
    for (final r in rows) {
      final stamp = r['stamp'] as String?;
      final topic = r['topic'] as String?;
      if (stamp == null ||
          stamp.length < 16 ||
          DateTime.tryParse(stamp) == null ||
          topic == null ||
          !(_sounds.contains(topic) || _words.contains(topic)))
        continue;
      found.add(Moment(topic, stamp, r['days'] as int));
    }
    return found;
  }
}
