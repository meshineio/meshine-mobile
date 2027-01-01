import 'dart:ffi';
import 'dart:io';

import 'package:app_engine/runtime_tree.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshine_runtime/property_app.dart';
import 'package:meshine_runtime/runtime_session.dart';

import '../core/app_foreground.dart';
import '../theme/legacy_material_theme.dart';

class RuntimeProperties extends StatefulWidget {
  const RuntimeProperties({super.key, required this.realm, required this.appId, required this.connect});

  final String realm;
  final String appId;

  /// Called each time the app opens, so a retry uses the current connection.
  final PropertyHost Function() connect;

  @override
  State<RuntimeProperties> createState() => _RuntimePropertiesState();
}

class _RuntimePropertiesState extends State<RuntimeProperties> {
  final _foreground = AppForeground.instance.isForeground;
  PropertyApp? _app;
  PropertyAppState _state = const PropertyLoading();

  @override
  void initState() {
    super.initState();
    _foreground.addListener(_onForegroundChanged);
    _open();
  }

  @override
  void dispose() {
    _foreground.removeListener(_onForegroundChanged);
    _app?.close();
    super.dispose();
  }

  /// Ends access here because Flutter may not rebuild until the app is back on screen.
  void _onForegroundChanged() {
    _app?.close();
    setState(() => _state = const PropertyLoading());
    if (_foreground.value) _open();
  }

  void _open() {
    const path = String.fromEnvironment('MESHINE_RUNTIME_LIBRARY', defaultValue: 'libmeshine_runtime.so');
    _app = PropertyApp(
      id: widget.appId,
      open: () => RuntimeSession(Platform.isIOS ? DynamicLibrary.process() : DynamicLibrary.open(path)),
      host: widget.connect(),
      onState: (state) => setState(() => _state = state),
    );
  }

  @override
  Widget build(BuildContext context) {
    return switch (_state) {
      PropertyLoading() => const Center(child: CircularProgressIndicator()),
      PropertyFailed() => Center(
        child: FilledButton(onPressed: _open, child: const Text('Control unavailable. Retry')),
      ),
      PropertyConsent(:final capability, :final allow) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text('Allow ${widget.appId} to read and change $capability on ${widget.realm} while this screen is open?'),
            FilledButton(onPressed: allow, child: const Text('Allow once')),
          ],
        ),
      ),
      PropertyReady(:final tree, :final send) => SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: legacyMaterialSurface(RuntimeTree(tree: tree, onCommand: send)),
      ),
    };
  }
}
