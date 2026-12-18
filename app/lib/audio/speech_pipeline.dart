import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'audio_front.dart';
import 'model_manager.dart';
import 'playback_denoiser.dart';

const int kSpeechSampleRate = 16000;
const int kVadWindowSize = 512;
const int kVadPreRollSamples = 4000; // 250 ms pre-roll so VAD never clips the first syllable
const int kMaxVoiceTemplates = 16;
const double kDiarMinSecs = 3.0; // Only run speaker diarization on segments >= 3.0 s

class DiarTurn {
  const DiarTurn({
    required this.start,
    required this.end,
    required this.speaker,
  });

  final double start;
  final double end;
  final int speaker;
}

/// Cleans and merges raw pyannote speaker diarization turns into stable non-overlapping runs.
/// Returns `null` when fewer than 2 distinct speakers remain (no split needed).
List<DiarTurn>? mergeSpeakerTurns(List<DiarTurn> rawTurns, double durationSecs) {
  if (rawTurns.length < 2 || durationSecs < kDiarMinSecs) return null;

  // Drop brief backchannels (< 1.0 s) that overlap >= 50% with another speaker's longer turn
  final filtered = <DiarTurn>[];
  for (final t in rawTurns) {
    final len = t.end - t.start;
    var buriedBackchannel = false;
    if (len < 1.0) {
      for (final other in rawTurns) {
        if (other.speaker == t.speaker) continue;
        final otherLen = other.end - other.start;
        final overlap = math.min(t.end, other.end) - math.max(t.start, other.start);
        if (otherLen > len && overlap >= 0.5 * len) {
          buriedBackchannel = true;
          break;
        }
      }
    }
    if (!buriedBackchannel) filtered.add(t);
  }

  final spkSet1 = {for (final t in filtered) t.speaker};
  if (spkSet1.length < 2) return null;

  // Rasterize onto a 0.1 s grid; overlapping regions belong to the later speaker
  final n = (durationSecs * 10).floor() + 1;
  final grid = List<int>.filled(n, -1);
  for (final t in filtered) {
    final a = (t.start * 10).floor().clamp(0, n - 1);
    final b = math.min(n, (t.end * 10).floor() + 1);
    for (var i = a; i < b; i++) {
      grid[i] = t.speaker;
    }
  }

  // Merge runs of the same speaker separated by <= 0.7 s (7 grid cells)
  final runs = <List<int>>[];
  for (var i = 0; i < n; i++) {
    final s = grid[i];
    if (s < 0) continue;
    if (runs.isNotEmpty && runs.last[2] == s && i - runs.last[1] <= 7) {
      runs.last[1] = i + 1;
    } else {
      runs.add([i, i + 1, s]);
    }
  }

  // Drop tiny fragments shorter than 0.4 s (4 grid cells)
  final cleanRuns = [
    for (final r in runs)
      if (r[1] - r[0] >= 4) r,
  ];
  final spkSet2 = {for (final r in cleanRuns) r[2]};
  if (spkSet2.length < 2) return null;

  return [
    for (final r in cleanRuns)
      DiarTurn(
        start: math.max(0.0, r[0] / 10.0 - 0.1),
        end: math.min(durationSecs, r[1] / 10.0 + 0.1),
        speaker: r[2],
      ),
  ];
}

/// Legacy Omi/欧米 wake regexes kept when the user explicitly includes `欧米` or `omi`.
final RegExp _legacyOneWake = RegExp(
  r'(?:(?:欧|歐|偶|噢|哦|鸥|呕|殴)\s*米|o\s*-?\s*m\s*i)',
  caseSensitive: false,
);
final RegExp _legacyDoubleWake = RegExp(
  r'(?:(?:欧|歐|偶|噢|哦|鸥|呕|殴)\s*米|o\s*-?\s*m\s*i)[\s,，、.。!！]*(?:(?:欧|歐|偶|噢|哦|鸥|呕|殴)\s*米|o\s*-?\s*m\s*i)',
  caseSensitive: false,
);
final RegExp _legacyWakeAtStart = RegExp(
  r'^[\s,，、.。!！]*(?:(?:欧|歐|偶|噢|哦|鸥|呕|殴)\s*米|o\s*-?\s*m\s*i)',
  caseSensitive: false,
);
final RegExp _hallucination = RegExp(
  r'优优独播剧场|YoYo Television|字幕由|字幕提供|字幕志愿者|请不吝点赞|订阅.{0,6}频道|Amara\.org|明镜与点点|感谢观看|谢谢观看|Thank you for watching',
  caseSensitive: false,
);

/// 句首允许出现的语气词和标点（「嗯，记一下……」「那个，帮我……」）
const String _leadFiller = r'[\s,，、.。!！嗯啊呃哦噢欸诶哎那好]{0,4}';

const Map<String, String> _wakeHomophones = {
  '帮': '[帮把给]',
  '我': '[我偶哦]',
  '记': '[记寄计纪际]',
  '一': '[一已以]',
  '下': '[下夏吓]',
  '小': '[小肖晓]',
  '鱼': '[鱼余于渔玉]',
  '干': '[干甘肝感杆]',
  '苏': '[苏速素酥]',
  '打': '[打达大答]',
  '饼': '[饼丙并]',
  '提': '[提替踢题]',
  '米': '[米迷咪]',
  '欧': '[欧歐偶噢哦鸥呕殴]',
  '嘿': '[嘿黑嗨]',
};

/// 叫搭档的名字也算唤醒：「饼饼帮我……」「饼饼撤销」「饼饼，把刚才那条删了」。
/// 只叫一声「饼饼」不算，免得聊天里提到她就被当成命令。
final RegExp _mascotWake = RegExp(
  r'[饼丙并冰]\s*[饼丙并冰][\s,，、.。!！]*(?:[帮给替]\s*[我偶](?:\s*一下)?|(?=把|记|删|撤|取消|归档|完成|提醒|标))',
);

