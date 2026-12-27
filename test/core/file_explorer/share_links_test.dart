import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:deskconn_mobile_app/core/file_explorer/share_links.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xconn/xconn.dart';

String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List _fromB64url(String s) => base64Url.decode(s.padRight((s.length + 3) ~/ 4 * 4, '='));

class _Fake {
  final added = <Map<String, dynamic>>[];
  final removed = <String>[];
  final calls = <(String, List<dynamic>, Map<String, dynamic>)>[];
  final List<dynamic> Function(String procedure) answer;

  _Fake(this.answer);

  Future<String> share(String path, ShareOptions options, {bool signedIn = true}) => createShare(
    path: path,
    desktopAuthid: 'machine-1',
    options: options,
    signedIn: () => signedIn,
    addOnDesktop: (add) async {
      added.add(add);
      return const SharedContent(contentType: 'folder', name: 'photos', size: 42);
    },
    removeFromDesktop: (id) async => removed.add(id),
    cloudCall: (procedure, args, kwargs) async {
      calls.add((procedure, args, kwargs));
      return answer(procedure);
    },
  );
}

void main() {
  test('public link keys match the share spec vectors', () {
    final keys = publicLinkKeys(
      Uint8List.fromList(List.generate(16, (i) => 0xa0 + i)),
      Uint8List.fromList(List.generate(32, (i) => i)),
    );
    expect(keys.token, 'oKGio6SlpqeoqaqrrK2urwABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f');
    expect(keys.authTokenHash, 'f015fdcfef4983f51ab7b23e460a78e5966854cb60a73ac5929794fe75f766e9');
    expect(_hex(keys.contentKey), 'eb884a7bcf4110ef71d3d22189938cc71cdc037184af105b2cb1fdf4c100e9c1');
  });

  test('a public link: the desktop gets the content key, the share service only the hash', () async {
    final fake = _Fake(
      (_) => [
        {'share_url': 'https://share.example/'},
      ],
    );
    final link = await fake.share('/home/u/photos', const ShareOptions());

    expect(link, startsWith('https://share.example/#'));
    final token = _fromB64url(link.split('#')[1]);
    expect(token, hasLength(48));
    final keys = publicLinkKeys(token.sublist(0, 16), token.sublist(16));
    final add = fake.added.single;
    final (procedure, args, kwargs) = fake.calls.single;
    expect(add, {
      'id': matches(RegExp(r'^[A-Za-z0-9_-]{22}$')),
      'path': '/home/u/photos',
      'auth_token_hash': keys.authTokenHash,
      'content_key': base64Encode(keys.contentKey),
      'not_after': kwargs['not_after'],
    });
    expect(procedure, shareCreateProcedure);
    expect(args, [add['id'], 'machine-1', 'folder', 'photos']);
    expect(kwargs, {'not_after': isA<String>(), 'size': 42, 'auth_token_hash': keys.authTokenHash});
    final days = DateTime.parse(kwargs['not_after'] as String).difference(DateTime.now()).inMinutes / (24 * 60);
    expect(days, closeTo(7, 0.01));
    expect(jsonEncode(kwargs), isNot(contains(add['content_key'] as String)));
  });

  test('a link for named people carries their rules and no key', () async {
    final fake = _Fake(
      (_) => [
        {'share_url': 'https://share.example/'},
      ],
    );
    final link = await fake.share(
      '/home/u/photos',
      const ShareOptions(recipients: ['a@example.com'], expiresInDays: 1, maxDownloads: 3),
    );
    final id = fake.added.single['id'];
    expect(link, 'https://share.example/s/$id');
    expect(fake.added.single, {'id': id, 'path': '/home/u/photos', 'not_after': fake.calls.single.$3['not_after']});
    expect(fake.calls.single.$3, containsPair('recipients', ['a@example.com']));
    expect(fake.calls.single.$3, containsPair('max_downloads', 3));
    expect(fake.calls.single.$3, isNot(contains('auth_token_hash')));
  });

  test('uses the default share site when the service names none', () async {
    final fake = _Fake((_) => []);
    expect(await fake.share('/x', const ShareOptions()), startsWith('$defaultShareSite/#'));
  });

  test('takes the share back off the desktop when the share service refuses it', () async {
    final fake = _Fake(
      (_) => throw ApplicationError('io.xconn.error.share_limit', args: ['At most 1000 active shares per user']),
    );
    await expectLater(
      fake.share('/x', const ShareOptions()),
      throwsA(isA<ShareServiceError>().having((e) => e.message, 'message', 'At most 1000 active shares per user')),
    );
    expect(fake.removed, [fake.added.single['id']]);
  });

  test('says so when the share service is down', () async {
    final fake = _Fake((_) => throw ApplicationError('wamp.error.no_such_procedure'));
    await expectLater(
      fake.share('/x', const ShareOptions()),
      throwsA(isA<ShareServiceError>().having((e) => e.message, 'message', contains('isn’t available right now'))),
    );
    expect(fake.removed, hasLength(1));
  });

  test('leaves the share on the desktop when the service may have it', () async {
    for (final error in <Object>[ApplicationError('wamp.error.timeout'), Exception('connection closed')]) {
      final fake = _Fake((_) => throw error);
      await expectLater(fake.share('/x', const ShareOptions()), throwsA(same(error)));
      expect(fake.removed, isEmpty);
    }
  });

  test('never gives the desktop the share when signed out', () async {
    final fake = _Fake((_) => []);
    await expectLater(fake.share('/x', const ShareOptions(), signedIn: false), throwsA(isA<ShareServiceError>()));
    expect(fake.added, isEmpty);
    expect(fake.calls, isEmpty);
  });

  test('never makes an ID that starts with "-"', () {
    final draws = [0xf9, 0xfb, 0x12];
    final id = newShareId(_FirstByte(draws));
    expect(id[0], 0x12);
    expect(base64UrlEncode(id), isNot(startsWith('-')));
  });

  test('lists the shares of the account as the service reports them', () async {
    final calls = <String>[];
    final shares = await listShares((procedure, args, kwargs) async {
      calls.add(procedure);
      return [
        {
          'id': 's1',
          'content_type': 'folder',
          'name': 'photos',
          'size': 42,
          'desktop_name': 'Office',
          'recipients': ['a@example.com'],
          'link': null,
          'not_after': '2027-01-03T10:00:00Z',
          'max_downloads': 10,
          'downloads': 3,
          'status': 'available',
          'revoked_at': null,
        },
        {'id': 's2', 'name': 'old.txt', 'status': 'expired', 'not_after': '2026-01-01T00:00:00Z'},
        {'id': 's3', 'name': 'gone.txt', 'status': 'revoked', 'revoked_at': '2026-12-01T00:00:00Z'},
        {'id': 's4', 'name': 'lost-admin.txt', 'status': 'revoked'},
        {'id': 's5', 'name': 'odd.txt', 'status': 'available', 'recipients': 'a@example.com'},
      ];
    });
    expect(calls, [shareListProcedure]);
    expect(shares.map((s) => s.id), ['s1', 's2', 's3', 's4', 's5']);
    // A malformed field doesn't stop the rest of the list from loading.
    expect(shares.last.recipients, isEmpty);
    final first = shares.first;
    expect(first.contentType, 'folder');
    expect(first.size, 42);
    expect(first.desktopName, 'Office');
    expect(first.recipients, ['a@example.com']);
    expect(first.notAfter, DateTime.utc(2027, 1, 3, 10).toLocal());
    expect((first.downloads, first.maxDownloads), (3, 10));
    expect(first.status, ShareStatus.available);
    // Stoppable unless stopped or expired; one stopped only by losing admin can still be stopped.
    expect(shares.map((s) => s.canStop), [true, false, false, true, true]);
  });

  test('stops a share by its ID, and explains a refusal', () async {
    final calls = <(String, List<dynamic>)>[];
    await revokeShare((procedure, args, kwargs) async {
      calls.add((procedure, args));
      return [];
    }, 's1');
    expect(calls.single.$1, shareRevokeProcedure);
    expect(calls.single.$2, ['s1']);

    await expectLater(
      revokeShare((_, _, _) async => throw ApplicationError('wamp.error.no_such_procedure'), 's1'),
      throwsA(isA<ShareServiceError>().having((e) => e.message, 'message', contains('isn’t available'))),
    );
  });
}

/// Random whose every 16th draw (each ID's first byte) comes from [firsts].
class _FirstByte implements Random {
  final List<int> firsts;
  var _n = 0;
  _FirstByte(this.firsts);

  @override
  int nextInt(int max) => _n++ % 16 == 0 ? firsts.removeAt(0) : 7;

  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0;
}
