import 'package:deskconn_mobile_app/theme/overlay.dart';
import 'package:deskconn_mobile_app/theme/system_ui.dart';
import 'package:deskconn_mobile_app/widgets/desktop_nav_bar.dart';
import 'package:deskconn_mobile_app/widgets/machine_grid.dart';
import 'package:material_ui/material_ui.dart';

class RestoringMachinesScreen extends StatelessWidget {
  const RestoringMachinesScreen({super.key, required this.machines, required this.connecting});

  final List<Map<String, dynamic>> machines;
  final bool connecting;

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
          body: MachineGrid(preview: machines, previewConnecting: connecting, overlay: true),
        ),
      ],
    );
  }
}
