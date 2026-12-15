import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'playback_denoiser.dart';

class ModelPaths {
  const ModelPaths({
    required this.sileroVad,
    required this.senseVoiceModel,
    required this.senseVoiceTokens,
    this.speakerModel,
    this.speakerModelKind,
    this.diarizationModel,
    this.denoiserModel,
    this.audioTagModel,
    this.audioTagLabels,
  });

  final String sileroVad;
  final String senseVoiceModel;
  final String senseVoiceTokens;
  final String? speakerModel;
  /// 'eres2net' | 'campplus' | null
  final String? speakerModelKind;
  /// Optional pyannote-segmentation-3-0 ONNX model for splitting multi-speaker turns
  final String? diarizationModel;
  final String? denoiserModel;
  final String? audioTagModel;
  final String? audioTagLabels;

  String get speakerModelLabel => switch (speakerModelKind) {
        'eres2net' => 'ERes2Net',
        'campplus' => 'CAM++',
        _ => '未安装',
      };

  bool get asrReady =>
      File(sileroVad).existsSync() &&
      File(senseVoiceModel).existsSync() &&
      File(senseVoiceTokens).existsSync();

  bool get speakerReady =>
      speakerModel != null && File(speakerModel!).existsSync();

  bool get diarizationReady =>
      diarizationModel != null && File(diarizationModel!).existsSync();
}

class ModelDownloadProgress {
  const ModelDownloadProgress({
    required this.stage,
    required this.receivedBytes,
    required this.totalBytes,
  });

  final String stage;
  final int receivedBytes;
  final int totalBytes;

  double? get fraction =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

/// 官方 SenseVoiceSmall（FunAudioLLM / iic/SenseVoiceSmall）的 sherpa-onnx int8 转换版。
/// 不再使用 2025-09-09 的粤语微调版（ASLP-lab WSYue-ASR）。
/// 目录名和旧版不同，老用户升级后会重新下载 / 推送官方版。
const kSenseVoiceDir = 'sense-voice-official';

class _ModelSpec {
  const _ModelSpec({
    required this.label,
    required this.relPath,
    required this.minBytes,
    required this.urls,
    this.optional = false,
  });

  final String label;
  final String relPath;
  final int minBytes;
  final List<String> urls;
  final bool optional;
}

/// Manages local offline models for Silero VAD, SenseVoice-Small int8, and CAM++ voiceprint.
/// Supports both:
///   1) In-app direct streaming download (China hf-mirror first, HuggingFace/GitHub fallback)
///   2) Zero-permission USB/ADB push into `<externalFiles>/models/`
class ModelManager {
  static const List<_ModelSpec> _specs = [
    _ModelSpec(
      label: 'Silero VAD (2 MB)',
      relPath: 'silero_vad.onnx',
      minBytes: 500 * 1024,
      urls: [
        'https://hf-mirror.com/csukuangfj/sherpa-onnx-vad/resolve/main/silero_vad.onnx',
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx',
        'https://huggingface.co/csukuangfj/sherpa-onnx-vad/resolve/main/silero_vad.onnx',
      ],
    ),
    _ModelSpec(
      label: 'SenseVoice 词表',
      relPath: '$kSenseVoiceDir/tokens.txt',
      minBytes: 50 * 1024,
      urls: [
        'https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/tokens.txt',
        'https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/tokens.txt',
      ],
    ),
    _ModelSpec(
      label: 'SenseVoice 离线语音模型 (228 MB)',
      relPath: '$kSenseVoiceDir/model.int8.onnx',
      minBytes: 100 * 1024 * 1024,
      urls: [
        'https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/model.int8.onnx',
        'https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/model.int8.onnx',
      ],
    ),
    _ModelSpec(
      label: 'ERes2Net 声纹模型 (38 MB)',
      relPath: 'eres2net_base_zh.onnx',
      minBytes: 20 * 1024 * 1024,
      optional: true,
      urls: [
        'https://hf-mirror.com/csukuangfj/speaker-embedding-models/resolve/main/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx',
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx',
        'https://huggingface.co/csukuangfj/speaker-embedding-models/resolve/main/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx',
      ],
    ),
    _ModelSpec(
      label: 'Pyannote 对话切割模型 (6 MB)',
      relPath: 'pyannote-segmentation-3-0/model.onnx',
      minBytes: 4 * 1024 * 1024,
      optional: true,
      urls: [
        'https://hf-mirror.com/csukuangfj/sherpa-onnx-pyannote-segmentation-3-0/resolve/main/model.onnx',
        'https://huggingface.co/csukuangfj/sherpa-onnx-pyannote-segmentation-3-0/resolve/main/model.onnx',
      ],
    ),
  ];

