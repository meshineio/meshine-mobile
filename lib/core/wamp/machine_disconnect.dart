import 'dart:async';

import 'package:deskconn_mobile_app/core/file_explorer/file_explorer_controller.dart';
import 'package:deskconn_mobile_app/core/port_forward/port_forward_controller.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_registry.dart';
import 'package:deskconn_mobile_app/core/vpn/vpn_controller.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/last_used_realm_store.dart';

/// Disconnects this device from [realm] alone, until the user connects it again. Its terminal
/// sessions run on, to be opened again later.
Future<void> disconnectMachine(String realm) async {
  final manager = DesktopConnectionManager()..refuseReconnect(realm);
  Future<void> atMost(int seconds, List<Future<void>> work) =>
      Future.wait(work)
          .then<void>((_) {}, onError: (Object _) {})
          .timeout(Duration(seconds: seconds), onTimeout: () {});
  // While connected, so that the desktop hears of it; a dead connection mustn't hold it up. Uploads
  // stop between chunks, then delete what they wrote.
  await Future.wait([
    atMost(2, [
      TerminalRegistry().closeTerminal(realm, release: false, endSessions: false),
      PortForwardController.forRealm(realm).stopAll(),
      if (VpnController.shared.isConnectedTo(realm)) VpnController.shared.disconnect(),
    ]),
    atMost(20, [FileExplorerController.uploadsEnded(realm)]),
  ]);
  // The user may have connected it again meanwhile.
  if (!manager.isDisconnectedByUser(realm)) return;
  await manager.disconnect(realm);
  await LastUsedRealmStore.forget(realm);
}
