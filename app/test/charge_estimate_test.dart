import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/ble/charge_estimate.dart';

void main() {
  final t0 = DateTime(2026, 12, 16, 9);

  test('20 minutes of charging adds about 15%, not 30%', () {
    final c = ChargeEstimator();
    c.onPower(usb: true, charging: true, shown: 40, raw: 52, now: t0);
    // 电压读数已经被充电抬高到 70%，但估算只涨 ~15%
    final shown = c.display(raw: 70, shown: 40, now: t0.add(const Duration(minutes: 20)));
    expect(shown, inInclusiveRange(54, 56));
  });

  test('never above the voltage reading, never below the start, 99% until the chip says full', () {
    final c = ChargeEstimator();
    c.onPower(usb: true, charging: true, shown: 60, raw: 70, now: t0);
    expect(c.display(raw: 62, shown: 60, now: t0.add(const Duration(minutes: 10))), 62);
    expect(c.display(raw: 55, shown: 60, now: t0.add(const Duration(minutes: 10))), 60);
    expect(c.display(raw: 100, shown: 98, now: t0.add(const Duration(hours: 5))), 99);
    c.onPower(usb: true, charging: false, shown: 99, raw: 100, now: t0.add(const Duration(hours: 5)));
    expect(c.display(raw: 100, shown: 99, now: t0.add(const Duration(hours: 5))), 100);
  });

  test('slows down past 80%', () {
    final c = ChargeEstimator();
    c.onPower(usb: true, charging: true, shown: 80, raw: 90, now: t0);
    final after20 = c.display(raw: 100, shown: 80, now: t0.add(const Duration(minutes: 20)))!;
    expect(after20 - 80, lessThan(10));
  });

  test('holds the shown value for a few minutes after unplugging', () {
    final c = ChargeEstimator();
    c.onPower(usb: true, charging: true, shown: 50, raw: 60, now: t0);
    c.onPower(usb: false, charging: false, shown: 70, raw: 80, now: t0.add(const Duration(minutes: 30)));
    expect(c.display(raw: 64, shown: 70, now: t0.add(const Duration(minutes: 32))), 70);
    expect(c.display(raw: 64, shown: 70, now: t0.add(const Duration(minutes: 40))), isNull);
  });

  test('restores the start point after an app restart', () {
    final a = ChargeEstimator();
    a.onPower(usb: true, charging: true, shown: 30, raw: 42, now: t0);
    final b = ChargeEstimator()..restore(a.toJson(), t0.add(const Duration(minutes: 40)));
    b.onPower(usb: true, charging: true, shown: null, raw: 75, now: t0.add(const Duration(minutes: 40)));
    expect(b.display(raw: 75, shown: null, now: t0.add(const Duration(minutes: 40))), 60);
  });
}
