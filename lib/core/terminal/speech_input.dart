import 'dart:async';

import 'package:app_settings/app_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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
  SpeechInputController({SpeechRecognizer? recognizer}) : _recognizer = recognizer ?? PluginSpeechRecognizer() {
    text.addListener(_onTextChanged);
  }

  final SpeechRecognizer _recognizer;
  final TextEditingController text = TextEditingController();

  /// Changes each time recognized words are put in the box, so the box can scroll to them.
  final ValueNotifier<int> heard = ValueNotifier(0);

  bool _ready = false;
  bool _listening = false;
  bool _disposed = false;
  // The recognizer reports every word heard since listening started, each time. The box shows
  // [_base], the text from before, followed by those words, less the first [_consumedWords] of
  // them, which the user's own edits have already taken in.
  String _base = '';
  int _consumedWords = 0;
  String _heard = '';
  String _shown = '';
  // Results from an earlier listen, such as a late final one, belong to a session that has ended.
  int _session = 0;
  String? _message;
  SpeechProblem? _problem;

  bool get listening => _listening;

  /// Why listening stopped or couldn't start, or null.
  String? get message => _message;

  SpeechProblem? get problem => _problem;

  /// True from a tap of the mic until listening has started or failed, so a second tap meanwhile
  /// doesn't start a second listen.
  bool _starting = false;

  Future<void> start() async {
    if (_listening || _starting || _disposed) return;
    _starting = true;
    try {
      await _start();
    } finally {
      _starting = false;
    }
  }

  Future<void> _start() async {
    _setProblem(null, null);
    if (!_ready) {
      _ready = await _recognizer.initialize(onError: _onError, onStatus: _onStatus);
      if (_disposed) return;
      if (!_ready) {
        final permitted = await _recognizer.hasPermission;
        if (_disposed) return;
        if (permitted) {
          _setProblem(SpeechProblem.unavailable, 'Speech recognition isn\'t available on this phone.');
        } else {
          _setProblem(SpeechProblem.permission, permissionMessage);
        }
        return;
      }
    }
    // On iOS, with speech recognition allowed, the plugin's initialize succeeds without looking at
    // the microphone, and listening then hears nothing. Its permission check covers both, and is
    // made each time, as either can be turned off in Settings.
    final permitted = await _recognizer.hasPermission;
    if (_disposed) return;
    if (!permitted) return _setProblem(SpeechProblem.permission, permissionMessage);
    final session = ++_session;
    _base = text.text.trimRight();
    _consumedWords = 0;
    _heard = '';
    void onResult(String words) => _onResult(session, words);
    _listening = true;
    notifyListeners();
    try {
      await _recognizer.listen(onDevice: true, onResult: onResult);
    } on PlatformException catch (e) {
      // iOS reports that on-device recognition isn't available here instead of falling back.
      if (e.code != 'onDeviceError') return _failed();
      try {
        await _recognizer.listen(onDevice: false, onResult: onResult);
      } catch (_) {
        _failed();
      }
    } catch (_) {
      _failed();
    }
  }

  Future<void> stop() async {
    if (!_listening) return;
    await _recognizer.stop();
  }

  /// Stops listening and forgets the text.
  Future<void> discard() async {
    _session++;
    text.clear();
    _setProblem(null, null);
    if (_listening) {
      _listening = false;
      notifyListeners();
      await _recognizer.cancel();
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
    _heard = words;
    // By count, not by text, as the recognizer may still change words it has already reported.
    final fresh = _words(words).skip(_consumedWords).join(' ');
    final joined = fresh.isEmpty ? _base : (_base.isEmpty ? fresh : '$_base $fresh');
    _shown = joined;
    text.value = TextEditingValue(
      text: joined,
      selection: TextSelection.collapsed(offset: joined.length),
    );
    heard.value++;
  }

  void _onStatus(String status) {
    if (_disposed) return;
    if (status == 'done' || status == 'notListening' || status == 'doneNoResult') {
      if (!_listening) return;
      _listening = false;
      notifyListeners();
    }
  }

  void _onError(String error, bool permanent) {
    if (_disposed) return;
    _listening = false;
    switch (error) {
      // Nothing was heard before the pause: the text stays and the mic can be tapped again.
      case 'error_no_match' || 'error_speech_timeout':
        notifyListeners();
      case 'error_permission' || 'error_insufficient_permissions':
        _setProblem(SpeechProblem.permission, permissionMessage);
      case 'error_language_unavailable' || 'error_language_not_supported':
        _setProblem(SpeechProblem.unavailable, 'Speech recognition isn\'t available for this language on this phone.');
      case 'error_network' || 'error_network_timeout' || 'error_server_disconnected':
        _setProblem(SpeechProblem.failed, 'Speech recognition needs a connection on this phone. Try again online.');
      default:
        _setProblem(SpeechProblem.failed, 'Speech recognition stopped. Tap the mic to try again.');
    }
  }

  void _failed() {
    _listening = false;
    _setProblem(SpeechProblem.failed, 'Couldn\'t start listening. Tap the mic to try again.');
  }

  void _setProblem(SpeechProblem? problem, String? message) {
    _problem = problem;
    _message = message;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_listening) unawaited(_recognizer.cancel());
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
