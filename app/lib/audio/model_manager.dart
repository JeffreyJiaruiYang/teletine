import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart' show extractFileToDisk;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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
/// 目录名和旧版（粤语微调版 sense-voice/）不同。
const kSenseVoiceDir = 'sense-voice-official';

/// assets/model_manifest.json 里的一项。来源只有 GitHub k2-fsa/sherpa-onnx 官方 Releases，
/// 加载前一律按 size + sha256 校验。
class ModelEntry {
  ModelEntry.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        label = j['label'] as String,
        path = j['path'] as String,
        size = (j['size'] as num).toInt(),
        sha256 = j['sha256'] as String,
        required = j['required'] as bool? ?? false,
        bundled = j['delivery'] == 'bundled',
        asset = j['asset'] as String?,
        url = (j['source'] as Map)['url'] as String,
        member = (j['source'] as Map)['member'] as String?;

  final String id;
  final String label;
  final String path;
  final int size;
  final String sha256;
  final bool required;
  final bool bundled;
  final String? asset;
  final String url;
  final String? member;
}

const _officialPrefix = 'https://github.com/k2-fsa/sherpa-onnx/releases/download/';

Future<List<ModelEntry>> loadModelManifest() async {
  final j = jsonDecode(await rootBundle.loadString('assets/model_manifest.json')) as Map;
  final list = [
    for (final m in j['models'] as List) ModelEntry.fromJson(Map<String, dynamic>.from(m as Map)),
  ];
  for (final m in list) {
    if (!m.url.startsWith(_officialPrefix)) {
      throw StateError('模型清单里有非官方来源：${m.id}');
    }
  }
  return list;
}

/// 流式算文件的 SHA-256（在后台 isolate 里跑，228 MB 的模型不卡界面）
Future<String> sha256OfFile(String path) =>
    Isolate.run(() async => (await sha256.bind(File(path).openRead()).first).toString());

/// 管理离线模型。
///
/// 两个目录：
/// - 中转目录 `<外部文件目录>/models/`：adb 推送、联网下载都先落在这里。这里 adb/USB 能写，不可信。
/// - 私有目录 `<app 支持目录>/models/`：只有 app 自己能读写。
///
/// 启动时按清单逐个处理：私有目录里已有且大小对 → 直接用；否则看中转目录，指纹对上了就
/// 复制进私有目录、删掉中转的那份；对不上就删掉、不加载。打包进 APK 的（GTCRN、CED）解压时同样核对。
class ModelManager {
  /// 上一次处理时被拒的文件（指纹或大小对不上），给设置页和日志用
  final List<String> rejected = [];

  Future<Directory> _stagingDir() async {
    final ext = await getExternalStorageDirectory();
    final root = ext ?? await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(root.path, 'models'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> _privateDir() async {
    final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'models'));
    await dir.create(recursive: true);
    return dir;
  }

  /// adb 推送的目标目录（设置页提示用）
  Future<String> get modelsDirPath async => (await _stagingDir()).path;

  Future<bool> _matches(File f, ModelEntry m) async =>
      await f.exists() && await f.length() == m.size && await sha256OfFile(f.path) == m.sha256;

  /// 把一项模型准备到私有目录，成功返回路径
  Future<String?> _prepare(ModelEntry m, Directory staging, Directory private) async {
    final dest = File(p.join(private.path, m.path));
    final staged = File(p.join(staging.path, m.path));
    // 私有目录只有 app 自己能写：大小对就认（完整校验在放进来时做过）
    if (await dest.exists() && await dest.length() == m.size) {
      if (await staged.exists()) await _delete(staged); // 旧版留在中转目录的副本
      return dest.path;
    }
    final tmp = File('${dest.path}.part');
    await dest.parent.create(recursive: true);
    try {
      if (m.bundled) {
        final data = await rootBundle.load(m.asset!);
        await tmp.writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
        if (await staged.exists()) await _delete(staged);
      } else {
        if (!await staged.exists()) return null;
        if (!await _matches(staged, m)) {
          rejected.add(m.path);
          debugPrint('TeletineModels 拒绝 ${m.path}：和清单的指纹或大小对不上，已删除');
          await _delete(staged);
          return null;
        }
        await staged.copy(tmp.path);
      }
      // 复制出来的再核一遍，确认写进私有目录的就是清单上的那个文件
      if (!await _matches(tmp, m)) {
        rejected.add(m.path);
        debugPrint('TeletineModels 拒绝 ${m.path}：复制后校验失败');
        await _delete(tmp);
        return null;
      }
      if (await dest.exists()) await dest.delete();
      await tmp.rename(dest.path);
      if (!m.bundled) await _delete(staged);
      debugPrint('TeletineModels 已校验 ${m.path}');
      return dest.path;
    } catch (e) {
      debugPrint('TeletineModels ${m.path} 处理失败：$e');
      await _delete(tmp);
      return null;
    }
  }

