import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const int kImuRate = 100;
const double kImuDt = 1.0 / kImuRate;
const int kAudioRate = 16000;
const double kRearmSec = 0.28;
const double kPostWaitSec = 0.14;

class ImuSample {
  const ImuSample({
    required this.t,
    required this.ax,
    required this.ay,
    required this.az,
    required this.gx,
    required this.gy,
    required this.gz,
    required this.aMag,
    required this.jerk,
    required this.wMag,
  });

  final double t;
  final double ax, ay, az; // g
  final double gx, gy, gz; // deg/s
  final double aMag, jerk, wMag;
}

class ParsedImuPacket {
  const ParsedImuPacket({
    required this.seq,
    required this.rateHz,
    required this.values,
  });

  final int seq;
  final int rateHz;
  // N x 6 flattened: [ax, ay, az (g), gx, gy, gz (deg/s)]
  final Float32List values;
  int get count => values.length ~/ 6;
}

ParsedImuPacket? parseImuPacket(Uint8List data) {
  if (data.length < 4) return null;
  final bd = ByteData.sublistView(data);
  final seq = bd.getUint16(0, Endian.little);
  final rateHz = bd.getUint8(2);
  final count = bd.getUint8(3);
  if (count == 0 || data.length < 4 + count * 12) return null;
  final vals = Float32List(count * 6);
  var off = 4;
  for (var i = 0; i < count; i++) {
    vals[i * 6 + 0] = bd.getInt16(off + 0, Endian.little) * 0.001;
    vals[i * 6 + 1] = bd.getInt16(off + 2, Endian.little) * 0.001;
    vals[i * 6 + 2] = bd.getInt16(off + 4, Endian.little) * 0.001;
    vals[i * 6 + 3] = bd.getInt16(off + 6, Endian.little) * 0.1;
    vals[i * 6 + 4] = bd.getInt16(off + 8, Endian.little) * 0.1;
    vals[i * 6 + 5] = bd.getInt16(off + 10, Endian.little) * 0.1;
    off += 12;
  }
  return ParsedImuPacket(seq: seq, rateHz: rateHz, values: vals);
}

class SlideHit {
  const SlideHit({
    required this.kind,
    required this.conf,
    required this.jerk,
    required this.gyro,
    required this.snr,
  });

  final String kind; // slide | spin | slide_quiet
  final double conf;
  final double jerk;
  final double gyro;
  final double snr;
}

class LiveImuSnapshot {
  const LiveImuSnapshot({
    this.imuOk = false,
    this.aDyn = 0.0,
    this.jerk = 0.0,
    this.gyro = 0.0,
    this.rateHz = 0,
  });

  final bool imuOk;
  final double aDyn;
  final double jerk;
  final double gyro;
  final int rateHz;
}

class CalibrationResult {
  const CalibrationResult({
    required this.label,
    required this.captured,
    required this.posTotal,
    required this.negTotal,
    required this.active,
  });

  final String label;
  final int captured;
  final int posTotal;
  final int negTotal;
  final bool active;
}

/// Lightweight Dart-only personalized classifier trained from 1-click calibration
/// (matches `FusionModel` in `client/slide_sound.py`).
class FusionModel {
  FusionModel(this._path, [Map<String, dynamic>? data]) : _data = data ?? {};

  final String _path;
  Map<String, dynamic> _data;

  static Future<FusionModel> load(String path) async {
    final f = File(path);
    if (await f.exists()) {
      try {
        final map = jsonDecode(await f.readAsString()) as Map;
        return FusionModel(path, Map<String, dynamic>.from(map));
      } catch (_) {}
    }
    return FusionModel(path);
  }

  Future<void> save() async {
    final f = File(_path);
    await f.parent.create(recursive: true);
    await f.writeAsString(jsonEncode(_data));
  }

  Future<void> reset() async {
    _data = {};
    final f = File(_path);
    if (await f.exists()) {
      await f.delete();
    }
  }

