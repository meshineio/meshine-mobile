import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:xconn/crypto.dart' as xconn_crypto;
import 'package:xconn/xconn.dart';

/// Sharing a desktop's files, as the website and `desk share` do: the desktop is
/// told what to serve, then the share service records who may download it.
const shareAddProcedure = 'com.deskconn.admin.share.add';
const shareRemoveProcedure = 'com.deskconn.admin.share.remove';
const shareCreateProcedure = 'com.deskconn.share.create';
const defaultShareSite = 'https://share.deskconn.com';
const shareListProcedure = 'com.deskconn.share.list';
const shareRevokeProcedure = 'com.deskconn.share.revoke';

class ShareOptions {
  /// Emails the share is for. Empty: anyone with the link.
  final List<String> recipients;
  final int expiresInDays;
  final int? maxDownloads;

  const ShareOptions({this.recipients = const [], this.expiresInDays = 7, this.maxDownloads});
}

/// The share service refused a call (or isn't there), as opposed to not answering.
class ShareServiceError implements Exception {
  final String message;
  const ShareServiceError(this.message);

  @override
  String toString() => message;
}

/// A public link's secret, and what the desktop and the share service keep of it.
class PublicLinkKeys {
  final String authTokenHash;
  final Uint8List contentKey;

  /// The public link's fragment: the link is `<share site>/#<token>`.
  final String token;

  const PublicLinkKeys({required this.authTokenHash, required this.contentKey, required this.token});
}

String _b64url(List<int> bytes) => base64UrlEncode(bytes).replaceAll('=', '');

Uint8List _derive(Uint8List secret, String info) =>
    xconn_crypto.deriveKey(secret, Uint8List.fromList(utf8.encode(info)));

PublicLinkKeys publicLinkKeys(Uint8List rawId, Uint8List secret) {
  final ticket = _b64url(_derive(secret, 'deskconn-share-auth'));
  return PublicLinkKeys(
    authTokenHash: sha256.convert(utf8.encode(ticket)).toString(),
    contentKey: _derive(secret, 'deskconn-share-content'),
    token: _b64url([...rawId, ...secret]),
  );
}

/// A share ID's 16 random bytes, never ones whose base64url starts with "-" (a first
/// byte 0xf8-0xfb), which `desk share revoke <id>` would take for a flag.
Uint8List newShareId([Random? random]) {
  final rng = random ?? Random.secure();
  while (true) {
    final id = Uint8List.fromList(List.generate(16, (_) => rng.nextInt(256)));
    if (id[0] < 0xf8 || id[0] > 0xfb) return id;
  }
}

/// What the desktop answers to share.add.
class SharedContent {
  final String contentType;
  final String name;
  final int size;

  const SharedContent({required this.contentType, required this.name, required this.size});
}

typedef DesktopShareAdd = Future<SharedContent> Function(Map<String, dynamic> add);
typedef DesktopShareRemove = Future<void> Function(String id);
typedef CloudCall = Future<List<dynamic>> Function(String procedure, List<dynamic> args, Map<String, dynamic> kwargs);

/// Shares [path] on the desktop ([desktopAuthid]: its ID with the account service) and
/// returns the link to send.
Future<String> createShare({
  required String path,
  required String desktopAuthid,
  required ShareOptions options,
  required DesktopShareAdd addOnDesktop,
  required DesktopShareRemove removeFromDesktop,
  required CloudCall cloudCall,
  bool Function()? signedIn,
  DateTime? now,
  Random? random,
}) async {
  final rawId = newShareId(random);
  final id = _b64url(rawId);
  final notAfter = (now ?? DateTime.now()).toUtc().add(Duration(days: options.expiresInDays)).toIso8601String();
  // The desktop forgets the share when it ends, without waiting to hear from the share service.
  final add = <String, dynamic>{'id': id, 'path': path, 'not_after': notAfter};
  final kwargs = <String, dynamic>{'not_after': notAfter};
  if (options.maxDownloads != null) kwargs['max_downloads'] = options.maxDownloads;

  String Function(String site) link = (site) => '$site/s/$id';
  if (options.recipients.isNotEmpty) {
    kwargs['recipients'] = options.recipients;
  } else {
    final rng = random ?? Random.secure();
    final secret = Uint8List.fromList(List.generate(32, (_) => rng.nextInt(256)));
    final keys = publicLinkKeys(rawId, secret);
    add['auth_token_hash'] = keys.authTokenHash;
    // Go's encoding/json reads []byte as standard base64.
    add['content_key'] = base64Encode(keys.contentKey);
    kwargs['auth_token_hash'] = keys.authTokenHash;
    link = (site) => '$site/#${keys.token}';
  }

  // Signed in before the desktop has the share: a share.create that can't be sent leaves nothing to undo.
  if (signedIn != null && !signedIn()) {
    throw const ShareServiceError('Signed out of Deskconn. Sign in again to share.');
  }
  final added = await addOnDesktop(add);
  kwargs['size'] = added.size;
  List<dynamic> created;
  try {
    created = await _cloud(cloudCall, shareCreateProcedure, [id, desktopAuthid, added.contentType, added.name], kwargs);
  } on ShareServiceError {
    // Only when the share service refused it: after a timeout it may have it, and the
    // desktop drops one the service doesn't have when it next syncs.
    try {
      await removeFromDesktop(id);
    } catch (_) {}
    rethrow;
  }
  final answer = created.isNotEmpty && created.first is Map ? created.first as Map : const {};
  final site = (answer['share_url'] as String?) ?? defaultShareSite;
  return link(site.replaceFirst(RegExp(r'/+$'), ''));
}

