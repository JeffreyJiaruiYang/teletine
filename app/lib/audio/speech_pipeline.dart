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

/// Wake word regex matching `client/organizer.py` (`欧米欧米` anywhere, or leading `欧米`/`omi`).
final RegExp _oneWake = RegExp(
  r'(?:(?:欧|歐|偶|噢|哦|鸥|呕|殴)\s*米|o\s*-?\s*m\s*i)',
  caseSensitive: false,
);
final RegExp _doubleWake = RegExp(
  r'(?:(?:欧|歐|偶|噢|哦|鸥|呕|殴)\s*米|o\s*-?\s*m\s*i)[\s,，、.。!！]*(?:(?:欧|歐|偶|噢|哦|鸥|呕|殴)\s*米|o\s*-?\s*m\s*i)',
  caseSensitive: false,
);
final RegExp _wakeAtStart = RegExp(
  r'^[\s,，、.。!！]*(?:(?:欧|歐|偶|噢|哦|鸥|呕|殴)\s*米|o\s*-?\s*m\s*i)',
  caseSensitive: false,
);
final RegExp _hallucination = RegExp(
  r'优优独播剧场|YoYo Television|字幕由|字幕提供|字幕志愿者|请不吝点赞|订阅.{0,6}频道|Amara\.org|明镜与点点|感谢观看|谢谢观看|Thank you for watching',
  caseSensitive: false,
);

String? extractAfterWake(String text) {
  Match? last;
  for (final m in _doubleWake.allMatches(text)) {
    last = m;
  }
  last ??= _wakeAtStart.firstMatch(text);
  if (last == null) return null;
  var rest = text.substring(last.end);
  rest = rest.replaceFirst(RegExp(r'^[ ，,。.：:、！!？?]+'), '');
  return rest;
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
      'denoiserModel': paths.denoiserModel,
      'audioTagModel': paths.audioTagModel,
      'audioTagLabels': paths.audioTagLabels,
      'voiceprintPath': voiceprintPath,
      'voiceCheckEnabled': voiceCheckEnabled,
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

  void setKeepAudio(bool keep) {
    _workerPort?.send({'cmd': 'keepAudio', 'enabled': keep});
  }

  void enrollVoiceprint(Int16List pcm) {
    if (!_running || _workerPort == null) return;
    _workerPort!.send({
      'cmd': 'enroll',
      'data': TransferableTypedData.fromList([pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes)]),
    });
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
    denoiserModel: init['denoiserModel'] as String?,
    audioTagModel: init['audioTagModel'] as String?,
    audioTagLabels: init['audioTagLabels'] as String?,
    voiceprintPath: init['voiceprintPath'] as String,
    voiceCheckEnabled: init['voiceCheckEnabled'] as bool? ?? true,
  )
    ..audioDir = init['audioDir'] as String?
    ..keepAudio = init['keepAudio'] as bool? ?? false;

  try {
    worker.init();
    reply.send({
      '_type': 'ready',
      'speakerAvailable': worker.speakerAvailable,
      'enrolled': worker.isEnrolled,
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
    } else if (cmd == 'keepAudio') {
      worker.keepAudio = msg['enabled'] as bool? ?? false;
    } else if (cmd == 'enroll') {
      final ttd = msg['data'] as TransferableTypedData;
      final bytes = ttd.materialize().asUint8List();
      final pcm = bytes.buffer.asInt16List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 2);
      worker.enroll(pcm);
    } else if (cmd == 'stop') {
      worker.dispose();
      inbox.close();
    }
  });
}

class _ActiveCmd {
  _ActiveCmd({
    required this.parts,
    required this.audio,
    required this.startT,
    required this.lastT,
  });

  final List<String> parts;
  final List<Float32List> audio;
  final double startT;
  double lastT;
}

class _SpeechWorker {
  _SpeechWorker({
    required this.reply,
    required this.sileroVadPath,
    required this.senseVoiceModel,
    required this.senseVoiceTokens,
    required this.speakerModel,
    required this.denoiserModel,
    required this.audioTagModel,
    required this.audioTagLabels,
    required this.voiceprintPath,
    required this.voiceCheckEnabled,
  });