  int get posCount => (_data['pos'] as List? ?? const []).length;
  int get negCount => (_data['neg'] as List? ?? const []).length;
  bool get active => posCount >= 3 && _data['weights'] != null;

  Future<void> addSamples(String label, List<List<double>> vecs) async {
    final cur = ((_data[label] as List?) ?? [])
        .map((e) => (e as List).map((x) => (x as num).toDouble()).toList())
        .toList();
    cur.addAll(vecs);
    final trimmed = cur.length > 120 ? cur.sublist(cur.length - 120) : cur;
    _data[label] = trimmed;
    _fit();
    await save();
  }

  void _fit() {
    final pos = ((_data['pos'] as List?) ?? [])
        .map((e) => (e as List).map((x) => (x as num).toDouble()).toList())
        .toList();
    final neg = ((_data['neg'] as List?) ?? [])
        .map((e) => (e as List).map((x) => (x as num).toDouble()).toList())
        .toList();
    if (pos.length < 3) {
      _data.remove('weights');
      return;
    }
    final dim = pos.first.length;
    if (neg.length >= 3) {
      final all = [...pos, ...neg];
      final y = [
        ...List<double>.filled(pos.length, 1.0),
        ...List<double>.filled(neg.length, 0.0),
      ];
      final mu = List<double>.filled(dim, 0.0);
      final sd = List<double>.filled(dim, 0.0);
      for (final row in all) {
        for (var j = 0; j < dim; j++) {
          mu[j] += row[j];
        }
      }
      for (var j = 0; j < dim; j++) {
        mu[j] /= all.length;
      }
      for (final row in all) {
        for (var j = 0; j < dim; j++) {
          final d = row[j] - mu[j];
          sd[j] += d * d;
        }
      }
      for (var j = 0; j < dim; j++) {
        sd[j] = math.max(math.sqrt(sd[j] / all.length), 0.15);
      }

      final w = List<double>.filled(dim, 0.0);
      var b = 0.0;
      const reg = 0.08;
      const lr = 0.8;
      final pwPos = 0.5 / pos.length;
      final pwNeg = 0.5 / neg.length;

      for (var step = 0; step < 150; step++) {
        final gw = List<double>.filled(dim, 0.0);
        var gb = 0.0;
        for (var i = 0; i < all.length; i++) {
          var z = b;
          for (var j = 0; j < dim; j++) {
            z += ((all[i][j] - mu[j]) / sd[j]) * w[j];
          }
          z = z.clamp(-20.0, 20.0);
          final p = 1.0 / (1.0 + math.exp(-z));
          final pw = y[i] > 0.5 ? pwPos : pwNeg;
          final diff = (p - y[i]) * pw;
          gb += diff;
          for (var j = 0; j < dim; j++) {
            gw[j] += ((all[i][j] - mu[j]) / sd[j]) * diff;
          }
        }
        for (var j = 0; j < dim; j++) {
          w[j] -= lr * (gw[j] + reg * w[j]);
        }
        b -= lr * gb;
      }
      _data['weights'] = {
        'mode': 'logreg',
        'mu': mu,
        'sd': sd,
        'w': w,
        'b': b,
        'threshold': 0.52,
      };
    } else {
      final mu = List<double>.filled(dim, 0.0);
      final sd = List<double>.filled(dim, 0.0);
      for (var j = 0; j < dim; j++) {
        final col = pos.map((r) => r[j]).toList()..sort();
        mu[j] = col[col.length ~/ 2];
        var v = 0.0;
        for (final x in col) {
          final d = x - mu[j];
          v += d * d;
        }
        sd[j] = math.max(math.sqrt(v / col.length), 0.28);
      }
      final dists = <double>[];
      for (final row in pos) {
        var s = 0.0;
        for (var j = 0; j < dim; j++) {
          final z = (row[j] - mu[j]) / sd[j];
          s += z * z;
        }
        dists.add(math.sqrt(s / dim));
      }
      dists.sort();
      final p90 = dists[(dists.length * 0.9).floor().clamp(0, dists.length - 1)];
      final maxD = math.max(p90 * 1.45 + 0.55, 1.55);
      _data['weights'] = {
        'mode': 'proto',
        'mu': mu,
        'sd': sd,
        'max_d': maxD,
      };
    }
  }

