import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/models/app_models.dart';

RingItem task(int id, {String? when, bool done = false}) => RingItem(
      id: id,
      kind: 'task',
      text: 't$id',
      time: '2026-12-16 10:00',
      when: when,
      done: done,
    );

void main() {
  test('没有手动顺序时按时间排，完成的在后面', () {
    final r = sortTasks([
      task(1, when: '2026-12-20'),
      task(2, done: true),
      task(3, when: '2026-12-18'),
    ], const []);
    expect(r.map((t) => t.id), [3, 1, 2]);
  });

  test('拖动排出的顺序优先，新加的任务排最上面', () {
    final r = sortTasks([
      task(1, when: '2026-12-18'),
      task(2, when: '2026-12-19'),
      task(3),
      task(4, done: true),
    ], const [2, 1]);
    expect(r.map((t) => t.id), [3, 2, 1, 4]);
  });
}