class WakeWordMatcher {
  WakeWordMatcher(String rawSpec) {
    _patterns.add(_mascotWake);
    final phrases = rawSpec
        .split(RegExp(r'[,，、;\n；]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (phrases.isEmpty) phrases.add('帮我记一下');
    for (final phrase in phrases) {
      final lower = phrase.toLowerCase();
      if (lower.contains('欧米') || lower.contains('omi')) {
        _useLegacyOmi = true;
        continue;
      }
      if (phrase.contains('帮我记一下') || phrase == '记一下') {
        // 句子中间出现的「记下」「记着」不算（「经上记着说」「第一段的时候先记下」都被误唤醒过）：
        // 要么前面有「帮我 / 给我 / 把我」，要么「记一下 / 记下」在句首（前面最多几个语气词）。
        if (phrase.startsWith('帮我')) {
          _patterns.add(RegExp(r'[帮给把]\s*[我偶]\s*[记寄计纪](?:录)?\s*(?:一\s*)?[下着]'));
        }
        _patterns.add(RegExp(r'^' + _leadFiller + r'(?:[我偶]\s*)?[记寄计纪](?:录)?\s*(?:一\s*)?下'));
        continue;
      }
      final sb = StringBuffer();
      final chars = phrase.runes.map(String.fromCharCode).toList();
      for (var i = 0; i < chars.length; i++) {
        if (i > 0) sb.write(r'[\s,，、.。]*');
        final ch = chars[i];
        sb.write(_wakeHomophones[ch] ?? RegExp.escape(ch));
      }
      _patterns.add(RegExp(sb.toString(), caseSensitive: false));
    }
  }

  final List<RegExp> _patterns = [];
  bool _useLegacyOmi = false;

  bool hasMatch(String text) {
    if (_useLegacyOmi && _legacyOneWake.hasMatch(text)) return true;
    for (final p in _patterns) {
      if (p.hasMatch(text)) return true;
    }
    return false;
  }

  String? extractAfterWake(String text) {
    Match? best;
    for (final p in _patterns) {
      for (final m in p.allMatches(text)) {
        if (best == null || m.end > best.end) best = m;
      }
    }
    if (_useLegacyOmi) {
      Match? leg;
      for (final m in _legacyDoubleWake.allMatches(text)) {
        leg = m;
      }
      leg ??= _legacyWakeAtStart.firstMatch(text);
      if (leg != null && (best == null || leg.end > best.end)) {
        best = leg;
      }
    }
    if (best == null) return null;
    var rest = text.substring(best.end);
    rest = rest.replaceFirst(RegExp(r'^[ ，,。.：:、！!？?]+'), '');
    return rest;
  }
}

WakeWordMatcher _defaultWakeMatcher = WakeWordMatcher('帮我记一下');

String? extractAfterWake(String text, {WakeWordMatcher? matcher}) {
  return (matcher ?? _defaultWakeMatcher).extractAfterWake(text);
}

class SpeechEvent {
  const SpeechEvent(this.type, this.data);
  final String type;
  final Map<String, dynamic> data;
}

/// Runs Silero VAD + SenseVoice-Small int8 + CAM++ voiceprint inside a dedicated background Isolate
/// so UI rendering and 100 Hz BLE streams stay completely jank-free.
class SpeechPipeline {
  Isolate? _isolate;
  SendPort? _workerPort;
  ReceivePort? _mainPort;
  StreamSubscription? _sub;

  final _events = StreamController<SpeechEvent>.broadcast();
  Stream<SpeechEvent> get events => _events.stream;

  bool _running = false;
  bool get isRunning => _running;

  Future<void> start({
    required ModelPaths paths,
    required String voiceprintPath,
    required bool voiceCheckEnabled,
    double speakerThreshold = 0.38,
    String wakeWords = '帮我记一下',
    String? audioDir,
    bool keepAudio = false,
  }) async {
    await stop();
    if (!paths.asrReady) return;

    _mainPort = ReceivePort();
    final readyCompleter = Completer<SendPort>();

    _sub = _mainPort!.listen((msg) {
      if (msg is SendPort) {
        if (!readyCompleter.isCompleted) readyCompleter.complete(msg);
      } else if (msg is Map) {
        final map = Map<String, dynamic>.from(msg);
        final type = map.remove('_type') as String? ?? 'log';
        _events.add(SpeechEvent(type, map));
      }
    });

    _isolate = await Isolate.spawn(_workerMain, {
      'replyPort': _mainPort!.sendPort,
      'sileroVad': paths.sileroVad,
      'senseVoiceModel': paths.senseVoiceModel,
      'senseVoiceTokens': paths.senseVoiceTokens,
      'speakerModel': paths.speakerModel,
      'speakerModelKind': paths.speakerModelKind,
      'diarizationModel': paths.diarizationModel,
      'denoiserModel': paths.denoiserModel,
      'audioTagModel': paths.audioTagModel,
      'audioTagLabels': paths.audioTagLabels,
      'voiceprintPath': voiceprintPath,
      'voiceCheckEnabled': voiceCheckEnabled,
      'speakerThreshold': speakerThreshold,
      'wakeWords': wakeWords,
      'audioDir': audioDir,
      'keepAudio': keepAudio,
    });

    _workerPort = await readyCompleter.future.timeout(
      const Duration(seconds: 25),
    );
    _running = true;
  }

  void feedPcm16(Int16List pcm) {
    if (!_running || _workerPort == null || pcm.isEmpty) return;
    _workerPort!.send({
      'cmd': 'pcm',
      'data': TransferableTypedData.fromList([pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes)]),
    });
  }

  void setPtt(bool down) {
    _workerPort?.send({'cmd': 'ptt', 'down': down});
  }

  void setVoiceCheckEnabled(bool enabled) {
    _workerPort?.send({'cmd': 'voiceCheck', 'enabled': enabled});
  }

  void setSpeakerThreshold(double threshold) {
    _workerPort?.send({'cmd': 'speakerThreshold', 'value': threshold});
  }

  void setWakeWords(String wakeWords) {
    _workerPort?.send({'cmd': 'wakeWords', 'value': wakeWords});
  }

  void setKeepAudio(bool keep) {
    _workerPort?.send({'cmd': 'keepAudio', 'enabled': keep});
  }

  void enrollVoiceprint(Int16List pcm, {bool append = false}) {
    if (!_running || _workerPort == null) return;
    _workerPort!.send({
      'cmd': 'enroll',
      'append': append,
      'data': TransferableTypedData.fromList([pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes)]),
    });
  }

  void addVoiceSampleFromWav(String wavPath) {
    if (!_running || _workerPort == null) return;
    _workerPort!.send({'cmd': 'addSampleWav', 'path': wavPath});
  }

  void clearVoiceprint() {
    _workerPort?.send({'cmd': 'clearVoiceprint'});
  }

  Future<void> stop() async {
    _running = false;
    _workerPort?.send({'cmd': 'stop'});
    _workerPort = null;
    await _sub?.cancel();
    _sub = null;
    _mainPort?.close();
    _mainPort = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }

  void dispose() {
    stop();
    _events.close();
  }
}

// =============================================================================
// Background Isolate Implementation
// =============================================================================

void _workerMain(Map<String, dynamic> init) {
  final reply = init['replyPort'] as SendPort;
  final inbox = ReceivePort();
  reply.send(inbox.sendPort);

  final worker = _SpeechWorker(
    reply: reply,
    sileroVadPath: init['sileroVad'] as String,
    senseVoiceModel: init['senseVoiceModel'] as String,
    senseVoiceTokens: init['senseVoiceTokens'] as String,
    speakerModel: init['speakerModel'] as String?,
    speakerModelKind: init['speakerModelKind'] as String?,
    diarizationModel: init['diarizationModel'] as String?,
    denoiserModel: init['denoiserModel'] as String?,
    audioTagModel: init['audioTagModel'] as String?,
    audioTagLabels: init['audioTagLabels'] as String?,
    voiceprintPath: init['voiceprintPath'] as String,
    voiceCheckEnabled: init['voiceCheckEnabled'] as bool? ?? true,
    speakerThreshold: (init['speakerThreshold'] as num?)?.toDouble() ?? 0.38,
    wakeWords: init['wakeWords'] as String? ?? '帮我记一下',
  )
    ..audioDir = init['audioDir'] as String?
    ..keepAudio = init['keepAudio'] as bool? ?? false;

  try {
    worker.init();
    reply.send({
      '_type': 'ready',
      'speakerAvailable': worker.speakerAvailable,
      'speakerModelKind': worker.speakerModelKind,
      'diarizationAvailable': worker.diarizationAvailable,
      'enrolled': worker.isEnrolled,
      'voiceSamples': worker.voiceSampleCount,
      'voiceMismatch': worker.voiceprintMismatch,
    });
  } catch (e) {
    reply.send({'_type': 'error', 'message': '离线语音引擎初始化失败：$e'});
    return;
  }

  inbox.listen((msg) {
    if (msg is! Map) return;
    final cmd = msg['cmd'] as String?;
    if (cmd == 'pcm') {
      final ttd = msg['data'] as TransferableTypedData;
      final bytes = ttd.materialize().asUint8List();
      final pcm = bytes.buffer.asInt16List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 2);
      worker.onPcm(pcm);
    } else if (cmd == 'ptt') {
      worker.onPtt(msg['down'] as bool? ?? false);
    } else if (cmd == 'voiceCheck') {
      worker.voiceCheckEnabled = msg['enabled'] as bool? ?? true;
    } else if (cmd == 'speakerThreshold') {
      final v = (msg['value'] as num?)?.toDouble();
      if (v != null) worker.speakerThreshold = v.clamp(0.22, 0.62).toDouble();
    } else if (cmd == 'wakeWords') {
      final w = msg['value'] as String?;
      if (w != null) worker.setWakeWords(w);
    } else if (cmd == 'keepAudio') {
      worker.keepAudio = msg['enabled'] as bool? ?? false;
    } else if (cmd == 'enroll') {
      final ttd = msg['data'] as TransferableTypedData;
      final bytes = ttd.materialize().asUint8List();
      final pcm = bytes.buffer.asInt16List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 2);
      worker.enroll(pcm, append: msg['append'] as bool? ?? false);
    } else if (cmd == 'addSampleWav') {
      final path = msg['path'] as String?;
      if (path != null) worker.addSampleFromWav(path);
    } else if (cmd == 'clearVoiceprint') {
      worker.clearVoiceprint();
    } else if (cmd == 'stop') {
      worker.dispose();
      inbox.close();
    }
  });
}