  (bool, double)? score(List<double> vec) {
    final w = _data['weights'] as Map<String, dynamic>?;
    if (w == null) return null;
    final mu = (w['mu'] as List).map((e) => (e as num).toDouble()).toList();
    final sd = (w['sd'] as List).map((e) => (e as num).toDouble()).toList();
    if (mu.length != vec.length) return null;
    if (w['mode'] == 'logreg') {
      final ww = (w['w'] as List).map((e) => (e as num).toDouble()).toList();
      var z = (w['b'] as num).toDouble();
      for (var j = 0; j < vec.length; j++) {
        z += ((vec[j] - mu[j]) / sd[j]) * ww[j];
      }
      z = z.clamp(-20.0, 20.0);
      final prob = 1.0 / (1.0 + math.exp(-z));
      final thr = (w['threshold'] as num?)?.toDouble() ?? 0.52;
      return (prob >= thr, double.parse(prob.toStringAsFixed(3)));
    } else {
      var s = 0.0;
      for (var j = 0; j < vec.length; j++) {
        final z = (vec[j] - mu[j]) / sd[j];
        s += z * z;
      }
      final d = math.sqrt(s / vec.length);
      final maxD = (w['max_d'] as num).toDouble();
      final conf = (1.0 - d / (maxD * 1.5)).clamp(0.0, 1.0);
      return (d <= maxD, double.parse(conf.toStringAsFixed(3)));
    }
  }
}

/// Real-time 6-Axis IMU (100 Hz) + 16 kHz Audio fusion detector for Omi fidget slider.
/// Includes walking autocorrelation rejection and rhythmic step-like cadence rejection.
class SlideFusionDetector {
  SlideFusionDetector(this.model);

  final FusionModel model;

  final ListQueue<(double, Int16List)> _audioChunks = ListQueue();
  int _audioSamples = 0;
  double? _audioLastT;

  final ListQueue<ImuSample> _imuBuf = ListQueue();
  List<double>? _gEst;
  List<double>? _prevAcc;

  final ListQueue<double> _pendingCands = ListQueue();
  final ListQueue<double> _recentHits = ListQueue();
  double _lastCandT = -10.0;
  double _lastHitT = -10.0;

  LiveImuSnapshot live = const LiveImuSnapshot();

  // Calibration state
  String? _calibLabel;
  double _calibUntil = 0.0;
  final List<List<double>> _calibVecs = [];
  bool get isCalibrating => _calibLabel != null;
  String? get calibLabel => _calibLabel;

  double _nowSec() => DateTime.now().millisecondsSinceEpoch / 1000.0;

  void startCalibration(String label, {double secs = 15.0}) {
    _calibLabel = label;
    _calibUntil = _nowSec() + secs;
    _calibVecs.clear();
  }

  Future<CalibrationResult?> checkCalibrationDone() async {
    if (_calibLabel == null) return null;
    if (_nowSec() < _calibUntil) return null;
    final label = _calibLabel!;
    final vecs = List<List<double>>.from(_calibVecs);
    _calibLabel = null;
    _calibVecs.clear();
    if (vecs.isNotEmpty) {
      await model.addSamples(label, vecs);
    }
    return CalibrationResult(
      label: label,
      captured: vecs.length,
      posTotal: model.posCount,
      negTotal: model.negCount,
      active: model.active,
    );
  }

  void feedAudio(Int16List pcm) {
    if (pcm.isEmpty) return;
    final t = _nowSec();
    _audioChunks.add((t, pcm));
    _audioSamples += pcm.length;
    _audioLastT = t;
    const maxSamples = kAudioRate * 3 + 3200;
    while (_audioSamples > maxSamples && _audioChunks.length > 1) {
      final old = _audioChunks.removeFirst();
      _audioSamples -= old.$2.length;
    }
  }

