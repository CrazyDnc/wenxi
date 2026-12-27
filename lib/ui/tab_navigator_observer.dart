import 'package:flutter/material.dart';

/// Reports how many routes are pushed above the root inside an embedded tab
/// navigator, so the shell can hide its own app bar while a tab-internal page
/// (cloud browser, download folder, …) provides its own title bar, and forward
/// system back into the tab instead of leaving it.
class TabNavigatorObserver extends NavigatorObserver {
  TabNavigatorObserver(this.onDepthChanged);
  final ValueChanged<int> onDepthChanged;
  int _depth = 0;
  // Builders of routes the user backed out of, newest last, so a forward
  // gesture can rebuild them. A fresh push clears the forward history.
  final List<WidgetBuilder> _forward = [];

  bool get canGoForward => _forward.isNotEmpty;

  WidgetBuilder? takeForward() =>
      _forward.isEmpty ? null : _forward.removeLast();

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) {
      _depth++;
      _forward.clear();
      onDepthChanged(_depth);
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_depth > 0) {
      _depth--;
      if (route is MaterialPageRoute) {
        _forward.add(route.builder);
        if (_forward.length > 20) _forward.removeAt(0);
      }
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