class _ActiveCmd {
  _ActiveCmd({
    required this.parts,
    required this.spkAudio,
    required this.startT,
    required this.lastT,
    required this.wakePassedMe,
  });

  final List<String> parts;
  /// Clean non-AGC high-pass-only audio chunks for accurate speaker verification
  final List<Float32List> spkAudio;
  final double startT;
  double lastT;
  bool wakePassedMe;
}

class _SpeechWorker {
  _SpeechWorker({
    required this.reply,
    required this.sileroVadPath,
    required this.senseVoiceModel,
    required this.senseVoiceTokens,
    required this.speakerModel,
    required this.speakerModelKind,
    required this.diarizationModel,
    required this.denoiserModel,
    required this.audioTagModel,
    required this.audioTagLabels,
    required this.voiceprintPath,
    required this.voiceCheckEnabled,
    required this.speakerThreshold,
    required String wakeWords,
  }) : _wake = WakeWordMatcher(wakeWords);

  final SendPort reply;
  final String sileroVadPath;
  final String senseVoiceModel;
  final String senseVoiceTokens;
  final String? speakerModel;
  final String? speakerModelKind;
  final String? diarizationModel;
  final String? denoiserModel;
  final String? audioTagModel;
  final String? audioTagLabels;
  final String voiceprintPath;
  bool voiceCheckEnabled;
  double speakerThreshold;
  WakeWordMatcher _wake;
  String? audioDir;
  bool keepAudio = false;
  int _audioSeq = 0;

  void setWakeWords(String raw) {
    _wake = WakeWordMatcher(raw);
  }

  /// 把符合声纹的机主语音存成 16 kHz 单声道 16 位原声 wav，同时在旁路生成 GTCRN 降噪后的 `.clean.wav` 供回放；
  /// 隐私合规：非机主语音（isMe == false）默认绝不落盘原声 wav。没开或失败返回 null。
  String? _saveWav(Float32List? audio, {required bool isMe}) {
    final dir = audioDir;
    if (!keepAudio || !isMe || dir == null || audio == null || audio.isEmpty) return null;
    try {
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final day = '${now.year}-${two(now.month)}-${two(now.day)}';
      final folder = Directory('$dir/$day')..createSync(recursive: true);
      final name = '${two(now.hour)}${two(now.minute)}${two(now.second)}-${(_audioSeq++ % 1000).toString().padLeft(3, '0')}.wav';
      final rawPath = '${folder.path}/$name';
      File(rawPath).writeAsBytesSync(encodePcm16Wav(audio), flush: false);

      // Side-car GTCRN denoised playback copy (best-effort; never alters raw WAV)
      final dn = _denoiser;
      if (dn != null) {
        try {
          final enhanced = dn.run(samples: audio, sampleRate: kSpeechSampleRate);
          if (enhanced.samples.isNotEmpty) {
            final outSr = enhanced.sampleRate > 0 ? enhanced.sampleRate : kSpeechSampleRate;
            final normed = normalizePlaybackAudio(enhanced.samples);
            File(cleanWavPathFor(rawPath))
                .writeAsBytesSync(encodePcm16Wav(normed, sampleRate: outSr), flush: false);
          }
        } catch (_) {}
      }
      return rawPath;
    } catch (_) {
      return null;
    }
  }

  sherpa.VoiceActivityDetector? _vad;
  sherpa.OfflineRecognizer? _asr;
  sherpa.SpeakerEmbeddingExtractor? _speaker;
  sherpa.OfflineSpeakerDiarization? _diarizer;
  sherpa.OfflineSpeechDenoiser? _denoiser;
  sherpa.AudioTagging? _tagger;
  Float32List? _meVec;
  final List<Float32List> _meSamples = [];
  bool _voiceprintMismatch = false;
  double _lastConfirmedMeAt = -999.0;

  final _hp = HighPassFilter();
  final _agc = SmoothAgc();

  // Accumulate float32 samples into 512-sample windows for Silero VAD
  final List<double> _vadPending = [];
  // Parallel clean high-pass-only ring buffer & AGC ring buffer (35 s) aligned to VAD sample index
  static const int _rawRingCap = kSpeechSampleRate * 35;
  final Float32List _rawRing = Float32List(_rawRingCap);
  final Float32List _agcRing = Float32List(_rawRingCap);
  final List<double> _rawPending = [];
  int _vadSampleCursor = 0;
  int _lastVadEndSample = 0;

  // Push-to-talk buffering (AGC for ASR + clean HP-only for WAV playback / voiceprint)
  bool _pttDown = false;
  final ListQueue<Float32List> _prePtt = ListQueue();
  final ListQueue<Float32List> _prePttRaw = ListQueue();
  List<Float32List>? _pttBuf;
  List<Float32List>? _pttRawBuf;
  int _pttTailSamples = 0;

  // Command window state
  _ActiveCmd? _cmd;
  double _audioT = 0.0;
  static const double _cmdQuietS = 4.0;
  static const double _cmdMaxS = 30.0;
  /// 拼起来超过这么长就不当命令（12-17 一段读经被拼成了 5 段、上百字的「命令」）
  static const int _cmdMaxChars = 150;

  // Recent transcript lines for LLM context (time, text, me)
  final ListQueue<(String, String, bool)> _recent = ListQueue();

  bool get speakerAvailable => _speaker != null;
  bool get diarizationAvailable => _diarizer != null;
  bool get isEnrolled => _meVec != null;
  int get voiceSampleCount => _meSamples.isNotEmpty ? _meSamples.length : (_meVec != null ? 1 : 0);
  bool get voiceprintMismatch => _voiceprintMismatch;
  int? get _expectedDim => speakerModelKind == 'eres2net'
      ? 512
      : (speakerModelKind == 'campplus' ? 192 : null);

