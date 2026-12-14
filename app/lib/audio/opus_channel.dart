import 'dart:typed_data';

import 'package:opus_codec/opus_codec.dart' as opus_loader;
import 'package:opus_codec_dart/opus_codec_dart.dart';

/// Direct native C libopus 1.5.2 decoder via FFI (`opus_codec` + `opus_codec_dart`).
/// Decodes raw Omi BLE Opus frames (16 kHz mono, 10 ms per frame) straight into 16 kHz Int16 PCM.
class OpusDecoderChannel {
  static bool _libInitialized = false;
  SimpleOpusDecoder? _decoder;

  int decodedFrames = 0;
  int decodeErrors = 0;
  String? lastError;

  Future<void> init() async {
    try {
      if (!_libInitialized) {
        final lib = await opus_loader.load();
        initOpus(lib);
        _libInitialized = true;
      }
      _decoder?.destroy();
      _decoder = SimpleOpusDecoder(sampleRate: 16000, channels: 1);
      lastError = null;
    } catch (e) {
      lastError = '$e';
      _decoder = null;
    }
  }

  /// Decode a batch of complete raw Opus frames into concatenated 16 kHz mono Int16 PCM.
  Future<Int16List> decodeBatch(List<Uint8List> frames) async {
    if (frames.isEmpty) return Int16List(0);
    if (_decoder == null || _decoder!.destroyed) {
      await init();
    }
    final dec = _decoder;
    if (dec == null) return Int16List(0);

    final chunks = <Int16List>[];
    var totalLen = 0;
    for (final frame in frames) {
      if (frame.isEmpty) continue;
      try {
        final pcm = dec.decode(input: frame);
        if (pcm.isNotEmpty) {
          chunks.add(pcm);
          totalLen += pcm.length;
          decodedFrames++;
        }
      } catch (e) {
        decodeErrors++;
        lastError = '$e';
      }
    }

    if (totalLen == 0) return Int16List(0);
    if (chunks.length == 1) return chunks.first;
    final out = Int16List(totalLen);
    var pos = 0;
    for (final c in chunks) {
      out.setAll(pos, c);
      pos += c.length;
    }
    return out;
  }

  Future<void> release() async {
    try {
      _decoder?.destroy();
    } catch (_) {}
    _decoder = null;
  }
}
