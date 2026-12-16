import 'dart:typed_data';

const opusBundleMarker = 0xff;
const adaptiveBundleMarker = 0xfe;

/// Sequence (LE16), marker, count, then repeated [length, Opus frame].
/// Validate the whole notification before committing any frames to the decoder.
List<Uint8List>? decodeOpusBundle(List<int> packet) {
  if (packet.length < 4 || packet[2] != opusBundleMarker) return null;
  final count = packet[3];
  if (count < 2 || count > 5) return null;
  return _frames(packet, 4, count);
}

List<Uint8List>? _frames(List<int> packet, int offset, int count) {
  final bytes = packet is Uint8List ? packet : Uint8List.fromList(packet);
  final frames = <Uint8List>[];
  for (var i = 0; i < count; i++) {
    if (offset >= bytes.length) return null;
    final size = bytes[offset++];
    if (size == 0 || offset + size > bytes.length) return null;
    frames.add(Uint8List.sublistView(bytes, offset, offset + size));
    offset += size;
  }
  return offset == bytes.length ? frames : null;
}

/// TB2 numbers 20 ms frames at the microphone, before either firmware queue.
/// The notification sequence alone cannot expose discarded capture blocks.
class AdaptiveBundle {
  AdaptiveBundle._(this.first, this.backlog, this.kbps, this.ptt, this.frames);

  final int first;
  final int backlog;
  final int kbps;
  final bool ptt;
  final List<Uint8List> frames;

  static AdaptiveBundle? parse(List<int> packet) {
    if (packet.length < 8 || packet[2] != adaptiveBundleMarker) return null;
    final count = packet[3];
    if (count < 1 || count > 5) return null;
    final frames = _frames(packet, 8, count);
    if (frames == null) return null;
    return AdaptiveBundle._(
      packet[4] | (packet[5] << 8),
      packet[6],
      packet[7] & 0x7f,
      packet[7] & 0x80 != 0,
      frames,
    );
  }
}

/// TB2 正常码率（固件 AUDIO_TOP_KBPS）。离线测试里 20 kbps 的转写和 32 kbps 一样准。
/// 旧固件顶档是 32，掉到 20 时这里视为正常，不再一直占着高优先级。
const kAudioTopKbps = 20;

/// 积压不超过这么多帧（200 ms）就算健康，可以准备切回普通优先级。
const kHealthyBacklog = 10;

class AudioLink {
  int? _expected;
  int _lastSamples = 0;
  int _lastMs = 0;
  int? _healthySince;
  int missingFrames = 0;
  int backlog = 0;
  int? kbps;
  double? coverage;
  bool high = false;

  void resetStream() {
    _expected = null;
    backlog = 0;
    kbps = null;
  }

  void markCongested() {
    _healthySince = null;
  }

  /// Return null for duplicates or old packets, including across wraparound.
  int? accept(AdaptiveBundle packet) {
    final gap = (packet.first - (_expected ?? packet.first)) & 0xffff;
    if (gap >= 0x8000) return null;
    _expected = (packet.first + packet.frames.length) & 0xffff;
    missingFrames += gap;
    backlog = packet.backlog;
    kbps = packet.kbps;
    return gap;
  }

  /// Use decoded sample time, since TB1 and TB2 have different frame sizes.
  /// Never count inserted silence as received audio.
  bool measure(int elapsedMs, int samples, {required bool talking}) {
    final ms = elapsedMs - _lastMs;
    if (ms < 2000) return high;
    coverage = (samples - _lastSamples) / (ms * 16);
    _lastSamples = samples;
    _lastMs = elapsedMs;
    if (talking || backlog >= 12 || coverage! < 0.90) {
      _healthySince = null;
      return true;
    }
    // 吊坠因为拥堵降到顶档以下时，先保持高优先级等它恢复。
    // 积压 2～7 帧是正常的（不连耳机、毫无拥堵时实测也这样），
    // 门槛定在 10：以前是 5，耳机通话过后会一直卡在高优先级，白白耗电。
    if (coverage! < 0.97 || backlog > kHealthyBacklog || (kbps ?? kAudioTopKbps) < kAudioTopKbps) {
      _healthySince = null;
      return high;
    }
    _healthySince ??= elapsedMs;
    return high && elapsedMs - _healthySince! < 30000;
  }
}
