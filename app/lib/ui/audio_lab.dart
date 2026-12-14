import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../ble/pendant_controller.dart';
import '../audio/playback_denoiser.dart';
import '../audio/audio_front.dart';
import 'home_screen.dart';

class AudioLab extends StatefulWidget {
  const AudioLab({super.key, required this.controller});
  final PendantController controller;
  @override
  State<AudioLab> createState() => _LabState();
}

class _LabState extends State<AudioLab> with WidgetsBindingObserver {
  static const screen = MethodChannel('teletine/audio_lab');
  bool continuous = false;
  int round = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      stop = true;
    }
  }

  PendantController get c => widget.controller;
  static const scenes = [
    '手机距吊坠 10 厘米',
    '手机距吊坠 2 米',
    '手机放进口袋，身体遮挡',
    '手机放在隔壁房间',
    '回到 10 厘米复测',
    '自定义场景',
  ];
  int scene = 0, seconds = 0;
  bool busy = false, stop = false;
  String status = '等待开始', result = '';
  late int epoch;
  void check() {
    if (stop || !mounted) throw StateError('已取消');
    if (c.audioConnectionEpoch != epoch || c.linkState != 'connected') {
      throw StateError('连接中断，请重测');
    }
  }

  List<int> counts() => [
    c.audioPackets,
    c.audioBundles,
    c.bundledFrames,
    c.lostPackets,
    c.invalidBundles,
    c.opusDecodedFrames,
    c.opusDecodeErrors,
  ];
  Future<void> wait(String title, int duration) async {
    final clock = Stopwatch()..start();
    while (clock.elapsedMilliseconds < duration * 1000) {
      check();
      final left = duration - clock.elapsed.inSeconds;
      if (seconds != left || status != title) {
        setState(() {
          status = title;
          seconds = left;
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    check();
  }

  Future<void> run() async {
    if (busy) return;
    epoch = c.audioConnectionEpoch;
    setState(() {
      busy = true;
      stop = false;
      round = 0;
      result = '';
    });
    try {
      await screen.invokeMethod<void>('awake', true);
      do {
        check();
        round++;
        await runPair();
      } while (continuous && !stop);
    } catch (e) {
      result = e is StateError ? e.message : '未完成，请检查蓝牙连接后重试';
    } finally {
      c.onLabPcm = null;
      try {
        await c.setAudioBatch(true);
      } catch (_) {
        result += '\n恢复合包失败，请重连';
      }
      await screen.invokeMethod<void>('awake', false);
      if (mounted) {
        setState(() {
          busy = false;
          status = '等待开始';
          seconds = 0;
        });
      }
    }
  }

  Future<void> runPair() async {
    final singleFirst = continuous ? round.isOdd : scene.isEven;
    final clips = <String, Uint8List>{};
    final meta = <String, dynamic>{
      'scene': continuous ? '连续实验 · 第 $round 轮' : scenes[scene],
      'order': singleFirst ? 'single-first' : 'batch-first',
      'index': scene,
      'battery': c.battery,
      'charging': c.batteryCharging,
    };
    final stamp = DateTime.now().millisecondsSinceEpoch;
    Future<void> record(String name, String title, int duration) async {
      final pcm = BytesBuilder();
      final before = counts();
      final time = Stopwatch()..start();
      final trace = <List<int>>[];
      c.onLabPcm = (a) {
        pcm.add(Uint8List.view(a.buffer, a.offsetInBytes, a.lengthInBytes));
        trace.add([time.elapsedMilliseconds, pcm.length ~/ 2, ...counts()]);
      };
      try {
        await wait(title, duration);
      } finally {
        c.onLabPcm = null;
      }
      final after = counts();
      final d = List.generate(after.length, (i) => after[i] - before[i]);
      final data = pcm.takeBytes();
      if (data.length < duration * 16000) throw StateError('音频不足，请检查连接');
      clips[name] = encodePcm16Wav(
        pcm16ToFloat32(
          Int16List.view(data.buffer, data.offsetInBytes, data.length ~/ 2),
        ),
      );
      meta[name] = {'ms': time.elapsedMilliseconds, 'delta': d, 'trace': trace};
    }

    try {
      await record('label', continuous ? '第 $round 轮 · 可口述场景' : '说出场景和距离', 5);
      for (final batch in (singleFirst ? [false, true] : [true, false])) {
        await c.setAudioBatch(batch);
        await wait('请保持安静 · 切换中', 2);
        await record(
          batch ? 'batch' : 'single',
          batch ? '保持安静 · 合包' : '保持安静 · 单帧',
          9,
        );
      }
      check();
      final base = await getExternalStorageDirectory();
      if (base == null) throw StateError('存储不可用');
      final dir = await Directory('${base.path}/audio_lab/$stamp')
          .create(recursive: true);
      for (final entry in clips.entries) {
        await File('${dir.path}/${entry.key}.wav')
            .writeAsBytes(entry.value, flush: true);
      }
      final ready = await File('${dir.path}/meta.tmp')
          .writeAsString(jsonEncode(meta), flush: true);
      await ready.rename('${dir.path}/meta.json');
      final s = meta['single']['delta'], b = meta['batch']['delta'];
      final ok = s[1] == 0 && b[1] > 0;
      result =
          '第 ${continuous ? round : scene + 1} 组已保存 · 单帧 ${s[0]} 包 / 合包 ${b[0]} 包\n丢包 ${s[3] + b[3]} · 解码错误 ${s[6] + b[6]}';
      if (!ok) {
        result += '\n合包切换异常，请重测';
        stop = true;
      } else if (!continuous && scene < scenes.length - 1) {
        scene++;
      }
    } finally {
      c.onLabPcm = null;
    }
  }

  @override
  void dispose() {
    stop = true;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('吊坠声音实验'),
      actions: [
        TextButton(
          onPressed: busy
              ? null
              : () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => HomeScreen(controller: c)),
                ),
          child: const Text('回首页'),
        ),
      ],
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(22),
        children: [
          ListenableBuilder(
            listenable: c,
            builder: (_, child) => Text(
              c.linkState == 'connected'
                  ? '已连接 · 收到 ${c.audioPackets} 包'
                  : '等待吊坠连接…',
            ),
          ),
          const SizedBox(height: 22),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('连续测试'),
            subtitle: const Text('每 27 秒保存一组 · 离开前台自动停止'),
            value: continuous,
            onChanged: busy ? null : (v) => setState(() => continuous = v),
          ),
          if (!continuous)
            DropdownButton<int>(
              isExpanded: true,
              value: scene,
              items: [
                for (int i = 0; i < scenes.length; i++)
                  DropdownMenuItem(
                    value: i,
                    child: Text('${i + 1}   ${scenes[i]}'),
                  ),
              ],
              onChanged: busy ? null : (v) => setState(() => scene = v!),
            ),
          const SizedBox(height: 20),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  Text(status, style: Theme.of(context).textTheme.titleLarge),
                  Text(
                    busy ? '$seconds' : '27 秒',
                    style: Theme.of(context).textTheme.displayLarge,
                  ),
                  const Text(
                    '先口述 5 秒，随后安静 22 秒。\n自动对比单帧和合包。',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (busy)
            OutlinedButton(
              onPressed: () => stop = true,
              child: Text(continuous ? '停止连续测试' : '取消本组'),
            )
          else
            ListenableBuilder(
              listenable: c,
              builder: (_, child) => FilledButton(
                onPressed: c.linkState == 'connected' && c.audioPackets > 0
                    ? run
                    : null,
                child: Text(continuous ? '开始连续测试' : '开始本组'),
              ),
            ),
          const SizedBox(height: 12),
          Text(result),
          const SizedBox(height: 18),
          const Text(
            '固定吊坠，移动手机。请保持本页亮屏，避免触碰吊坠。\n本组会另存本地测试 WAV，不受日常保存开关控制。日常转写仍在运行。',
          ),
        ],
      ),
    ),
  );
}
