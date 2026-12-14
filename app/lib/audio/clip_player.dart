import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

import 'replay_gate.dart';

class ClipPlayer {
  ClipPlayer(this.gate);
  final ReplayGate gate;
  AudioPlayer? _active;

  Future<void> stop() async {
    final player = _active;
    if (player == null) return;
    _active = null;
    try {
      await player.dispose();
    } finally {
      gate.end(player);
    }
  }

  Future<void> play(String path, void Function(bool failed) done) =>
      _play(DeviceFileSource(path), done);

  Future<void> chirp(Uint8List audio, void Function(bool failed) done) =>
      _play(BytesSource(audio, mimeType: 'audio/wav'), done);

  Future<void> _play(Source source, void Function(bool failed) done) async {
    final player = AudioPlayer();
    _active = player;
    void finish(bool failed) {
      if (_active != player) return;
      unawaited(stop());
      done(failed);
    }

    player.eventStream.listen((e) {
      if (e.eventType == AudioEventType.complete) finish(false);
    }, onError: (Object _) => finish(true));
    gate.begin(player);
    try {
      await player.play(source);
    } catch (_) {
      finish(true);
    }
  }
}