  Int16List _sliceAudioAround(double tCenter, {double halfWin = 0.12}) {
    if (_audioChunks.isEmpty || _audioLastT == null) return Int16List(0);
    final all = Int16List(_audioSamples);
    var pos = 0;
    for (final c in _audioChunks) {
      all.setAll(pos, c.$2);
      pos += c.$2.length;
    }
    final totalDur = all.length / kAudioRate;
    final tStart = _audioLastT! - totalDur;
    final i0 = ((tCenter - halfWin - tStart) * kAudioRate)
        .round()
        .clamp(0, all.length);
    final i1 = ((tCenter + halfWin - tStart) * kAudioRate)
        .round()
        .clamp(i0, all.length);
    return all.sublist(i0, i1);
  }

  List<SlideHit> feedImu(ParsedImuPacket pkt) {
    final n = pkt.count;
    if (n == 0) return const [];
    final tEnd = _nowSec();
    final dtS = 1.0 / math.max(1, pkt.rateHz);

    var maxA = 0.0;
    var maxJ = 0.0;
    var maxG = 0.0;
    final v = pkt.values;

    for (var i = 0; i < n; i++) {
      final tI = tEnd - (n - 1 - i) * dtS;
      final ax = v[i * 6 + 0];
      final ay = v[i * 6 + 1];
      final az = v[i * 6 + 2];
      final gx = v[i * 6 + 3];
      final gy = v[i * 6 + 4];
      final gz = v[i * 6 + 5];

      if (_gEst == null) {
        _gEst = [ax, ay, az];
        _prevAcc = [ax, ay, az];
      } else {
        _gEst![0] = 0.92 * _gEst![0] + 0.08 * ax;
        _gEst![1] = 0.92 * _gEst![1] + 0.08 * ay;
        _gEst![2] = 0.92 * _gEst![2] + 0.08 * az;
      }

      final dx = ax - _gEst![0];
      final dy = ay - _gEst![1];
      final dz = az - _gEst![2];
      final aMag = math.sqrt(dx * dx + dy * dy + dz * dz);

      final jx = ax - _prevAcc![0];
      final jy = ay - _prevAcc![1];
      final jz = az - _prevAcc![2];
      final jerk = math.sqrt(jx * jx + jy * jy + jz * jz);

      final wMag = math.sqrt(gx * gx + gy * gy + gz * gz);
      _prevAcc = [ax, ay, az];

      _imuBuf.add(ImuSample(
        t: tI,
        ax: ax,
        ay: ay,
        az: az,
        gx: gx,
        gy: gy,
        gz: gz,
        aMag: aMag,
        jerk: jerk,
        wMag: wMag,
      ));
      if (_imuBuf.length > 400) _imuBuf.removeFirst();

      if (aMag > maxA) maxA = aMag;
      if (jerk > maxJ) maxJ = jerk;
      if (wMag > maxG) maxG = wMag;

      if ((jerk >= 0.22 || wMag >= 95.0) && (tI - _lastCandT >= 0.16)) {
        _pendingCands.add(tI);
        _lastCandT = tI;
      }
    }

    live = LiveImuSnapshot(
      imuOk: true,
      aDyn: double.parse(maxA.toStringAsFixed(2)),
      jerk: double.parse(maxJ.toStringAsFixed(2)),
      gyro: double.parse(maxG.toStringAsFixed(1)),
      rateHz: pkt.rateHz,
    );

    return _evaluateReady(tEnd);
  }

