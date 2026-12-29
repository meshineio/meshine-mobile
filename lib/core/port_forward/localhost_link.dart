/// A link to a server on the machine itself, such as `http://localhost:3000/` printed by a dev
/// server. Tapped in the terminal, it is opened through a port forward instead of on the phone.
class LocalhostLink {
  /// The port on the machine.
  final int port;
  final Uri _uri;

  const LocalhostLink._(this.port, this._uri);

  static const _hosts = {'localhost', '127.0.0.1', '0.0.0.0', '::', '::1'};

  /// The link as a [LocalhostLink], or null for any other link, including one with no port.
  static LocalhostLink? parse(String link) {
    final uri = Uri.tryParse(link.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return null;
    if (!_hosts.contains(uri.host.toLowerCase()) || !uri.hasPort) return null;
    if (uri.port <= 0 || uri.port > 65535) return null;
    return LocalhostLink._(uri.port, uri);
  }

  /// The same page on this device's [localPort], with the path, query and fragment kept.
  Uri pageAt(int localPort) => _uri.replace(host: 'localhost', port: localPort);
}
