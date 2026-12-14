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
          : '$when那条关于${m.word}的记录，让我想给那天挑首歌。',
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
