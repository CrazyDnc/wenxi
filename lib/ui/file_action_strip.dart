import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app_popup_menu.dart';

/// Whether the current UI target normally gets a pointer-driven desktop layout.
///
/// This uses [defaultTargetPlatform] (not `dart:io`) so widget tests and
/// platform previews can exercise both layouts through the standard override.
bool usesDesktopFileActionLayout() =>
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.linux;

/// Whether a compact inline action strip leaves enough room for the file name.
///
/// The threshold is about the complete row, not just the buttons: a row still
/// needs its glyph and a readable two-line title. Callers can therefore keep
/// the existing overflow menu when a phone-sized row would otherwise collapse
/// the file name to a few characters.
bool fileRowActionsFit({
  required double width,
  required int actionCount,
  required double textScale,
}) {
  if (actionCount <= 0) return false;
  final scalePenalty = textScale > 1.3 ? 70.0 : 0.0;
  return width >= 260 + actionCount * 34 + scalePenalty;
}

/// Compact, always-visible buttons for the primary row actions.
class FileActionStrip extends StatelessWidget {
  const FileActionStrip({
    super.key,
    required this.actions,
    required this.onSelected,
    this.keyPrefix,
    this.buttonSize = 32,
    this.iconSize = 18,
  });

  final List<AppMenuAction<String>> actions;
  final ValueChanged<String> onSelected;
  final String? keyPrefix;
  final double buttonSize;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final action in actions)
          IconButton(
            key: keyPrefix == null
                ? null
                : ValueKey('$keyPrefix-${action.value}'),
            tooltip: action.label,
            onPressed: action.enabled ? () => onSelected(action.value) : null,
            icon: Icon(
              action.icon,
              size: iconSize,
              color: action.destructive ? error : null,
            ),
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tightFor(
              width: buttonSize,
              height: buttonSize,
            ),
            style: IconButton.styleFrom(
              minimumSize: Size.square(buttonSize),
              maximumSize: Size.square(buttonSize),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
            ),
          ),
      ],
    );
  }
}
