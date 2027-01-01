import 'package:deskconn_mobile_app/core/background/background_work.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart';

import 'package:deskconn_mobile_app/core/port_forward/port_forward_service.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_background_service.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';

enum PortForwardDirection { local, remote }

enum PortForwardStatus { stopped, starting, active, failed }

class PortForwardRule {
  PortForwardRule({
    required this.id,
    required this.direction,
    required this.localPort,
    required this.remotePort,
    this.temporary = false,
  });

  final String id;
  final PortForwardDirection direction;
  final int localPort;
  final int remotePort;

  /// Opened for a link tapped in a terminal: not saved, and removed once every terminal that
  /// opened it has closed.
  final bool temporary;
  final Set<Object> _owners = {};

  PortForwardStatus status = PortForwardStatus.stopped;
  String? error;
  int connections = 0;

  bool get isRunning => status == PortForwardStatus.starting || status == PortForwardStatus.active;

  Map<String, dynamic> toJson() => {
    'id': id,
    'direction': direction.name,
    'local_port': localPort,
    'remote_port': remotePort,
  };

  static PortForwardRule? fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String?;
    final localPort = (json['local_port'] as num?)?.toInt();
    final remotePort = (json['remote_port'] as num?)?.toInt();
    if (id == null || localPort == null || remotePort == null) return null;
    final direction = PortForwardDirection.values.firstWhere(
      (d) => d.name == json['direction'],
      orElse: () => PortForwardDirection.local,
    );
    return PortForwardRule(id: id, direction: direction, localPort: localPort, remotePort: remotePort);
  }
}

class PortForwardLinkException implements Exception {
  final String message;

  const PortForwardLinkException(this.message);

  @override
  String toString() => message;
}

class PortForwardController extends ChangeNotifier {
  PortForwardController._(this.realm);

  static final Map<String, PortForwardController> _controllers = {};

  factory PortForwardController.forRealm(String realm) {
    return _controllers.putIfAbsent(realm, () => PortForwardController._(realm));
  }

  final String realm;

  final List<PortForwardRule> _rules = [];
  final Map<String, PortForwardSession> _forwards = {};
  final Map<String, PortReverseSession> _reverses = {};

  bool _loaded = false;
  var _nextId = 0;

  List<PortForwardRule> get rules => List.unmodifiable(_rules);

  @override
  void notifyListeners() {
    _syncBackgroundWork();
    super.notifyListeners();
  }

  /// Running forwards need the desktop's connection even while the app is in the background.
  void _syncBackgroundWork() {
    final running = _rules.where((rule) => rule.isRunning).toList();
    final id = 'ports:$realm';
    if (running.isEmpty) {
      BackgroundWork.instance.remove(id);
      return;
    }
    final single = running.length == 1 ? running.single : null;
    BackgroundWork.instance.add(
      BackgroundWorkItem(
        id: id,
        realm: realm,
        kind: BackgroundWorkKind.portForward,
        count: running.length,
        localPort: single?.localPort,
        remotePort: single?.remotePort,
      ),
    );
  }

