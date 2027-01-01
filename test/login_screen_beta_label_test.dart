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

// REQ-PLATFORM-066 AC-006/AC-005: the login screen shows the beta label beside
// the version and the add-on API major, as literal text.

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../integration_test/helpers/fake_auth_client.dart';

class _FixedQrScanner implements QrScanner {
  @override
  bool get isSupported => true;

  @override
  Future<String?> scan(BuildContext context) async =>
      'http://scanned.example:8765';
}

Future<ServerConfig> _scan(
  WidgetTester tester, {
  required bool confirm,
  EndpointListController? savedServers,
}) async {
  final serverConfig = ServerConfig(initialUrl: 'http://localhost:8765');
  if (savedServers != null) {
    serverConfig.follow(savedServers);
  }
  await tester.pumpWidget(
    MaterialApp(
      home: MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthController>(
            create: (_) => AuthController(FakeAuthClient()),
          ),
          ChangeNotifierProvider<AppVersionInfo>(
            create: (_) => AppVersionInfo(),
          ),
          ChangeNotifierProvider<ServerConfig>.value(value: serverConfig),
          Provider<QrScanner>.value(value: _FixedQrScanner()),
        ],
        child: const LoginScreen(),
      ),
    ),
  );
  await tester.tap(find.byKey(LoginScreen.scanToConnectKey));
  await tester.pumpAndSettle();
  expect(find.textContaining('http://scanned.example:8765'), findsOneWidget);
  expect(find.byKey(LoginScreen.scanInsecureWarningKey), findsOneWidget);
  expect(serverConfig.url, 'http://localhost:8765');
  await tester.tap(
    confirm
        ? find.byKey(LoginScreen.confirmScannedServerKey)
        : find.text('Cancel'),
  );
  await tester.pumpAndSettle();
  return serverConfig;
}

void main() {
  testWidgets('a scanned server is used only after a confirmation', (
    tester,
  ) async {
    final serverConfig = await _scan(tester, confirm: true);
    expect(serverConfig.url, 'http://scanned.example:8765');
  });

  testWidgets('a scanned plain-http address replaces the saved server after its '
      'warning', (tester) async {
    final savedServers = EndpointListController(
      store: InMemoryEndpointListStore(),
      probe: EndpointProbe(),
    );
    await savedServers.bootstrap(migrationSeedUrl: 'http://localhost:8765');

    final serverConfig = await _scan(
      tester,
      confirm: true,
      savedServers: savedServers,
    );

    expect(serverConfig.url, 'http://scanned.example:8765');
    expect(savedServers.active!.insecureAcknowledged, isTrue);
    expect(find.byKey(LoginScreen.scanErrorKey), findsNothing);
  });

  testWidgets('a scanned address that another saved server has is refused', (
    tester,
  ) async {
    final savedServers = EndpointListController(
      store: InMemoryEndpointListStore(),
      probe: EndpointProbe(),
    );
    await savedServers.bootstrap(migrationSeedUrl: 'http://localhost:8765');
    await savedServers.add(
      url: 'http://scanned.example:8765',
      insecureAcknowledged: true,
    );

    final serverConfig = await _scan(
      tester,
      confirm: true,
      savedServers: savedServers,
    );

    expect(serverConfig.url, 'http://localhost:8765');
    expect(find.text('This server is already saved.'), findsOneWidget);
  });

  testWidgets('a scanned server that is not confirmed changes nothing', (
    tester,
  ) async {
    final serverConfig = await _scan(tester, confirm: false);
    expect(serverConfig.url, 'http://localhost:8765');
  });

  testWidgets('the login screen shows the beta label beside the version', (
    tester,
  ) async {
    final versionInfo = AppVersionInfo(
      packageInfo: PackageInfo(
        appName: 'Artalized',
        packageName: 'com.artalized.artalizedUi',
        version: '0.1.0',
        buildNumber: '1',
      ),
      buildCommit: 'abc1234',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthController>(
              create: (_) => AuthController(FakeAuthClient()),
            ),
            ChangeNotifierProvider<AppVersionInfo>.value(value: versionInfo),
            ChangeNotifierProvider<ServerConfig>(
              create: (_) => ServerConfig(initialUrl: 'http://localhost:8765'),
            ),
            Provider<QrScanner>.value(value: const UnsupportedQrScanner()),
          ],
          child: const LoginScreen(),
        ),
      ),
    );
    await tester.pump();

    final label = tester
        .widget<Text>(find.byKey(LoginScreen.versionLabelKey))
        .data!;
    expect(label, 'v0.1.0 beta (abc1234) - API major $kClientPublicApiMajor');
    for (final placeholder in [r'${', '{{', '}}', '<TAG>']) {
      expect(label, isNot(contains(placeholder)));
    }
  });
}
