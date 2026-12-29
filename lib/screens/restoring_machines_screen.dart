import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:deskconn_mobile_app/theme/overlay.dart';
import 'package:deskconn_mobile_app/theme/spacing.dart';
import 'package:deskconn_mobile_app/theme/system_ui.dart';
import 'package:deskconn_mobile_app/widgets/desktop_nav_bar.dart';
import 'package:deskconn_mobile_app/widgets/machine_grid.dart';
import 'package:flutter/material.dart';

class RestoringMachinesScreen extends StatelessWidget {
  const RestoringMachinesScreen({super.key, required this.machines, required this.failed, required this.status});

  final List<Map<String, dynamic>> machines;
  final bool failed;
  final Widget status;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        const Positioned.fill(child: DefaultWallpaper()),
        Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            title: const Text('Machines'),
            backgroundColor: Colors.transparent,
            foregroundColor: DeskconnOverlay.foreground,
            surfaceTintColor: Colors.transparent,
            scrolledUnderElevation: 0,
            systemOverlayStyle: DeskconnSystemUi.darkScreen,
          ),
          body: LayoutBuilder(
            builder: (context, constraints) => Column(
              children: [
                Expanded(
                  child: MachineGrid(preview: machines, previewConnecting: !failed, overlay: true),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: constraints.maxHeight * 0.7),
                  child: Theme(
                    data: DeskconnTheme.dark(),
                    child: Material(
                      color: DeskconnOverlay.surface,
                      child: SafeArea(
                        top: false,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(vertical: DeskconnSpacing.md),
                          child: SizedBox(width: double.infinity, child: status),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
