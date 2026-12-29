import 'package:deskconn_mobile_app/core/port_forward/localhost_link.dart';
import 'package:deskconn_mobile_app/core/port_forward/port_forward_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('localhost links with a port are opened through a forward', () {
    for (final link in [
      'http://localhost:3000',
      'http://127.0.0.1:3000/',
      'http://0.0.0.0:3000/app',
      'https://LOCALHOST:3000/',
      'http://[::]:3000/',
      'http://[::1]:3000/',
    ]) {
      expect(LocalhostLink.parse(link)?.port, 3000, reason: link);
    }
  });

  test('other links open as before', () {
    for (final link in [
      'http://localhost',
      'https://example.com:3000/',
      'ftp://localhost:21',
      'localhost:3000',
      'http://192.168.1.4:3000/',
      'not a link',
    ]) {
      expect(LocalhostLink.parse(link), isNull, reason: link);
    }
  });

  test('the page keeps its path, query and fragment and opens at localhost', () {
    final link = LocalhostLink.parse('http://0.0.0.0:5173/auth/callback?code=abc#done')!;
    expect(link.pageAt(5173).toString(), 'http://localhost:5173/auth/callback?code=abc#done');
    expect(link.pageAt(41234).toString(), 'http://localhost:41234/auth/callback?code=abc#done');
    expect(LocalhostLink.parse('http://[::]:8000/')!.pageAt(8000).toString(), 'http://localhost:8000/');
  });

  test('errors from the machine read clearly', () {
    expect(
      PortForwardController.linkError(3000, Exception('dial tcp [::1]:3000: connect: connection refused')),
      'Nothing is listening on port 3000 on the machine.',
    );
    for (final error in [
      'ports is disabled on this machine: enable it there with `desk setup`',
      'wamp.error.no_such_procedure',
    ]) {
      expect(PortForwardController.linkError(3000, Exception(error)), contains('Port forwarding is turned off'));
    }
    expect(PortForwardController.linkError(3000, Exception('boom')), 'Could not open port 3000: boom');
  });
}