  static Future<void> _delete(FileSystemEntity f) async {
    try {
      if (await f.exists()) await f.delete(recursive: true);
    } catch (_) {}
  }

  Future<ModelPaths> resolvePaths() async {
    final staging = await _stagingDir();
    final private = await _privateDir();
    rejected.clear();
    // 旧版的粤语微调版（sense-voice/）、清单外的 CAM++：一律不用，清掉
    for (final old in ['sense-voice', 'campplus_zh.onnx']) {
      await _delete(Directory(p.join(staging.path, old)));
      await _delete(File(p.join(staging.path, old)));
    }
    final got = <String, String>{};
    for (final m in await loadModelManifest()) {
      final path = await _prepare(m, staging, private);
      if (path != null) got[m.id] = path;
    }
    String at(String rel) => p.join(private.path, rel);
    return ModelPaths(
      sileroVad: got['silero_vad'] ?? at('silero_vad.onnx'),
      senseVoiceModel: got['sensevoice_model'] ?? at('$kSenseVoiceDir/model.int8.onnx'),
      senseVoiceTokens: got['sensevoice_tokens'] ?? at('$kSenseVoiceDir/tokens.txt'),
      speakerModel: got['eres2net'],
      speakerModelKind: got['eres2net'] == null ? null : 'eres2net',
      diarizationModel: got['pyannote'],
      denoiserModel: got['gtcrn'],
      audioTagModel: got['ced_model'],
      audioTagLabels: got['ced_labels'],
    );
  }

  /// 联网版（TELETINE_NETWORK）才用：从清单里的官方地址下载到中转目录，再走 resolvePaths 校验。
  Future<ModelPaths> downloadAll({
    required void Function(ModelDownloadProgress progress) onProgress,
    bool includeSpeaker = true,
  }) async {
    final staging = await _stagingDir();
    final private = await _privateDir();
    final pending = <ModelEntry>[];
    for (final m in await loadModelManifest()) {
      if (m.bundled || (!m.required && !includeSpeaker)) continue;
      final dest = File(p.join(private.path, m.path));
      if (await dest.exists() && await dest.length() == m.size) continue;
      pending.add(m);
    }
    // 同一个压缩包只下一次（SenseVoice 的模型和词表在一个包里）
    final byUrl = <String, List<ModelEntry>>{};
    for (final m in pending) {
      byUrl.putIfAbsent(m.url, () => []).add(m);
    }
    for (final MapEntry(key: url, value: entries) in byUrl.entries) {
      final label = entries.map((e) => e.label).join(' + ');
      try {
        if (entries.first.member == null) {
          final dest = File(p.join(staging.path, entries.first.path));
          await dest.parent.create(recursive: true);
          await _streamDownload(url: url, dest: dest, label: label, onProgress: onProgress);
        } else {
          final tmpDir = await Directory(p.join(staging.path, '.download')).create(recursive: true);
          final arc = File(p.join(tmpDir.path, p.basename(Uri.parse(url).path)));
          await _streamDownload(url: url, dest: arc, label: label, onProgress: onProgress);
          onProgress(ModelDownloadProgress(stage: '解压 $label', receivedBytes: 0, totalBytes: 0));
          final out = p.join(tmpDir.path, 'x');
          await extractFileToDisk(arc.path, out);
          for (final m in entries) {
            final src = File(p.join(out, m.member!));
            final dest = File(p.join(staging.path, m.path));
            await dest.parent.create(recursive: true);
            if (await src.exists()) await src.rename(dest.path);
          }
          await _delete(tmpDir);
        }
      } catch (e) {
        if (entries.any((m) => m.required)) rethrow;
        debugPrint('TeletineModels 可选模型 $label 下载失败：$e');
      }
    }
    final paths = await resolvePaths();
    if (!paths.asrReady) {
      throw Exception(rejected.isEmpty ? '模型下载不完整' : '下载的模型和清单对不上：${rejected.join('、')}');
    }
    return paths;
  }

  Future<void> _streamDownload({
    required String url,
    required File dest,
    required String label,
    required void Function(ModelDownloadProgress progress) onProgress,
  }) async {
    if (!url.startsWith(_officialPrefix)) throw Exception('拒绝非官方来源：$url');
    final client = http.Client();
    final tmp = File('${dest.path}.part');
    try {
      final resp = await client
          .send(http.Request('GET', Uri.parse(url)))
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) {
        throw HttpException('HTTP ${resp.statusCode} for $url');
      }
      final total = resp.contentLength ?? 0;
      final sink = tmp.openWrite();
      var received = 0;
      var lastEmit = 0;
      try {
        await for (final chunk in resp.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (received - lastEmit >= 256 * 1024 || received == total) {
            lastEmit = received;
            onProgress(ModelDownloadProgress(stage: label, receivedBytes: received, totalBytes: total));
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (await dest.exists()) await dest.delete();
      await tmp.rename(dest.path);
    } catch (_) {
      await _delete(tmp);
      rethrow;
    } finally {
      client.close();
    }
  }
}
