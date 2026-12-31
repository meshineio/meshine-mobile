import 'dart:async';

import 'package:deskconn_mobile_app/core/device/device_identity.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:flutter/foundation.dart';

import 'terminal_background_service.dart';
import 'terminal_controller.dart';
import 'terminal_registry.dart';
import 'terminal_session_store.dart';
import 'terminal_stream.dart';

Future<DesktopSessionLaunchConfig> _launchConfig(String realm, String desktopName, bool webRtcEnabled) async {
  final authId = await DeviceIdentity.desktopAuthId();
  final privateKey = await DeviceIdentity.desktopPrivateKey();
  if (authId == null || privateKey == null) {
    throw Exception('Missing terminal credentials.');
  }
  return DesktopSessionLaunchConfig(
    sessionKey: 'terminal:$realm',
    desktopName: desktopName,
    realm: realm,
    authId: authId,
    privateKey: privateKey,
    webRtcEnabled: webRtcEnabled,
  );
}

/// Opens a terminal tab: a new session in the folder of [previousSession], or [resume], one the app had open.
Future<TerminalController> startNewTerminalTab({
  required String realm,
  required String desktopName,
  required bool webRtcEnabled,
  StoredTerminalSession? resume,
  bool takeover = false,
  String? previousSession,
}) async {
  final config = await _launchConfig(realm, desktopName, webRtcEnabled);
  final controller = TerminalController(
    config: config,
    resume: resume,
    takeover: takeover,
    previousSession: previousSession,
  );
  unawaited(controller.start());
  return controller;
}

Future<DesktopConnection> _connection(String realm, String desktopName, bool webRtcEnabled) async {
  final existing = DesktopConnectionManager().get(realm);
  if (existing != null) return existing;
  final config = await _launchConfig(realm, desktopName, webRtcEnabled);
  return DesktopConnectionManager().connect(
    realm: realm,
    authId: config.authId,
    privateKey: config.privateKey,
    webRtcEnabled: webRtcEnabled,
  );
}

/// Every session running on [realm] for this user, whichever device started it, oldest first.
Future<List<TerminalSessionInfo>> runningTerminalSessions({
  required String realm,
  required String desktopName,
  required bool webRtcEnabled,
}) async {
  final connection = await _connection(realm, desktopName, webRtcEnabled);
  return listTerminalSessions(connection.session);
}

/// Ends [id] on [realm], and forgets it if the app had it open.
Future<void> endTerminalSession({
  required String realm,
  required String desktopName,
  required bool webRtcEnabled,
  required String id,
}) async {
  final connection = await _connection(realm, desktopName, webRtcEnabled);
  try {
    await terminateTerminalSession(connection.session, id);
  } on TerminalRefused catch (refused) {
    if (refused.code != TerminalRefusal.notFound) rethrow;
  }
  await TerminalSessionStore.instance.remove(realm, id);
}

/// What runs on a desktop when its terminal opens: its sessions, and which of them this app had
/// open.
class RunningSessions {
  const RunningSessions(this.sessions, this.mine);

  /// Oldest first.
  final List<TerminalSessionInfo> sessions;

  /// This app's tokens for the sessions it had open, by ID.
  final Map<String, String> mine;

  /// Open on another device: opening it here means taking it over. One still shown as attached
  /// that this app had open is taken to be this phone's own, from before the app stopped.
  bool elsewhere(TerminalSessionInfo session) => session.attached && !mine.containsKey(session.id);
}

/// Sessions fetched before the terminal opens, over [connection].
class _Prefetch {
  _Prefetch(this.connection, this.running);

  final DesktopConnection connection;
  final Future<RunningSessions?> running;
  final _age = Stopwatch()..start();

  /// Sessions may start and end elsewhere, so what was fetched is only good for a while.
  static const _maxAge = Duration(seconds: 15);

  bool usableOn(DesktopConnection? current) => identical(connection, current) && _age.elapsed < _maxAge;
}

final Map<String, _Prefetch> _prefetches = {};

/// Fetches the sessions running on [realm], if it is connected, for the terminal to open without
/// waiting for them (see [sessionsToResume]).
void prefetchSessions({required String realm, required String desktopName, required bool webRtcEnabled}) {
  final connection = DesktopConnectionManager().peek(realm);
  // With tabs open, the terminal shows those instead.
  if (connection == null || TerminalRegistry().hasTabs(realm)) return;
  if (_prefetches[realm]?.usableOn(connection) ?? false) return;
  _prefetches[realm] = _Prefetch(
    connection,
    _fetchSessions(realm: realm, desktopName: desktopName, webRtcEnabled: webRtcEnabled),
  );
}

/// The sessions running on [realm], to resume when its terminal opens. Sessions the app had
/// open that ended meanwhile are forgotten, and ones whose tab was closed while offline are ended
/// now instead of offered. Null when the desktop can't be asked, such as an older one without
/// persistent sessions.
Future<RunningSessions?> sessionsToResume({
  required String realm,
  required String desktopName,
  required bool webRtcEnabled,
}) async {
  final prefetch = _prefetches.remove(realm);
  if (prefetch != null && prefetch.usableOn(DesktopConnectionManager().peek(realm))) {
    final running = await prefetch.running;
    if (running != null) return running;
  }
  return _fetchSessions(realm: realm, desktopName: desktopName, webRtcEnabled: webRtcEnabled);
}

Future<RunningSessions?> _fetchSessions({
  required String realm,
  required String desktopName,
  required bool webRtcEnabled,
}) async {
  try {
    final connection = await _connection(realm, desktopName, webRtcEnabled);
    // Read before asking, so that a session opened meanwhile isn't taken for one that ended.
    final remembered = await TerminalSessionStore.instance.sessions(realm);
    final running = await listTerminalSessions(connection.session);
    final runningIds = {for (final s in running) s.id};
    final mine = <String, String>{};
    final ended = <String>{};
    for (final stored in remembered) {
      if (!runningIds.contains(stored.id)) {
        await TerminalSessionStore.instance.remove(realm, stored.id);
      } else if (stored.closing) {
        try {
          await terminateTerminalSession(connection.session, stored.id);
          await TerminalSessionStore.instance.remove(realm, stored.id);
          ended.add(stored.id);
        } catch (e) {
          debugPrint('[Terminal $realm] could not end closed session: $e');
          ended.add(stored.id);
        }
      } else {
        mine[stored.id] = stored.token;
      }
    }
    return RunningSessions([
      for (final s in running)
        if (!ended.contains(s.id)) s,
    ], mine);
  } catch (e) {
    debugPrint('[Terminal $realm] could not list sessions: $e');
    return null;
  }
}