  void init() {
    sherpa.initBindings();

    final vadCfg = sherpa.VadModelConfig(
      sileroVad: sherpa.SileroVadModelConfig(
        model: sileroVadPath,
        threshold: 0.35,
        minSilenceDuration: 0.6,
        minSpeechDuration: 0.25,
        windowSize: kVadWindowSize,
        maxSpeechDuration: 20.0,
      ),
      sampleRate: kSpeechSampleRate,
      numThreads: 1,
      debug: false,
    );
    _vad = sherpa.VoiceActivityDetector(
      config: vadCfg,
      bufferSizeInSeconds: 30.0,
    );

    final asrCfg = sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        senseVoice: sherpa.OfflineSenseVoiceModelConfig(
          model: senseVoiceModel,
          language: 'auto',
          useInverseTextNormalization: true,
        ),
        tokens: senseVoiceTokens,
        numThreads: 2,
        debug: false,
      ),
    );
    _asr = sherpa.OfflineRecognizer(asrCfg);

    if (speakerModel != null && File(speakerModel!).existsSync()) {
      try {
        _speaker = sherpa.SpeakerEmbeddingExtractor(
          config: sherpa.SpeakerEmbeddingExtractorConfig(
            model: speakerModel!,
            numThreads: 2,
            debug: false,
          ),
        );
        _loadVoiceprint();
      } catch (_) {
        _speaker = null;
      }
    }

    if (diarizationModel != null &&
        speakerModel != null &&
        File(diarizationModel!).existsSync() &&
        File(speakerModel!).existsSync()) {
      try {
        _diarizer = sherpa.OfflineSpeakerDiarization(
          sherpa.OfflineSpeakerDiarizationConfig(
            segmentation: sherpa.OfflineSpeakerSegmentationModelConfig(
              pyannote: sherpa.OfflineSpeakerSegmentationPyannoteModelConfig(
                model: diarizationModel!,
              ),
              numThreads: 2,
              debug: false,
            ),
            embedding: sherpa.SpeakerEmbeddingExtractorConfig(
              model: speakerModel!,
              numThreads: 2,
              debug: false,
            ),
            clustering: const sherpa.FastClusteringConfig(
              numClusters: -1,
              threshold: 0.9,
            ),
            minDurationOn: 0.3,
            minDurationOff: 0.5,
          ),
        );
      } catch (_) {
        _diarizer = null;
      }
    }

    if (denoiserModel != null && File(denoiserModel!).existsSync()) {
      try {
        _denoiser = sherpa.OfflineSpeechDenoiser(
          sherpa.OfflineSpeechDenoiserConfig(
            model: sherpa.OfflineSpeechDenoiserModelConfig(
              gtcrn: sherpa.OfflineSpeechDenoiserGtcrnModelConfig(
                model: denoiserModel!,
              ),
              numThreads: 2,
              debug: false,
            ),
          ),
        );
      } catch (_) {
        _denoiser = null;
      }
    }

    if (audioTagModel != null &&
        audioTagLabels != null &&
        File(audioTagModel!).existsSync() &&
        File(audioTagLabels!).existsSync()) {
      try {
        _tagger = sherpa.AudioTagging(
          config: sherpa.AudioTaggingConfig(
            model: sherpa.AudioTaggingModelConfig(
              ced: audioTagModel!,
              numThreads: 2,
              debug: false,
            ),
            labels: audioTagLabels!,
          ),
        );
      } catch (_) {
        _tagger = null;
      }
    }
  }

  void _loadVoiceprint() {
    _meVec = null;
    _meSamples.clear();
    _voiceprintMismatch = false;
    final f = File(voiceprintPath);
    if (!f.existsSync()) return;
    try {
      final decoded = jsonDecode(f.readAsStringSync());
      final expDim = _expectedDim;
      if (decoded is Map) {
        final savedModel = decoded['model'] as String?;
        final centroidRaw = decoded['centroid'];
        final samplesRaw = decoded['samples'];
        if (savedModel != null &&
            speakerModelKind != null &&
            savedModel != speakerModelKind) {
          _voiceprintMismatch = true;
          return;
        }
        if (samplesRaw is List) {
          for (final row in samplesRaw) {
            if (row is List && row.isNotEmpty) {
              if (expDim != null && row.length != expDim) {
                _voiceprintMismatch = true;
                _meSamples.clear();
                return;
              }
              _meSamples.add(_unitNorm(Float32List.fromList(
                row.map((e) => (e as num).toDouble()).toList(),
              )));
            }
          }
        }
        if (_meSamples.isNotEmpty) {
          _meVec = _computeCentroid(_meSamples);
        } else if (centroidRaw is List && centroidRaw.isNotEmpty) {
          if (expDim != null && centroidRaw.length != expDim) {
            _voiceprintMismatch = true;
            return;
          }
          final c = _unitNorm(Float32List.fromList(
            centroidRaw.map((e) => (e as num).toDouble()).toList(),
          ));
          _meVec = c;
          _meSamples.add(c);
        }
      } else if (decoded is List && decoded.isNotEmpty) {
        // Legacy v1 flat centroid vector
        if (expDim != null && decoded.length != expDim) {
          _voiceprintMismatch = true;
          return;
        }
        final c = _unitNorm(Float32List.fromList(
          decoded.map((e) => (e as num).toDouble()).toList(),
        ));
        _meVec = c;
        _meSamples.add(c);
      }
    } catch (_) {}
  }

  void _saveVoiceprint() {
    if (_meVec == null) return;
    final f = File(voiceprintPath);
    f.parent.createSync(recursive: true);
    final payload = {
      'version': 2,
      'model': speakerModelKind ?? 'unknown',
      'dim': _meVec!.length,
      'centroid': [for (final v in _meVec!) double.parse(v.toStringAsFixed(6))],
      'samples': [
        for (final s in _meSamples)
          [for (final v in s) double.parse(v.toStringAsFixed(6))],
      ],
    };
    f.writeAsStringSync(jsonEncode(payload));
  }

  void clearVoiceprint() {
    _meVec = null;
    _meSamples.clear();
    _voiceprintMismatch = false;
    final f = File(voiceprintPath);
    if (f.existsSync()) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
    reply.send({
      '_type': 'voiceprintUpdated',
      'enrolled': false,
      'voiceSamples': 0,
      'voiceMismatch': false,
    });
  }

  static Float32List _unitNorm(Float32List v) {
    var norm = 0.0;
    for (var i = 0; i < v.length; i++) {
      norm += v[i] * v[i];
    }
    norm = math.sqrt(norm) + 1e-9;
    final out = Float32List(v.length);
    for (var i = 0; i < v.length; i++) {
      out[i] = v[i] / norm;
    }
    return out;
  }

  static double _dot(Float32List a, Float32List b) {
    var s = 0.0;
    final n = math.min(a.length, b.length);
    for (var i = 0; i < n; i++) {
      s += a[i] * b[i];
    }
    return s;
  }

  static Float32List _computeCentroid(List<Float32List> vecs) {
    final dim = vecs.first.length;
    final avg = Float32List(dim);
    for (final v in vecs) {
      for (var i = 0; i < dim; i++) {
        avg[i] += v[i];
      }
    }
    for (var i = 0; i < dim; i++) {
      avg[i] /= vecs.length;
    }
    return _unitNorm(avg);
  }

  void onPtt(bool down) {
    _pttDown = down;
    if (down && _pttBuf == null) {
      _pttBuf = [..._prePtt];
      _pttRawBuf = [..._prePttRaw];
      _pttTailSamples = 0;
    }
  }

  void onPcm(Int16List pcm) {
    if (pcm.isEmpty) return;
    final raw = pcm16ToFloat32(pcm);
    final hpOnly = _hp.process(raw);
    final clean = _agc.process(hpOnly);
    _audioT += clean.length / kSpeechSampleRate;

    // Maintain 0.4 s pre-roll for PTT
    _prePtt.add(clean);
    _prePttRaw.add(hpOnly);
    while (_prePtt.length > 5) {
      _prePtt.removeFirst();
      _prePttRaw.removeFirst();
    }

    // PTT capture mode overrides VAD
    if (_pttBuf != null) {
      _pttBuf!.add(clean);
      _pttRawBuf?.add(hpOnly);
      if (!_pttDown) {
        _pttTailSamples += clean.length;
        if (_pttTailSamples >= (kSpeechSampleRate * 0.4).round()) {
          final merged = _concat(_pttBuf!);
          final mergedRaw = keepAudio && _pttRawBuf != null
              ? _concat(_pttRawBuf!)
              : null;
          _pttBuf = null;
          _pttRawBuf = null;
          _pttTailSamples = 0;
          _handlePttSegment(merged, playbackAudio: mergedRaw);
        }
      }
      return;
    }

    // Feed Silero VAD in 512-sample chunks while recording exact aligned HP-only & AGC rings
    final vad = _vad;
    if (vad == null) return;
    for (var i = 0; i < clean.length; i++) {
      _vadPending.add(clean[i]);
      _rawPending.add(hpOnly[i]);
    }
    while (_vadPending.length >= kVadWindowSize) {
      final win = Float32List(kVadWindowSize);
      for (var i = 0; i < kVadWindowSize; i++) {
        final cVal = _vadPending[i];
        win[i] = cVal;
        final slot = _vadSampleCursor % _rawRingCap;
        _agcRing[slot] = cVal;
        _rawRing[slot] = _rawPending[i];
        _vadSampleCursor++;
      }
      _vadPending.removeRange(0, kVadWindowSize);
      _rawPending.removeRange(0, kVadWindowSize);
      vad.acceptWaveform(win);
    }

    while (!vad.isEmpty()) {
      final seg = vad.front();
      vad.pop();
      if (seg.samples.length >= (kSpeechSampleRate * 0.25).round()) {
        final segEnd = seg.start + seg.samples.length;
        final padStart = math.max(_lastVadEndSample, seg.start - kVadPreRollSamples);
        _lastVadEndSample = segEnd;
        final preRollSamples = (seg.start - padStart).clamp(0, kVadPreRollSamples);
        final asrAudio = slicePlaybackAudio(
              _agcRing,
              _vadSampleCursor,
              padStart,
              segEnd - padStart,
            ) ??
            seg.samples;
        // Clean HP-only non-AGC audio for speaker embedding & diarization
        final spkAudio = slicePlaybackAudio(
              _rawRing,
              _vadSampleCursor,
              seg.start,
              seg.samples.length,
            ) ??
            seg.samples;
        final playAudio = keepAudio
            ? (slicePlaybackAudio(
                    _rawRing, _vadSampleCursor, padStart, segEnd - padStart) ??
                spkAudio)
            : null;
        _handleSpeechSegment(
          asrAudio,
          spkAudio: spkAudio,
          playbackAudio: playAudio,
          preRollSamples: asrAudio.length == segEnd - padStart ? preRollSamples : 0,
        );
      }
    }

    // Check if an open wake-word command window should close
    if (_cmd != null &&
        !vad.isDetected() &&
        (_audioT - _cmd!.lastT >= _cmdQuietS ||
            _audioT - _cmd!.startT >= _cmdMaxS)) {
      _closeCommand();
    }
  }

  String? _cleanTag(String raw, Set<String> ignore) {
    final s = raw.replaceAll(RegExp(r'[<|>]'), '').trim();
    if (s.isEmpty || ignore.contains(s)) return null;
    return s;
  }

  (String, String?, String?) _transcribe(Float32List samples) {
    final asr = _asr;
    if (asr == null || samples.isEmpty) return ('', null, null);
    final stream = asr.createStream();
    try {
      stream.acceptWaveform(samples: samples, sampleRate: kSpeechSampleRate);
      asr.decode(stream);
      final res = asr.getResult(stream);
      final raw = res.text.trim();
      final emotion = _cleanTag(res.emotion, const {'EMO_UNKNOWN', 'UNK'});
      final event = _cleanTag(res.event, const {'Speech', 'Event_UNK', 'UNK'});
      // Strip SenseVoice emotion/event tags like <|zh|><|NEUTRAL|><|Speech|> if present
      final text = fixEnglishCase(raw.replaceAll(RegExp(r'<\|[^|]+\|>'), '').trim());
      return (text, emotion, event);
    } finally {
      stream.free();
    }
  }

  /// Constant-scalar RMS normalization: scales the whole speech segment by one uniform gain
  /// so formant ratios and Fbank spectral statistics are 100% preserved (no AGC pumping).
  Float32List _normalizeForSpeaker(Float32List x, {double targetRms = 0.08, double maxGain = 15.0}) {
    if (x.isEmpty) return x;
    var sumSq = 0.0;
    for (var i = 0; i < x.length; i++) {
      sumSq += x[i] * x[i];
    }
    final rms = math.sqrt(sumSq / x.length);
    if (rms < 1e-6) return x;
    final gain = (targetRms / rms).clamp(0.5, maxGain).toDouble();
    final out = Float32List(x.length);
    for (var i = 0; i < x.length; i++) {
      out[i] = (x[i] * gain).clamp(-1.0, 1.0).toDouble();
    }
    return out;
  }

  /// Extracts L2-normalized speaker embedding + active speech duration (seconds) from clean HP-only audio.
  (Float32List?, double) _embedClean(Float32List hpSamples, {double minActiveSecs = 0.65}) {
    final spk = _speaker;
    if (spk == null || hpSamples.isEmpty) return (null, 0.0);
    final trimmed = _trimSilenceClean(hpSamples);
    final activeSecs = trimmed.length / kSpeechSampleRate;
    if (activeSecs < minActiveSecs) return (null, activeSecs);
    final normed = _normalizeForSpeaker(trimmed);
    final stream = spk.createStream();
    try {
      stream.acceptWaveform(samples: normed, sampleRate: kSpeechSampleRate);
      stream.inputFinished();
      if (!spk.isReady(stream)) return (null, activeSecs);
      final v = spk.compute(stream);
      if (v.isEmpty) return (null, activeSecs);
      return (_unitNorm(Float32List.fromList(v)), activeSecs);
    } finally {
      stream.free();
    }
  }

  double _scoreEmbedding(Float32List v) {
    final centroid = _meVec!;
    final cScore = _dot(v, centroid);
    if (_meSamples.length < 2) return cScore;
    var best1 = -1.0;
    var best2 = -1.0;
    for (final s in _meSamples) {
      if (s.length != v.length) continue;
      final d = _dot(v, s);
      if (d > best1) {
        best2 = best1;
        best1 = d;
      } else if (d > best2) {
        best2 = d;
      }
    }
    if (best2 < -0.5) return cScore;
    final top2 = (best1 + best2) * 0.5;
    return 0.45 * cScore + 0.55 * top2;
  }

  (double?, bool) _checkSpeaker(Float32List hpSamples, {bool forCommand = false}) {
    if (!voiceCheckEnabled || _speaker == null || _meVec == null) {
      return (null, true);
    }
    final (v, activeSecs) = _embedClean(hpSamples);
    if (v == null) {
      // 太短（有效语音 < 0.65 s）算不出声纹：只有几秒前刚确认过是你，才当成你。
      // 命令以前在这里一律放行，别人一句含糊的「……记着……」就能生成条目（12-16 19:18）。
      final recentMe = _lastConfirmedMeAt >= 0 && (_audioT - _lastConfirmedMeAt) <= 8.0;
      return (null, recentMe);
    }
    if (v.length != _meVec!.length) return (null, true);
    final score = _scoreEmbedding(v);
    // Short 0.65..1.1 s utterances naturally have slightly lower cosine stability
    final effThr = activeSecs < 1.1
        ? math.max(0.22, speakerThreshold - 0.04)
        : speakerThreshold;
    if (score >= effThr) {
      _lastConfirmedMeAt = _audioT;
      return (score, true);
    }
    if (forCommand &&
        _lastConfirmedMeAt >= 0 &&
        (_audioT - _lastConfirmedMeAt) <= 6.0 &&
        score >= effThr - 0.05) {
      return (score, true);
    }
    return (score, false);
  }

  /// Extracts pure speech frames from clean HP-only enrollment audio using an isolated Silero VAD.
  Float32List _extractPureSpeech(Float32List hpFull) {
    final vadCfg = sherpa.VadModelConfig(
      sileroVad: sherpa.SileroVadModelConfig(
        model: sileroVadPath,
        threshold: 0.42,
        minSilenceDuration: 0.35,
        minSpeechDuration: 0.25,
        windowSize: kVadWindowSize,
        maxSpeechDuration: 15.0,
      ),
      sampleRate: kSpeechSampleRate,
      numThreads: 1,
      debug: false,
    );
    final vad = sherpa.VoiceActivityDetector(config: vadCfg, bufferSizeInSeconds: 60.0);
    final probe = _normalizeForSpeaker(hpFull, targetRms: 0.12, maxGain: 12.0);
    final segs = <Float32List>[];
    try {
      void drain() {
        while (!vad.isEmpty()) {
          final seg = vad.front();
          vad.pop();
          final a = seg.start.clamp(0, hpFull.length);
          final b = (seg.start + seg.samples.length).clamp(a, hpFull.length);
          if (b - a >= kSpeechSampleRate ~/ 4) {
            segs.add(hpFull.sublist(a, b));
          }
        }
      }
      final limit = (probe.length ~/ kVadWindowSize) * kVadWindowSize;
      for (var i = 0; i < limit; i += kVadWindowSize) {
        vad.acceptWaveform(probe.sublist(i, i + kVadWindowSize));
        drain();
      }
      vad.flush();
      drain();
    } finally {
      vad.free();
    }
    if (segs.isNotEmpty) return _concat(segs);
    return _trimSilenceClean(hpFull);
  }

  void _mergeTemplates(List<Float32List> incoming, {required bool append}) {
    if (!append) {
      _meSamples.clear();
    }
    for (final v in incoming) {
      if (_meSamples.isNotEmpty && _meSamples.first.length != v.length) {
        _meSamples.clear();
      }
      var redundant = false;
      for (final existing in _meSamples) {
        if (_dot(existing, v) > 0.94) {
          redundant = true;
          break;
        }
      }
      if (!redundant || _meSamples.length < 4) {
        _meSamples.add(v);
      }
    }
    while (_meSamples.length > kMaxVoiceTemplates) {
      // Keep first anchor + newest diverse scenes
      _meSamples.removeAt(1);
    }
    if (_meSamples.isNotEmpty) {
      _meVec = _computeCentroid(_meSamples);
      _voiceprintMismatch = false;
      _saveVoiceprint();
    }
  }

  void enroll(Int16List pcm, {bool append = false}) {
    if (_speaker == null) {
      reply.send({'_type': 'enroll', 'ok': false, 'error': '未安装声纹模型（ERes2Net / CAM++）'});
      return;
    }
    // Isolated high-pass filter — NEVER mutates live _hp / _agc stream state!
    final hp = HighPassFilter();
    final hpFull = hp.process(pcm16ToFloat32(pcm));
    final speech = _extractPureSpeech(hpFull);
    final speechSecs = speech.length / kSpeechSampleRate;
    if (speechSecs < 2.0) {
      reply.send({
        '_type': 'enroll',
        'ok': false,
        'error': '有效人声太少（仅 ${speechSecs.toStringAsFixed(1)} 秒），请对着吊坠自然连续说话',
      });
      return;
    }

    final rawVecs = <Float32List>[];
    const winLen = kSpeechSampleRate * 3;
    const hopLen = (kSpeechSampleRate * 1.5);
    if (speech.length <= (kSpeechSampleRate * 3.5).round()) {
      final (v, _) = _embedClean(speech, minActiveSecs: 1.2);
      if (v != null) rawVecs.add(v);
    } else {
      for (var off = 0; off + (kSpeechSampleRate * 1.8).round() <= speech.length; off += hopLen.round()) {
        final end = math.min(off + winLen, speech.length);
        final (v, _) = _embedClean(speech.sublist(off, end), minActiveSecs: 1.2);
        if (v != null) rawVecs.add(v);
        if (end >= speech.length) break;
      }
    }

    if (rawVecs.isEmpty) {
      reply.send({
        '_type': 'enroll',
        'ok': false,
        'error': '未能提取有效声纹特征，请靠近吊坠清晰说话 10~15 秒',
      });
      return;
    }

    // Reject outlier windows (coughs / bumps / brief background voices)
    List<Float32List> kept = rawVecs;
    if (rawVecs.length >= 3) {
      final prelim = _computeCentroid(rawVecs);
      final filtered = [
        for (final v in rawVecs)
          if (_dot(v, prelim) >= 0.40) v,
      ];
      if (filtered.length >= 2) kept = filtered;
    }

    _mergeTemplates(kept, append: append);
    reply.send({
      '_type': 'enroll',
      'ok': true,
      'appended': append,
      'segments': kept.length,
      'totalSamples': _meSamples.length,
      'speechSecs': double.parse(speechSecs.toStringAsFixed(1)),
    });
  }

  void addSampleFromWav(String wavPath) {
    if (_speaker == null) {
      reply.send({'_type': 'voiceprintUpdated', 'ok': false, 'error': '未安装声纹模型'});
      return;
    }
    try {
      final f = File(wavPath);
      if (!f.existsSync()) {
        reply.send({'_type': 'voiceprintUpdated', 'ok': false, 'error': '该句无本地原声文件'});
        return;
      }
      final parsed = readPcm16Wav(f.readAsBytesSync());
      if (parsed == null) {
        reply.send({'_type': 'voiceprintUpdated', 'ok': false, 'error': '音频解析失败'});
        return;
      }
      final (samples, _) = parsed;
      final (v, _) = _embedClean(samples, minActiveSecs: 0.75);
      if (v == null) {
        reply.send({'_type': 'voiceprintUpdated', 'ok': false, 'error': '该句人声过短（< 0.75 秒），无法加入声纹库'});
        return;
      }
      _mergeTemplates([v], append: _meSamples.isNotEmpty);
      reply.send({
        '_type': 'voiceprintUpdated',
        'ok': true,
        'enrolled': isEnrolled,
        'voiceSamples': _meSamples.length,
        'voiceMismatch': _voiceprintMismatch,
      });
    } catch (e) {
      reply.send({'_type': 'voiceprintUpdated', 'ok': false, 'error': '$e'});
    }
  }

  String _recentContext() {
    final lines = <String>[];
    for (final r in _recent) {
      if (r.$3) lines.add('${r.$1} ${r.$2}');
    }
    return lines.join('\n');
  }

  String _hmsNow() {
    final d = DateTime.now();
    return '${d.hour.toString().padLeft(2, '0')}:'
        '${d.minute.toString().padLeft(2, '0')}:'
        '${d.second.toString().padLeft(2, '0')}';
  }

  void _pushRecent(String stamp, String text, bool me) {
    _recent.add((stamp, text, me));
    while (_recent.length > 20) {
      _recent.removeFirst();
    }
  }

  void _handlePttSegment(Float32List audio, {required Float32List? playbackAudio}) {
    if (_cmd != null) _closeCommand();
    final (text, emotion, event) = _transcribe(audio);
    final stamp = _hmsNow();
    final secs = double.parse((audio.length / kSpeechSampleRate).toStringAsFixed(1));
    reply.send({
      '_type': 'transcript',
      'time': stamp,
      'text': text.isEmpty ? '（没听清）' : text,
      'score': null,
      'me': true,
      'ptt': true,
      'wake': text.isNotEmpty,
      'cont': false,
      'drop': null,
      'secs': secs,
      'audio': _saveWav(playbackAudio, isMe: true),
      'emotion': emotion,
      'event': event,
    });
    if (text.isNotEmpty && !_hallucination.hasMatch(text)) {
      _lastConfirmedMeAt = _audioT;
      final cleanSaid = _wake.extractAfterWake(text) ?? text;
      reply.send({
        '_type': 'command',
        'said': cleanSaid,
        'score': null,
        'me': true,
        'ptt': true,
        'context': _recentContext(),
      });
      _pushRecent(stamp, text, true);
    }
  }

  _AudioTagResult? _tagAudio(Float32List samples) {
    final tagger = _tagger;
    if (tagger == null || samples.length < kSpeechSampleRate ~/ 4) return null;
    try {
      final events = _tagEvents(tagger, samples);
      if (events.isEmpty) return null;

      var speechProb = 0.0;
      var singProb = 0.0;
      var musicProb = 0.0;
      var noiseOnlyProb = 0.0;
      String? notableEvent;
      var notableProb = 0.0;

      for (final e in events) {
        final name = e.name.toLowerCase();
        final p = e.prob;
        if (name == 'speech' ||
            name.contains('speech') ||
            name == 'conversation' ||
            name.contains('narration') ||
            name == 'whispering') {
          if (p > speechProb) speechProb = p;
        }
        if (name.contains('singing') ||
            name == 'song' ||
            name == 'choir' ||
            name == 'chant' ||
            name == 'humming' ||
            name == 'rapping' ||
            name == 'vocal music') {
          if (p > singProb) singProb = p;
        }
        if (name == 'music' ||
            name.contains('music') ||
            name.contains('instrument') ||
            name == 'guitar' ||
            name == 'piano' ||
            name == 'drum' ||
            name == 'orchestra') {
          if (p > musicProb) musicProb = p;
        }
        if (name == 'silence' ||
            name.contains('typing') ||
            name.contains('keyboard') ||
            name.contains('traffic') ||
            name.contains('vehicle') ||
            name.contains('white noise') ||
            name.contains('static') ||
            name.contains('click')) {
          if (p > noiseOnlyProb) noiseOnlyProb = p;
        }

        String? mapped;
        if (name == 'laughter' ||
            name == 'giggle' ||
            name == 'snicker' ||
            name == 'chuckle, chortle' ||
            name == 'belly laugh') {
          mapped = 'Laughter';
        } else if (name == 'applause' || name == 'clapping') {
          mapped = 'Applause';
        } else if (name.contains('crying') || name.contains('sobbing')) {
          mapped = 'Crying';
        } else if (name == 'cough' || name == 'throat clearing') {
          mapped = 'Cough';
        } else if (name == 'sneeze') {
          mapped = 'Sneeze';
        } else if (name == 'cat' || name == 'meow' || name == 'purr') {
          mapped = 'Cat';
        } else if (name == 'dog' || name == 'bark' || name == 'yip' || name == 'bow-wow') {
          mapped = 'Dog';
        }
        if (mapped != null && p > notableProb) {
          notableEvent = mapped;
          notableProb = p;
        }
      }

      return _AudioTagResult(
        speechProb: speechProb,
        singProb: singProb,
        musicProb: musicProb,
        noiseOnlyProb: noiseOnlyProb,
        notableEvent: notableEvent,
        notableProb: notableProb,
      );
    } catch (_) {
      return null;
    }
  }

  /// CED-tiny 一次最多吃约 10 秒（187 个时间块），超过会在原生层 abort，把整个 app 带崩，
  /// try/catch 也接不住。所以长片段切成不超过 9 秒的几段（最多 4 段，均匀分布），
  /// 每个标签取各段里的最大概率。
  static const _tagMaxSamples = kSpeechSampleRate * 9;
  static const _tagMaxChunks = 4;

  List<sherpa.AudioEvent> _tagEvents(sherpa.AudioTagging tagger, Float32List samples) {
    final chunks = <Float32List>[];
    if (samples.length <= _tagMaxSamples) {
      chunks.add(samples);
    } else {
      final n = (samples.length / _tagMaxSamples).ceil().clamp(2, _tagMaxChunks);
      final span = samples.length - _tagMaxSamples;
      for (var i = 0; i < n; i++) {
        final start = (span * i / (n - 1)).round();
        chunks.add(Float32List.sublistView(samples, start, start + _tagMaxSamples));
      }
    }
    final best = <String, sherpa.AudioEvent>{};
    for (final chunk in chunks) {
      final stream = tagger.createStream();
      try {
        stream.acceptWaveform(samples: chunk, sampleRate: kSpeechSampleRate);
        for (final e in tagger.compute(stream: stream, topK: 8)) {
          final had = best[e.name];
          if (had == null || e.prob > had.prob) best[e.name] = e;
        }
      } finally {
        stream.free();
      }
    }
    return best.values.toList()..sort((a, b) => b.prob.compareTo(a.prob));
  }

  void _handleSpeechSegment(
    Float32List audio, {
    required Float32List spkAudio,
    required Float32List? playbackAudio,
    int preRollSamples = 0,
  }) {
    final stamp = _hmsNow();
    final secs = double.parse((audio.length / kSpeechSampleRate).toStringAsFixed(1));
    final tag = _tagAudio(audio);

    // 1. Pure Singing / Music gate (CED-Tiny AudioSet): skip ASR to stop lyric hallucinations!
    if (tag != null &&
        tag.speechProb < 0.35 &&
        (tag.singProb >= 0.35 || tag.musicProb >= 0.45)) {
      final isSing = tag.singProb >= 0.30;
      reply.send({
        '_type': 'transcript',
        'time': stamp,
        'text': isSing ? '（唱歌）' : '（音乐）',
        'score': null,
        'me': false,
        'ptt': false,
        'wake': false,
        'cont': false,
        'drop': isSing ? '唱歌' : '音乐',
        'secs': secs,
        'audio': _saveWav(playbackAudio, isMe: false),
        'emotion': null,
        'event': isSing ? 'Singing' : 'BGM',
      });
      return;
    }

    // 2. Pure non-speech sound events (laughter / applause / cat / cough) or mechanical noise
    if (tag != null && tag.speechProb < 0.15) {
      if (tag.notableEvent != null && tag.notableProb >= 0.35) {
        const labels = {
          'Laughter': '笑声',
          'Applause': '掌声',
          'Crying': '哭声',
          'Cough': '咳嗽',
          'Sneeze': '打喷嚏',
          'Cat': '猫叫',
          'Dog': '狗叫',
        };
        final zh = labels[tag.notableEvent!] ?? tag.notableEvent!;
        reply.send({
          '_type': 'transcript',
          'time': stamp,
          'text': '（$zh）',
          'score': null,
          'me': true,
          'ptt': false,
          'wake': false,
          'cont': false,
          'drop': zh,
          'secs': secs,
        'audio': _saveWav(playbackAudio, isMe: true),
          'emotion': null,
          'event': tag.notableEvent,
        });
        return;
      }
      if (tag.noiseOnlyProb >= 0.45) {
        return; // Drop pure keyboard/traffic/static silently
      }
    }

    // 3. Long-segment speaker diarization (pyannote-3.0 + pooled speaker embeddings):
    //    If a >= 3.0 s segment contains >= 2 alternating speakers, split into per-turn utterances
    //    so bystanders / reply turns never get merged into the wearer's speech.
    final diar = _diarizer;
    final durSecs = spkAudio.length / kSpeechSampleRate;
    if (diar != null && durSecs >= kDiarMinSecs) {
      List<DiarTurn>? turns;
      try {
        final normed = _normalizeForSpeaker(spkAudio);
        final raw = diar.process(samples: normed);
        turns = mergeSpeakerTurns(
          [
            for (final s in raw)
              DiarTurn(start: s.start, end: s.end, speaker: s.speaker),
          ],
          durSecs,
        );
      } catch (_) {
        turns = null;
      }

      if (turns != null && turns.length >= 2) {
        // Pool all clean slices per local speaker ID for a rock-solid ERes2Net score
        final pooledBySpk = <int, List<Float32List>>{};
        for (final t in turns) {
          final a = (t.start * kSpeechSampleRate).round().clamp(0, spkAudio.length);
          final b = (t.end * kSpeechSampleRate).round().clamp(a, spkAudio.length);
          if (b - a >= 320) {
            pooledBySpk.putIfAbsent(t.speaker, () => []).add(spkAudio.sublist(a, b));
          }
        }
        final spkVerdict = <int, (double?, bool)>{};
        for (final entry in pooledBySpk.entries) {
          spkVerdict[entry.key] = _checkSpeaker(_concat(entry.value));
        }

        for (var idx = 0; idx < turns.length; idx++) {
          final t = turns[idx];
          final spkA = (t.start * kSpeechSampleRate).round().clamp(0, spkAudio.length);
          final spkB = (t.end * kSpeechSampleRate).round().clamp(spkA, spkAudio.length);
          if (spkB - spkA < (kSpeechSampleRate * 0.25).round()) continue;
          final asrA = idx == 0
              ? 0
              : (preRollSamples + spkA).clamp(0, audio.length);
          final asrB = (preRollSamples + spkB).clamp(asrA, audio.length);
          if (asrB - asrA < (kSpeechSampleRate * 0.25).round()) continue;
          final subAsr = audio.sublist(asrA, asrB);
          final subSpk = spkAudio.sublist(spkA, spkB);
          Float32List? subPlay;
          if (playbackAudio != null) {
            final pA = idx == 0 ? 0 : (preRollSamples + spkA).clamp(0, playbackAudio.length);
            final pB = (preRollSamples + spkB).clamp(pA, playbackAudio.length);
            if (pB > pA) subPlay = playbackAudio.sublist(pA, pB);
          }
          _processUtterance(
            subAsr,
            spkAudio: subSpk,
            playbackAudio: subPlay,
            stamp: stamp,
            tag: tag,
            precomputedSpeaker: spkVerdict[t.speaker],
          );
        }
        return;
      }
    }

    _processUtterance(
      audio,
      spkAudio: spkAudio,
      playbackAudio: playbackAudio,
      stamp: stamp,
      tag: tag,
    );
  }

  void _processUtterance(
    Float32List audio, {
    required Float32List spkAudio,
    required Float32List? playbackAudio,
    required String stamp,
    required _AudioTagResult? tag,
    (double?, bool)? precomputedSpeaker,
  }) {
    final secs = double.parse((audio.length / kSpeechSampleRate).toStringAsFixed(1));
    final (text, emotion, svEvent) = _transcribe(audio);
    // Fuse SenseVoice event with CED-Tiny event (CED catches Singing / Cat / subtle Laughter)
    String? event = svEvent;
    if (tag != null) {
      if (tag.singProb >= 0.35 && (event == null || event == 'BGM')) {
        event = 'Singing';
      } else if (tag.musicProb >= 0.50 && event == null) {
        event = 'BGM';
      } else if (event == null && tag.notableEvent != null && tag.notableProb >= 0.38) {
        event = tag.notableEvent;
      }
    }

    if (text.isEmpty && event == null) return;
    final displayText = text.isNotEmpty ? text : '（$event）';
    var said = text.isNotEmpty ? _wake.extractAfterWake(text) : null;
    final (score, me) = precomputedSpeaker ?? _checkSpeaker(spkAudio, forCommand: said != null);
    String? drop;
    if (text.isNotEmpty && _hallucination.hasMatch(text)) {
      drop = '幻听';
      said = null;
    }
    if (said != null && !me) {
      // 唤醒词是别人说的（或电视、视频里的）：当普通的一句记下来，不进命令模式，
      // 也不震动、不弹「听到了」。只回报一个分数，方便开发者模式里排查。
      reply.send({'_type': 'wake_rejected', 'score': score});
      said = null;
    }
    final isMusicHeavy = event == 'BGM' || event == 'Singing';
    final inCmd = drop == null && said == null && _cmd != null && me && text.isNotEmpty;

    reply.send({
      '_type': 'transcript',
      'time': stamp,
      'text': displayText,
      'score': score,
      'me': me,
      'ptt': false,
      'wake': said != null,
      'cont': inCmd,
      'drop': drop,
      'secs': secs,
      'audio': _saveWav(playbackAudio, isMe: me),
      'emotion': emotion,
      'event': event,
    });

    if (drop != null || text.isEmpty) return;

    if (said != null) {
      if (_cmd != null) _closeCommand();
      _cmd = _ActiveCmd(
        parts: [said],
        spkAudio: [spkAudio],
        startT: _audioT,
        lastT: _audioT,
        wakePassedMe: me,
      );
      reply.send({
        '_type': 'wake',
        'time': stamp,
        'preview': said.isEmpty ? '正在听…' : said,
      });
    } else if (inCmd) {
      _cmd!.parts.add('，$text');
      _cmd!.spkAudio.add(spkAudio);
      _cmd!.lastT = _audioT;
    } else if (me && !isMusicHeavy && !_wake.hasMatch(text)) {
      reply.send({
        '_type': 'passive',
        'text': text,
        'context': _recentContext(),
      });
    }
    if (!isMusicHeavy) _pushRecent(stamp, text, me);
  }

  void _closeCommand() {
    final c = _cmd;
    _cmd = null;
    if (c == null) return;
    final said = c.parts.join('').replaceAll(RegExp(r'^[，,\s]+|[，,\s]+$'), '');
    if (said.length < 2) return;
    if (said.length > _cmdMaxChars) {
      reply.send({'_type': 'wake_rejected', 'score': null, 'reason': 'too_long', 'chars': said.length});
      return;
    }
    final fullSpk = _concat(c.spkAudio);
    final (score, fullMe) = _checkSpeaker(fullSpk, forCommand: true);
    // 唤醒那句已经确认是你（不是你的话根本不会开命令窗口），整段再核一次时放宽 0.05
    final me = fullMe ||
        (c.wakePassedMe && (score == null || score >= speakerThreshold - 0.05));
    reply.send({
      '_type': 'command',
      'said': said,
      'score': score,
      'me': me,
      'ptt': false,
      'context': _recentContext(),
    });
  }

  Float32List _concat(List<Float32List> chunks) {
    var total = 0;
    for (final c in chunks) {
      total += c.length;
    }
    final out = Float32List(total);
    var pos = 0;
    for (final c in chunks) {
      out.setAll(pos, c);
      pos += c.length;
    }
    return out;
  }

  /// Gentle energy-based silence trimmer with ±1 frame hangover for clean non-AGC audio.
  Float32List _trimSilenceClean(Float32List x) {
    const frame = 320; // 20 ms
    final n = x.length ~/ frame;
    if (n == 0) return x;
    final energies = Float32List(n);
    var maxE = 0.0;
    for (var i = 0; i < n; i++) {
      var s = 0.0;
      final base = i * frame;
      for (var k = 0; k < frame; k++) {
        final v = x[base + k];
        s += v * v;
      }
      final e = math.sqrt(s / frame);
      energies[i] = e;
      if (e > maxE) maxE = e;
    }
    final thr = math.max(maxE * 0.08, 0.0025);
    final active = List<bool>.filled(n, false);
    for (var i = 0; i < n; i++) {
      if (energies[i] > thr) {
        active[i] = true;
        if (i > 0) active[i - 1] = true;
        if (i + 1 < n) active[i + 1] = true;
      }
    }
    var count = 0;
    for (var i = 0; i < n; i++) {
      if (active[i]) count++;
    }
    final out = Float32List(count * frame);
    var pos = 0;
    for (var i = 0; i < n; i++) {
      if (!active[i]) continue;
      final base = i * frame;
      for (var k = 0; k < frame; k++) {
        out[pos++] = x[base + k];
      }
    }
    return out;
  }

  void dispose() {
    _vad?.free();
    _asr?.free();
    _speaker?.free();
    _diarizer?.free();
    _denoiser?.free();
    _tagger?.free();
    _vad = null;
    _asr = null;
    _speaker = null;
    _diarizer = null;
    _denoiser = null;
    _tagger = null;
  }
}

