// Looks up widgets of the old Material library, which app_engine still uses.
// ignore_for_file: deprecated_member_use

import 'package:app_engine/app_engine.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:deskconn_mobile_app/theme/legacy_material_theme.dart';
import 'package:flutter/material.dart' as legacy;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final theme in [DeskconnTheme.light(), DeskconnTheme.dark()]) {
    testWidgets("${theme.brightness.name}: a manifest app's blocks and dialogs use the app's theme", (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          builder: (context, child) => LegacyMaterialTheme(child: child!),
          home: Scaffold(
            body: Center(
              child: SizedBox.square(
                dimension: 200,
                child: ManifestBlockView(
                  block: const {
                    'component': {'type': 'button', 'label': 'Shut down', 'confirm': 'Shut down the desktop?'},
                  },
                  context: const {},
                  caller: (procedure, arg) async => null,
                ),
              ),
            ),
          ),
        ),
      );

      legacy.Material legacySurface(Type type) => tester.widget<legacy.Material>(
        find.descendant(of: find.byType(type), matching: find.byType(legacy.Material)).first,
      );

      final card = legacySurface(legacy.Card);
      expect(card.color, theme.cardTheme.color);
      expect(card.shape, theme.cardTheme.shape);
      expect(card.elevation, theme.cardTheme.elevation);
      final label = tester.widget<Text>(find.text('Shut down'));
      expect(label.style!.color, theme.textTheme.titleSmall!.color);

      await tester.tap(find.text('Shut down'));
      await tester.pumpAndSettle();
      expect(find.text('Shut down the desktop?'), findsOneWidget);
      final dialog = legacySurface(legacy.AlertDialog);
      expect(dialog.color, theme.dialogTheme.backgroundColor);
      expect(dialog.shape, theme.dialogTheme.shape);
      expect(tester.widget<ModalBarrier>(find.byType(ModalBarrier).last).color, theme.dialogTheme.barrierColor);
    });
  }
}
