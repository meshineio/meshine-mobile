import 'package:deskconn_mobile_app/core/background/open_target.dart';
import 'package:deskconn_mobile_app/core/background/background_suspender.dart';
import 'package:deskconn_mobile_app/core/app_foreground.dart';

import 'dart:async';
import 'dart:ui';

import 'package:deskconn_mobile_app/core/constants.dart';
import 'package:deskconn_mobile_app/core/device/device_identity.dart';
import 'package:deskconn_mobile_app/core/network/connectivity_service.dart';
import 'package:deskconn_mobile_app/core/share/share_service.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_background_service.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_registry.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_screen.dart';
import 'package:deskconn_mobile_app/core/wamp/cloud_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/cloud_protocol.dart';
import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/last_used_realm_store.dart';
import 'package:deskconn_mobile_app/providers/auth_provider.dart';
import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/providers/theme_provider.dart';
import 'package:deskconn_mobile_app/screens/desktop_details_screen.dart';
import 'package:deskconn_mobile_app/screens/desktop_list_screen.dart';
import 'package:deskconn_mobile_app/screens/restoring_machines_screen.dart';
import 'package:deskconn_mobile_app/screens/share_upload_screen.dart';
import 'package:deskconn_mobile_app/screens/sign_in_screen.dart';
import 'package:deskconn_mobile_app/theme/app_theme.dart';
import 'package:deskconn_mobile_app/theme/legacy_material_theme.dart';
import 'package:deskconn_mobile_app/theme/motion.dart';
import 'package:deskconn_mobile_app/theme/system_ui.dart';
import 'package:deskconn_mobile_app/theme/typography.dart';
import 'package:deskconn_mobile_app/widgets/exit_guard.dart';
import 'package:deskconn_mobile_app/widgets/launch_status.dart';
import 'package:deskconn_mobile_app/widgets/logo.dart';
import 'package:deskconn_mobile_app/widgets/offline_dialog.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:deskconn_mobile_app/core/update/update_service.dart';
import 'package:deskconn_mobile_app/firebase_options.dart';
import 'package:deskconn_mobile_app/widgets/dismiss_keyboard_on_tap.dart';
import 'package:provider/provider.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_opens.dart';
import 'package:deskconn_mobile_app/screens/terminal_open.dart';

final navigatorKey = GlobalKey<NavigatorState>();
final scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppForeground.instance.start();

  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    FirebaseCrashlytics.instance.recordFlutterFatalError(details);
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
    return true;
  };

  TerminalOpens.instance.opener = (request) async {
    final navigator = navigatorKey.currentState;
    if (navigator != null) await openFromTerminal(navigator, request);
  };

  const MethodChannel('deskconn/shell_notification').setMethodCallHandler((call) async {
    final realm = (call.arguments as Map?)?.entries
        .firstWhere((e) => e.key == 'realm', orElse: () => const MapEntry('realm', null))
        .value
        ?.toString();

    switch (call.method) {
      case 'closeTerminal':
        if (realm != null) unawaited(TerminalRegistry().closeTerminal(realm));
      case 'openTerminal':
        if (realm != null) {
          final group = TerminalRegistry().getActive(realm);
          if (group != null) {
            final sample = group.tabs.first.controller.config;
            navigatorKey.currentState?.push(
              MaterialPageRoute(
                builder: (_) =>
                    TerminalScreen(realm: realm, desktopName: sample.desktopName, webRtcEnabled: sample.webRtcEnabled),
              ),
            );
          }
        }
    }
  });

  // A broken preferences store must not keep the app from starting: fall back to System Default.
  final themeMode = await ThemeProvider.loadSavedMode().catchError((_) => ThemeMode.system);
  CloudConnectionManager().protocol = await CloudProtocol.loadSaved().catchError((_) => CloudProtocol.automatic);
  runApp(DeskconnApp(initialThemeMode: themeMode));

  unawaited(_initializeAppServices());
}

Future<void> _initializeAppServices() async {
  try {
    await initializeDesktopSessionBackgroundService();
    await ShareService.instance.initialize();
    // The foreground service runs only while a desktop session is open, not for the app's lifetime.
    DesktopSessionForeground.instance.start();
    await BackgroundSuspender.instance.start();
  } catch (e) {
    debugPrint('App service initialization failed: $e');
  }
}

class DeskconnApp extends StatelessWidget {
  const DeskconnApp({super.key, this.initialThemeMode = ThemeMode.system});

  final ThemeMode initialThemeMode;

