import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/ble/battery_curve.dart';

void main() {
  test('满电和见底都封顶', () {
    expect(percentFromMv(4200), 100);
    expect(percentFromMv(4160), 100);
    expect(percentFromMv(3300), 0);
  });

  test('旧表的 100%（4074mV）在新曲线上约 90%', () {
    final p = percentFromMv(4074);
    expect(p, inInclusiveRange(89, 92));
  });

  test('曲线单调：电压越低电量越少', () {
    var last = 101;
    for (var mv = 4200; mv >= 3300; mv -= 5) {
      final p = percentFromMv(mv);
      expect(p, lessThanOrEqualTo(last));
      last = p;
    }
  });

  test('中位数平滑挡住蓝牙发射时的单次掉压', () {
    final s = MvSmoother();
    for (final mv in [3870, 3868, 3871]) {
      s.add(mv);
    }
    expect(s.add(3790), greaterThan(3860));
    expect(s.add(3869), 3869);
  });
}