const _noAnswer = ['wamp.error.canceled', 'wamp.error.timeout'];

// The share service's errors as sentences: its message, or why it didn't answer.
Future<List<dynamic>> _cloud(CloudCall call, String procedure, List<dynamic> args, Map<String, dynamic> kwargs) async {
  try {
    return await call(procedure, args, kwargs);
  } on ApplicationError catch (e) {
    if (_noAnswer.contains(e.message)) rethrow;
    if (e.message.endsWith('no_such_procedure')) {
      throw const ShareServiceError('Sharing isn’t available right now. Try again later.');
    }
    final first = e.args?.isNotEmpty == true ? e.args!.first : null;
    throw ShareServiceError(first?.toString() ?? e.message);
  }
}

/// Where a share stands, as the share service reports it.
enum ShareStatus { available, notYet, expired, exhausted, revoked, unknown }

ShareStatus _status(Object? value) => switch (value) {
  'available' => ShareStatus.available,
  'not_yet' => ShareStatus.notYet,
  'expired' => ShareStatus.expired,
  'exhausted' => ShareStatus.exhausted,
  'revoked' => ShareStatus.revoked,
  _ => ShareStatus.unknown,
};

/// One of the account's shares, as `com.deskconn.share.list` returns it.
class ShareRecord {
  final String id;
  final String contentType;
  final String name;
  final int? size;
  final String desktopName;
  final List<String> recipients;
  final DateTime? notAfter;
  final int? maxDownloads;
  final int downloads;
  final ShareStatus status;
  final bool revoked;
  final DateTime? createdAt;

  const ShareRecord({
    required this.id,
    required this.contentType,
    required this.name,
    this.size,
    this.desktopName = '',
    this.recipients = const [],
    this.notAfter,
    this.maxDownloads,
    this.downloads = 0,
    this.status = ShareStatus.unknown,
    this.revoked = false,
    this.createdAt,
  });

  factory ShareRecord.fromMap(Map<dynamic, dynamic> map) {
    int? asInt(Object? v) => v is num ? v.toInt() : null;
    DateTime? asTime(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
    final recipients = map['recipients'];
    return ShareRecord(
      id: '${map['id'] ?? ''}',
      contentType: '${map['content_type'] ?? 'file'}',
      name: '${map['name'] ?? ''}',
      size: asInt(map['size']),
      desktopName: '${map['desktop_name'] ?? ''}',
      recipients: recipients is List ? [for (final r in recipients) '$r'] : const [],
      notAfter: asTime(map['not_after']),
      maxDownloads: asInt(map['max_downloads']),
      downloads: asInt(map['downloads']) ?? 0,
      status: _status(map['status']),
      revoked: map['revoked_at'] != null,
      createdAt: asTime(map['created_at']),
    );
  }

  /// Whether it can still be stopped. By [revoked], not [status], as on the website: a share
  /// whose sharer lost admin shows as stopped, but would work again if they got it back.
  bool get canStop => !revoked && status != ShareStatus.expired;

  /// Whether its link can still be used, now or later.
  bool get isActive => canStop && (status == ShareStatus.available || status == ShareStatus.notYet);

  /// This share once stopped.
  ShareRecord stopped() => ShareRecord(
    id: id,
    contentType: contentType,
    name: name,
    size: size,
    desktopName: desktopName,
    recipients: recipients,
    notAfter: notAfter,
    maxDownloads: maxDownloads,
    downloads: downloads,
    status: ShareStatus.revoked,
    revoked: true,
    createdAt: createdAt,
  );
}

/// The account's shares, newest as the service orders them.
Future<List<ShareRecord>> listShares(CloudCall cloudCall) async {
  final result = await _cloud(cloudCall, shareListProcedure, const [], const {});
  return [
    for (final item in result)
      if (item is Map) ShareRecord.fromMap(item),
  ];
}

/// Stops share [id]: its link no longer downloads anything.
Future<void> revokeShare(CloudCall cloudCall, String id) async {
  await _cloud(cloudCall, shareRevokeProcedure, [id], const {});
}
