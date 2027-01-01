import 'dart:async';

import 'package:deskconn_mobile_app/core/terminal/speech_input.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeRecognizer implements SpeechRecognizer {
  bool available = true;
  bool permission = true;
  // Speech recognition allowed but the microphone off: iOS's initialize still succeeds.
  bool micOff = false;
  bool onDeviceMissing = false;
  Future<void>? listenGate;
  Future<void>? stopGate;
  Future<void>? permissionGate;
  Object? listenError;
  final List<bool> listens = [];
  final List<String> calls = [];
  int cancels = 0;

  void Function(String error, bool permanent)? onError;
  void Function(String status)? onStatus;
  void Function(String words)? onResult;

  @override
  Future<bool> initialize({
    required void Function(String error, bool permanent) onError,
    required void Function(String status) onStatus,
  }) async {
    this.onError = onError;
    this.onStatus = onStatus;
    return available && permission;
  }

  @override
  Future<bool> get hasPermission async {
    await permissionGate;
    return permission && !micOff;
  }

  @override
  Future<void> listen({required bool onDevice, required void Function(String words) onResult}) async {
    listens.add(onDevice);
    calls.add('listen');
    await listenGate;
    if (listenError != null) throw listenError!;
    if (onDevice && onDeviceMissing) throw PlatformException(code: 'onDeviceError');
    this.onResult = onResult;
    onStatus?.call('listening');
  }

  @override
  Future<void> stop() async {
    await stopGate;
    onStatus?.call('done');
  }

  @override
  Future<void> cancel() async {
    cancels++;
    calls.add('cancel');
  }
}

