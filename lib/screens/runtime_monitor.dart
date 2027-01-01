import 'dart:ffi';
import 'dart:io';

import 'package:deskconn_mobile_app/core/runtime/meshine.dart';
import 'package:deskconn_mobile_app/core/runtime/resource_monitor.dart';
import 'package:meshine_runtime/runtime_session.dart';
import 'package:app_engine/runtime_tree.dart';
import 'package:material_ui/material_ui.dart';

import '../core/constants.dart';

class RuntimeMonitor extends StatefulWidget {
  const RuntimeMonitor({super.key, required this.call, required this.read, required this.allowReconnect});

  final VoidCallback allowReconnect;
  final Future<Object?> Function(String, List<String>) call;
  final Future<Object?> Function(String, Map<String, dynamic>) read;

  @override
  State<RuntimeMonitor> createState() => _RuntimeMonitorState();
}

class _RuntimeMonitorState extends State<RuntimeMonitor> {
  RuntimeSession? _session;
  VoidCallback? _stop;
  Map<String, dynamic>? _tree;
  bool _failed = false;
  bool _unavailable = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _close() {
    _stop?.call();
    _stop = null;
    _session?.dispose();
    _session = null;
  }

  @override
  void dispose() {
    _close();
    super.dispose();
  }

  void _fail() {
    if (!mounted) return;
    _close();
    setState(() => _failed = true);
  }

  void _send(Map<String, dynamic> command) {
    try {
      final response = _session!.send(command);
      setState(() {
        if (command['op'] == 'snapshot') _unavailable = command['values']['online'] != true;
        _tree = response['tree'];
      });
    } catch (_) {
      _fail();
    }
  }

  Future<void> _load() async {
    setState(() {
      _failed = false;
      _unavailable = false;
      _tree = null;
    });
    try {
      const path = String.fromEnvironment('MESHINE_RUNTIME_LIBRARY', defaultValue: 'libmeshine_runtime.so');
      final session = RuntimeSession(Platform.isIOS ? DynamicLibrary.process() : DynamicLibrary.open(path));
      _session = session;
      await loadMeshineApp(
        session: session,
        id: 'runtime-system',
        grants: {'system': resourceMonitorGrant()},
        call: (procedure, args) => widget.call(procedure, args).timeout(DeskconnConfig.callTimeout),
      );
      if (!mounted) return;
      _stop = subscribeResourceMonitor(
        (procedure, args) => widget.read(procedure, args).timeout(DeskconnConfig.callTimeout),
        _send,
      );
    } catch (_) {
      _fail();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Center(
        child: FilledButton(
          onPressed: () {
            widget.allowReconnect();
            _load();
          },
          child: const Text('Retry loading Resource Monitor'),
        ),
      );
    }
    if (_unavailable) return const Center(child: Text('Resource Monitor unavailable'));
    if (_tree == null) return const Center(child: CircularProgressIndicator());
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: RuntimeTree(tree: _tree!, onCommand: _send),
    );
  }
}
