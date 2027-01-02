import 'dart:ffi';
import 'dart:io';

import 'package:app_engine/runtime_tree.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshine_runtime/property_app.dart';
import 'package:meshine_runtime/runtime_session.dart';

import '../core/app_foreground.dart';
import '../core/errors/deskconn_error_mapper.dart';

class RuntimeApp extends StatefulWidget {
  const RuntimeApp({
    super.key,
    required this.realm,
    required this.appId,
    required this.connect,
    required this.allowReconnect,
  });

  final String realm;
  final String appId;

  /// Called each time the app opens, so a retry uses the current connection.
  final PropertyHost Function() connect;

  /// Called when the user retries, so it can undo their own disconnect.
  final VoidCallback allowReconnect;

  @override
  State<RuntimeApp> createState() => _RuntimeAppState();
}

class _RuntimeAppState extends State<RuntimeApp> {
  final _foreground = AppForeground.instance.isForeground;
  PropertyApp? _app;
  PropertyAppState _state = const PropertyLoading();

  @override
  void initState() {
    super.initState();
    _foreground.addListener(_onForegroundChanged);
    if (_foreground.value) _open();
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
      PropertyFailed(:final error) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Text(
              DeskconnErrorMapper.messageFor(error ?? '', fallback: 'This app is unavailable.'),
              textAlign: TextAlign.center,
            ),
            FilledButton(
              onPressed: () {
                widget.allowReconnect();
                _open();
              },
              child: const Text('Retry'),
            ),
          ],
        ),
      ),
      PropertyOutdated() => const Center(child: Text('This app needs updating.')),
      PropertyConsent(:final permission, :final allow) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text('Allow ${widget.appId} to $permission on ${widget.realm} while this screen is open?'),
            FilledButton(onPressed: allow, child: const Text('Allow once')),
          ],
        ),
      ),
      PropertyReady(:final tree, :final send) => SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: RuntimeTree(tree: tree, onCommand: send),
      ),
    };
  }
}