class _AudioTagResult {
  const _AudioTagResult({
    required this.speechProb,
    required this.singProb,
    required this.musicProb,
    required this.noiseOnlyProb,
    required this.notableEvent,
    required this.notableProb,
  });

  final double speechProb;
  final double singProb;
  final double musicProb;
  final double noiseOnlyProb;
  final String? notableEvent;
  final double notableProb;
}


/// SenseVoice 的英文词表全是大写（输出 "HELLO WORLD"）：转成正常大小写。
/// 常见缩写保持大写；单独的 I 和每句开头的英文词首字母大写。
const _keepUpper = {'AI', 'API', 'USB', 'OK', 'PDF', 'PPT', 'CEO', 'IMU', 'BLE', 'LED', 'GPS', 'APP', 'ID', 'TV', 'PC', 'UI', 'iOS'};

String fixEnglishCase(String text) {
  return text.replaceAllMapped(RegExp(r"[A-Za-z][A-Za-z']*"), (m) {
    final w = m[0]!;
    if (w != w.toUpperCase()) return w;                 // 本来就有小写（iPhone 之类），别动
    if (_keepUpper.contains(w)) return w == 'APP' ? 'app' : w;
    final lower = w.toLowerCase();
    if (lower == 'i' || lower.startsWith("i'")) return 'I${lower.substring(1)}';
    // 句首（文本开头，或英文句号 / 问号 / 感叹号之后）的英文词首字母大写
    final before = text.substring(0, m.start).trimRight();
    final sentenceStart = before.isEmpty || RegExp(r'[.!?]$').hasMatch(before);
    return sentenceStart ? lower[0].toUpperCase() + lower.substring(1) : lower;
  });
}