  @override
  Widget build(BuildContext context) {
    // Wrap the entire app in DismissKeyboardOnTap to enable keyboard dismissal
    // anywhere in the app when users tap outside of input fields
    return DismissKeyboardOnTap(
      child: MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AuthProvider()),
          ChangeNotifierProvider(create: (_) => SessionProvider()),
          ChangeNotifierProvider(create: (_) => ThemeProvider(initialMode: initialThemeMode)),
        ],
        child: Consumer<ThemeProvider>(
          builder: (context, theme, _) {
            return MaterialApp(
              navigatorKey: navigatorKey,
              scaffoldMessengerKey: scaffoldMessengerKey,
              debugShowCheckedModeBanner: false,
              theme: DeskconnTheme.light(),
              darkTheme: DeskconnTheme.dark(),
              themeMode: theme.mode,
              onNavigationNotification: keepFrameworkHandlingBack,
              builder: (context, child) {
                final brightness = Theme.of(context).brightness;

                return AnnotatedRegion<SystemUiOverlayStyle>(
                  value: DeskconnSystemUi.overlayStyle(brightness),
                  child: AppLifetime(
                    navigatorKey: navigatorKey,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        LegacyMaterialTheme(child: child ?? const SizedBox.shrink()),
                        // Over every screen: what the terminals asked to open meanwhile.
                        TerminalOpenBanner(opens: TerminalOpens.instance),
                      ],
                    ),
                  ),
                );
              },
              home: const AppBootstrap(),
            );
          },
        ),
      ),
    );
  }
}

class _SplashContent extends StatelessWidget {
  const _SplashContent({this.status});

  final Widget? status;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: DeskconnMotion.reduce(context) ? Duration.zero : DeskconnMotion.normal,
      curve: DeskconnMotion.standard,
      builder: (context, opacity, child) => Opacity(opacity: opacity, child: child),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const DeskconnLogo(size: 44),
          const SizedBox(height: 16),
          Text('Deskconn', style: DeskconnTypography.title(context)),
          const SizedBox(height: 40),
          status ?? const SizedBox(height: 24, width: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
        ],
      ),
    );
  }
}

class AppLifetime extends StatefulWidget {
  const AppLifetime({super.key, required this.navigatorKey, required this.child});

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  State<AppLifetime> createState() => _AppLifetimeState();
}

class _AppLifetimeState extends State<AppLifetime> with WidgetsBindingObserver {
  bool _wasOffline = false;

