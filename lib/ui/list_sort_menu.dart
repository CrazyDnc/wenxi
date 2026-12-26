import 'package:flutter/cupertino.dart';

import '../domain/list_sort.dart';
import 'app_popup_menu.dart';

/// Shared sort menu for the download, upload and local file lists. Mirrors the
/// cloud browser's sort menu wording (字段 · 正序/倒序) with an extra default
/// entry that restores the manager's status grouping.
class ListSortMenu extends StatelessWidget {
  const ListSortMenu({
    super.key,
    required this.sort,
    required this.onChanged,
  });

  final ListSort sort;
  final ValueChanged<ListSort> onChanged;

  static IconData _icon(String field) => switch (field) {
    'time' => CupertinoIcons.clock,
    'name' => CupertinoIcons.textformat_abc,
    'size' => CupertinoIcons.doc,
    _ => CupertinoIcons.arrow_up_arrow_down,
  };

  @override
  Widget build(BuildContext context) => AppPopupMenuButton<String>(
    tooltip: '排序',
    icon: CupertinoIcons.sort_down,
    actions: [
      for (final option in ListSort.options)
        AppMenuAction(
          value: option.value,
          label: option.label,
          icon: _icon(option.field),
          selected: sort.value == option.value,
        ),
    ],
    onSelected: (value) => onChanged(ListSort.parse(value)),
  );
}