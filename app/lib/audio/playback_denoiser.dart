import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

const String kGtcrnAssetPath = 'assets/models/gtcrn_simple.onnx';
const String kGtcrnFileName = 'gtcrn_simple.onnx';
const int kPlaybackSampleRate = 16000;

/// 删掉一句的原声和旁边的降噪副本（比如改标为「别人」时：只留自己的声音）。
Future<void> deleteClip(String rawWavPath) async {
  for (final path in {rawWavPath, cleanWavPathFor(rawWavPath)}) {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

/// Companion denoised WAV path right beside the preserved raw WAV.
String cleanWavPathFor(String rawWavPath) {
  if (rawWavPath.endsWith('.clean.wav')) return rawWavPath;
  if (rawWavPath.endsWith('.wav')) {
    return '${rawWavPath.substring(0, rawWavPath.length - 4)}.clean.wav';
  }
  return '$rawWavPath.clean.wav';
}

/// Ensures the bundled ~535 KB GTCRN ONNX model is materialized on disk so
/// sherpa-onnx C++ bindings can load it by path.
Future<String?> ensureGtcrnModelFile(String modelsDirPath) async {
  try {
    final dest = File(p.join(modelsDirPath, kGtcrnFileName));
    if (await dest.exists() && (await dest.length()) > 200 * 1024) {
      return dest.path;
    }
    final data = await rootBundle.load(kGtcrnAssetPath);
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

/// Writes 16 kHz mono 16-bit PCM WAV bytes from float32 samples in [-1, 1].
Uint8List encodePcm16Wav(Float32List samples, {int sampleRate = kPlaybackSampleRate}) {
  final n = samples.length;
  final b = ByteData(44 + n * 2);
  void str(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  b.setUint32(4, 36 + n * 2, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little); // PCM
  b.setUint16(22, 1, Endian.little); // mono
  b.setUint32(24, sampleRate, Endian.little);
  b.setUint32(28, sampleRate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  str(36, 'data');
  b.setUint32(40, n * 2, Endian.little);
  for (var i = 0; i < n; i++) {
    final v = (samples[i] * 32767.0).round().clamp(-32768, 32767);
    b.setInt16(44 + i * 2, v, Endian.little);
  }
  return b.buffer.asUint8List();
}

/// Copy the high-pass-only samples at their original level. If the segment
/// expired, skip playback instead of saving the boosted recognition audio.
Float32List? slicePlaybackAudio(Float32List ring, int cursor, int start, int length) {
  if (length <= 0 || start < 0 || start < cursor - ring.length || start + length > cursor) {
    return null;
  }
  final out = Float32List(length);
  final offset = start % ring.length;
  final first = math.min(length, ring.length - offset);
  out.setRange(0, first, ring, offset);
  if (first < length) out.setRange(first, length, ring);
  return out;
}

/// Limit makeup gain after GTCRN, including on-demand playback.
Float32List normalizePlaybackAudio(Float32List samples, {double target = 0.72, double maxGain = 2.0}) {
  if (samples.isEmpty) return samples;
  var peak = 0.0;
  for (var i = 0; i < samples.length; i++) {
    final a = samples[i].abs();
    if (a > peak) peak = a;
  }
  if (peak < 1e-5) return samples;
  final gain = (target / peak).clamp(1.0, maxGain).toDouble();
  if ((gain - 1.0).abs() < 0.02) return samples;
  final out = Float32List(samples.length);
  for (var i = 0; i < samples.length; i++) {
    out[i] = (samples[i] * gain).clamp(-1.0, 1.0).toDouble();
  }
  return out;
}

/// Reads 16-bit mono PCM samples from a standard WAV file into float32 [-1, 1].
(Float32List, int)? readPcm16Wav(Uint8List bytes) {
  if (bytes.length < 44) return null;
  final bd = ByteData.sublistView(bytes);
  // Locate 'fmt ' and 'data' chunks cleanly
  var sr = kPlaybackSampleRate;
  var pos = 12;
  int? dataOffset;
  int? dataSize;
  while (pos + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(pos, pos + 4));
    final sz = bd.getUint32(pos + 4, Endian.little);
    final payloadStart = pos + 8;
    if (id == 'fmt ' && payloadStart + 16 <= bytes.length) {
      sr = bd.getUint32(payloadStart + 4, Endian.little);
    } else if (id == 'data') {
      dataOffset = payloadStart;
      dataSize = math.min(sz, bytes.length - payloadStart);
      break;
    }
    pos = payloadStart + sz + (sz.isOdd ? 1 : 0);
  }
  if (dataOffset == null || dataSize == null || dataSize < 2) return null;
  final count = dataSize ~/ 2;
  final out = Float32List(count);
  for (var i = 0; i < count; i++) {
    out[i] = bd.getInt16(dataOffset + i * 2, Endian.little) / 32768.0;
  }
  return (out, sr);
}

/// On-demand GTCRN denoising for previously recorded WAV files that do not yet
/// have a companion `.clean.wav`. Runs inside a short-lived background Isolate
/// so the UI never stutters. Always preserves [rawWavPath] untouched.
Future<String> ensureCleanPlaybackWav(String rawWavPath, String? gtcrnModelPath) async {
  if (gtcrnModelPath == null || gtcrnModelPath.isEmpty) return rawWavPath;
  final cleanPath = cleanWavPathFor(rawWavPath);
  final cleanFile = File(cleanPath);
  if (await cleanFile.exists() && (await cleanFile.length()) > 44) {
    return cleanPath;
  }
  if (!await File(rawWavPath).exists() || !await File(gtcrnModelPath).exists()) {
    return rawWavPath;
  }
  try {
    final ok = await Isolate.run<bool>(() {
      final rawBytes = File(rawWavPath).readAsBytesSync();
      final parsed = readPcm16Wav(rawBytes);
      if (parsed == null) return false;
      final (samples, sr) = parsed;
      if (samples.isEmpty) return false;

      sherpa.initBindings();
      final denoiser = sherpa.OfflineSpeechDenoiser(
        sherpa.OfflineSpeechDenoiserConfig(
          model: sherpa.OfflineSpeechDenoiserModelConfig(
            gtcrn: sherpa.OfflineSpeechDenoiserGtcrnModelConfig(
              model: gtcrnModelPath,
            ),
            numThreads: 2,
            debug: false,
          ),
        ),
      );
      try {
        final enhanced = denoiser.run(samples: samples, sampleRate: sr);
        if (enhanced.samples.isEmpty) return false;
        final outSr = enhanced.sampleRate > 0 ? enhanced.sampleRate : sr;
        final normed = normalizePlaybackAudio(enhanced.samples);
        final wavBytes = encodePcm16Wav(normed, sampleRate: outSr);
        final tmp = File('$cleanPath.part');
        tmp.writeAsBytesSync(wavBytes, flush: true);
        if (File(cleanPath).existsSync()) File(cleanPath).deleteSync();
        tmp.renameSync(cleanPath);
        return true;
      } finally {
        denoiser.free();
      }
    });
    return ok ? cleanPath : rawWavPath;
  } catch (_) {
    return rawWavPath;
  }
}
