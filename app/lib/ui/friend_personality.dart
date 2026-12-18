import '../llm/quick_commands.dart';
import '../search/local_search.dart';

const interests = {
  'bingbing': ['Cat', 'Dog', '小猫', '小狗', '猫叫', '狗叫'],
  'wheat': ['咖啡', '拿铁', '奶茶'],
  'blueberry': ['BGM', 'Singing', '听歌', '音乐', '唱歌', '吉他', '耳机'],
  'taro': ['日落', '拍照', '画画', '下雨', '公园', '散步'],
  'bun': ['磁铁', '3d打印', '传感器', '键盘', '游戏'],
};

List<Moment> orderMoments(List<Moment> found, String preset, DateTime now) {
  final likes = interests[preset] ?? const <String>[];
  final preferred = found.where((m) => likes.contains(m.topic)).toList();
  final other = found.where((m) => !likes.contains(m.topic)).toList();
  // Prefer the newest favourite. Rotate the other topics so the same
  // high-frequency sound needn't open every conversation.
  preferred.sort((a, b) => b.stamp.compareTo(a.stamp));
  final offset = other.isEmpty ? 0 : now.minute % other.length;
  final seen = <String>{};
  return [
    ...preferred,
    ...other.skip(offset),
    ...other.take(offset),
  ].where((m) => seen.add(m.word)).toList();
}

typedef Exchange = ({String question, String choice, String response});

Exchange? personalityLine(String preset, Moment? m, DateTime now) {
  final when = m?.when(now) ?? '';
  if (m == null) {
    return switch (preset) {
      'bingbing' => (
        question: '嘘。要是窗外有只小狗冲我打招呼，我要不要回它一声？',
        choice: '回它一声',
        response: '喵。……我只会这一种。',
      ),
      'blueberry' => (
        question: '给今天配一段前奏吧。先来两个鼓点？',
        choice: '咚咚！',
        response: '好，接下来留一拍空白。给你进歌。',
      ),
      'taro' => (
        question: '要把今天画进本子里，你想留一块什么颜色？',
        choice: '一点紫色',
        response: '就用我的颜色吧。记得给晚霞也留一小块。',
      ),
      'bun' => (
        question: '我在想，给发呆做一个开关，会有人用吗？',
        choice: '按一下',
        response: '咔哒。……刚才我们聊到哪儿了？',
      ),
      _ => (
        question: '我想开一家只摆两把椅子的咖啡店。你坐哪边？',
        choice: '靠窗那边',
        response: '好，我把另一把挪过去。这样咱俩都能看见窗外。',
      ),
    };
  }
  if (!(interests[preset]?.contains(m.topic) ?? false)) return null;
  return switch (preset) {
    'bingbing' => switch (m.topic) {
      'Cat' => (
        question: '$when，好像有只猫在说话。等一下……它是不是在叫我？',
        choice: '你听懂了？',
        response: '前半句听懂了。后半句，我猜是要加餐。',
      ),
      'Dog' => (
        question: '$when那声好像是汪！我耳朵都竖起来了。',
        choice: '有点怕？',
        response: '才没有。我只是想坐到你肩膀上听。',
      ),
      _ => (
        question: '$when那条记录里有「${m.word}」。我一眼就看见了。',
        choice: '这么在意呀？',
        response: '当然。附近的小家伙，我都想认识一下。',
      ),
    },
    'wheat' => (
      question: m.days > 1
          ? '近 30 天里，有 ${m.days} 天提到「${m.word}」。$when又见到它了。我的杯子呢？'
          : '$when那条记录里有「${m.word}」。我光看这两个字就想去找杯子了。',
      choice: '给你留一口',
      response: '那我就坐在杯沿这边。奶泡最厚的地方。',
    ),
    'blueberry' => (
      question: m.sound
          ? '$when，好像${m.topic == "Singing" ? "有人在唱歌" : "响起了一段音乐"}。你还记得开头那几个音吗？'
          : '$when那条关于${m.word}的记录，让我想给${m.dayRef(now)}挑首歌。',
      choice: '你来起个调',
      response: '噔、噔，哒。剩下的半句交给你啦。',
    ),
    'taro' => (
      question: '$when那条记录里有「${m.word}」。要是把那一刻画下来，你会先画什么？',
      choice: '先画光',
      response: '那我把纸留白一小块，等光落进来。',
    ),
    _ => (
      question: '$when，我在记录里发现了「${m.word}」。要不要一起捣鼓点东西？',
      choice: '你负责什么？',
      response: '我负责试按。最好是那种按下去会咔哒一声的。',
    ),
  };
}

