import 'dart:async';

import 'package:app_settings/app_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'package:deskconn_mobile_app/theme/terminal_colors.dart';

import 'terminal_theme.dart';

/// The phone's own speech recognizer, behind an interface so tests can use a fake.
abstract class SpeechRecognizer {
  /// Whether recognition can be used. False when the phone has none, or the microphone or speech
  /// recognition permission was refused. Asks for the permissions the first time.
  Future<bool> initialize({
    required void Function(String error, bool permanent) onError,
    required void Function(String status) onStatus,
  });

  Future<bool> get hasPermission;

  /// Listens until a pause or [stop]. On iOS, asking for [onDevice] where it isn't available
  /// throws a [PlatformException] with the code `onDeviceError`.
  Future<void> listen({required bool onDevice, required void Function(String words) onResult});

  Future<void> stop();

  Future<void> cancel();
}

class PluginSpeechRecognizer implements SpeechRecognizer {
  final SpeechToText _speech = SpeechToText();

  @override
  Future<bool> initialize({
    required void Function(String error, bool permanent) onError,
    required void Function(String status) onStatus,
  }) {
    void errors(SpeechRecognitionError error) => onError(error.errorMsg, error.permanent);
    // The plugin is one object for the whole app and keeps the listeners from its first successful
    // initialize, so each speech box sets its own.
    _speech.errorListener = errors;
    _speech.statusListener = onStatus;
    return _speech.initialize(onError: errors, onStatus: onStatus);
  }

  @override
  Future<bool> get hasPermission => _speech.hasPermission;

  @override
  Future<void> listen({required bool onDevice, required void Function(String words) onResult}) async {
    await _speech.listen(
      onResult: (result) => onResult(result.recognizedWords),
      listenOptions: SpeechListenOptions(
        onDevice: onDevice,
        partialResults: true,
        listenMode: ListenMode.dictation,
        cancelOnError: true,
      ),
    );
  }

  @override
  Future<void> stop() => _speech.stop();

  @override
  Future<void> cancel() => _speech.cancel();
}

/// Asks for the permissions speaking needs. iOS has a separate switch for speech recognition,
/// next to the microphone's, which is easy to miss.
String get permissionMessage => defaultTargetPlatform == TargetPlatform.iOS
    ? 'Please allow the microphone and speech recognition for Deskconn in Settings to speak.'
    : 'Please allow microphone access in Settings to speak.';

/// What went wrong, so the box can offer the right way out.
enum SpeechProblem { permission, unavailable, failed }

/// The speech box's state: the text so far, which the user can edit, and whether it's listening.
/// Each time listening starts, new words are added after the text already there.
class SpeechInputController extends ChangeNotifier {
  SpeechInputController({
    SpeechRecognizer? recognizer,
    this.restartDelay = const Duration(milliseconds: 400),
    this.doneTimeout = const Duration(seconds: 3),
    this.silenceLimit = const Duration(seconds: 10),
    DateTime Function()? clock,
  }) : _recognizer = recognizer ?? PluginSpeechRecognizer(),
       _clock = clock ?? DateTime.now {
    text.addListener(_onTextChanged);
  }

  final SpeechRecognizer _recognizer;
  final DateTime Function() _clock;

  /// How long after the recognizer stops at a pause it is started again.
  final Duration restartDelay;

  /// How long listening goes on with nothing heard before it stops by itself.
  final Duration silenceLimit;

  /// How long after "notListening" a session counts as ended if "done" hasn't come. The plugin
  /// holds "done" back until the final result, which it forces after about two seconds.
  final Duration doneTimeout;

  final TextEditingController text = TextEditingController();

  /// Changes each time recognized words are put in the box, so the box can scroll to them.
  final ValueNotifier<int> heard = ValueNotifier(0);

  bool _ready = false;
  bool _disposed = false;

  // Android's recognizer stops after a short pause, and iOS's after a while. The user's tap means
  // "listen until I say stop", so [_wanted] lasts from the tap until the next one, closing the
  // box, an error, or [silenceLimit] with nothing heard; [_active] is the recognizer's own state,
  // and each time it stops meanwhile, it's started again.
  bool _wanted = false;
  bool _active = false;
  Future<void>? _stopping;
  Future<void>? _launching;
  Timer? _restart;
  Timer? _doneFallback;
  DateTime _lastHeard = DateTime.fromMillisecondsSinceEpoch(0);
  // Where on-device recognition was refused once (iOS), restarts go straight to the ordinary one.
  bool _onDevice = true;

