import 'package:flutter/widgets.dart';

/// Reports how many routes are pushed above the root inside an embedded tab
/// navigator, so the shell can hide its own app bar while a tab-internal page
/// (cloud browser, download folder, …) provides its own title bar, and forward
/// system back into the tab instead of leaving it.
class TabNavigatorObserver extends NavigatorObserver {
  TabNavigatorObserver(this.onDepthChanged);
  final ValueChanged<int> onDepthChanged;
  int _depth = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) {
      _depth++;
      onDepthChanged(_depth);
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_depth > 0) {
      _depth--;
      onDepthChanged(_depth);
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && _depth > 0) {
      _depth--;
      onDepthChanged(_depth);
    }
  }
}