/// 搭档对某个片段说的话（未回应时是开场，回应后是接话）。
/// 主页气泡和「聊两句」面板共用。
String talkLine(String preset, Moment? m, DateTime now, bool answered) {
  final exchange = personalityLine(preset, m, now);
  if (exchange != null) return answered ? exchange.response : exchange.question;
  if (m == null) return '';
  final when = m.when(now);
  if (answered) {
    return switch (m.topic) {
      'Cat' || 'Dog' => '下次要是还能碰见它，替我打个招呼呀。',
      'BGM' || 'Singing' => '要是能把这段日子做成歌单，我想把它排在第一首。',
      '咖啡' || '奶茶' => '那我也想尝一小口。就一小口。',
      '散步' || '公园' || '骑车' => '下回也带上我吧。我在口袋里就行。',
      '磁铁' || '传感器' || '3d打印' => '等你做出来，我想当第一个试玩的。',
      _ => '嘿，原来一小段记录，真的能把那一刻找回来。',
    };
  }
  if (m.days > 1 && !m.sound) {
    return '近 30 天里，有 ${m.days} 天的记录都提到「${m.word}」。最近一次是$when，还记得吗？';
  }
  return switch (m.topic) {
    'Cat' => '$when，好像有一声喵。是哪只小猫路过了呀？',
    'Dog' => '$when，好像有小狗在叫。是附近的小家伙吗？',
    'Laughter' => '$when，好像有一阵笑声。还记得那会儿在笑什么吗？',
    'Applause' => '$when，我听到像是掌声的声音。那会儿在庆祝什么吗？',
    'BGM' => '$when，有一小段音乐。要是现在哼两句，还能接得上吗？',
    'Singing' => '$when，好像有人在唱歌。你还记得是哪首吗？',
    '咖啡' || '奶茶' => '$when那条关于${m.word}的记录，把我看馋了。你喜欢加冰吗？',
    '磁铁' || '传感器' || '3d打印' => '$when的记录里有「${m.word}」。那会儿在琢磨什么新玩意儿呀？',
    '日落' || '拍照' => '$when提到了${m.word}。那会儿的天是什么颜色呀？',
    _ => '$when，我翻到「${m.word}」这几个字。你还记得当时的事吗？',
  };
}

/// 按时间关心一句：饭点、深夜。不看任何录音内容。
Exchange? careLine(DateTime now) {
  final h = now.hour;
  if (h >= 23 || h < 5) {
    return (question: '这么晚还醒着呀。今天累不累？', choice: '有一点', response: '那就早点睡吧。我替你守着今天的记录。');
  }
  if (h >= 11 && h < 13) {
    return (question: '中午啦，吃饭了没？', choice: '吃过了', response: '好。吃饱了，下午才有力气。');
  }
  if (h >= 17 && h < 19) {
    return (question: '天快黑了。晚饭想吃什么？', choice: '还没想好', response: '那我先帮你想：热乎的就好。');
  }
  if (h >= 7 && h < 9) {
    return (question: '早呀。早饭吃了吗？', choice: '吃了', response: '真棒。今天也慢慢来。');
  }
  return null;
}


