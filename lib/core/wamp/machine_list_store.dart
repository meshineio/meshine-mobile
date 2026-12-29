import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class MachineListStore {
  static const _key = 'known_machines';

  static Future<void> save(String email, List<Map<String, dynamic>> machines) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({
        'email': email,
        'machines': [
          for (final machine in machines)
            if (machine['realm'] != null) {'realm': machine['realm'].toString(), 'name': machine['name']?.toString()},
        ],
      }),
    );
  }

  static Future<List<Map<String, dynamic>>> load(String email) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return const [];
      final saved = jsonDecode(raw) as Map;
      if (saved['email'] != email) return const [];
      return [for (final machine in saved['machines'] as List) Map<String, dynamic>.from(machine as Map)];
    } catch (_) {
      return const [];
    }
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}
