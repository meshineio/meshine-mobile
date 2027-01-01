import 'package:material_ui/material_ui.dart';

enum DeskconnDestination {
  machines(Icons.desktop_windows_outlined, 'Machines'),
  apps(Icons.grid_view_rounded, 'Apps'),
  more(Icons.more_horiz, 'More'),
  account(Icons.person_outline, 'Account');

  const DeskconnDestination(this.icon, this.label);

  final IconData icon;
  final String label;
}