/// 饼饼自己的生活：刚睡醒、晒太阳、发呆……跟录音内容无关，只看时间。
/// 同一时段有好几句，按日期和小时轮换，一天里不总说同一句。
Exchange lifeLine(String preset, DateTime now, {int salt = 0}) {
  final h = now.hour;
  final pool = <Exchange>[
    if (h >= 5 && h < 10) ...[
      (question: '我刚睡醒……胡子还压扁着一边。你醒多久啦？', choice: '早醒了', response: '那你比我厉害。我再伸个懒腰就追上你。'),
      (question: '早上的太阳刚好照到窗台，我抢到最暖的那一格了。', choice: '分我一点', response: '往这边挪挪。尾巴别压着就行。'),
      (question: '我做了个梦，梦见整条街的猫都来找你记事情。', choice: '都记了吗？', response: '记了！就是全是「几点吃饭」。'),
    ],
    if (h >= 10 && h < 14) ...[
      (question: '我刚才在数窗外的麻雀，数到七就数乱了。', choice: '再数一遍', response: '一、二……算了，它们一直在跳。'),
      (question: '我把你的记录本从头翻到尾，又从尾翻回头。', choice: '翻出什么了？', response: '翻出一根我自己的毛。夹在里面当书签吧。'),
      (question: '刚刚舔了半天爪子，现在亮晶晶的。', choice: '给我看看', response: '喏。……别碰，刚弄好的。'),
    ],
    if (h >= 14 && h < 18) ...[
      (question: '下午好困，我刚在纸箱里打了个盹。', choice: '睡得好吗？', response: '好。梦见纸箱变大了，能装下两只我。'),
      (question: '我在追一个光斑，它跑到墙上就不见了。', choice: '是太阳反光', response: '我知道。可它跑得那么快，不追不礼貌。'),
      (question: '我刚把一支笔推下了桌子。不是故意的。……有一点故意。', choice: '捡起来！', response: '好吧。下次推一块橡皮，轻一点。'),
    ],
    if (h >= 18 && h < 23) ...[
      (question: '天黑了，我的眼睛变圆了。这样看你看得更清楚。', choice: '看到什么了？', response: '看到你今天也挺努力的。'),
      (question: '我在窗边听楼下有人吵吵嚷嚷，好像在抢最后一块蛋糕。', choice: '谁赢了？', response: '没看清。但我站蛋糕那边。'),
      (question: '晚上我会把今天的记录排排好，像排小鱼干一样。', choice: '排好了吗？', response: '排好啦。最长的那条放在最中间。'),
    ],
    if (h >= 23 || h < 5) ...[
      (question: '嘘，我刚才差点睡着，被一只飞蛾吵醒了。', choice: '赶走它', response: '赶走啦。现在只剩我们俩醒着。'),
      (question: '夜里好安静，我听得见冰箱在嗡嗡。', choice: '它在唱歌', response: '那它唱得不太好。我们小声点，别打扰它。'),
    ],
    ...switch (preset) {
      'wheat' => [
        (question: '我刚研究了一下，奶泡要打多久才不塌。', choice: '多久？', response: '还没研究出来。先尝了三口。'),
      ],
      'blueberry' => [
        (question: '我刚哼了一段新调子，哼完就忘了。', choice: '再哼一次', response: '嗯……嗯嗯……不对，这是另一首。'),
      ],
      'taro' => [
        (question: '我刚在本子角上画了只小猫，画成了一个饭团。', choice: '饭团也可爱', response: '那就叫它饭团猫。'),
      ],
      'bun' => [
        (question: '我刚把两块磁铁吸在一起，掰不开了。', choice: '我来帮你', response: '谢谢。……下次我挑小一点的。'),
      ],
      _ => [
        (question: '我刚把尾巴卷成一个圈，自己转了三圈才找到尾巴尖。', choice: '找到了吗？', response: '找到了。它一直在我后面。'),
      ],
    },
  ];
  final seed = now.day * 7 + h + salt;
  return pool[seed % pool.length];
}

/// 偶尔教一句可以对饼饼说的话。
Exchange commandTip(DateTime now, {int salt = 0}) {
  final e = kVoiceCommandExamples[(now.day + now.hour + salt) % kVoiceCommandExamples.length];
  return (
    question: '告诉你个小秘密：你可以对我说「${e.say}」，我就会帮你${e.does.replaceAll(RegExp(r'（.*?）'), '')}。',
    choice: '记住了',
    response: '好～在设置里「可以这样跟饼饼说」还能看到更多。',
  );
}
