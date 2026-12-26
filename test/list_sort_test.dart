import 'package:flutter_test/flutter_test.dart';
import 'package:asterlink/domain/list_sort.dart';

void main() {
  test('parses persisted values and rejects malformed input', () {
    expect(ListSort.parse(null).isDefault, isTrue);
    expect(ListSort.parse('').isDefault, isTrue);
    expect(ListSort.parse('default').value, 'default');
    expect(ListSort.parse('time:asc').field, 'time');
    expect(ListSort.parse('time:asc').ascending, isTrue);
    expect(ListSort.parse('size:desc').ascending, isFalse);
    expect(ListSort.parse('name:asc').label, '名称 · 正序');
    for (final bad in ['time', 'time:', 'week:asc', 'time:up', 42, <String>[]]) {
      expect(ListSort.parse(bad).isDefault, isTrue, reason: '$bad');
    }
  });

  test('every option round-trips through its persisted value', () {
    for (final option in ListSort.options) {
      expect(ListSort.parse(option.value).value, option.value);
      expect(option.label, isNotEmpty);
    }
    expect(ListSort.options.first.isDefault, isTrue);
  });

  test('comparator sorts by the selected field and direction', () {
    final rows = [
      (name: 'b.txt', time: 2, size: 30),
      (name: 'A.txt', time: 3, size: 10),
      (name: 'c.txt', time: 1, size: 20),
    ];
    List<({String name, int time, int size})> sorted(ListSort sort) => [...rows]
      ..sort(
        sort.comparator(
          time: (r) => r.time,
          name: (r) => r.name,
          size: (r) => r.size,
        ),
      );
    expect(sorted(ListSort.parse('name:asc')).map((r) => r.name), [
      'A.txt',
      'b.txt',
      'c.txt',
    ]);
    expect(sorted(ListSort.parse('name:desc')).map((r) => r.name), [
      'c.txt',
      'b.txt',
      'A.txt',
    ]);
    expect(sorted(ListSort.parse('time:asc')).map((r) => r.time), [1, 2, 3]);
    expect(sorted(ListSort.parse('size:desc')).map((r) => r.size), [30, 20, 10]);
  });

  test('name sort uses natural episode numbers like the cloud browser', () {
    final rows = [
      (name: '旅行回忆 第10集.mp4', time: 1),
      (name: '旅行回忆 第2集.mp4', time: 2),
    ];
    final sorted = [...rows]
      ..sort(
        ListSort.parse('name:asc').comparator(
          time: (r) => r.time,
          name: (r) => r.name,
          size: (_) => 0,
        ),
      );
    expect(sorted.map((r) => r.name), [
      '旅行回忆 第2集.mp4',
      '旅行回忆 第10集.mp4',
    ]);
  });

  test('equal keys fall back to the provided order', () {
    const sort = ListSort('name', true);
    final a = (name: 'same', time: 1);
    final b = (name: 'SAME', time: 2);
    int compare(ListSort sort) => sort
        .comparator<({String name, int time})>(
          time: (r) => r.time,
          name: (r) => r.name,
          size: (_) => 0,
          fallback: (x, y) => y.time.compareTo(x.time),
        )
        .call(a, b);
    expect(compare(sort), greaterThan(0));
    expect(compare(ListSort.standard), greaterThan(0));
  });
}
