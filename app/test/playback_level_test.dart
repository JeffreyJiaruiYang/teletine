import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/audio/playback_denoiser.dart';

void main() {
  test('quiet playback keeps its level through ring wrap and WAV encoding', () {
    final ring = Float32List.fromList([.03125, -.0625, 0, .015625]);
    final raw = slicePlaybackAudio(ring, 6, 3, 3)!;
    ring.fillRange(0, ring.length, 0);
    expect(raw, [.015625, .03125, -.0625]);
    final wav = ByteData.sublistView(encodePcm16Wav(raw));
    expect(wav.getInt16(48, Endian.little), -2048);
  });

  test('missing raw samples cannot fall back to recognition audio', () {
    final ring = Float32List(4);
    expect(slicePlaybackAudio(ring, 6, 1, 2), isNull);
    expect(slicePlaybackAudio(ring, 6, 5, 2), isNull);
    expect(slicePlaybackAudio(ring, 6, 2, 4), hasLength(4));
  });

  test('clean playback caps gain at 2x without rewriting the input', () {
    final quiet = Float32List.fromList([.03125, -.0625]);
    expect(normalizePlaybackAudio(quiet), [.0625, -.125]);
    expect(quiet, [.03125, -.0625]);
    final loud = Float32List.fromList([.875, -.25]);
    expect(normalizePlaybackAudio(loud), loud);
    expect(normalizePlaybackAudio(Float32List(16)), everyElement(0));
  });
}