  final SendPort reply;
  final String sileroVadPath;
  final String senseVoiceModel;
  final String senseVoiceTokens;
  final String? speakerModel;
  final String? denoiserModel;
  final String? audioTagModel;
  final String? audioTagLabels;
  final String voiceprintPath;
  bool voiceCheckEnabled;
  String? audioDir;
  bool keepAudio = false;
  int _audioSeq = 0;

  /// 把一句话的音频存成 16 kHz 单声道 16 位原声 wav，同时在旁路生成 GTCRN 降噪后的 `.clean.wav` 供回放；
  /// 严禁影响转写 / VAD / 声纹链路。没开或失败返回 null。
  String? _saveWav(Float32List? audio) {
    final dir = audioDir;
    if (!keepAudio || dir == null || audio == null || audio.isEmpty) return null;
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
  sherpa.OfflineSpeechDenoiser? _denoiser;
  sherpa.AudioTagging? _tagger;
  Float32List? _meVec;

  final _hp = HighPassFilter();
  final _agc = SmoothAgc();

  // Accumulate float32 samples into 512-sample windows for Silero VAD
  final List<double> _vadPending = [];
  // Parallel clean high-pass-only ring buffer (35 s) aligned to VAD sample index for clean WAV playback
  static const int _rawRingCap = kSpeechSampleRate * 35;
  final Float32List _rawRing = Float32List(_rawRingCap);
  final List<double> _rawPending = [];
  int _vadSampleCursor = 0;

  // Push-to-talk buffering (AGC for ASR + clean HP-only for WAV playback)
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
  static const double _cmdMaxS = 60.0;
  static const double _speakerThreshold = 0.45;

  // Recent transcript lines for LLM context (time, text, me)
  final ListQueue<(String, String, bool)> _recent = ListQueue();

  bool get speakerAvailable => _speaker != null;
  bool get isEnrolled => _meVec != null;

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
    final f = File(voiceprintPath);
    if (!f.existsSync()) return;
    try {
      final list = (jsonDecode(f.readAsStringSync()) as List)
          .map((e) => (e as num).toDouble())
          .toList();
      if (list.isNotEmpty) {
        _meVec = Float32List.fromList(list);
      }
    } catch (_) {}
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

    // Feed Silero VAD in 512-sample chunks while recording exact aligned HP-only samples
    final vad = _vad;
    if (vad == null) return;
    for (var i = 0; i < clean.length; i++) {
      _vadPending.add(clean[i]);
      _rawPending.add(hpOnly[i]);
    }
    while (_vadPending.length >= kVadWindowSize) {
      final win = Float32List(kVadWindowSize);
      for (var i = 0; i < kVadWindowSize; i++) {
        win[i] = _vadPending[i];
        _rawRing[_vadSampleCursor % _rawRingCap] = _rawPending[i];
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
        final playAudio = keepAudio
            ? slicePlaybackAudio(_rawRing, _vadSampleCursor, seg.start, seg.samples.length)
            : null;
        _handleSpeechSegment(seg.samples, playbackAudio: playAudio);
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

  Float32List? _embed(Float32List samples) {
    final spk = _speaker;
    if (spk == null) return null;
    final trimmed = _trimSilence(samples);
    if (trimmed.length < kSpeechSampleRate) return null;
    final stream = spk.createStream();
    try {
      stream.acceptWaveform(samples: trimmed, sampleRate: kSpeechSampleRate);
      stream.inputFinished();
      if (!spk.isReady(stream)) return null;
      final v = spk.compute(stream);
      if (v.isEmpty) return null;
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
    } finally {
      stream.free();
    }
  }

  (double?, bool) _checkSpeaker(Float32List samples) {
    if (!voiceCheckEnabled || _speaker == null || _meVec == null) {
      return (null, true);
    }
    final v = _embed(samples);
    if (v == null || v.length != _meVec!.length) return (null, false);
    var dot = 0.0;
    for (var i = 0; i < v.length; i++) {
      dot += v[i] * _meVec![i];
    }
    return (dot, dot >= _speakerThreshold);
  }

  void enroll(Int16List pcm) {
    if (_speaker == null) {
      reply.send({'_type': 'enroll', 'ok': false, 'error': '未安装 CAM++ 声纹模型'});
      return;
    }
    final clean = _agc.process(_hp.process(pcm16ToFloat32(pcm)));
    const chunkLen = kSpeechSampleRate * 3;
    final vecs = <Float32List>[];
    for (var off = 0; off + chunkLen <= clean.length; off += chunkLen) {
      final v = _embed(clean.sublist(off, off + chunkLen));
      if (v != null) vecs.add(v);
    }
    if (vecs.length < 2) {
      reply.send({
        '_type': 'enroll',
        'ok': false,
        'error': '有效语音太少，请对着吊坠连续说话 15~20 秒',
      });
      return;
    }
    final dim = vecs.first.length;
    final avg = Float32List(dim);
    for (final v in vecs) {
      for (var i = 0; i < dim; i++) {
        avg[i] += v[i];
      }
    }
    var norm = 0.0;
    for (var i = 0; i < dim; i++) {
      avg[i] /= vecs.length;
      norm += avg[i] * avg[i];
    }
    norm = math.sqrt(norm) + 1e-9;
    for (var i = 0; i < dim; i++) {
      avg[i] /= norm;
    }
    _meVec = avg;
    final f = File(voiceprintPath);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(jsonEncode(avg.toList()));
    reply.send({'_type': 'enroll', 'ok': true, 'segments': vecs.length});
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
      'audio': _saveWav(playbackAudio),
      'emotion': emotion,
      'event': event,
    });
    if (text.isNotEmpty && !_hallucination.hasMatch(text)) {
      final cleanSaid = extractAfterWake(text) ?? text;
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
    final stream = tagger.createStream();
    try {
      stream.acceptWaveform(samples: samples, sampleRate: kSpeechSampleRate);
      final events = tagger.compute(stream: stream, topK: 8);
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
    } finally {
      stream.free();
    }
  }

  void _handleSpeechSegment(Float32List audio, {required Float32List? playbackAudio}) {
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
        'audio': _saveWav(playbackAudio),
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
        'audio': _saveWav(playbackAudio),
          'emotion': null,
          'event': tag.notableEvent,
        });
        return;
      }
      if (tag.noiseOnlyProb >= 0.45) {
        return; // Drop pure keyboard/traffic/static silently
      }
    }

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
    final (score, me) = _checkSpeaker(audio);
    var said = text.isNotEmpty ? extractAfterWake(text) : null;
    String? drop;
    if (text.isNotEmpty && _hallucination.hasMatch(text)) {
      drop = '幻听';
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
      'audio': _saveWav(playbackAudio),
      'emotion': emotion,
      'event': event,
    });

    if (drop != null || text.isEmpty) return;

    if (said != null) {
      if (_cmd != null) _closeCommand();
      _cmd = _ActiveCmd(
        parts: [said],
        audio: [audio],
        startT: _audioT,
        lastT: _audioT,
      );
      reply.send({
        '_type': 'wake',
        'time': stamp,
        'preview': said.isEmpty ? '正在听…' : said,
      });
    } else if (inCmd) {
      _cmd!.parts.add('，$text');
      _cmd!.audio.add(audio);
      _cmd!.lastT = _audioT;
    } else if (me && !isMusicHeavy && _oneWake.hasMatch(text) == false) {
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
    final fullAudio = _concat(c.audio);
    final (score, me) = _checkSpeaker(fullAudio);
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

  Float32List _trimSilence(Float32List x) {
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
    final thr = math.max(maxE * 0.1, 0.01);
    final keep = <double>[];
    for (var i = 0; i < n; i++) {
      if (energies[i] > thr) {
        final base = i * frame;
        for (var k = 0; k < frame; k++) {
          keep.add(x[base + k]);
        }
      }
    }
    return Float32List.fromList(keep);
  }

  void dispose() {
    _vad?.free();
    _asr?.free();
    _speaker?.free();
    _denoiser?.free();
    _tagger?.free();
    _vad = null;
    _asr = null;
    _speaker = null;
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