void main() {
  // Restarts at once, and pauses end silence only when the test moves the clock.
  DateTime now = DateTime(2026);
  SpeechInputController controllerFor(_FakeRecognizer recognizer) =>
      SpeechInputController(recognizer: recognizer, restartDelay: Duration.zero, clock: () => now);
  Future<void> afterRestart() => Future<void>.delayed(Duration.zero);

  test('words appear as they are spoken, and stopping then listening again adds to the text', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);

    await speech.start();
    expect(speech.listening, isTrue);
    recognizer.onResult!('fix the');
    recognizer.onResult!('fix the failing test');
    await speech.stop();
    expect(speech.listening, isFalse);
    expect(speech.text.text, 'fix the failing test');

    speech.text.text = 'fix the failing login test';
    await speech.start();
    recognizer.onResult!('and explain it');
    expect(speech.text.text, 'fix the failing login test and explain it');
  });

  test('after a pause it listens again by itself and adds to the text', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    recognizer.onResult!('fix the failing test');
    recognizer.onStatus!('done');
    expect(speech.listening, isTrue);
    await afterRestart();

    expect(recognizer.listens, hasLength(2));
    recognizer.onResult!('and explain it');
    expect(speech.text.text, 'fix the failing test and explain it');
    expect(speech.listening, isTrue);
  });

  test('a pause with nothing heard listens again without an error', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    recognizer.onResult!('hello');
    recognizer.onError!('error_no_match', false);
    recognizer.onStatus!('done');
    await afterRestart();
    expect(recognizer.listens, hasLength(2));
    expect(speech.listening, isTrue);
    expect(speech.message, isNull);
    expect(speech.text.text, 'hello');
  });

  test('it stops by itself after the silence limit with nothing heard', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    recognizer.onResult!('hello');
    now = now.add(const Duration(seconds: 6));
    recognizer.onStatus!('done');
    await afterRestart();
    expect(speech.listening, isTrue, reason: 'still within the limit');

    now = now.add(const Duration(seconds: 5));
    recognizer.onStatus!('done');
    await afterRestart();
    expect(speech.listening, isFalse);
    expect(recognizer.listens, hasLength(2));
    expect(speech.message, isNull);
    expect(speech.text.text, 'hello');
  });

  test('stopping or closing the box ends the restarts', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    await speech.stop();
    recognizer.onStatus!('done');
    await afterRestart();
    expect(recognizer.listens, hasLength(1));

    await speech.start();
    await speech.discard();
    recognizer.onStatus!('done');
    await afterRestart();
    expect(recognizer.listens, hasLength(2));
    expect(speech.listening, isFalse);
  });

  test('"nothing heard" followed by "done" restarts once, not twice', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    // Android sends both, one straight after the other, well within the restart delay.
    recognizer.onError!('error_no_match', false);
    recognizer.onStatus!('doneNoResult');
    await afterRestart();
    expect(recognizer.listens, hasLength(2));
    expect(speech.listening, isTrue);
  });

  test('a session that stops without "done" still counts as ended', () async {
    final recognizer = _FakeRecognizer();
    final speech = SpeechInputController(
      recognizer: recognizer,
      restartDelay: Duration.zero,
      doneTimeout: Duration.zero,
      clock: () => now,
    );
    await speech.start();
    recognizer.onStatus!('notListening');
    await afterRestart();
    await afterRestart();
    expect(recognizer.listens, hasLength(2));
  });

  test('words removed while listening stay removed as more words come in', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    recognizer.onResult!('please fix the broken login test');
    speech.text.text = 'please fix the login test';
    recognizer.onResult!('please fix the broken login test now');
    expect(speech.text.text, 'please fix the login test now');
  });

  test('words removed after stopping stay removed when the final result arrives late', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    final late = recognizer.onResult!;
    late('hello there world');
    await speech.stop();
    speech.text.text = 'hello world';
    late('hello there world');
    expect(speech.text.text, 'hello world');

    await speech.start();
    recognizer.onResult!('again');
    expect(speech.text.text, 'hello world again');
  });

  test('a late result from the session before a restart is ignored', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    final first = recognizer.onResult!;
    first('one');
    recognizer.onStatus!('done');
    await afterRestart();
    first('one two');
    expect(speech.text.text, 'one');
    recognizer.onResult!('three');
    expect(speech.text.text, 'one three');
  });

  test('on iOS it falls back to the ordinary recognizer when on-device is missing', () async {
    final recognizer = _FakeRecognizer()..onDeviceMissing = true;
    final speech = SpeechInputController(recognizer: recognizer);
    await speech.start();
    expect(recognizer.listens, [true, false]);
    expect(speech.listening, isTrue);
    expect(speech.message, isNull);
  });

  test('a refused permission or a phone with no recognizer says so', () async {
    final refused = SpeechInputController(recognizer: _FakeRecognizer()..permission = false);
    await refused.start();
    expect(refused.problem, SpeechProblem.permission);
    expect(refused.listening, isFalse);

    final none = SpeechInputController(recognizer: _FakeRecognizer()..available = false);
    await none.start();
    expect(none.problem, SpeechProblem.unavailable);
  });

  test('discarding stops listening and forgets the text', () async {
    final recognizer = _FakeRecognizer();
    final speech = SpeechInputController(recognizer: recognizer);
    await speech.start();
    recognizer.onResult!('never mind');
    await speech.discard();
    expect(speech.text.text, isEmpty);
    expect(speech.listening, isFalse);
    expect(recognizer.cancels, 1);
  });

  testWidgets('Insert and Send pass the corrected text, and stay off while the box is empty', (tester) async {
    final recognizer = _FakeRecognizer();
    final speech = SpeechInputController(recognizer: recognizer);
    final inserted = <String>[];
    final sent = <String>[];
    var closed = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpeechInputPanel(
            controller: speech,
            onInsert: inserted.add,
            onSend: sent.add,
            onClose: () => closed = true,
          ),
        ),
      ),
    );

    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Insert')).onPressed, isNull);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Send')).onPressed, isNull);

    await speech.start();
    await tester.pump();
    recognizer.onResult!('run the tests');
    await speech.stop();
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'run the unit tests ');
    await tester.tap(find.text('Insert'));
    await tester.tap(find.text('Send'));
    expect(inserted, ['run the unit tests']);
    expect(sent, ['run the unit tests']);

    await tester.tap(find.byTooltip('Close'));
    expect(closed, isTrue);
  });

  testWidgets('a long spoken prompt scrolls to show the newest words', (tester) async {
    final recognizer = _FakeRecognizer();
    final speech = SpeechInputController(recognizer: recognizer);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SpeechInputPanel(controller: speech, onInsert: (_) {}, onSend: (_) {}, onClose: () {}),
          ),
        ),
      ),
    );
    await speech.start();
    await tester.pump();
    recognizer.onResult!(List.generate(80, (i) => 'word$i').join(' '));
    await tester.pump();
    await tester.pump();

    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: find.byType(TextField), matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    expect(scrollable.position.pixels, scrollable.position.maxScrollExtent);
  });

  testWidgets('a refused permission offers Settings', (tester) async {
    final speech = SpeechInputController(recognizer: _FakeRecognizer()..permission = false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpeechInputPanel(controller: speech, onInsert: (_) {}, onSend: (_) {}, onClose: () {}),
        ),
      ),
    );
    await speech.start();
    await tester.pump();
    expect(find.text(permissionMessage), findsOneWidget);
    expect(find.text('Open Settings'), findsOneWidget);
  });

  testWidgets('on a small phone with large text the whole message shows and nothing overflows', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final speech = SpeechInputController(recognizer: _FakeRecognizer()..permission = false);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.6)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SpeechInputPanel(controller: speech, onInsert: (_) {}, onSend: (_) {}, onClose: () {}),
            ),
          ),
        ),
      ),
    );
    await speech.start();
    await tester.pump();

    expect(tester.takeException(), isNull);
    final message = tester.widget<Text>(find.text(permissionMessage));
    expect(message.maxLines, isNull);
    expect(message.overflow, isNull);
    expect(find.text('Open Settings'), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
  });

  test('the permission message asks politely, and names speech recognition on iOS', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(permissionMessage, 'Please allow the microphone and speech recognition for Deskconn in Settings to speak.');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(permissionMessage, 'Please allow microphone access in Settings to speak.');
    debugDefaultTargetPlatformOverride = null;
  });

  test('with only the microphone turned off it says so instead of listening to nothing', () async {
    final recognizer = _FakeRecognizer()..micOff = true;
    final speech = SpeechInputController(recognizer: recognizer);
    await speech.start();
    expect(speech.problem, SpeechProblem.permission);
    expect(speech.message, permissionMessage);
    expect(speech.listening, isFalse);
    expect(recognizer.listens, isEmpty);

    recognizer.micOff = false;
    await speech.start();
    expect(speech.problem, isNull);
    expect(speech.listening, isTrue);
  });

  testWidgets('the text box and buttons line up', (tester) async {
    final speech = SpeechInputController(recognizer: _FakeRecognizer());
    speech.text.text = 'hello';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SpeechInputPanel(controller: speech, onInsert: (_) {}, onSend: (_) {}, onClose: () {}),
          ),
        ),
      ),
    );

    final insert = tester.getRect(find.widgetWithText(OutlinedButton, 'Insert'));
    final send = tester.getRect(find.widgetWithText(FilledButton, 'Send'));
    final close = tester.getRect(find.byTooltip('Close'));
    final field = tester.getRect(find.byType(TextField));
    expect(insert.height, send.height);
    expect(insert.center.dy, send.center.dy);
    expect(close.center.dy, send.center.dy);
    expect(send.right, field.right);
    expect(close.left, field.left);
  });

  test('a second tap while listening is still starting does not start a second listen', () async {
    final recognizer = _FakeRecognizer();
    final speech = SpeechInputController(recognizer: recognizer);
    await Future.wait([speech.start(), speech.start()]);
    expect(recognizer.listens, [true]);
    expect(speech.listening, isTrue);
  });

  test('a late error after stopping does not show a message', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    await speech.stop();
    recognizer.onError!('error_server_disconnected', true);
    expect(speech.message, isNull);
    expect(speech.problem, isNull);
    expect(speech.listening, isFalse);
  });

  test('discarding while listening is starting cancels the mic and hides late errors', () async {
    final gate = Completer<void>();
    final recognizer = _FakeRecognizer()..listenGate = gate.future;
    final speech = controllerFor(recognizer);
    final starting = speech.start();
    await afterRestart();
    await speech.discard();
    gate.complete();
    await starting;

    expect(speech.listening, isFalse);
    expect(speech.message, isNull);
    expect(recognizer.cancels, 2);

    final failingGate = Completer<void>();
    final failing = _FakeRecognizer()
      ..listenGate = failingGate.future
      ..listenError = StateError('boom');
    final speech2 = controllerFor(failing);
    final starting2 = speech2.start();
    await afterRestart();
    await speech2.discard();
    failingGate.complete();
    await starting2;

    expect(speech2.listening, isFalse);
    expect(speech2.message, isNull);
    expect(speech2.problem, isNull);
  });

  test('discarding while permission is checked never starts listening', () async {
    final gate = Completer<void>();
    final recognizer = _FakeRecognizer()..permissionGate = gate.future;
    final speech = controllerFor(recognizer);
    final starting = speech.start();
    await afterRestart();
    await speech.discard();
    gate.complete();
    await starting;

    expect(recognizer.listens, isEmpty);
    expect(speech.listening, isFalse);
  });

  test('starting again right after stopping waits for the previous stop to finish', () async {
    final gate = Completer<void>();
    final recognizer = _FakeRecognizer()..stopGate = gate.future;
    final speech = controllerFor(recognizer);
    await speech.start();
    final stopping = speech.stop();
    final restarting = speech.start();
    await afterRestart();
    expect(recognizer.listens, hasLength(1));

    gate.complete();
    await Future.wait([stopping, restarting]);
    expect(recognizer.listens, hasLength(2));
    expect(speech.listening, isTrue);
  });

  for (final discard in [true, false]) {
    test(
      'a restart that finishes late after ${discard ? 'discarding' : 'stopping'} leaves the next listen on',
      () async {
        final gate = Completer<void>();
        final recognizer = _FakeRecognizer();
        final speech = controllerFor(recognizer);
        await speech.start();
        recognizer.listenGate = gate.future;
        recognizer.onStatus!('done');
        await afterRestart();
        expect(recognizer.listens, hasLength(2));

        await (discard ? speech.discard() : speech.stop());
        recognizer.listenGate = null;
        final starting = speech.start();
        await afterRestart();
        expect(recognizer.listens, hasLength(2));
        gate.complete();
        await starting;
        await afterRestart();

        expect(recognizer.calls.last, 'listen');
        expect(speech.listening, isTrue);
        recognizer.onResult!('still here');
        expect(speech.text.text, 'still here');
      },
    );
  }

  test('the last words arriving while listening starts again are kept', () async {
    final gate = Completer<void>();
    final recognizer = _FakeRecognizer()..stopGate = gate.future;
    final speech = controllerFor(recognizer);
    await speech.start();
    recognizer.onResult!('git status');
    final stopping = speech.stop();
    final restarting = speech.start();
    await afterRestart();
    recognizer.onResult!('git status please');
    gate.complete();
    await Future.wait([stopping, restarting]);

    expect(speech.text.text, 'git status please');
    recognizer.onResult!('now');
    expect(speech.text.text, 'git status please now');
  });

  test('a stop that fails does not keep listening from starting again', () async {
    final gate = Completer<void>();
    final recognizer = _FakeRecognizer()..stopGate = gate.future;
    final speech = controllerFor(recognizer);
    await speech.start();
    final stopping = expectLater(speech.stop(), throwsStateError);
    final restarting = speech.start();
    gate.completeError(StateError('stop failed'));
    await stopping;
    await restarting;

    expect(recognizer.listens, hasLength(2));
    expect(speech.listening, isTrue);
  });

  test('the last words arriving after the stop returned are not repeated', () async {
    final recognizer = _FakeRecognizer();
    final speech = SpeechInputController(
      recognizer: recognizer,
      restartDelay: const Duration(milliseconds: 60),
      clock: () => now,
    );
    await speech.start();
    recognizer.onResult!('git status');
    await speech.stop();
    final restarting = speech.start();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(recognizer.listens, hasLength(1));
    recognizer.onResult!('git status please');
    await restarting;
    expect(recognizer.listens, hasLength(2));
    expect(speech.text.text, 'git status please');
  });

  test('a stopped session does not end the next one later', () async {
    final recognizer = _FakeRecognizer();
    final speech = SpeechInputController(
      recognizer: recognizer,
      restartDelay: Duration.zero,
      doneTimeout: const Duration(milliseconds: 30),
      clock: () => now,
    );
    await speech.start();
    recognizer.onStatus!('notListening');
    await speech.discard();
    await speech.start();
    recognizer.onStatus!('listening');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(recognizer.listens, hasLength(2));
  });

  test('a closed box does not turn off the mic of the box opened after it', () async {
    final gate = Completer<void>();
    final recognizer = _FakeRecognizer()..listenGate = gate.future;
    final closed = SpeechInputController(recognizer: recognizer, restartDelay: Duration.zero, clock: () => now);
    final starting = closed.start();
    await afterRestart();
    await closed.discard();
    closed.dispose();
    recognizer.listenGate = null;
    final speech = controllerFor(recognizer);
    await speech.start();
    gate.complete();
    await starting;
    expect(recognizer.calls.last, 'listen');
  });

  test('a tap after stopping a start that is still running listens again', () async {
    final gate = Completer<void>();
    final recognizer = _FakeRecognizer()..listenGate = gate.future;
    final speech = controllerFor(recognizer);
    final first = speech.start();
    await afterRestart();
    await speech.stop();
    recognizer.listenGate = null;
    final second = speech.start();
    gate.complete();
    await Future.wait([first, second]);
    expect(recognizer.calls.last, 'listen');
    expect(speech.listening, isTrue);
  });

  test('an error behind the silence limit still says why listening ended', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    now = now.add(const Duration(seconds: 11));
    recognizer.onStatus!('done');
    expect(speech.listening, isFalse);
    recognizer.onError!('error_network', true);
    expect(speech.problem, SpeechProblem.failed);
  });

  test('an unchanged result does not move the cursor or notify listeners', () async {
    final recognizer = _FakeRecognizer();
    final speech = controllerFor(recognizer);
    await speech.start();
    recognizer.onResult!('hello world');
    speech.text.selection = const TextSelection.collapsed(offset: 5);
    final before = speech.heard.value;

    recognizer.onResult!('hello world');
    expect(speech.heard.value, before);
    expect(speech.text.selection.baseOffset, 5);
  });

  test('closing the box while the permission check runs is harmless', () async {
    final speech = SpeechInputController(recognizer: _FakeRecognizer()..permission = false);
    final starting = speech.start();
    speech.dispose();
    await starting;
  });

  testWidgets('the keyboard stays down when the box opens and comes up when the field is tapped', (tester) async {
    final speech = SpeechInputController(recognizer: _FakeRecognizer());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpeechInputPanel(controller: speech, onInsert: (_) {}, onSend: (_) {}, onClose: () {}),
        ),
      ),
    );
    await tester.pump();
    final field = tester.widget<EditableText>(find.byType(EditableText));
    expect(field.focusNode.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);

    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(field.focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
  });
}
