import 'dart:math' as math;

/// 充电时的电量估算。
///
/// 固件的电量是按电池电压查表算的；充电时充电电流把电压抬高，查出来的百分比会虚高
/// （20 分钟能「涨」30%）。充电芯片 BQ25101 是恒流 100mA 充，所以充电时改成
/// 「插上时的电量 + 时间 × 电流 ÷ 容量」来估，过了 80% 进入恒压阶段，速度放慢；
/// 芯片报「充满」才显示 100%。拔掉后电压要回落一阵，先稳住几分钟再用电压。
class ChargeEstimator {
  ChargeEstimator({
    this.capacityMah = 200,
    this.chargeMa = 100,
    this.efficiency = 0.9,
    this.settle = const Duration(minutes: 5),
  });

  final int capacityMah;
  final int chargeMa;
  final double efficiency;
  final Duration settle;

  int? startPct;
  DateTime? startAt;
  DateTime? unpluggedAt;
  bool usb = false;
  bool charging = false;

  /// 恒流阶段每分钟涨多少（%）：100mA × 0.9 ÷ 200mAh ≈ 0.75%/分钟
  double get _ccPerMin => chargeMa * efficiency / capacityMah * 100 / 60;
  static const _cvFrom = 80;
  static const _cvSlowdown = 0.45;

  /// 固件报来的充电状态。[shown] 是当前显示的电量，[raw] 是电压查表的电量。
  void onPower({
    required bool usb,
    required bool charging,
    required int? shown,
    required int? raw,
    required DateTime now,
  }) {
    if (charging && !this.charging && startPct == null) {
      // 刚开始充（重启后恢复的记录除外）：从插上前显示的电量起算；没有的话用电压读数减掉充电抬高的那一截
      startPct = shown ?? (raw == null ? null : math.max(0, raw - 10));
      startAt = now;
    }
    if (this.usb && !usb) unpluggedAt = now;
    if (usb) unpluggedAt = null;
    if (!charging) {
      startPct = null;
      startAt = null;
    }
    this.usb = usb;
    this.charging = charging;
  }

  /// 要显示的电量；返回 null 表示不用估算，照电压读数走。
  int? display({required int raw, required int? shown, required DateTime now}) {
    if (charging) {
      startPct ??= math.max(0, raw - 10);
      startAt ??= now;
      final est = estimate(now);
      // 电压读数在充电时只会偏高，用它兜个上限；没充满之前最多 99%
      return math.max(startPct!, math.min(math.min(est, raw), 99));
    }
    if (usb) return 100; // 插着线但芯片说不在充 = 充满了
    final off = unpluggedAt;
    if (off != null && now.difference(off) < settle && shown != null) return shown;
    return null;
  }

  int estimate(DateTime now) {
    final start = startPct!.toDouble();
    var minutes = now.difference(startAt!).inSeconds / 60.0;
    if (minutes < 0) minutes = 0;
    var p = start;
    if (p < _cvFrom) {
      final toCv = (_cvFrom - p) / _ccPerMin;
      if (minutes <= toCv) return (p + minutes * _ccPerMin).floor();
      minutes -= toCv;
      p = _cvFrom.toDouble();
    }
    return (p + minutes * _ccPerMin * _cvSlowdown).floor();
  }

  Map<String, Object?> toJson() => {
        'startPct': startPct,
        'startAt': startAt?.millisecondsSinceEpoch,
      };

  /// app 重启（比如装新版）时接着算，不从头来。超过 8 小时的旧记录不要。
  void restore(Map<String, Object?> j, DateTime now) {
    final pct = j['startPct'] as int?;
    final at = j['startAt'] as int?;
    if (pct == null || at == null) return;
    final t = DateTime.fromMillisecondsSinceEpoch(at);
    if (now.difference(t) > const Duration(hours: 8) || t.isAfter(now)) return;
    startPct = pct;
    startAt = t;
  }
}
