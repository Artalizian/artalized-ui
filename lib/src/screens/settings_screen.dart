// Copyright 2026 Dennis Logghe
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../auth/auth_controller.dart';
import '../config/app_version_info.dart';
import '../config/server_config.dart';
import '../editor/fix_helper_preferences.dart';
import '../endpoints/endpoint_address_parser.dart';
import '../endpoints/endpoint_list_controller.dart';
import '../pairing/pairing_qr_dialog.dart';
import '../theme/theme_mode_controller.dart';
import '../updates/update_check_preferences.dart';
import '../updates/update_dialog.dart';
import '../copy/copy_format.dart';
import '../people/account_requests_controller.dart';
import '../people/people_api_service.dart';
import 'about_screen.dart';
import 'people_screen.dart';
import '../theme/app_tokens.dart';

class SettingsScreen extends StatefulWidget {
  /// Opens the desktop companion QR dialog (REQ-UI-080).
  static const pairDeviceKey = Key('settings-pair-device');

  const SettingsScreen({super.key});

  static const serverUrlFieldKey = Key('server-url-field');
  static const saveButtonKey = Key('save-settings');
  static const errorTextKey = Key('settings-error');
  static const insecureAckKey = Key('settings-insecure-ack');
  static const licenceButtonKey = Key('settings-licence-button');
  // Shown only to the owner of a server that knows accounts.
  static const peopleKey = Key('settings-people');
  static const aboutKey = Key('settings-about');
  static const checkForUpdatesKey = Key('settings-check-for-updates');
  static const themeModeControlKey = Key('settings-theme-mode');
  static const themeModeDarkKey = Key('settings-theme-mode-dark');
  static const themeModeLightKey = Key('settings-theme-mode-light');
  static const themeModeSystemKey = Key('settings-theme-mode-system');
  // REQ-UI-082 (DEV-008): logout, relocated here from the old project
  // picker's AppBar. The workbench's no-project state also offers sign-out
  // directly (see AuthGate's doc comment).
  static const logoutButtonKey = Key('settings-logout-button');
  // REQ-UI-104 AC-005: the AI fix helper on/off setting.
  static const fixHelperSwitchKey = Key('settings-fix-helper-switch');

