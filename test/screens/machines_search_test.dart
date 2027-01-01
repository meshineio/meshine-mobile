import 'package:deskconn_mobile_app/core/wamp/desktop_connection_manager.dart';
import 'package:deskconn_mobile_app/core/wamp/machine_view_prefs.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'machines_home_test.dart' show pumpHome;

const _machines = [
  {'id': '1', 'name': 'zeta', 'realm': 'r.zeta'},
  {'id': '2', 'name': 'Alpha laptop', 'realm': 'r.alpha'},
  {'id': '3', 'name': 'beta server', 'realm': 'r.beta'},
];

void main() {
  setUpAll(DesktopConnectionManager.new);
  setUp(MachineViewPrefs.reset);
  tearDown(MachineViewPrefs.reset);

  /// The machine names on screen, in reading order.
  List<String> shownNames(WidgetTester tester) {
    final names = [for (final m in _machines) m['name']!];
    final found = [
      for (final name in names)
        if (find.text(name).evaluate().isNotEmpty) name,
    ];
    // Reading order: by row, then left to right, for both the grid and the list.
    found.sort((a, b) {
      final pa = tester.getTopLeft(find.text(a)), pb = tester.getTopLeft(find.text(b));
      final row = (pa.dy - pb.dy).abs() < 1 ? 0 : pa.dy.compareTo(pb.dy);
      return row != 0 ? row : pa.dx.compareTo(pb.dx);
    });
    return found;
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
  }

  Future<void> sortBy(WidgetTester tester, String label) async {
    await openMenu(tester);
    await tester.tap(find.text('Sort by'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('the header has search and a menu, no back arrow and no gear', (tester) async {
    await pumpHome(tester, desktops: _machines);

    expect(find.byTooltip('Search machines'), findsOneWidget);
    expect(find.byTooltip('More options'), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    expect(find.byIcon(Icons.settings_outlined), findsNothing);
  });

  testWidgets('the names have no laptop icon beside them', (tester) async {
    await pumpHome(tester, desktops: [_machines.first]);
    await tester.pumpAndSettle();

    final name = find.text('zeta');
    final row = find.ancestor(of: name, matching: find.byType(Row));
    expect(find.descendant(of: row, matching: find.byIcon(Icons.computer)), findsNothing);
  });

  testWidgets('search filters by name, ignoring case, and closing it restores the list', (tester) async {
    await pumpHome(tester, desktops: _machines);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Search machines'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'ALPHA');
    await tester.pump();
    expect(shownNames(tester), ['Alpha laptop']);

    await tester.enterText(find.byType(TextField), 'nothing');
    await tester.pump();
    expect(find.text('No machines match “nothing”'), findsOneWidget);

    await tester.tap(find.byTooltip('Close search'));
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(shownNames(tester), hasLength(3));
  });

  testWidgets('Back closes the search before anything else', (tester) async {
    await pumpHome(tester, desktops: _machines);
    await tester.tap(find.byTooltip('Search machines'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'zeta');
    await tester.pump();

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(shownNames(tester), hasLength(3));
  });

  testWidgets('machines are sorted by name until another order is chosen', (tester) async {
    await pumpHome(tester, desktops: _machines);
    await tester.pumpAndSettle();
    expect(shownNames(tester), ['Alpha laptop', 'beta server', 'zeta']);
  });

  testWidgets('last accessed puts the most recently opened first and the never opened last', (tester) async {
    await pumpHome(tester, desktops: _machines);
    await MachineViewPrefs.instance.recordAccess('r.beta', now: DateTime(2026, 12, 1));
    await MachineViewPrefs.instance.recordAccess('r.zeta', now: DateTime(2026, 12, 30));
    await sortBy(tester, 'Last accessed');

    expect(shownNames(tester), ['zeta', 'beta server', 'Alpha laptop']);
    expect(MachineViewPrefs.instance.sort, MachineSort.lastAccessed);
    expect((await SharedPreferences.getInstance()).getString('machines_sort'), 'lastAccessed');
  });

  testWidgets('availability keeps machines in the same state in name order', (tester) async {
    await pumpHome(tester, desktops: _machines);
    await sortBy(tester, 'Availability');
    // All are offline here.
    expect(shownNames(tester), ['Alpha laptop', 'beta server', 'zeta']);
  });

  testWidgets('the menu switches between grid and list, and remembers it', (tester) async {
    await pumpHome(tester, desktops: _machines);
    expect(find.byType(GridView), findsOneWidget);

    await openMenu(tester);
    await tester.tap(find.text('List view'));
    await tester.pumpAndSettle();
    expect(find.byType(GridView), findsNothing);
    expect(find.byType(ListView), findsOneWidget);
    expect(shownNames(tester), ['Alpha laptop', 'beta server', 'zeta']);
    expect((await SharedPreferences.getInstance()).getBool('machines_list_view'), isTrue);

    await openMenu(tester);
    expect(find.text('Grid view'), findsOneWidget);
  });

  testWidgets('Manage access is offered only with an account', (tester) async {
    await pumpHome(tester, desktops: _machines);
    await openMenu(tester);
    expect(find.text('List view'), findsOneWidget);
    expect(find.text('Manage access'), findsNothing);
  });

  testWidgets('with an account the menu ends with Manage access', (tester) async {
    await pumpHome(tester, desktops: _machines, account: {'email': 'user@example.com'});
    await openMenu(tester);
    expect(find.text('Manage access'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Manage access')).dy, greaterThan(tester.getTopLeft(find.text('Sort by')).dy));
  });

  test('saved choices and access times are read back', () async {
    SharedPreferences.setMockInitialValues({
      'machines_list_view': true,
      'machines_sort': 'availability',
      'machines_last_accessed': '{"r.alpha": 5}',
    });
    final prefs = MachineViewPrefs.instance;
    await prefs.load();
    expect(prefs.list, isTrue);
    expect(prefs.sort, MachineSort.availability);
    expect(prefs.lastAccessed('r.alpha'), 5);
    expect(prefs.lastAccessed('r.beta'), isNull);
  });
}
