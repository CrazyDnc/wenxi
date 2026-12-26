import '../core/natural_name.dart';

/// User-facing list ordering shared by the transfer lists and the files tab.
///
/// The default keeps each manager's status grouping; other fields sort within
/// the existing groups so running tasks stay on top. Persisted as the compact
/// `field:asc|desc` string (or `default`) in the state store.
class ListSort {
  const ListSort(this.field, this.ascending);

  /// One of `default`, `time`, `name`, `size`.
  final String field;
  final bool ascending;

  static const standard = ListSort('default', false);
  static const _fields = {'time', 'name', 'size'};

  bool get isDefault => field == 'default';

  String get value =>
      isDefault ? 'default' : '$field:${ascending ? 'asc' : 'desc'}';

  static ListSort parse(Object? json) {
    final text = json is String ? json : '';
    if (text.isEmpty || text == 'default') return standard;
    final parts = text.split(':');
    if (parts.length != 2 ||
        !_fields.contains(parts[0]) ||
        (parts[1] != 'asc' && parts[1] != 'desc')) {
      return standard;
    }
    return ListSort(parts[0], parts[1] == 'asc');
  }

  static const options = [
    standard,
    ListSort('time', false),
    ListSort('time', true),
    ListSort('name', true),
    ListSort('name', false),
    ListSort('size', false),
    ListSort('size', true),
  ];

  String get label => switch (field) {
    'time' => '时间 · ${ascending ? '正序' : '倒序'}',
    'name' => '名称 · ${ascending ? '正序' : '倒序'}',
    'size' => '大小 · ${ascending ? '正序' : '倒序'}',
    _ => '默认 · 状态优先',
  };

  /// Builds a comparator for the selected field, falling back to [fallback]
  /// (usually the manager's creation-time order) when the keys are equal.
  /// Name keys reuse the cloud browser's natural/pinyin ordering and are
  /// cached for the lifetime of one sort.
  int Function(T, T) comparator<T>({
    required int Function(T) time,
    required String Function(T) name,
    required int Function(T) size,
    int Function(T, T)? fallback,
  }) {
    final keys = <T, NaturalName>{};
    NaturalName keyOf(T row) =>
        keys.putIfAbsent(row, () => NaturalName(name(row)));
    return (a, b) {
      final order = switch (field) {
        'time' => time(a).compareTo(time(b)),
        'size' => size(a).compareTo(size(b)),
        'name' => keyOf(a).compareTo(keyOf(b)),
        _ => 0,
      };
      if (order != 0) return ascending ? order : -order;
      return fallback?.call(a, b) ?? 0;
    };
  }
}