  @override
  void initState() {
    super.initState();
    _wasOffline = !ConnectivityService().hasConnection;
    if (_wasOffline) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _wasOffline) _showOfflineDialog();
      });
    }
    ConnectivityService().addListener(_handleConnectivityChange);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ConnectivityService().removeListener(_handleConnectivityChange);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(ConnectivityService().refresh());
    unawaited(DesktopConnectionManager().verifyConnections());
  }

  void _handleConnectivityChange() {
    final hasConnection = ConnectivityService().hasConnection;
    if (!hasConnection && !_wasOffline) {
      _showOfflineDialog();
    } else if (hasConnection && _wasOffline && mounted) {
      final session = context.read<SessionProvider>();
      if (session.loggedIn) unawaited(session.loadDesktops());
    }
    _wasOffline = !hasConnection;
  }

  void _showOfflineDialog() {
    final ctx = widget.navigatorKey.currentContext;
    if (ctx == null) return;
    unawaited(
      showDialog<void>(
        context: ctx,
        barrierDismissible: false,
        builder: (_) => OfflineDialog(
          connectivity: ConnectivityService(),
          isOnline: () => ConnectivityService().hasConnection,
          recheck: ConnectivityService().refresh,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class AppBootstrap extends StatefulWidget {
  const AppBootstrap({super.key});

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  late final Future<void> _initialization;
  Map<String, String>? _desktopNames;
  bool _handlingSharedFiles = false;
  Map<String, dynamic>? _autoOpenDesktop;
  String? _aheadRealm;
  Completer<bool>? _recovery;
  bool _updateCheckStarted = false;
  static const _previewAfter = Duration(seconds: 1);
  Timer? _previewTimer;
  bool _previewReady = false;
  bool _previewEnded = !ConnectivityService().hasConnection;
  bool _previewSlow = false;
  late final StreamSubscription<void> _networkSubscription;

  @override
  void initState() {
    super.initState();
    _networkSubscription = ConnectivityService().onNetworkChanged.listen((_) {
      if (_recovery != null) _retryRestore();
    });
    final lastRealm = LastUsedRealmStore.get().catchError((Object _) => null);
    _previewTimer = Timer(_previewAfter, () async {
      if (await lastRealm != null || !mounted) return;
      setState(() => _previewReady = true);
      _previewTimer = Timer(LaunchStatus.slowAfter - _previewAfter, () {
        if (!_previewEnded) setState(() => _endPreview(slow: true));
      });
    });
    ConnectivityService().addListener(_handleConnectivityChange);
    ShareService.instance.pendingFiles.addListener(_handlePendingSharedFiles);

    final completer = Completer<void>();
    _initialization = completer.future;
    OpenTargets.instance.pending.addListener(_handleOpenTarget);
    _handleOpenTarget();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        if (!completer.isCompleted) completer.complete();
        return;
      }
      final session = context.read<SessionProvider>();
      Future<void> connectKnown() async => _connectKnownMachine(session, await lastRealm);
      try {
        session.addListener(connectKnown);
        try {
          await _restoreSession(session);
        } finally {
          session.removeListener(connectKnown);
        }
        _resolveAutoOpenDesktop(session, await lastRealm);
        if (!completer.isCompleted) completer.complete();
      } catch (e) {
        debugPrint('Session initialization failed: $e');
        if (!completer.isCompleted) completer.complete();
      }
      _startUpdateCheck();
    });
  }

  void _endPreview({bool slow = false}) {
    _previewEnded = true;
    _previewSlow = slow;
  }

  void _handleConnectivityChange() {
    setState(() {
      if (!ConnectivityService().hasConnection) _endPreview();
    });
  }

  Future<void> _restoreSession(SessionProvider session) async {
    while (true) {
      await session.initialize();
      if (!session.restoreFailed || !mounted) return;
      final recovery = Completer<bool>();
      setState(() {
        _recovery = recovery;
        _endPreview();
      });
      _startUpdateCheck();
      final retry = await recovery.future;
      if (!mounted) return;
      setState(() => _recovery = null);
      if (!retry) return;
    }
  }

  void _retryRestore() {
    final recovery = _recovery;
    if (recovery == null) {
      CloudConnectionManager().interrupt();
    } else if (!recovery.isCompleted) {
      recovery.complete(true);
    }
  }

  void _useAutomaticProtocol() {
    unawaited(CloudConnectionManager().setProtocol(CloudProtocol.automatic));
    if (_recovery != null) {
      _retryRestore();
    } else {
      setState(() {});
    }
  }

  void _skipRestore() {
    final recovery = _recovery;
    if (recovery != null && !recovery.isCompleted) recovery.complete(false);
  }

  // Mirrors the web app: skip the machine picker on launch when a
  // previously-used desktop is known, and land directly on it instead.
  // The list stays reachable afterwards via the status pill's "switch
  // machine" action, which forgets this value.
  void _resolveAutoOpenDesktop(SessionProvider session, String? lastRealm) {
    if (!mounted || !session.loggedIn) {
      _dropAhead();
      return;
    }

    Map<String, dynamic>? find(String? realm) =>
        realm == null ? null : session.desktops.where((d) => d['realm']?.toString() == realm).firstOrNull;

    _autoOpenDesktop = find(lastRealm);
    final opening = find(OpenTargets.instance.pending.value?.realm) ?? _autoOpenDesktop;
    final realm = opening?['realm']?.toString();
    if (realm != _aheadRealm) _dropAhead();
    if (realm != null) unawaited(_connectAhead(realm));
  }

  /// Connects to the machine the app is about to open while the account still signs in, as the key
  /// saved on this phone is all it takes.
  void _connectKnownMachine(SessionProvider session, String? lastRealm) {
    if (!mounted || _aheadRealm != null || session.loggedIn || session.restoreFailed) return;
    final realm = OpenTargets.instance.pending.value?.realm ?? lastRealm;
    if (realm == null || !session.knownMachines.any((d) => d['realm'] == realm)) return;
    unawaited(_connectAhead(realm, signedIn: false));
  }

  void _dropAhead() {
    final realm = _aheadRealm;
    _aheadRealm = null;
    if (realm != null) unawaited(DesktopConnectionManager().release(realm));
  }

  Future<void> _connectAhead(String realm, {bool signedIn = true}) async {
    _aheadRealm = realm;
    bool canConnect() =>
        mounted &&
        _aheadRealm == realm &&
        AppForeground.instance.isForeground.value &&
        ConnectivityService().hasConnection;
    if (!canConnect()) return;
    try {
      if (!signedIn && await SessionProvider.keyRenewalDue()) return;
      final (authId, privateKey) = await (DeviceIdentity.desktopAuthId(), DeviceIdentity.desktopPrivateKey()).wait;
      if (authId == null || privateKey == null || !canConnect()) return;
      await DesktopConnectionManager().acquire(
        realm: realm,
        authId: authId,
        privateKey: privateKey,
        webRtcEnabled: defaultWebRtcEnabled,
      );
    } catch (e) {
      debugPrint('Connecting ahead failed: $e');
    }
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    unawaited(_networkSubscription.cancel());
    ConnectivityService().removeListener(_handleConnectivityChange);
    ShareService.instance.pendingFiles.removeListener(_handlePendingSharedFiles);
    OpenTargets.instance.pending.removeListener(_handleOpenTarget);
    super.dispose();
  }

  void _startUpdateCheck() {
    if (_updateCheckStarted) return;
    _updateCheckStarted = true;
    unawaited(_checkForUpdate());
  }

  Future<void> _checkForUpdate() => UpdateService().checkForUpdate(() => scaffoldMessengerKey.currentState);

  void _syncDesktopNames(SessionProvider session) {
    final names = {
      for (final d in session.desktops)
        if (d['realm'] != null && d['name'] is String) d['realm'].toString(): d['name'] as String,
    };
    if (mapEquals(names, _desktopNames)) return;
    _desktopNames = names;
    final foreground = DesktopSessionForeground.instance;
    foreground.desktopName = (realm) => names[realm];
    WidgetsBinding.instance.addPostFrameCallback((_) => foreground.refresh());
  }

  /// A tapped notification's target that no open desktop took (see MachinePager): its desktop is
  /// opened, and opens the app.
  void _handleOpenTarget() {
    if (OpenTargets.instance.pending.value == null) return;
    // At launch, the session and desktops load first; then a desktop page may take the target.
    unawaited(
      _initialization.then((_) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _openTarget());
        WidgetsBinding.instance.scheduleFrame();
      }),
    );
  }

  void _openTarget() {
    final target = OpenTargets.instance.pending.value;
    if (target == null || !mounted) return;
    final session = context.read<SessionProvider>();
    final desktop = session.desktops.where((d) => d['realm']?.toString() == target.realm).firstOrNull;
    final navigator = navigatorKey.currentState;
    if (!session.loggedIn || desktop == null || navigator == null) {
      OpenTargets.instance.pending.value = null;
      return;
    }
    unawaited(
      navigator.pushAndRemoveUntil(MaterialPageRoute(builder: (_) => MachinePager(desktop: desktop)), (_) => false),
    );
  }

  void _handlePendingSharedFiles() {
    if (!mounted || _handlingSharedFiles) return;
    final session = context.read<SessionProvider>();
    if (!session.loggedIn || ShareService.instance.pendingFiles.value.isEmpty) {
      return;
    }
    // Set synchronously (not via setState) so a call made from build() itself
    // is reflected in that same build pass without violating Flutter's
    // no-setState-during-build rule; the deferred setState below only
    // matters for calls triggered outside of build (e.g. the pendingFiles
    // listener) and for reverting the flag once the dialog closes.
    _handlingSharedFiles = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      setState(() {});
      final files = ShareService.instance.takePendingFiles();
      if (files.isEmpty) {
        _handlingSharedFiles = false;
        if (mounted) setState(() {});
        return;
      }
      final ctx = navigatorKey.currentContext;
      if (ctx != null) {
        await showDialog<void>(
          context: ctx,
          barrierDismissible: false,
          builder: (_) => ShareUploadScreen(files: files),
        );
      }
      _handlingSharedFiles = false;
      if (mounted) setState(() {});
      if (ShareService.instance.pendingFiles.value.isNotEmpty) {
        _handlePendingSharedFiles();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _initialization,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          final failed = _recovery != null;
          final machines = context.watch<SessionProvider>().knownMachines;
          final online = ConnectivityService().hasConnection;
          final preview = online ? _previewReady && !_previewEnded : _previewReady || failed;
          if (machines.isNotEmpty && preview) {
            return RestoringMachinesScreen(machines: machines, connecting: online);
          }
          final status = online
              ? LaunchStatus(
                  failed: failed,
                  slow: _previewSlow,
                  protocol: CloudConnectionManager().protocol,
                  onRetry: _retryRestore,
                  onUseAutomatic: _useAutomaticProtocol,
                  onSignIn: _skipRestore,
                )
              : const SizedBox(height: 24);
          return Scaffold(
            body: Center(
              child: SingleChildScrollView(child: _SplashContent(status: status)),
            ),
          );
        }

        final session = context.watch<SessionProvider>();
        _syncDesktopNames(session);
        if (session.loggedIn) _handlePendingSharedFiles();
        if (_handlingSharedFiles) {
          return const Scaffold(body: Center(child: _SplashContent()));
        }
        if (!session.loggedIn) return const SignInScreen();
        final autoOpen = _autoOpenDesktop;
        return autoOpen != null ? MachinePager(desktop: autoOpen) : const DesktopListScreen();
      },
    );
  }
}
