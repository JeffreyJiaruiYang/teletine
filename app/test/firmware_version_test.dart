import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/ble/pendant_controller.dart';

void main() {
  test('firmware version compares by number, suffix ignored', () {
    expect(firmwareUpToDate('2.0.13-tb2-20k-imu0-pwr'), isTrue);
    expect(firmwareUpToDate('2.0.14-whatever'), isTrue);
    expect(firmwareUpToDate('2.1.0'), isTrue);
    expect(firmwareUpToDate('2.0.12-tb2-20k-imu0'), isFalse);
    expect(firmwareUpToDate('2.0.11-tb2-led6'), isFalse);
    expect(firmwareUpToDate('garbage'), isFalse);
  });
}