  // The recognizer reports every word heard since listening started, each time. The box shows
  // [_base], the text from before, followed by those words, less the first [_consumedWords] of
  // them, which the user's own edits have already taken in.
  String _base = '';
  int _consumedWords = 0;
  String _heard = '';
  String _shown = '';
  // Results from an earlier listen, such as a late final one, belong to a session that has ended.
  int _session = 0;
  int _startAttempt = 0;
  bool _stoppedByUser = false;
  final _sinceStop = Stopwatch();
  static SpeechInputController? _micOwner;
  String? _message;
  SpeechProblem? _problem;

  /// Whether the box is listening, through the recognizer's own pauses and restarts.
  bool get listening => _wanted;

  /// Why listening stopped or couldn't start, or null.
  String? get message => _message;

  SpeechProblem? get problem => _problem;

  /// True from a tap of the mic until listening has started or failed, so a second tap meanwhile
  /// doesn't start a second listen.
  bool _starting = false;

  Future<void> start() async {
    if (_wanted || _starting || _disposed) return;
    final attempt = ++_startAttempt;
    _starting = true;
    try {
      await _start(attempt);
    } finally {
      if (attempt == _startAttempt) _starting = false;
    }
  }

  Future<void> _start(int attempt) async {
    _setProblem(null, null);
    if (_stopping != null) {
      try {
        await _stopping;
      } catch (_) {}
      if (_disposed || attempt != _startAttempt) return;
    }
    if (_sinceStop.isRunning) {
      final remaining = restartDelay - _sinceStop.elapsed;
      _sinceStop.stop();
      if (remaining > Duration.zero) await Future<void>.delayed(remaining);
      if (_disposed || attempt != _startAttempt) return;
    }
    if (!_ready) {
      _ready = await _recognizer.initialize(onError: _onError, onStatus: _onStatus);
      if (_disposed || attempt != _startAttempt) return;
      if (!_ready) {
        final permitted = await _recognizer.hasPermission;
        if (_disposed || attempt != _startAttempt) return;
        if (permitted) {
          _setProblem(SpeechProblem.unavailable, 'Speech recognition isn\'t available on this phone.');
        } else {
          _setProblem(SpeechProblem.permission, permissionMessage);
        }
        return;
      }
    }
    final permitted = await _recognizer.hasPermission;
    if (_disposed || attempt != _startAttempt) return;
    if (!permitted) return _setProblem(SpeechProblem.permission, permissionMessage);
    _wanted = true;
    _starting = false;
    _stoppedByUser = false;
    _lastHeard = _clock();
    notifyListeners();
    await _listen();
  }

  Future<void> _listen() async {
    final session = ++_session;
    _doneFallback?.cancel();
    while (_launching != null) {
      await _launching;
    }
    if (_disposed || !_wanted || session != _session) return;
    await (_launching = _launch(session).whenComplete(() => _launching = null));
  }

