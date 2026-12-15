part of 'mascot.dart';

Future<void> _chat(
  BuildContext context,
  PendantController controller,
  FriendStyle style,
  PaperPalette pal,
) async {
  final picked = await showModalBottomSheet<Moment>(
    context: context,
    backgroundColor: pal.paper,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _FriendChat(controller, style, pal),
  );
  if (picked == null || !context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => SearchPage(
        store: controller.db,
        palette: pal,
        controller: controller,
        speaker: controller.settings.trSpeaker,
        moment: picked,
      ),
    ),
  );
}

class _FriendChat extends StatefulWidget {
  const _FriendChat(this.c, this.style, this.pal);
  final PendantController c;
  final FriendStyle style;
  final PaperPalette pal;
  @override
  State<_FriendChat> createState() => _FriendChatState();
}

class _FriendChatState extends State<_FriendChat> {
  late final player = ClipPlayer(widget.c.replayGate);
  Timer? timeout;
  bool sound = false, playing = false, answered = false, failed = false;
  String? soundNotice;
  List<Moment>? cards;
  int index = 0;
  final now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final found = await LocalSearch(widget.c.db)
          .moments(now: now, mine: widget.c.settings.trMine);
      if (!mounted) return;
      setState(() => cards = orderMoments(found, widget.style.look.id, now));
    } catch (_) {
      if (mounted)
        setState(() {
          failed = true;
          cards = [];
        });
    }
  }

  @override
  void dispose() {
    timeout?.cancel();
    unawaited(player.stop());
    super.dispose();
  }

  void _chirp() {
    if (!sound || playing) return;
    final c = widget.c;
    if (c.enrollingVoice || c.heard.busy || c.replayGate.muted) {
      setState(() => soundNotice = '正在收音或回放，这句先轻声读。');
      return;
    }
    setState(() {
      playing = true;
      soundNotice = null;
    });
    void finish(bool error) {
      timeout?.cancel();
      if (mounted)
        setState(() {
          playing = false;
          if (error) {
            sound = false;
            soundNotice = '这次没能播放，已切回静音。';
          }
        });
    }

    timeout = Timer(const Duration(seconds: 2), () {
      unawaited(player.stop());
      finish(true);
    });
    unawaited(
      player.chirp(
        companionVoice(widget.style.look.id, question: !answered),
        finish,
      ),
    );
  }

  String _line(Moment? m) {
    if (cards == null) return '等一下，我翻翻这阵子的记录…';
    if (failed) return '这会儿没翻开记录。晚点再来找我吧。';
    final exchange = personalityLine(widget.style.look.id, m, now);
    if (exchange != null)
      return answered ? exchange.response : exchange.question;
    if (m == null) return '';
    final when = m.when(now);
    if (answered)
      return switch (m.topic) {
        'Cat' || 'Dog' => '下次要是还能碰见它，替我打个招呼呀。',
        'BGM' || 'Singing' => '要是能把这段日子做成歌单，我想把它排在第一首。',
        '咖啡' || '奶茶' => '那我也想尝一小口。就一小口。',
        '散步' || '公园' || '骑车' => '下回也带上我吧。我在口袋里就行。',
        '磁铁' || '传感器' || '3d打印' => '等你做出来，我想当第一个试玩的。',
        _ => '嘿，原来一小段记录，真的能把那一刻找回来。',
      };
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

  @override
  Widget build(BuildContext context) {
    final p = widget.pal;
    final list = cards ?? const <Moment>[];
    // Include a personal conversation starter even without a matching memory.
    final m = index == list.length ? null : list[index];
    final name = widget.style.name;
    final line = _line(m);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '和$name聊两句',
                    style: p.serifStyle(size: 19, weight: FontWeight.w700),
                  ),
                ),
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      sound = !sound;
                      soundNotice = null;
                    });
                    if (sound) {
                      _chirp();
                    } else {
                      timeout?.cancel();
                      playing = false;
                      unawaited(player.stop());
                    }
                  },
                  icon: Icon(
                    sound ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                    size: 19,
                  ),
                  label: Text(sound ? '有声' : '静音'),
                ),
              ],
            ),
            Center(
              child: Friend(
                style: widget.style,
                size: 126,
                pose: playing
                    ? 'done'
                    : answered
                    ? 'stretch'
                    : cards == null
                    ? 'search'
                    : 'listen',
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              child: _Bubble(
                key: ValueKey(line),
                style: widget.style,
                text: line,
                pal: p,
              ),
            ),
            const SizedBox(height: 16),
            if (cards != null && !failed)
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (list.isNotEmpty)
                    TextButton(
                      onPressed: () {
                        setState(() {
                          answered = false;
                          index = (index + 1) % (list.length + 1);
                        });
                        _chirp();
                      },
                      child: const Text('换个话题'),
                    ),
                  if (!answered)
                    FilledButton.tonal(
                      onPressed: () {
                        setState(() => answered = true);
                        _chirp();
                      },
                      child: Text(
                        personalityLine(widget.style.look.id, m, now)?.choice ??
                            '想起来了',
                      ),
                    ),
                  if (m != null)
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(m),
                      child: Text('看当天记录'),
                    ),
                ],
              ),
            const SizedBox(height: 12),
            Text(
              soundNotice ??
                  (sound
                      ? '只在点选时出声，发声及尾音期间约 1 秒不收录现场声音。'
                      : '点「静音」可试听。发声时约 1 秒不收录现场声音。'),
              textAlign: TextAlign.center,
              style: TextStyle(color: p.muted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