  bool _isWalking(double tEvt) {
    final a = <double>[];
    for (final r in _imuBuf) {
      if (r.t >= tEvt - 3.0 && r.t <= tEvt) a.add(r.aMag);
    }
    if (a.length < 200) return false;
    var mean = 0.0;
    for (final x in a) {
      mean += x;
    }
    mean /= a.length;
    var variance = 0.0;
    for (var i = 0; i < a.length; i++) {
      a[i] -= mean;
      variance += a[i] * a[i];
    }
    final std = math.sqrt(variance / a.length);
    if (std < 0.04 || variance < 1e-9) return false;

    const lo = 35; // 0.35 s
    const hi = 70; // 0.70 s
    var maxAc = -1.0;
    for (var lag = lo; lag <= hi && lag < a.length; lag++) {
      var dot = 0.0;
      for (var i = 0; i < a.length - lag; i++) {
        dot += a[i] * a[i + lag];
      }
      final ac = dot / variance;
      if (ac > maxAc) maxAc = ac;
    }
    return maxAc >= 0.45;
  }

  bool _isRhythmic(double tEvt) {
    final ts = [..._recentHits, tEvt];
    if (ts.length < 5) return false;
    final tail = ts.sublist(ts.length - 5);
    final gaps = <double>[];
    for (var i = 1; i < tail.length; i++) {
      gaps.add(tail[i] - tail[i - 1]);
    }
    final mean = gaps.reduce((a, b) => a + b) / gaps.length;
    if (mean >= 1.0 || mean < 1e-6) return false;
    var v = 0.0;
    for (final g in gaps) {
      v += (g - mean) * (g - mean);
    }
    final std = math.sqrt(v / gaps.length);
    return (std / mean) < 0.15;
  }

  Map<String, double>? _imuWindowFeatures(double tEvt) {
    final arr = <ImuSample>[];
    final pre = <double>[];
    for (final r in _imuBuf) {
      if (r.t >= tEvt - 0.08 && r.t <= tEvt + 0.14) {
        arr.add(r);
      } else if (r.t >= tEvt - 0.30 && r.t < tEvt - 0.08) {
        pre.add(r.aMag);
      }
    }
    if (arr.length < 5) return null;

    var peakA = 0.0;
    var sumA = 0.0;
    var peakJ = 0.0;
    var peakG = 0.0;
    var sumG = 0.0;
    for (final r in arr) {
      if (r.aMag > peakA) peakA = r.aMag;
      sumA += r.aMag;
      if (r.jerk > peakJ) peakJ = r.jerk;
      if (r.wMag > peakG) peakG = r.wMag;
      sumG += r.wMag;
    }
    final meanA = sumA / arr.length + 1e-4;
    final rotAngle = sumG * kImuDt;
    final sharpness = peakA / meanA;
    var preQuiet = 0.0;
    if (pre.isNotEmpty) {
      pre.sort();
      preQuiet = pre[pre.length ~/ 2];
    }
    return {
      'peak_a_dyn': peakA,
      'peak_jerk': peakJ,
      'peak_gyro': peakG,
      'rot_angle': rotAngle,
      'sharpness': sharpness,
      'pre_quiet_a': preQuiet,
    };
  }

