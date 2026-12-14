import 'dart:typed_data';

const opusBundleMarker = 0xff;

/// Sequence (LE16), marker, count, then repeated [length, Opus frame].
/// Validate the whole notification before committing any frames to the decoder.
List<Uint8List>? decodeOpusBundle(List<int> packet) {
  if (packet.length < 4 || packet[2] != opusBundleMarker) return null;
  final count = packet[3];
  if (count < 2 || count > 5) return null;
  final bytes = packet is Uint8List ? packet : Uint8List.fromList(packet);
  final frames = <Uint8List>[];
  var offset = 4;
  for (var i = 0; i < count; i++) {
    if (offset >= bytes.length) return null;
    final size = bytes[offset++];
    if (size == 0 || offset + size > bytes.length) return null;
    frames.add(Uint8List.sublistView(bytes, offset, offset + size));
    offset += size;
  }
  return offset == bytes.length ? frames : null;
}
