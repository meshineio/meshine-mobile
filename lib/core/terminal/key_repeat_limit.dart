import 'dart:async';

class KeyRepeatLimit {
  KeyRepeatLimit({required Future<void> Function() roundTrip}) : _roundTrip = roundTrip;

  static const maxInFlight = 8;

  final Future<void> Function() _roundTrip;
  int _sent = 0;
  int _delivered = 0;
  bool _checking = false;

  void press() {
    _sent++;
    unawaited(_check());
  }

  bool take() {
    final allowed = _sent - _delivered < maxInFlight;
    if (allowed) _sent++;
    unawaited(_check());
    return allowed;
  }

  Future<void> _check() async {
    if (_checking) return;
    _checking = true;
    final sent = _sent;
    try {
      await _roundTrip();
      _delivered = sent;
    } catch (_) {
    } finally {
      _checking = false;
    }
  }
}
