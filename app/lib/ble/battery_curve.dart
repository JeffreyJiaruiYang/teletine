import 'dart:io';

/// 按电池电压算电量。
///
/// 固件那张表是给别的电池用的，最高只到 4.074V = 100%，而充电芯片会充到 4.2V，
/// 结果刚充满那一截（约 10%）一直显示 100%，快没电时又掉得飞快。这里换一张单节锂聚合物
/// 电池小电流放电的通用曲线（满电静置约 4.16V）。等有了这颗电池完整放一次电的记录，
/// 再按实测数据替换。
const List<(int mv, int pct)> kLipoCurve = [
  (4160, 100),
  (4110, 95),
  (4070, 90),
  (4030, 85),
  (3990, 80),
  (3950, 75),
  (3920, 70),
  (3890, 65),
  (3860, 60),
  (3840, 55),
  (3820, 50),
  (3800, 45),
  (3790, 40),
  (3770, 35),
  (3760, 30),
  (3740, 25),
  (3720, 20),
  (3700, 15),
  (3680, 10),
  (3620, 5),
  (3400, 0),
];

int percentFromMv(int mv, [List<(int mv, int pct)> curve = kLipoCurve]) {
  if (mv >= curve.first.$1) return curve.first.$2;
  if (mv <= curve.last.$1) return curve.last.$2;
  for (var i = 0; i < curve.length - 1; i++) {
    final (hiMv, hiPct) = curve[i];
    final (loMv, loPct) = curve[i + 1];
    if (mv <= hiMv && mv > loMv) {
      final f = (mv - loMv) / (hiMv - loMv);
      return (loPct + f * (hiPct - loPct)).round();
    }
  }
  return curve.last.$2;
}

/// 电压每 10 秒来一次，蓝牙发射时会往下抖几十 mV：取最近 6 次（约 1 分钟）的中位数。
class MvSmoother {
  final _win = <int>[];

  bool get isEmpty => _win.isEmpty;

  int add(int mv) {
    _win.add(mv);
    if (_win.length > 6) _win.removeAt(0);
    final s = List<int>.from(_win)..sort();
    return s[s.length ~/ 2];
  }

  void clear() => _win.clear();
}

/// 把每次收到的电压追加到 CSV，给之后按这颗电池实测校准曲线用。
/// 文件在 app 的外部目录（Android/data/<包名>/files/battery_mv.csv），超过 3MB 换新文件。
class BatteryCsvLog {
  BatteryCsvLog(this._dir);

  final Future<Directory?> Function() _dir;
  File? _file;
  bool _busy = false;

  Future<void> append({
    required DateTime at,
    required int mv,
    required bool usb,
    required bool charging,
    required int? firmwarePct,
    required int? shownPct,
  }) async {
    if (_busy) return;
    _busy = true;
    try {
      final f = _file ??= await _open();
      if (f == null) return;
      if (await f.exists() && await f.length() > 3 * 1024 * 1024) {
        await f.rename('${f.path}.old');
      }
      final head = await f.exists() ? '' : 'ts_ms,time,mv,usb,charging,fw_pct,shown_pct\n';
      await f.writeAsString(
        '$head${at.millisecondsSinceEpoch},${at.toIso8601String()},$mv,${usb ? 1 : 0},'
        '${charging ? 1 : 0},${firmwarePct ?? ''},${shownPct ?? ''}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  Future<File?> _open() async {
    final d = await _dir();
    if (d == null) return null;
    return File('${d.path}${Platform.pathSeparator}battery_mv.csv');
  }
}
