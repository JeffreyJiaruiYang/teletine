import 'dart:typed_data';

/// Silence preserves the VAD timeline and lets pre-playback speech finish.
/// Overlapping or rapidly replaced players own independent leases.
class ReplayGate {
  ReplayGate({Duration Function()? clock})
      : _now = clock ?? _monotonic();
  static Duration Function() _monotonic() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final Duration Function() _now;
  final _owners = <Object>{};
  Duration _resume = Duration.zero;
  static const tail = Duration(milliseconds: 600);

  bool get muted => _owners.isNotEmpty || _now() < _resume;
  void begin(Object owner) => _owners.add(owner);
  void end(Object owner) {
    if (_owners.remove(owner) && _owners.isEmpty) _resume = _now() + tail;
  }

  Int16List filter(Int16List pcm) => muted ? Int16List(pcm.length) : pcm;
}
