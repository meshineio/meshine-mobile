import 'dart:convert';

import 'package:deskconn_mobile_app/core/background/background_work.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_background_service.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_controller.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_menu_button.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_registry.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_screen.dart';
import 'package:deskconn_mobile_app/core/terminal/terminal_session_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ghostty_dart_xterm/xterm.dart' show TerminalView, TerminalViewState;

class _FakeTerminalController extends TerminalController {
  _FakeTerminalController(DesktopSessionLaunchConfig config, {this.sessionId, super.previousSession})
    : super(config: config);

  @override
  final String? sessionId;

  bool disposed = false;

  @override
  bool get isActive => true;

  @override
  bool get isReady => true;

  @override
  void dispose({bool endSession = true}) => disposed = true;
}

void main() {
  testWidgets('closing a tab keeps the other tabs running', (tester) async {
    const realm = 'tabs-test-realm';
    final config = DesktopSessionLaunchConfig(
      sessionKey: 'tabs-test',
      desktopName: 'Desktop',
      realm: realm,
      authId: 'user',
      privateKey: 'key',
      webRtcEnabled: false,
    );
    final group = TerminalRegistry().groupFor(realm);
    final controllers = [for (var i = 0; i < 3; i++) _FakeTerminalController(config)];
    for (final controller in controllers) {
      group.addTab(controller);
    }
    group.selectTab(group.tabs.first.id);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalTabsView(realm: realm, desktopName: 'Desktop', webRtcEnabled: false, embedded: true),
        ),
      ),
    );
    await tester.pump();

    group.closeTab(group.tabs.first.id);
    await tester.pump();

    expect(controllers[0].disposed, isTrue);
    expect(controllers[1].disposed, isFalse);
    expect(controllers[2].disposed, isFalse);
  });

  Future<TerminalGroup> pumpTabs(WidgetTester tester, String realm) async {
    final config = DesktopSessionLaunchConfig(
      sessionKey: realm,
      desktopName: 'Desktop',
      realm: realm,
      authId: 'user',
      privateKey: 'key',
      webRtcEnabled: false,
    );
    final group = TerminalRegistry().groupFor(realm);
    for (var i = 0; i < 3; i++) {
      group.addTab(_FakeTerminalController(config));
    }
    group.selectTab(group.tabs.first.id);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalTabsView(realm: realm, desktopName: 'Desktop', webRtcEnabled: false, embedded: true),
        ),
      ),
    );
    await tester.pump();
    return group;
  }

  test('a new tab follows the session of the tab in front', () {
    final config = DesktopSessionLaunchConfig(
      sessionKey: 'front',
      desktopName: 'Desktop',
      realm: 'tabs-front',
      authId: 'user',
      privateKey: 'key',
      webRtcEnabled: false,
    );
    final group = TerminalGroup('tabs-front');
    expect(group.activeSessionId, isNull);

    final first = group.addTab(_FakeTerminalController(config, sessionId: 's1'));
    group.addTab(_FakeTerminalController(config, sessionId: 's2'));
    expect(group.activeSessionId, 's2');
    group.selectTab(first.id);
    expect(group.activeSessionId, 's1');

    final resumed = TerminalController(
      config: config,
      resume: const StoredTerminalSession(id: 's3', token: ''),
      previousSession: 's1',
    );
    expect(resumed.previousSession, 's3', reason: 'its own folder, once it has had a session');

    group.addTab(_FakeTerminalController(config, previousSession: group.activeSessionId));
    expect(group.activeSessionId, 's1', reason: 'still connecting, it will start in the same folder');
  });

  testWidgets('the terminal has no top bar and the floating button opens tabs, new tab and sessions', (tester) async {
    await pumpTabs(tester, 'tabs-menu-realm');

    expect(find.byTooltip('Sessions'), findsNothing);
    expect(find.byTooltip('New tab'), findsNothing);
    expect(find.text('Desktop'), findsNothing);

    await tester.tap(find.byTooltip('Terminal menu'));
    await tester.pumpAndSettle();
    expect(find.text('Tabs (3)'), findsOneWidget);
    expect(find.text('New tab'), findsOneWidget);
    expect(find.text('Sessions'), findsOneWidget);

    await tester.tap(find.text('Tabs (3)'));
    await tester.pumpAndSettle();
    expect(find.text('Desktop'), findsOneWidget);
  });

  testWidgets('the tab switcher includes output waiting in a burst', (tester) async {
    final group = await pumpTabs(tester, 'tabs-preview');
    final controller = group.tabs.last.controller;
    controller.writeOutputBytes(utf8.encode('build '));
    controller.writeOutputBytes(utf8.encode('finished'));
    tester.widget<TerminalMenuButton>(find.byType(TerminalMenuButton)).onTabs();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('build finished'), findsOneWidget);
  });

  testWidgets('the floating button snaps to the nearest side and remembers where it was left', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await pumpTabs(tester, 'tabs-drag-realm');
    final button = find.byTooltip('Terminal menu');
    final screen = tester.getSize(find.byType(TerminalTabsView));
    expect(tester.getCenter(button).dx, greaterThan(screen.width / 2));

    await tester.drag(button, Offset(-screen.width * 0.7, 200));
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(button).dx, TerminalMenuButton.margin);
    final saved = TerminalMenuButtonPosition.decode(
      (await SharedPreferences.getInstance()).getString(TerminalMenuButton.prefKey),
    );
    expect(saved?.right, isFalse);
    expect(saved!.y, greaterThan(0));
  });

  test('the button position survives being saved and read back', () {
    const position = TerminalMenuButtonPosition(right: false, y: 0.25);
    expect(TerminalMenuButtonPosition.decode(position.encode()), position);
    expect(TerminalMenuButtonPosition.decode('x:0.5'), isNull);
    expect(TerminalMenuButtonPosition.decode('r:2'), const TerminalMenuButtonPosition(right: true, y: 1));
    expect(TerminalMenuButtonPosition.decode(null), isNull);
  });

  Future<void> switchTo(WidgetTester tester, String title) async {
    await tester.tap(find.byTooltip('Terminal menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tabs (3)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(title).last);
    await tester.pumpAndSettle();
  }

  BuildContext? focusedContext() => FocusManager.instance.primaryFocus?.context;

  bool keyboardOpenIn(WidgetTester tester, String tabId) => tester
      .state<TerminalViewState>(find.descendant(of: find.byKey(ValueKey(tabId)), matching: find.byType(TerminalView)))
      .hasInputConnection;

  testWidgets('switching tabs with the keyboard closed keeps it closed and taps reach the new tab', (tester) async {
    final group = await pumpTabs(tester, 'tabs-closed-keyboard');
    final target = group.tabs[1];

    await switchTo(tester, target.title);

    expect(group.activeId, target.id);
    expect(
      find.descendant(of: find.byKey(ValueKey(target.id)), matching: find.byType(TerminalView)).hitTestable(),
      findsOneWidget,
    );
    expect(find.byType(TerminalView).hitTestable(), findsOneWidget);
    for (final tab in group.tabs) {
      expect(keyboardOpenIn(tester, tab.id), isFalse);
    }

    await tester.tap(find.descendant(of: find.byKey(ValueKey(target.id)), matching: find.byType(TerminalView)));
    await tester.pumpAndSettle();
    expect(keyboardOpenIn(tester, target.id), isTrue);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('switching tabs with the keyboard open moves the cursor to the new tab', (tester) async {
    final group = await pumpTabs(tester, 'tabs-open-keyboard');
    final target = group.tabs[1];
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    addTearDown(tester.view.resetViewInsets);

    await switchTo(tester, target.title);

    expect(group.activeId, target.id);
    expect(focusedContext()?.findAncestorWidgetOfExactType<Visibility>()?.key, ValueKey(target.id));
    expect(keyboardOpenIn(tester, target.id), isTrue);
  });

  test('open terminals keep their desktop connected and show in the notification', () {
    const realm = 'tabs-work-realm';
    final config = DesktopSessionLaunchConfig(
      sessionKey: 'tabs-work',
      desktopName: 'Office',
      realm: realm,
      authId: 'user',
      privateKey: 'key',
      webRtcEnabled: false,
    );
    final group = TerminalGroup(realm);

    group.addTab(_FakeTerminalController(config));
    expect(BackgroundWork.instance.keeps(realm), isTrue);
    expect(BackgroundWork.instance.items.value.last.count, 1);

    group.addTab(_FakeTerminalController(config));
    expect(BackgroundWork.instance.items.value.last.count, 2);

    for (final tab in group.tabs) {
      group.closeTab(tab.id);
    }
    expect(BackgroundWork.instance.keeps(realm), isFalse);
  });

  test('closing all tabs closes each once, as each exits on closing', () async {
    const realm = 'tabs-close-all-realm';
    final config = DesktopSessionLaunchConfig(
      sessionKey: 'tabs-close-all',
      desktopName: 'Office',
      realm: realm,
      authId: 'user',
      privateKey: 'key',
      webRtcEnabled: false,
    );
    final group = TerminalGroup(realm);
    for (var i = 0; i < 3; i++) {
      group.addTab(TerminalController(config: config));
    }

    await group.closeAll();

    expect(group.tabs, isEmpty);
    expect(BackgroundWork.instance.keeps(realm), isFalse);
  });
}
