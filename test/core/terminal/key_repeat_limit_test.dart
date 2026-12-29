import 'dart:async';

import 'package:deskconn_mobile_app/core/terminal/key_repeat_limit.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const step = Duration(milliseconds: 50);

  Future<int> hold(WidgetTester tester, KeyRepeatLimit limit, Duration duration) async {
    limit.press();
    var steps = 1;
    for (var held = Duration.zero; held < duration; held += step) {
      if (limit.take()) steps++;
      await tester.pump(step);
    }
    return steps;
  }

  testWidgets('a quick connection repeats at full speed', (tester) async {
    final limit = KeyRepeatLimit(roundTrip: () => Future.delayed(const Duration(milliseconds: 100)));
    expect(await hold(tester, limit, const Duration(seconds: 2)), 41);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a slow connection never has more than the limit on the way', (tester) async {
    const roundTrip = Duration(seconds: 2);
    final limit = KeyRepeatLimit(roundTrip: () => Future.delayed(roundTrip));
    final sentAt = <int>[];
    limit.press();
    sentAt.add(0);
    for (var ms = 0; ms < 20000; ms += step.inMilliseconds) {
      if (limit.take()) sentAt.add(ms);
      final onTheWay = sentAt.where((at) => at > ms - roundTrip.inMilliseconds).length;
      expect(onTheWay, lessThanOrEqualTo(KeyRepeatLimit.maxInFlight));
      await tester.pump(step);
    }
    expect(sentAt.length, greaterThan(KeyRepeatLimit.maxInFlight * 3));
    await tester.pump(roundTrip);
  });

  testWidgets('holding again on a stalled connection adds only the presses', (tester) async {
    final stalled = Completer<void>();
    final limit = KeyRepeatLimit(roundTrip: () => stalled.future);
    expect(await hold(tester, limit, const Duration(seconds: 1)), KeyRepeatLimit.maxInFlight);
    expect(await hold(tester, limit, const Duration(seconds: 1)), 1);
    expect(await hold(tester, limit, const Duration(seconds: 1)), 1);

    stalled.complete();
    await tester.pump();
    expect(await hold(tester, limit, const Duration(seconds: 1)), greaterThan(KeyRepeatLimit.maxInFlight));
  });

  testWidgets('a check that times out is made again', (tester) async {
    var stalled = true;
    final limit = KeyRepeatLimit(
      roundTrip: () => stalled ? Completer<void>().future.timeout(const Duration(seconds: 5)) : Future.value(),
    );
    expect(await hold(tester, limit, const Duration(seconds: 1)), KeyRepeatLimit.maxInFlight);
    stalled = false;
    await tester.pump(const Duration(seconds: 5));
    expect(await hold(tester, limit, const Duration(seconds: 1)), greaterThan(KeyRepeatLimit.maxInFlight));
  });

  testWidgets('a failed check is made again', (tester) async {
    var failing = true;
    final limit = KeyRepeatLimit(
      roundTrip: () async {
        if (failing) throw StateError('not connected');
      },
    );
    expect(await hold(tester, limit, const Duration(seconds: 1)), KeyRepeatLimit.maxInFlight);
    failing = false;
    expect(await hold(tester, limit, const Duration(seconds: 1)), greaterThan(KeyRepeatLimit.maxInFlight));
  });
}