  Future<Directory> _baseDir() async {
    // Prefer app-specific external storage on Android so `adb push` works without root or storage permissions
    final ext = await getExternalStorageDirectory();
    final root = ext ?? await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(root.path, 'models'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<String> get modelsDirPath async => (await _baseDir()).path;

  Future<String?> _ensureBundledAsset(
    String assetPath,
    String destPath,
    int minBytes,
  ) async {
    try {
      final dest = File(destPath);
      if (await dest.exists() && (await dest.length()) >= minBytes) {
        return dest.path;
      }
      final data = await rootBundle.load(assetPath);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      await dest.parent.create(recursive: true);
      final tmp = File('${dest.path}.part');
      await tmp.writeAsBytes(bytes, flush: true);
      if (await dest.exists()) await dest.delete();
      await tmp.rename(dest.path);
      return dest.path;
    } catch (_) {
      return null;
    }
  }

  Future<ModelPaths> resolvePaths() async {
    final dir = await _baseDir();
    // 旧版装的是粤语微调版（WSYue-ASR）放在 sense-voice/；官方版就位后清掉，省 228 MB
    final official = File(p.join(dir.path, kSenseVoiceDir, 'model.int8.onnx'));
    final legacy = Directory(p.join(dir.path, 'sense-voice'));
    if (official.existsSync() &&
        official.lengthSync() >= 100 * 1024 * 1024 &&
        legacy.existsSync()) {
      try {
        legacy.deleteSync(recursive: true);
      } catch (_) {}
    }
    final eres = File(p.join(dir.path, 'eres2net_base_zh.onnx'));
    final camp = File(p.join(dir.path, 'campplus_zh.onnx'));
    String? spkPath;
    String? spkKind;
    if (eres.existsSync() && eres.lengthSync() >= 20 * 1024 * 1024) {
      spkPath = eres.path;
      spkKind = 'eres2net';
    } else if (camp.existsSync() && camp.lengthSync() >= 10 * 1024 * 1024) {
      spkPath = camp.path;
      spkKind = 'campplus';
    }
    final diar = File(p.join(dir.path, 'pyannote-segmentation-3-0', 'model.onnx'));
    final diarPath = (diar.existsSync() && diar.lengthSync() >= 4 * 1024 * 1024)
        ? diar.path
        : null;
    final gtcrn = await ensureGtcrnModelFile(dir.path);
    final cedModel = await _ensureBundledAsset(
      'assets/models/ced-tiny/model.int8.onnx',
      p.join(dir.path, 'ced-tiny', 'model.int8.onnx'),
      2 * 1024 * 1024,
    );
    final cedLabels = await _ensureBundledAsset(
      'assets/models/ced-tiny/class_labels_indices.csv',
      p.join(dir.path, 'ced-tiny', 'class_labels_indices.csv'),
      5 * 1024,
    );
    return ModelPaths(
      sileroVad: p.join(dir.path, 'silero_vad.onnx'),
      senseVoiceModel: p.join(dir.path, kSenseVoiceDir, 'model.int8.onnx'),
      senseVoiceTokens: p.join(dir.path, kSenseVoiceDir, 'tokens.txt'),
      speakerModel: spkPath,
      speakerModelKind: spkKind,
      diarizationModel: diarPath,
      denoiserModel: gtcrn,
      audioTagModel: cedModel,
      audioTagLabels: cedLabels,
    );
  }

  Future<ModelPaths> downloadAll({
    required void Function(ModelDownloadProgress progress) onProgress,
    bool includeSpeaker = true,
  }) async {
    final dir = await _baseDir();
    for (final spec in _specs) {
      if (spec.optional && !includeSpeaker) continue;
      final dest = File(p.join(dir.path, spec.relPath));
      if (await dest.exists() && (await dest.length()) >= spec.minBytes) {
        continue;
      }
      await dest.parent.create(recursive: true);
      final tmp = File('${dest.path}.part');
      Exception? lastErr;
      var ok = false;
      for (final url in spec.urls) {
        try {
          await _streamDownload(
            url: url,
            dest: tmp,
            minBytes: spec.minBytes,
            onProgress: (r, t) => onProgress(
              ModelDownloadProgress(
                stage: spec.label,
                receivedBytes: r,
                totalBytes: t,
              ),
            ),
          );
          if (await dest.exists()) await dest.delete();
          await tmp.rename(dest.path);
          ok = true;
          break;
        } catch (e) {
          lastErr = e is Exception ? e : Exception('$e');
          if (await tmp.exists()) {
            try {
              await tmp.delete();
            } catch (_) {}
          }
        }
      }
      if (!ok && !spec.optional) {
        throw lastErr ?? Exception('下载 ${spec.label} 失败');
      }
    }
    return resolvePaths();
  }

  Future<void> _streamDownload({
    required String url,
    required File dest,
    required int minBytes,
    required void Function(int received, int total) onProgress,
  }) async {
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url));
      final resp = await client.send(req).timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) {
        throw HttpException('HTTP ${resp.statusCode} for $url');
      }
      final total = resp.contentLength ?? 0;
      final sink = dest.openWrite();
      var received = 0;
      var lastEmit = 0;
      try {
        await for (final chunk in resp.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (received - lastEmit >= 256 * 1024 || received == total) {
            lastEmit = received;
            onProgress(received, total);
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (received < minBytes) {
        throw Exception('文件过小 ($received bytes)，可能被拦截');
      }
    } finally {
      client.close();
    }
  }
}