  Future<void> _launch(int session) async {
    _base = text.text.trimRight();
    _consumedWords = 0;
    _heard = '';
    void onResult(String words) => _onResult(session, words);
    _active = true;
    _micOwner = this;
    try {
      await _recognizer.listen(onDevice: _onDevice, onResult: onResult);
    } on PlatformException catch (e) {
      if (_disposed || !_wanted || session != _session) {
        _active = false;
        return;
      }
      if (e.code != 'onDeviceError' || !_onDevice) return _failed();
      _onDevice = false;
      try {
        await _recognizer.listen(onDevice: false, onResult: onResult);
      } catch (_) {
        if (_disposed || !_wanted || session != _session) {
          _active = false;
          return;
        }
        _failed();
      }
    } catch (_) {
      if (_disposed || !_wanted || session != _session) {
        _active = false;
        return;
      }
      _failed();
    }
    if (_disposed || !_wanted || session != _session) {
      _active = false;
      if (!identical(_micOwner, this)) return;
      _micOwner = null;
      try {
        await _recognizer.cancel();
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    if (!_wanted) return;
    _wanted = false;
    _stoppedByUser = true;
    _restart?.cancel();
    _doneFallback?.cancel();
    notifyListeners();
    if (_active) {
      _sinceStop
        ..reset()
        ..start();
      final stopping = _recognizer.stop();
      _stopping = stopping;
      try {
        await stopping;
      } finally {
        if (identical(_stopping, stopping)) _stopping = null;
      }
    }
  }

  Future<void> discard() async {
    _session++;
    _startAttempt++;
    _starting = false;
    _stoppedByUser = true;
    _wanted = false;
    _restart?.cancel();
    _doneFallback?.cancel();
    _heard = '';
    _consumedWords = 0;
    text.clear();
    _setProblem(null, null);
    if (_active) {
      _active = false;
      final stopping = _recognizer.cancel();
      _stopping = stopping;
      try {
        await stopping;
      } finally {
        if (identical(_stopping, stopping)) _stopping = null;
      }
    }
  }

  /// The user changed the text: keep their version, and add only the words heard from now on.
  void _onTextChanged() {
    if (text.text == _shown) return;
    _shown = text.text;
    _base = text.text.trimRight();
    _consumedWords = _words(_heard).length;
  }

  static List<String> _words(String text) => text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

  void _onResult(int session, String words) {
    if (_disposed || session != _session) return;
    if (words.trim().isNotEmpty && words != _heard) _lastHeard = _clock();
    _heard = words;
    // By count, not by text, as the recognizer may still change words it has already reported.
    final fresh = _words(words).skip(_consumedWords).join(' ');
    final joined = fresh.isEmpty ? _base : (_base.isEmpty ? fresh : '$_base $fresh');
    if (joined == _shown) return;
    _shown = joined;
    text.value = TextEditingValue(
      text: joined,
      selection: TextSelection.collapsed(offset: joined.length),
    );
    heard.value++;
  }

  void _onStatus(String status) {
    if (_disposed) return;
    // "notListening" comes before the session's final result, and "done" after it.
    if (status == 'done' || status == 'doneNoResult') return _ended();
    if (status == 'notListening' && _active) {
      _doneFallback?.cancel();
      _doneFallback = Timer(doneTimeout, _ended);
    }
  }

  /// The recognizer stopped by itself, at a pause: listen again while the user still wants to.
  /// A session ends once: a second end signal from it, such as "done" after "nothing heard", is
  /// ignored until the next session has started.
  void _ended() {
    _doneFallback?.cancel();
    if (!_active) return;
    _active = false;
    if (!_wanted || (_restart?.isActive ?? false)) return;
    if (_clock().difference(_lastHeard) >= silenceLimit) {
      _wanted = false;
      notifyListeners();
      return;
    }
    _restart = Timer(restartDelay, () {
      if (_wanted && !_active && !_disposed) unawaited(_listen());
    });
  }

  void _onError(String error, bool permanent) {
    if (_disposed || _stoppedByUser) return;
    switch (error) {
      // Nothing was heard before the pause: listen again, as after any pause.
      case 'error_no_match' || 'error_speech_timeout':
        _ended();
        return;
      case 'error_permission' || 'error_insufficient_permissions':
        _stopWith(SpeechProblem.permission, permissionMessage);
      case 'error_language_unavailable' || 'error_language_not_supported':
        _stopWith(SpeechProblem.unavailable, 'Speech recognition isn\'t available for this language on this phone.');
      case 'error_network' || 'error_network_timeout' || 'error_server_disconnected':
        _stopWith(SpeechProblem.failed, 'Speech recognition needs a connection on this phone. Try again online.');
      default:
        _stopWith(SpeechProblem.failed, 'Speech recognition stopped. Tap the mic to try again.');
    }
  }

  void _failed() => _stopWith(SpeechProblem.failed, 'Couldn\'t start listening. Tap the mic to try again.');

  void _stopWith(SpeechProblem problem, String message) {
    _wanted = false;
    _active = false;
    _restart?.cancel();
    _doneFallback?.cancel();
    _setProblem(problem, message);
  }

  void _setProblem(SpeechProblem? problem, String? message) {
    _problem = problem;
    _message = message;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _wanted = false;
    _restart?.cancel();
    _doneFallback?.cancel();
    if (_active) unawaited(_recognizer.cancel());
    text.dispose();
    heard.dispose();
    super.dispose();
  }
}

/// The note shown once, before the mic is first used.
const String speechPrivacyNoteKey = 'speech_input_note_seen';

Future<bool> confirmSpeechPrivacyNote(BuildContext context) async {
  final prefs = await SharedPreferences.getInstance();
  if (prefs.getBool(speechPrivacyNoteKey) ?? false) return true;
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Speak to the terminal'),
      content: const Text(
        'Your phone turns what you say into text, which you can correct before it is sent. '
        'Where your phone can\'t do that itself, it may send the audio to its speech service, '
        'such as Google or Apple.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Continue')),
      ],
    ),
  );
  if (ok != true) return false;
  await prefs.setBool(speechPrivacyNoteKey, true);
  return true;
}

