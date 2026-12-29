import 'dart:async';

import 'package:deskconn_mobile_app/core/app_foreground.dart';
import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/network/connectivity_service.dart';
import 'package:deskconn_mobile_app/core/wamp/cloud_protocol.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart';
import 'package:flutter/foundation.dart';

class CloudConnectionManager {
  static final _instance = CloudConnectionManager._();

  factory CloudConnectionManager() => _instance;

  CloudConnectionManager._() {
    ConnectivityService().onNetworkChanged.listen((_) => unawaited(close()));
    AppForeground.instance.isForeground.addListener(renewConnection);
  }

  // Cloud sessions share one connection. Drop it with them on a network change
  // so the next connection uses the new route.
  TransportPool? _pool;

  @visibleForTesting
  TransportPool get pool => _pool ??= TransportPool();

  @visibleForTesting
  Future<Session> Function(String url, String realm, ClientConfig config, {TransportPool? pool}) dial = connectSession;

  final _sessions = <Session>{};
  final _interruptions = <Completer<Never>>{};
  int _generation = 0;

  int get generation => _generation;

  /// The protocol new sessions use. main() loads the saved one before the app connects.
  CloudProtocol protocol = CloudProtocol.automatic;

  /// Closes every session, so that the next ones use [value], and saves it.
  Future<void> setProtocol(CloudProtocol value) async {
    protocol = value;
    // Not awaited: on a network that dropped the old protocol, a close waits out its timeout.
    interrupt();
    try {
      await value.save();
    } catch (e) {
      debugPrint('Saving the cloud protocol failed: $e');
    }
  }

  Future<Session> openSession(String realm, ClientConfig config) async {
    final generation = _generation;
    try {
      final connecting = _withRetry(
        () => dial(protocol.apply(DeskconnConfig.routerUrl), realm, config, pool: pool),
        generation: generation,
      );
      unawaited(connecting.then((session) => _closeIfStale(session, generation), onError: (_) {}));
      final session = await untilClosed(connecting);
      if (generation != _generation) {
        await session.close();
        throw StateError('Cloud connection closed during sign-in');
      }
      _sessions.removeWhere((session) => !session.isConnected());
      _sessions.add(session);
      ConnectivityService().reportBackendReachable();
      return session;
    } catch (_) {
      if (generation == _generation && _sessions.every((session) => !session.isConnected())) {
        ConnectivityService().reportBackendUnreachable();
      }
      rethrow;
    }
  }

  Future<T> untilClosed<T>(Future<T> work) async {
    final interrupted = Completer<Never>();
    interrupted.future.ignore();
    _interruptions.add(interrupted);
    try {
      return await Future.any<T>([work, interrupted.future]);
    } finally {
      _interruptions.remove(interrupted);
    }
  }

  Future<void> _closeIfStale(Session session, int generation) async {
    if (generation == _generation) return;
    try {
      await session.close();
    } catch (e) {
      debugPrint('Closing a stale cloud session failed: $e');
    }
  }

  /// Runs [attempt], and again if it fails after [close] ended its session, as on a network change.
  Future<T> retryInterrupted<T>(Future<T> Function() attempt) async {
    while (true) {
      final generation = _generation;
      try {
        return await attempt();
      } catch (e) {
        if (generation == _generation) rethrow;
        debugPrint('Cloud connection closed meanwhile, trying again: $e');
      }
    }
  }

  void interrupt() => unawaited(close().catchError((Object e) => debugPrint('Closing cloud sessions failed: $e')));

  /// Has the next session dial a new connection. Open ones keep theirs, which closes with the last.
  ///
  /// A connection may have died unnoticed while the phone slept, and joining it would wait for a
  /// timeout. An idle one would also keep the phone awake in the background.
  void renewConnection() {
    final pool = _pool;
    _pool = null;
    if (pool != null) unawaited(pool.close());
  }

  Future<void> close() async {
    _generation++;
    for (final interrupted in _interruptions.toList()) {
      interrupted.completeError(StateError('Cloud connection closed'));
    }
    _interruptions.clear();
    final sessions = _sessions.toList();
    _sessions.clear();
    renewConnection();
    await Future.wait(sessions.map((session) => session.close()));
  }

  // Retry transient failures during network handoffs.
  Future<T> _withRetry<T>(
    Future<T> Function() attempt, {
    required int generation,
    int maxAttempts = 3,
    Duration delay = const Duration(milliseconds: 300),
  }) async {
    for (var i = 0; i < maxAttempts; i++) {
      if (generation != _generation) throw StateError('Cloud connection closed during sign-in');
      try {
        return await attempt();
      } catch (e, st) {
        debugPrint('Cloud connect attempt ${i + 1}/$maxAttempts failed: $e');
        if (i == maxAttempts - 1) {
          debugPrint('$st');
          rethrow;
        }
        await Future.delayed(delay);
      }
    }
    throw StateError('unreachable');
  }
}
