import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:app_engine/app_engine.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshine_runtime/property_app.dart';

import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_background_service.dart';
import 'package:deskconn_mobile_app/core/wamp/core_client.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/session_encryption.dart';

import 'runtime_app.dart';

/// A manifest app the desktop lists in capabilities.list, enabled and with a manifest.
class ManifestAppEntry {
  const ManifestAppEntry({required this.id, required this.name, this.icon});

  final String id;
  final String name;

  /// Its manifest's icon: an icon name, one of the app's PNG files by its path, which
  /// [manifestFileLoader] loads, or an https URL. See [ManifestIcon].
  final String? icon;
}

/// Converts a WAMP result to plain JSON types, so maps are `Map<String, dynamic>`.
dynamic _plain(dynamic value) => jsonDecode(jsonEncode(value));

typedef DesktopApps = ({Map<String, bool> capabilities, List<ManifestAppEntry> manifestApps});

/// Reads capabilities.list's result: each app id with whether it's enabled, and the enabled
/// manifest apps.
@visibleForTesting
DesktopApps parseDesktopApps(dynamic list) {
  final apps = (_plain(list) as List).whereType<Map<String, dynamic>>();
  return (
    capabilities: {for (final app in apps) app['id'].toString(): app['enabled'] == true},
    manifestApps: [
      for (final app in apps)
        if (app['manifest'] == true && app['enabled'] == true)
          ManifestAppEntry(
            id: app['id'].toString(),
            name: app['name']?.toString() ?? app['id'].toString(),
            icon: app['icon'] is String ? app['icon'] as String : null,
          ),
    ],
  );
}

/// Loads [appId]'s own files, such as its icons, from the desktop at [realm] over [session].
/// Each file loads once: later loads get it from [manifestFileCache].
ManifestFileLoader manifestFileLoader(Session session, {required String realm, required String appId}) =>
    manifestFileCache.loader('$realm/$appId', (path) async {
      final result = await session
          .call(DeskconnProcedures.deskconndManifestFile, args: [appId, path])
          .timeout(DeskconnConfig.callTimeout);
      final data = result.args.first;
      return data is Uint8List ? data : Uint8List.fromList((data as List).cast<int>());
    });

/// The manifest app files loaded so far, kept while the app runs.
final manifestFileCache = ManifestFileCache();

/// Keeps loaded files in memory, so each one loads only once. A failed load isn't kept, so
/// it's tried again the next time.
class ManifestFileCache {
  final Map<String, Future<Uint8List>> _files = {};

  /// Loads files with [load], keeping them under [scope], e.g. a machine and app.
  ManifestFileLoader loader(String scope, ManifestFileLoader load) => (path) {
    final key = '$scope/$path';
    final cached = _files[key];
    if (cached != null) return cached;
    final loading = _files[key] = load(path);
    loading.then(
      (_) {},
      onError: (Object _) {
        if (identical(_files[key], loading)) _files.remove(key);
      },
    );
    return loading;
  };
}

/// Lists the desktop's apps once. The list is end-to-end encrypted.
Future<DesktopApps> listDesktopApps(Session session) async =>
    parseDesktopApps(await SessionEncryption.deskconnd(session).call(DeskconnProcedures.deskconndCapabilitiesList));

/// Calls [onChange] with the desktop's apps now and whenever they change, until the desktop
/// ends the watch (it does after a while, or when [session] goes away). Each update is
/// encrypted with the keys deskconnd had for [session] when the watch started.
Future<void> watchDesktopApps(Session session, void Function(DesktopApps apps) onChange) async {
  final sessionEncryption = SessionEncryption.deskconnd(session);
  for (var attempt = 0; ; attempt++) {
    final encryption = await sessionEncryption.keys();
    try {
      await session.callProgress(DeskconnProcedures.deskconndCapabilitiesWatch, (result) {
        if (result.args.isEmpty) return;
        onChange(parseDesktopApps(jsonDecode(utf8.decode(encryption.decrypt(coerceBytes(result.args.first))))));
      });
      return;
    } catch (e) {
      // The desktop no longer has these keys: exchange again and retry once.
      if (attempt == 0 && isKeysRejectedError(e)) {
        sessionEncryption.invalidate(encryption);
        continue;
      }
      rethrow;
    }
  }
}

Future<Session> _desktopSession(DesktopSessionLaunchConfig config) async {
  final connection =
      DesktopConnectionManager().get(config.realm) ??
      await DesktopConnectionManager().acquire(
        realm: config.realm,
        authId: config.authId,
        privateKey: config.privateKey,
        webRtcEnabled: config.webRtcEnabled,
      );
  return connection.session;
}

/// Opens manifest app [app] in the shared runtime.
class ManifestAppScreen extends StatelessWidget {
  const ManifestAppScreen({super.key, required this.config, required this.app});

  final DesktopSessionLaunchConfig config;
  final ManifestAppEntry app;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(app.name)),
      body: RuntimeApp(
        realm: config.realm,
        appId: app.id,
        allowReconnect: () => DesktopConnectionManager().allowReconnect(config.realm),
        connect: _connect,
      ),
    );
  }

  PropertyHost _connect() {
    // Connecting has its own, longer limits.
    late final session = _desktopSession(config);
    return (
      manifest: () async {
        final result = await (await session)
            .call(DeskconnProcedures.deskconndManifestGet, args: [app.id])
            .timeout(DeskconnConfig.callTimeout);
        return _plain(result.args.first);
      },
      capabilities: () async =>
          SessionEncryption.deskconnd(await session)
              .call(DeskconnProcedures.deskconndCapabilitiesList)
              .timeout(DeskconnConfig.callTimeout),
      invoke: (keyExchange, procedure, payload) async => SessionEncryption.forKeyExchange(
        await session,
        keyExchange,
      ).call(procedure, arg: payload).timeout(DeskconnConfig.callTimeout),
    );
  }
}
