import 'package:meshine_runtime/runtime_session.dart';

/// Supply a trusted host call returning its first result and grants already
/// approved for this application on the connected device.
Future<Map<String, dynamic>> loadMeshineApp({
  required Future<Object?> Function(String, List<String>) call,
  required RuntimeSession session,
  required String id,
  required Map<String, dynamic> grants,
}) async {
  final bundle = await call('com.deskconn.manifest.get', [id]);
  return session.send({'op': 'load_bundle', 'id': id, 'bundle': bundle, 'grants': grants});
}
