// The one place that still needs Flutter's old Material library and the bridge to it.
// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart' as legacy;
import 'package:material_ui/material_ui.dart';

/// Gives packages that still use `package:flutter/material.dart` (app_engine and re_editor) the
/// app's theme. Their widgets look up the old library's theme, so without this they would get
/// Flutter's default light one.
///
/// [MaterialUiCompatibilityBridge] carries over only the colours, text styles and localizations,
/// so the card and dialog styles that app_engine's screens use are added here. Remove this once
/// those packages use material_ui.
class LegacyMaterialTheme extends StatelessWidget {
  const LegacyMaterialTheme({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final card = theme.cardTheme;
    final dialog = theme.dialogTheme;

    return MaterialUiCompatibilityBridge(
      child: Builder(
        builder: (context) => legacy.Theme(
          data: legacy.Theme.of(context).copyWith(
            disabledColor: theme.disabledColor,
            cardTheme: legacy.CardThemeData(color: card.color, elevation: card.elevation, shape: card.shape),
            dialogTheme: legacy.DialogThemeData(
              backgroundColor: dialog.backgroundColor,
              surfaceTintColor: dialog.surfaceTintColor,
              barrierColor: dialog.barrierColor,
              shape: dialog.shape,
              titleTextStyle: dialog.titleTextStyle,
              contentTextStyle: dialog.contentTextStyle,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Runtime sliders need an ink surface from the same library as the renderer.
Widget legacyMaterialSurface(Widget child) => legacy.Material(type: legacy.MaterialType.transparency, child: child);