/// The box above the terminal's keys where spoken words appear. Nothing reaches the terminal
/// until Insert or Send is tapped.
class SpeechInputPanel extends StatefulWidget {
  final SpeechInputController controller;
  final void Function(String text) onInsert;
  final void Function(String text) onSend;
  final VoidCallback onClose;

  const SpeechInputPanel({
    super.key,
    required this.controller,
    required this.onInsert,
    required this.onSend,
    required this.onClose,
  });

  @override
  State<SpeechInputPanel> createState() => _SpeechInputPanelState();
}

class _SpeechInputPanelState extends State<SpeechInputPanel> {
  final ScrollController _scroll = ScrollController();

  SpeechInputController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.heard.addListener(_showNewest);
  }

  @override
  void didUpdateWidget(SpeechInputPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.heard.removeListener(_showNewest);
      controller.heard.addListener(_showNewest);
    }
  }

  @override
  void dispose() {
    controller.heard.removeListener(_showNewest);
    _scroll.dispose();
    super.dispose();
  }

  // Insert and Send share a size and shape, so they line up whatever their labels.
  static const double _buttonHeight = 36;
  static const double _buttonWidth = 84;
  static const EdgeInsets _buttonPadding = EdgeInsets.symmetric(horizontal: 16);
  static final OutlinedBorder _shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
  static final Color _disabled = DeskconnTerminal.muted.withValues(alpha: 0.6);
  static final Color _disabledBorder = DeskconnTerminal.border.withValues(alpha: 0.5);

  static OutlineInputBorder _border(Color color) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: BorderSide(color: color),
  );

  /// Keeps the newest words in view as they're spoken, once the text is taller than the box.
  void _showNewest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: DeskconnTerminal.bar,
        border: Border(top: BorderSide(color: DeskconnTerminal.border, width: 0.5)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: ListenableBuilder(
        listenable: Listenable.merge([controller, controller.text]),
        builder: (context, _) {
          final hasText = controller.text.text.trim().isNotEmpty;
          final message = controller.message;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: controller.text,
                scrollController: _scroll,
                minLines: 1,
                maxLines: 4,
                style: const TextStyle(color: DeskconnTerminal.text, fontSize: 15),
                cursorColor: kTerminalAccent,
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: DeskconnTerminal.surface,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: _border(DeskconnTerminal.border),
                  enabledBorder: _border(DeskconnTerminal.border),
                  focusedBorder: _border(kTerminalAccent),
                  hintText: controller.listening ? 'Speak now…' : 'Tap the mic to speak',
                  hintStyle: const TextStyle(color: DeskconnTerminal.muted),
                ),
              ),
              // A problem gets its own full-width line, so the whole message shows.
              if (message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 1),
                            child: Icon(Icons.error_outline_rounded, size: 16, color: DeskconnTerminal.error),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(message, style: const TextStyle(color: DeskconnTerminal.error, fontSize: 13)),
                          ),
                        ],
                      ),
                      if (controller.problem == SpeechProblem.permission)
                        Padding(
                          padding: const EdgeInsets.only(left: 22, top: 2),
                          child: TextButton(
                            onPressed: () => unawaited(AppSettings.openAppSettings()),
                            style: TextButton.styleFrom(
                              foregroundColor: kTerminalAccent,
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(0, 32),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('Open Settings'),
                          ),
                        ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: widget.onClose,
                      tooltip: 'Close',
                      style: IconButton.styleFrom(
                        fixedSize: const Size(_buttonHeight, _buttonHeight),
                        minimumSize: const Size(_buttonHeight, _buttonHeight),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(Icons.close_rounded, size: 20, color: DeskconnTerminal.muted),
                    ),
                    const SizedBox(width: 8),
                    // Wraps onto two lines rather than overflow on a narrow phone with large text.
                    Expanded(
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton(
                            onPressed: hasText ? () => widget.onInsert(controller.text.text.trim()) : null,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: DeskconnTerminal.text,
                              disabledForegroundColor: _disabled,
                              side: BorderSide(color: hasText ? DeskconnTerminal.border : _disabledBorder),
                              shape: _shape,
                              minimumSize: const Size(_buttonWidth, _buttonHeight),
                              padding: _buttonPadding,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('Insert'),
                          ),
                          FilledButton(
                            onPressed: hasText ? () => widget.onSend(controller.text.text.trim()) : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: kTerminalAccent,
                              foregroundColor: DeskconnTerminal.foreground,
                              disabledBackgroundColor: DeskconnTerminal.surface,
                              disabledForegroundColor: _disabled,
                              shape: _shape,
                              minimumSize: const Size(_buttonWidth, _buttonHeight),
                              padding: _buttonPadding,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: const Text('Send'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