  Map<String, dynamic> _audioFeatures(Int16List seg) {
    if (seg.length < 640) {
      return {
        'peak': 0.0,
        'rms': 0.0,
        'snr': 0.0,
        'crest': 0.0,
        'decay': 1.0,
        'hf_ratio': 0.0,
        'spec': List<double>.filled(8, 0.0),
      };
    }
    final n = seg.length;
    final x = Float32List(n);
    var mean = 0.0;
    for (var i = 0; i < n; i++) {
      x[i] = seg[i] / 32768.0;
      mean += x[i];
    }
    mean /= n;
    for (var i = 0; i < n; i++) {
      x[i] -= mean;
    }

    const hop = 80;
    const win = 160;
    final nFrames = math.max(1, (n - win) ~/ hop + 1);
    final rmsArr = List<double>.filled(nFrames, 0.0);
    var pkI = 0;
    var pkRms = 0.0;
    for (var i = 0; i < nFrames; i++) {
      var s = 0.0;
      final base = i * hop;
      for (var k = 0; k < win && base + k < n; k++) {
        final v = x[base + k];
        s += v * v;
      }
      final r = math.sqrt(s / win);
      rmsArr[i] = r;
      if (r > pkRms) {
        pkRms = r;
        pkI = i;
      }
    }

    final pkPos = pkI * hop + win ~/ 2;
    final a0 = math.max(0, pkPos - 120);
    final a1 = math.min(n, pkPos + 120);
    var peak = 0.0;
    for (var i = a0; i < a1; i++) {
      final a = x[i].abs();
      if (a > peak) peak = a;
    }

    final preSlice = pkI >= 5
        ? (rmsArr.sublist(0, pkI - 2)..sort())
        : (List<double>.from(rmsArr)..sort());
    final baseRms = preSlice[preSlice.length ~/ 2];
    final snr = pkRms / math.max(baseRms, 0.0025);
    final crest = peak / math.max(pkRms, 1e-6);

    final p0 = math.min(nFrames - 1, pkI + 6);
    final p1 = math.min(nFrames, pkI + 13);
    var decay = 1.0;
    if (p1 > p0) {
      var sumPost = 0.0;
      for (var i = p0; i < p1; i++) {
        sumPost += rmsArr[i];
      }
      decay = (sumPost / (p1 - p0)) / math.max(pkRms, 1e-6);
    }

    // Lightweight 8-band energy estimate via Goertzel / DFT on 256-sample Hann slice
    final s0 = math.max(0, pkPos - 64);
    const fftN = 256;
    final clip = Float32List(fftN);
    for (var i = 0; i < fftN; i++) {
      final idx = s0 + i;
      final sample = idx < n ? x[idx] : 0.0;
      final hann = 0.5 * (1.0 - math.cos(2.0 * math.pi * i / (fftN - 1)));
      clip[i] = sample * hann;
    }
    const edges = [0.0, 400.0, 800.0, 1500.0, 2500.0, 4000.0, 5500.0, 7000.0, 8000.0];
    final bands = List<double>.filled(8, 0.0);
    // Compute magnitude squared for frequency bins k = 1..127 (62.5 Hz per bin)
    for (var k = 1; k < fftN ~/ 2; k++) {
      final freq = k * (kAudioRate / fftN);
      final w = 2.0 * math.pi * k / fftN;
      final coeff = 2.0 * math.cos(w);
      var q1 = 0.0;
      var q2 = 0.0;
      for (var i = 0; i < fftN; i++) {
        final q0 = coeff * q1 - q2 + clip[i];
        q2 = q1;
        q1 = q0;
      }
      final mag2 = q1 * q1 + q2 * q2 - q1 * q2 * coeff;
      for (var b = 0; b < 8; b++) {
        if (freq >= edges[b] && freq < edges[b + 1]) {
          bands[b] += math.max(0.0, mag2);
          break;
        }
      }
    }
    final tot = bands.reduce((a, b) => a + b) + 1e-12;
    final hfRatio = (bands[3] + bands[4] + bands[5] + bands[6]) / tot;
    final logSpec = bands.map((v) => math.log(1.0 + v / tot * 100.0)).toList();
    final nrm = math.sqrt(logSpec.fold<double>(0.0, (s, v) => s + v * v));
    if (nrm > 1e-6) {
      for (var b = 0; b < 8; b++) {
        logSpec[b] /= nrm;
      }
    }
    return {
      'peak': peak,
      'rms': pkRms,
      'snr': snr,
      'crest': crest,
      'decay': decay,
      'hf_ratio': hfRatio,
      'spec': logSpec,
    };
  }

  List<double> _featureVector(
      Map<String, double> imuF, Map<String, dynamic> audF) {
    final spec = audF['spec'] as List<double>;
    return [
      imuF['peak_a_dyn']!,
      imuF['peak_jerk']!,
      imuF['peak_gyro']! / 100.0,
      imuF['rot_angle']! / 90.0,
      imuF['sharpness']!,
      imuF['pre_quiet_a']!,
      math.min((audF['snr'] as double), 15.0) / 5.0,
      math.min((audF['crest'] as double), 8.0) / 4.0,
      math.min((audF['decay'] as double), 2.0),
      audF['hf_ratio'] as double,
      spec[2] + spec[3],
      spec[4] + spec[5],
      spec[6] + spec[7],
      math.min((audF['peak'] as double), 1.0),
    ];
  }

