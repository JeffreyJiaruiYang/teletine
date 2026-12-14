import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/ble/opus_bundle.dart';

void main() {
  test(
    'preserves VBR frame boundaries and byte order at sequence rollover',
    () {
      for (var n = 2; n <= 5; n++) {
        final frames = List.generate(n, (i) => List.filled(40 + i, 255 - i));
        final packet = [
          255,
          255,
          255,
          n,
          for (final f in frames) ...[f.length, ...f],
        ];
        expect(decodeOpusBundle(packet), frames);
        for (var i = 0; i < packet.length; i++) {
          expect(decodeOpusBundle(packet.sublist(0, i)), isNull);
        }
        expect(decodeOpusBundle([...packet, 1]), isNull);
      }
    },
  );

  test('rejects legacy, empty frames and invalid counts', () {
    for (final marker in [0, 1, 2]) {
      expect(decodeOpusBundle([0, 0, marker, 2, 1, 3, 1, 4]), isNull);
    }
    expect(decodeOpusBundle([0, 0, 255, 2, 0, 1, 4]), isNull);
    expect(decodeOpusBundle([0, 0, 255, 1, 1, 4]), isNull);
    expect(decodeOpusBundle([0, 0, 255, 6, ...List.filled(12, 1)]), isNull);
  });
}
