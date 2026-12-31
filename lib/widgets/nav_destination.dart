import 'package:flutter/material.dart';

enum DeskconnDestination {
  machines(Icons.desktop_windows_outlined, 'Machines'),
  apps(Icons.grid_view_rounded, 'Apps'),
  more(Icons.more_horiz, 'More'),
  account(Icons.person_outline, 'Account');

  const DeskconnDestination(this.icon, this.label);

  final IconData icon;
  final String label;
}
