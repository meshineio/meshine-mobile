import 'package:deskconn_mobile_app/providers/session_provider.dart';
import 'package:deskconn_mobile_app/providers/theme_provider.dart';
import 'package:deskconn_mobile_app/screens/account_screen.dart';
import 'package:deskconn_mobile_app/screens/connection_screen.dart';
import 'package:deskconn_mobile_app/screens/shares_screen.dart';
import 'package:deskconn_mobile_app/screens/sign_in_screen.dart';
import 'package:deskconn_mobile_app/theme/spacing.dart';
import 'package:deskconn_mobile_app/widgets/content_width.dart';
import 'package:deskconn_mobile_app/widgets/app_card.dart';
import 'package:deskconn_mobile_app/widgets/section_header.dart';
import 'package:deskconn_mobile_app/widgets/settings_tile.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

class MoreScreen extends StatefulWidget {
  const MoreScreen({super.key});

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> {
  Future<void> _chooseTheme(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final theme = dialogContext.watch<ThemeProvider>();
        return SimpleDialog(
          title: const Text('Choose Theme'),
          children: [
            RadioGroup<ThemeMode>(
              groupValue: theme.mode,
              onChanged: (value) {
                if (value != null) theme.setTheme(value);
              },
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioListTile<ThemeMode>(title: Text('System Default'), value: ThemeMode.system),
                  RadioListTile<ThemeMode>(title: Text('Light'), value: ThemeMode.light),
                  RadioListTile<ThemeMode>(title: Text('Dark'), value: ThemeMode.dark),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('OK')),
              ),
            ),
          ],
        );
      },
    );
  }

  String _themeLabel(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.system => 'System Default',
      ThemeMode.light => 'Light',
      ThemeMode.dark => 'Dark',
    };
  }

  Future<void> _logout(BuildContext context) async {
    final session = context.read<SessionProvider>();
    await session.logout();
    if (context.mounted) {
      Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const SignInScreen()), (_) => false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>();

    // A standalone machine is reached without the cloud, so it has no shares or connection to choose.
    final cloud = context.watch<SessionProvider>().standalone == null;

    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ContentWidth(
        child: ListView(
          padding: const EdgeInsets.all(DeskconnSpacing.md),
          children: [
            const SectionHeader(title: 'MANAGEMENT'),
            AppCard(
              child: Column(
                children: [
                  SettingsTile(
                    icon: Icons.person_outline,
                    title: 'Account',
                    trailing: const Icon(Icons.chevron_right, size: 20),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AccountScreen())),
                  ),
                  if (cloud) ...[
                    const AppCardDivider(),
                    SettingsTile(
                      icon: Icons.share_outlined,
                      title: 'Shares',
                      trailing: const Icon(Icons.chevron_right, size: 20),
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SharesScreen())),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: DeskconnSpacing.lg),
            const SectionHeader(title: 'SETTINGS'),
            AppCard(
              child: Column(
                children: [
                  if (cloud) ...[
                    SettingsTile(
                      icon: Icons.settings_ethernet,
                      title: 'Connection',
                      trailing: const Icon(Icons.chevron_right, size: 20),
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ConnectionScreen())),
                    ),
                    const AppCardDivider(),
                  ],
                  SettingsTile(
                    icon: Icons.brightness_6_outlined,
                    title: 'Theme',
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _themeLabel(theme.mode),
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(Icons.chevron_right, size: 20),
                      ],
                    ),
                    onTap: () => _chooseTheme(context),
                  ),
                ],
              ),
            ),
            const SizedBox(height: DeskconnSpacing.lg),
            // On its own, away from the other cards, so it is not tapped by accident.
            AppCard(
              child: SettingsTile(
                icon: Icons.logout,
                title: 'Log out',
                destructive: true,
                onTap: () => _logout(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
