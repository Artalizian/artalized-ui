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

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../auth/auth_client.dart';
import '../auth/auth_controller.dart';
import '../config/app_version_info.dart';
import '../config/server_config.dart';
import '../config/server_url_validation.dart';
import '../endpoints/endpoint_address_parser.dart';
import '../pairing/qr_scanner.dart';
import '../endpoints/endpoint_chip.dart';
import '../theme/app_tokens.dart';
import '../tooltips/app_tooltips.dart';
import '../widgets/brand_wordmark.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  /// REQ-UI-080: pre-login action that scans a server-address QR code.
  static const scanToConnectKey = Key('login-scan-to-connect');

  /// The active server address sign-in will go to.
  static const serverUrlLabelKey = Key('login-server-url');

  /// Shown when a scanned QR code is not a usable server address.
  static const scanErrorKey = Key('login-scan-error');

  static const loginButtonKey = Key('login-button');

  /// Shown while a sign-in is waiting on the user's browser (REQ-BUG-014).
  static const signInProgressKey = Key('sign-in-progress-text');

  /// Stops waiting for the browser callback and returns the screen to idle.
  static const cancelSignInKey = Key('sign-in-cancel-button');

  /// Renders `AppVersionInfo.displayLabel` -- the build's own version and the
  /// public API major it speaks (AC-004). Shown pre-authentication, on this
  /// screen, so a user can tell whether their client matches the deployment
  /// they are about to connect to before they sign in.
  static const versionLabelKey = Key('login-version-label');

  /// Distinct from [signInErrorKey] so a build-time misconfiguration (missing
  /// `GOOGLE_CLIENT_SECRET`) is never confused with a rejected or failed
  /// sign-in attempt — the two point the user at different fixes.
  static const configurationErrorKey = Key('configuration-error-text');
  static const signInErrorKey = Key('sign-in-error-text');

  /// Why the previous sign-in ended by itself.
  static const signInEndKey = Key('sign-in-end-text');

  /// The keyed product tagline shown below the wordmark (AC-004): states
  /// what Artalized is before the user signs in, in both the real and the
  /// offline demo build. Per doc/house-style.md's Brand section, this is the
  /// house-style tagline itself, split at the comma between muted and accent
  /// text (arch-003).
  static const taglineKey = Key('login-tagline');

  /// The house-style wordmark lockup (AC-007, arch-002): 'artalized' with the
  /// 'A' and 'I' set as capitals reversed out of accent-filled squares, per
  /// doc/house-style.md's Brand section -- not a standalone icon over plain
  /// text.
  static const brandMarkKey = Key('login-brand-mark');

  static const continueLocallyKey = Key('login-continue-locally');

  static const confirmScannedServerKey = Key('login-confirm-scanned-server');

  /// Shown with a scanned plain-http address of another computer.
  static const scanInsecureWarningKey = Key('login-scan-insecure-warning');

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  static const _scanErrorMessage =
      'That QR code is not an Artalized server address. Expected an http:// '
      'or https:// URL including a host.';

  String? _scanError;

  /// Applies a scanned address only; never signs in (AC-005).
  Future<void> _scanToConnect() async {
    final serverConfig = context.read<ServerConfig>();
    final messenger = ScaffoldMessenger.of(context);
    final raw = await context.read<QrScanner>().scan(context);
    if (!mounted || raw == null) {
      return;
    }
    if (serverUrlValidationError(raw) != null) {
      setState(() => _scanError = _scanErrorMessage);
      return;
    }
    final address = raw.trim();
    if (address != serverConfig.url) {
      if (!await _confirmServer(address)) {
        return;
      }
      // Agreeing to the address is agreeing to the warning shown with it.
      final refusal = await serverConfig.setUrl(
        address,
        insecureAcknowledged: _isInsecureRemote(address),
      );
      if (!mounted) {
        return;
      }
      if (refusal != null) {
        setState(() => _scanError = refusal);
        return;
      }
    }
    setState(() => _scanError = null);
    messenger.showSnackBar(
      SnackBar(content: Text('Server set to ${serverConfig.url}')),
    );
  }

  static bool _isInsecureRemote(String address) =>
      EndpointAddressParser.isInsecureRemote(Uri.parse(address));

  /// The user signs in to this address next, so a scanned one is shown first.
  Future<bool> _confirmServer(String address) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Use this server?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$address\n\nYou sign in to this server next. Only use an '
              'address you trust.',
            ),
            if (_isInsecureRemote(address)) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                'This address uses plain http to a remote host. Traffic, '
                'including your sign-in, is not encrypted.',
                key: LoginScreen.scanInsecureWarningKey,
                style: TextStyle(
                  color: Theme.of(dialogContext).colorScheme.error,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: LoginScreen.confirmScannedServerKey,
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Use this server'),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  String _signInEndMessage(SignInEnd end) => switch (end) {
    SignInEnd.removed =>
      'Your access to this server has ended. Ask its owner if you still need '
          'it.',
    SignInEnd.signedOut ||
    SignInEnd.unknown => 'Your sign-in has ended. Sign in again.',
  };

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    final error = auth.lastError;
    final versionLabel = context.watch<AppVersionInfo>().displayLabel;
    final isConfigurationError = error is AuthConfigurationException;
    final signInInProgress = auth.isLoginInProgress;
    final canSignInLocally = auth.canSignInLocally;
    // A repeat click cannot start a parallel browser launch (REQ-BUG-014).
    final signInWithGoogle = signInInProgress ? null : () => auth.login();
    const googleLabel = Text('Sign in with Google');
    final tokens = context.tokens;
    final serverUrl = context.watch<ServerConfig>().url;
    final canScan = context.read<QrScanner>().isSupported;
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: BrandWordmark(
                    key: LoginScreen.brandMarkKey,
                    fontSize: AppBrandScale.signInWordmark,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              // REQ-UI-098 AC-003: sentence case everywhere `.toUpperCase()`
              // is not going through `SectionHeader` -- the bug-005 display-
              // layer uppercasing this comment used to describe is dropped;
              // the tagline now renders in its authored mixed case.
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: 'Deterministic orchestration,\n',
                      style: TextStyle(color: tokens.colors.textMuted),
                    ),
                    TextSpan(
                      text: 'non-deterministic intelligence',
                      // accent: highlights the tagline's key phrase.
                      style: TextStyle(color: tokens.colors.accentText),
                    ),
                  ],
                ),
                key: LoginScreen.taglineKey,
                textAlign: TextAlign.center,
                style: AppBrandScale.signInTaglineStyle,
              ),
              const SizedBox(height: 64),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const EndpointChip(),
                    const SizedBox(height: AppSpacing.lg),
                    if (auth.signInEnd case final end? when error == null) ...[
                      Text(
                        _signInEndMessage(end),
                        key: LoginScreen.signInEndKey,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: AppSpacing.lg),
                    ],
                    if (canSignInLocally) ...[
                      Tooltip(
                        message: AppTooltips.login.continueLocally,
                        child: FilledButton(
                          key: LoginScreen.continueLocallyKey,
                          onPressed: signInInProgress
                              ? null
                              : () => auth.signInLocally(),
                          child: const Text('Continue on this computer'),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                    ],
                    Tooltip(
                      message: AppTooltips.login.signIn,
                      child: canSignInLocally
                          ? OutlinedButton(
                              key: LoginScreen.loginButtonKey,
                              onPressed: signInWithGoogle,
                              child: googleLabel,
                            )
                          : FilledButton(
                              key: LoginScreen.loginButtonKey,
                              onPressed: signInWithGoogle,
                              child: googleLabel,
                            ),
                    ),
                    if (auth.isWaitingForBrowser) ...[
                      const SizedBox(height: AppSpacing.md),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.open_in_browser,
                            size: 18,
                            // accent: marks the waiting-on-browser state.
                            color: tokens.colors.accentText,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Flexible(
                            child: Text(
                              'Finish signing in in your browser. Artalized is '
                              'waiting for the Google sign-in to complete.',
                              key: LoginScreen.signInProgressKey,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      TextButton(
                        key: LoginScreen.cancelSignInKey,
                        onPressed: () => auth.cancelLogin(),
                        child: const Text('Cancel'),
                      ),
                    ],
                    if (canScan) ...[
                      const SizedBox(height: AppSpacing.md),
                      Tooltip(
                        message: AppTooltips.login.scanToConnect,
                        child: OutlinedButton.icon(
                          key: LoginScreen.scanToConnectKey,
                          onPressed: _scanToConnect,
                          icon: const Icon(Icons.qr_code_scanner),
                          label: const Text('Scan to connect'),
                        ),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      'Server: $serverUrl',
                      key: LoginScreen.serverUrlLabelKey,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: tokens.colors.textMuted,
                      ),
                    ),
                    if (_scanError != null) ...[
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        _scanError!,
                        key: LoginScreen.scanErrorKey,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    if (error != null) ...[
                      const SizedBox(height: AppSpacing.lg),
                      if (isConfigurationError)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.build_outlined,
                              size: 18,
                              color: Theme.of(context).colorScheme.error,
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Flexible(
                              child: Text(
                                'This build is misconfigured: ${error.message}',
                                key: LoginScreen.configurationErrorKey,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ],
                        )
                      else
                        Text(
                          switch (error) {
                            AccountNotAuthorisedException() => error.message,
                            AuthException() =>
                              'Sign-in failed: ${error.message}',
                            _ => 'Sign-in failed: $error',
                          },
                          key: LoginScreen.signInErrorKey,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                          textAlign: TextAlign.center,
                        ),
                    ],
                    if (versionLabel != null) ...[
                      const SizedBox(height: AppSpacing.xxl),
                      Text(
                        versionLabel,
                        key: LoginScreen.versionLabelKey,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