  String get _prefsKey => 'port_forward_rules_$realm';

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getStringList(_prefsKey) ?? const [];
    for (final entry in stored) {
      try {
        final rule = PortForwardRule.fromJson(jsonDecode(entry) as Map<String, dynamic>);
        if (rule != null) _rules.add(rule);
      } catch (_) {}
    }
    _nextId = _rules.length;
    notifyListeners();
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _prefsKey,
      _rules.where((rule) => !rule.temporary).map((rule) => jsonEncode(rule.toJson())).toList(),
    );
  }

  bool hasRule(PortForwardDirection direction, int localPort, int remotePort) {
    return _rules.any((r) => r.direction == direction && r.localPort == localPort && r.remotePort == remotePort);
  }

  Future<PortForwardRule> add({
    required PortForwardDirection direction,
    required int localPort,
    required int remotePort,
  }) async {
    final rule = PortForwardRule(
      id: 'pf${_nextId++}-${DateTime.now().microsecondsSinceEpoch}',
      direction: direction,
      localPort: localPort,
      remotePort: remotePort,
    );
    _rules.add(rule);
    notifyListeners();
    await _persist();
    return rule;
  }

  final Map<int, Future<int>> _linkForwards = {};

  /// Forwards [remotePort] for a link tapped in a terminal, and returns the port on this device to
  /// open. A running forward to that port is reused. Otherwise a temporary one is started, on the
  /// same port if it's free, since sign-in redirects often depend on it. [owner] is the terminal:
  /// pass it to [releaseLinkForwards] when that terminal closes.
  Future<int> forwardForLink(int remotePort, DesktopSessionLaunchConfig config, {required Object owner}) async {
    await load();
    // A link forward still starting hasn't been checked yet, so wait for it rather than reuse it.
    final pending = _linkForwards[remotePort];
    if (pending != null) {
      final localPort = await pending;
      _rules.where((r) => r.temporary && r.localPort == localPort).firstOrNull?._owners.add(owner);
      return localPort;
    }
    final running = _rules
        .where(
          (r) =>
              r.direction == PortForwardDirection.local &&
              r.remotePort == remotePort &&
              r.status == PortForwardStatus.active,
        )
        .firstOrNull;
    if (running != null) {
      if (running.temporary) running._owners.add(owner);
      return running.localPort;
    }
    final started = _startLinkForward(remotePort, config, owner);
    _linkForwards[remotePort] = started;
    try {
      return await started;
    } finally {
      _linkForwards.remove(remotePort);
    }
  }

  Future<int> _startLinkForward(int remotePort, DesktopSessionLaunchConfig config, Object owner) async {
    final rule = PortForwardRule(
      id: 'link${_nextId++}-${DateTime.now().microsecondsSinceEpoch}',
      direction: PortForwardDirection.local,
      localPort: await _freeLocalPort(remotePort),
      remotePort: remotePort,
      temporary: true,
    ).._owners.add(owner);
    _rules.add(rule);
    await start(rule, config);
    try {
      final forward = _forwards[rule.id];
      if (forward == null) throw PortForwardLinkException(rule.error ?? 'Could not forward port $remotePort.');
      await forward.probe();
    } catch (e) {
      await remove(rule);
      if (e is PortForwardLinkException) rethrow;
      throw PortForwardLinkException(linkError(remotePort, e));
    }
    return rule.localPort;
  }

  /// Stops the forwards [owner] opened for links, unless another terminal still uses them.
  Future<void> releaseLinkForwards(Object owner) async {
    for (final rule in _rules.where((r) => r.temporary && r._owners.remove(owner)).toList()) {
      if (rule._owners.isEmpty) await remove(rule);
    }
  }

  /// [preferred] if nothing on this device uses it, otherwise any free port.
  static Future<int> _freeLocalPort(int preferred) async {
    for (final port in [preferred, 0]) {
      try {
        final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
        final free = probe.port;
        await probe.close();
        return free;
      } on SocketException {
        continue;
      }
    }
    throw const PortForwardLinkException('No free port on this device.');
  }

  static String linkError(int remotePort, Object error) {
    final text = _friendlyError(error);
    final lower = text.toLowerCase();
    if (lower.contains('refused')) return 'Nothing is listening on port $remotePort on the machine.';
    // The machine refuses with "ports is disabled on this machine", or, with the feature off,
    // doesn't register the stream's procedure at all.
    if (lower.contains('disabled on this machine') || lower.contains('no_such_procedure')) {
      return 'Port forwarding is turned off on the machine. Turn it on there with `desk setup`.';
    }
    return 'Could not open port $remotePort: $text';
  }

  Future<void> remove(PortForwardRule rule) async {
    await stop(rule);
    _rules.removeWhere((r) => r.id == rule.id);
    notifyListeners();
    await _persist();
  }

  Future<void> start(PortForwardRule rule, DesktopSessionLaunchConfig config) async {
    if (rule.isRunning) return;
    rule.status = PortForwardStatus.starting;
    rule.error = null;
    rule.connections = 0;
    notifyListeners();

    try {
      final session = await _session(config);
      if (rule.direction == PortForwardDirection.local) {
        _forwards[rule.id] = await PortForwardSession.start(
          session: session,
          localPort: rule.localPort,
          remotePort: rule.remotePort,
          onChanged: () => _syncConnections(rule),
          onError: (error) => _recordError(rule, error),
        );
      } else {
        _reverses[rule.id] = await PortReverseSession.start(
          session: session,
          remotePort: rule.remotePort,
          localPort: rule.localPort,
          onChanged: () => _syncConnections(rule),
          onError: (error) => _recordError(rule, error),
          onClosed: () => _handleClosed(rule),
        );
      }
      rule.status = PortForwardStatus.active;
    } catch (e) {
      rule.status = PortForwardStatus.failed;
      rule.error = _friendlyError(e);
    }
    notifyListeners();
  }

  Future<void> stop(PortForwardRule rule) async {
    final forward = _forwards.remove(rule.id);
    final reverse = _reverses.remove(rule.id);
    try {
      await forward?.stop();
      await reverse?.stop();
    } finally {
      rule.connections = 0;
      if (rule.status != PortForwardStatus.failed) rule.status = PortForwardStatus.stopped;
      notifyListeners();
    }
  }

  Future<void> stopAll() async {
    await Future.wait([
      for (final rule in _rules.toList())
        stop(rule).catchError((Object e) => debugPrint('[PortForward] could not stop a forward cleanly: $e')),
    ]);
  }

  Future<Session> _session(DesktopSessionLaunchConfig config) async {
    final manager = DesktopConnectionManager();
    final connection =
        manager.get(realm) ??
        await manager.connect(
          realm: realm,
          authId: config.authId,
          privateKey: config.privateKey,
          webRtcEnabled: config.webRtcEnabled,
        );
    return connection.session;
  }

  void _syncConnections(PortForwardRule rule) {
    final count = _forwards[rule.id]?.connections ?? _reverses[rule.id]?.connections ?? 0;
    if (rule.connections == count) return;
    rule.connections = count;
    notifyListeners();
  }

  void _recordError(PortForwardRule rule, Object error) {
    rule.error = _friendlyError(error);
    notifyListeners();
  }

  void _handleClosed(PortForwardRule rule) {
    if (!_reverses.containsKey(rule.id)) return;
    _reverses.remove(rule.id);
    rule.connections = 0;
    rule.status = PortForwardStatus.failed;
    rule.error ??= 'The desktop closed this forward.';
    notifyListeners();
  }

  static String _friendlyError(Object error) {
    final text = error.toString();
    if (error is TimeoutException) return 'Timed out talking to the desktop.';
    return text.replaceFirst(RegExp(r'^(Exception|SocketException): '), '');
  }
}