  (String?, double) _classify(
    Map<String, double> imuF,
    Map<String, dynamic> audF,
    List<double> vec,
  ) {
    if (imuF['peak_a_dyn']! > 6.5) return (null, 0.0);

    final isSpin = imuF['peak_gyro']! >= 200.0 && imuF['rot_angle']! >= 90.0;
    final hasCrispAudio = (audF['snr'] as double) >= 2.2 &&
        (audF['peak'] as double) >= 0.035 &&
        (audF['decay'] as double) <= 0.68 &&
        (audF['hf_ratio'] as double) >= 0.16;

    if (model.active) {
      final res = model.score(vec);
      if (res != null) {
        if (!res.$1) return (null, res.$2);
        final kind = isSpin ? 'spin' : (hasCrispAudio ? 'slide' : 'slide_quiet');
        return (kind, res.$2);
      }
    }

    if (isSpin && imuF['pre_quiet_a']! < 0.25) {
      return (
        'spin',
        double.parse(
            math.min(0.98, 0.65 + imuF['rot_angle']! / 250.0).toStringAsFixed(3)),
      );
    }

    if (imuF['peak_jerk']! >= 0.32 &&
        imuF['sharpness']! >= 1.75 &&
        hasCrispAudio) {
      final conf = math.min(
        0.99,
        0.65 +
            0.15 * math.min(imuF['peak_jerk']!, 1.5) +
            0.05 * math.min(audF['snr'] as double, 4.0),
      );
      return ('slide', double.parse(conf.toStringAsFixed(3)));
    }

    if (imuF['peak_jerk']! >= 0.55 &&
        imuF['peak_a_dyn']! >= 0.42 &&
        imuF['sharpness']! >= 2.20 &&
        imuF['pre_quiet_a']! < 0.35) {
      final conf = math.min(0.92, 0.58 + 0.20 * math.min(imuF['peak_jerk']!, 1.5));
      return ('slide_quiet', double.parse(conf.toStringAsFixed(3)));
    }

    return (null, 0.0);
  }

  List<SlideHit> _evaluateReady(double now) {
    final hits = <SlideHit>[];
    while (_pendingCands.isNotEmpty &&
        (now - _pendingCands.first) >= kPostWaitSec) {
      final tEvt = _pendingCands.removeFirst();
      final imuF = _imuWindowFeatures(tEvt);
      if (imuF == null) continue;
      final seg = _sliceAudioAround(tEvt, halfWin: 0.12);
      final audF = _audioFeatures(seg);
      final vec = _featureVector(imuF, audF);

      if (_calibLabel != null && now <= _calibUntil) {
        if (imuF['peak_jerk']! >= 0.24 || imuF['peak_gyro']! >= 100.0) {
          if (tEvt - _lastHitT >= kRearmSec) {
            _calibVecs.add(vec);
            _lastHitT = tEvt;
          }
        }
        continue;
      }

      final (kind, conf) = _classify(imuF, audF, vec);
      if (kind == null) continue;
      if (_isWalking(tEvt)) continue;
      if (_isRhythmic(tEvt)) {
        _recentHits.add(tEvt);
        if (_recentHits.length > 8) _recentHits.removeFirst();
        continue;
      }
      if (tEvt - _lastHitT >= kRearmSec) {
        _recentHits.add(tEvt);
        if (_recentHits.length > 8) _recentHits.removeFirst();
        _lastHitT = tEvt;
        hits.add(SlideHit(
          kind: kind,
          conf: conf,
          jerk: double.parse(imuF['peak_jerk']!.toStringAsFixed(2)),
          gyro: double.parse(imuF['peak_gyro']!.toStringAsFixed(1)),
          snr: double.parse((audF['snr'] as double).toStringAsFixed(2)),
        ));
      }
    }
    return hits;
  }
}