  // REQ-PLATFORM-081 AC-003: the client's own update check on/off setting.
  static const updateCheckSwitchKey = Key('settings-update-check-switch');

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _controller;
  String? _error;
  final FixHelperPreferences _fixHelperPreferences = FixHelperPreferences();
  bool _fixHelperEnabled = true;
  final UpdateCheckPreferences _updateCheckPreferences =
      UpdateCheckPreferences();
  bool _updateCheckEnabled = true;
  bool _insecureAcknowledged = false;
  bool _managesPeople = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFixHelperEnabled());
    unawaited(_loadUpdateCheckEnabled());
    unawaited(_loadManagesPeople());
    final active = _endpoints?.active;
    _controller = TextEditingController(
      text: active?.url ?? context.read<ServerConfig>().url,
    );
    _insecureAcknowledged = active?.insecureAcknowledged ?? false;
  }

  /// The saved-endpoint list, absent in a host that mounts the screen
  /// without one (the URL then edits the plain server config).
  EndpointListController? get _endpoints {
    try {
      return Provider.of<EndpointListController>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _loadFixHelperEnabled() async {
    final enabled = await _fixHelperPreferences.load();
    if (mounted) setState(() => _fixHelperEnabled = enabled);
  }

  Future<void> _setFixHelperEnabled(bool enabled) async {
    setState(() => _fixHelperEnabled = enabled);
    await _fixHelperPreferences.save(enabled);
  }

  Future<void> _loadUpdateCheckEnabled() async {
    final enabled = await _updateCheckPreferences.load();
    if (mounted) setState(() => _updateCheckEnabled = enabled);
  }

  Future<void> _setUpdateCheckEnabled(bool enabled) async {
    setState(() => _updateCheckEnabled = enabled);
    await _updateCheckPreferences.save(enabled);
  }

  /// Asks the server, which alone knows who owns it. A server from before
  /// accounts could be managed refuses the request as well.
  Future<void> _loadManagesPeople() async {
    final factory = Provider.of<PeopleApiServiceFactory?>(
      context,
      listen: false,
    );
    if (factory == null) {
      return;
    }
    try {
      await factory().list();
    } on PeopleApiException {
      return;
    }
    if (mounted) setState(() => _managesPeople = true);
  }

  void _showPeople() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const PeopleScreen()),
    );
  }

  bool get _needsInsecureAcknowledgement {
    final uri = Uri.tryParse(_controller.text.trim());
    return uri != null &&
        uri.host.isNotEmpty &&
        EndpointAddressParser.isInsecureRemote(uri);
  }

  Future<void> _save() async {
    final raw = _controller.text.trim();
    final parsed = EndpointAddressParser.parseUrl(raw);
    if (parsed is! ParsedEndpointAddress) {
      setState(() =>
          _error = 'Enter a valid http:// or https:// URL including a host.');
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final endpoints = _endpoints;
    if (endpoints == null) {
      unawaited(context.read<ServerConfig>().setUrl(raw));
    } else {
      final active = endpoints.active;
      if (active == null) {
        return;
      }
      final result = await endpoints.updateUrl(
        active.id,
        raw,
        insecureAcknowledged: _insecureAcknowledged,
      );
      if (!mounted) {
        return;
      }
      if (!result.isOk) {
        setState(() => _error = result.message);
        return;
      }
    }
    setState(() => _error = null);
    messenger.showSnackBar(
      const SnackBar(content: Text('Server URL updated')),
    );
  }

  void _showLicences() {
    showLicensePage(
      context: context,
      applicationName: 'Artalized',
      applicationVersion: context.read<AppVersionInfo>().displayLabel ?? '',
    );
  }

  void _showAbout() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AboutScreen()),
    );
  }

  void _setThemeMode(ThemeMode mode) {
    context.read<ThemeModeController>().setMode(mode);
  }

  @override
  Widget build(BuildContext context) {
    final requestCount =
        context.watch<AccountRequestsController?>()?.waiting.length ?? 0;
    final themeMode = context.watch<ThemeModeController>().mode;
    return Scaffold(
      // REQ-UI-082 AC-005: `automaticallyImplyLeading` is deliberately left
      // at its default (true) rather than forced off, unlike the other
      // rehomed screens — this one is reachable both as the shell's
      // `settings` tab (no back arrow: nothing precedes it on the
      // Navigator) and as the modal dialog the no-project workbench
      // opens when no project/shell exists (a back arrow correctly appears
      // there, since the dialog route sits above one). Flutter computes
      // this per the `ModalRoute` actually wrapping this widget, so the
      // same AppBar is correct in both places without a manual switch.
      appBar: AppBar(title: const Text('Settings')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Server URL'),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: SettingsScreen.serverUrlFieldKey,
              controller: _controller,
              onChanged: (_) => setState(() {}),
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'https://artalized.example.com',
              ),
            ),
            if (_needsInsecureAcknowledgement)
              CheckboxListTile(
                key: SettingsScreen.insecureAckKey,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _insecureAcknowledged,
                onChanged: (value) =>
                    setState(() => _insecureAcknowledged = value ?? false),
                title: const Text(
                  'I understand this connection is not encrypted',
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                _error!,
                key: SettingsScreen.errorTextKey,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: AppSpacing.lg),
            FilledButton(
              key: SettingsScreen.saveButtonKey,
              onPressed: _save,
              child: const Text('Save'),
            ),
            const SizedBox(height: AppSpacing.xl),
            const Text('Appearance'),
            RadioGroup<ThemeMode>(
              groupValue: themeMode,
              onChanged: (mode) => _setThemeMode(mode!),
              child: Column(
                key: SettingsScreen.themeModeControlKey,
                children: const [
                  RadioListTile<ThemeMode>(
                    key: SettingsScreen.themeModeDarkKey,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Dark'),
                    value: ThemeMode.dark,
                  ),
                  RadioListTile<ThemeMode>(
                    key: SettingsScreen.themeModeLightKey,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Light'),
                    value: ThemeMode.light,
                  ),
                  RadioListTile<ThemeMode>(
                    key: SettingsScreen.themeModeSystemKey,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Follow system'),
                    value: ThemeMode.system,
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            SwitchListTile(
              key: SettingsScreen.fixHelperSwitchKey,
              contentPadding: EdgeInsets.zero,
              title: const Text('AI fix helper'),
              subtitle: const Text(
                  'Offer an AI proposed fix next to editor errors. '
                  'Nothing is written until you approve.'),
              value: _fixHelperEnabled,
              onChanged: _setFixHelperEnabled,
            ),
            SwitchListTile(
              key: SettingsScreen.updateCheckSwitchKey,
              contentPadding: EdgeInsets.zero,
              title: const Text('Look for client updates'),
              subtitle: const Text(
                  'Ask artalized.com for a newer client when you check for '
                  'updates. The server has its own setting.'),
              value: _updateCheckEnabled,
              onChanged: _setUpdateCheckEnabled,
            ),
            const Divider(),
            if (_managesPeople)
              ListTile(
                key: SettingsScreen.peopleKey,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.group_outlined),
                title: const Text('People'),
                subtitle: Text(
                  requestCount > 0
                      ? '${countLabel(requestCount, 'request')} to sign in'
                      : 'Who may sign in, and who is connected',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _showPeople,
              ),
            ListTile(
              key: SettingsScreen.pairDeviceKey,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.qr_code_2),
              title: const Text('Pair a device'),
              subtitle: const Text('Show a QR code of this server address'),
              onTap: () => showPairingQrDialog(context),
            ),
            const Divider(),
            ListTile(
              key: SettingsScreen.aboutKey,
              contentPadding: EdgeInsets.zero,
              title: const Text('About'),
              subtitle: const Text('Version and licence'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _showAbout,
            ),
            ListTile(
              key: SettingsScreen.checkForUpdatesKey,
              contentPadding: EdgeInsets.zero,
              title: const Text('Check for updates'),
              subtitle: const Text('Newest client and server version'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showUpdateDialog(context),
            ),
            ListTile(
              key: SettingsScreen.licenceButtonKey,
              contentPadding: EdgeInsets.zero,
              title: const Text('Licences'),
              subtitle: const Text('View all open-source licences'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _showLicences,
            ),
            const Divider(),
            // REQ-UI-082 (DEV-008): see `logoutButtonKey`'s doc comment.
            ListTile(
              key: SettingsScreen.logoutButtonKey,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.logout),
              title: const Text('Sign out'),
              onTap: () => context.read<AuthController>().logout(),
            ),
          ],
        ),
      ),
    );
  }
}
