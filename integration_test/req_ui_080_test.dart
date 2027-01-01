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

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/fake_auth_client.dart';
import 'helpers/fake_project_api_service.dart';
import 'helpers/fake_qr_scanner.dart';
import 'helpers/fake_running_pipelines_api_service.dart';
import 'helpers/mock_server.dart';
import 'helpers/pump_helpers.dart';

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

const _unreachable = 'http://127.0.0.1:1';

Future<void> _launch(
  WidgetTester tester, {
  required FakeQrScanner scanner,
  required FakeAuthClient auth,
  String initialUrl = _unreachable,
}) async {
  await tester.pumpWidget(
    ArtalizedApp(
      runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
      authClient: auth,
      qrScanner: scanner,
      initialServerUrl: initialUrl,
      connectionPollInterval: const Duration(milliseconds: 200),
      connectionRequestTimeout: const Duration(seconds: 1),
      projectApiService: FakeProjectApiService(),
    ),
  );
  await tester.pumpAndSettle();
}

String _shownUrl(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(LoginScreen.serverUrlLabelKey)).data!;

/// A scanned address takes effect only once the user agrees to it.
Future<void> _confirmScannedServer(WidgetTester tester) async {
  await tester.tap(find.byKey(LoginScreen.confirmScannedServerKey));
  await tester.pumpAndSettle();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('AC-002: Scan to connect is reachable before any connection', (
    tester,
  ) async {
    final scanner = FakeQrScanner();
    await _launch(tester, scanner: scanner, auth: FakeAuthClient());

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byKey(LoginScreen.scanToConnectKey), findsOneWidget);

    await tester.tap(find.byKey(LoginScreen.scanToConnectKey));
    await tester.pumpAndSettle();

    expect(scanner.scanCount, 1);
  });

  testWidgets('AC-003: a valid scan sets the server used by sign-in', (
    tester,
  ) async {
    final replacement = await MockServer.start();
    replacement.respondTo('/health', _okHealth);
    addTearDown(replacement.stop);
    final scanner = FakeQrScanner(payloads: [replacement.url]);
    await _launch(tester, scanner: scanner, auth: FakeAuthClient());

    await tester.tap(find.byKey(LoginScreen.scanToConnectKey));
    await tester.pumpAndSettle();
    await _confirmScannedServer(tester);

    expect(_shownUrl(tester), contains(replacement.url));
    expect(find.byKey(LoginScreen.scanErrorKey), findsNothing);

    await tester.tap(find.byKey(LoginScreen.loginButtonKey));
    await tester.pumpAndSettle();
    await pumpUntil(
      tester,
      () => replacement.requestsFor('/health').isNotEmpty,
      description: 'health request to the scanned server',
    );
  });

  testWidgets('AC-004: invalid QR codes are rejected and leave the URL alone', (
    tester,
  ) async {
    final replacement = await MockServer.start();
    addTearDown(replacement.stop);
    final scanner = FakeQrScanner(
      payloads: [
        'not a url',
        'ftp://host',
        'http://',
        'artalized://connect?url=http://x',
        replacement.url,
      ],
    );
    await _launch(tester, scanner: scanner, auth: FakeAuthClient());

    for (var attempt = 0; attempt < 4; attempt++) {
      await tester.tap(find.byKey(LoginScreen.scanToConnectKey));
      await tester.pumpAndSettle();
      expect(find.byKey(LoginScreen.scanErrorKey), findsOneWidget);
      expect(_shownUrl(tester), contains(_unreachable));
    }

    await tester.tap(find.byKey(LoginScreen.scanToConnectKey));
    await tester.pumpAndSettle();
    await _confirmScannedServer(tester);
    expect(find.byKey(LoginScreen.scanErrorKey), findsNothing);
    expect(_shownUrl(tester), contains(replacement.url));
  });

  testWidgets('AC-005: a scan does not sign the user in', (tester) async {
    final replacement = await MockServer.start();
    replacement.respondTo('/health', _okHealth);
    addTearDown(replacement.stop);
    final auth = FakeAuthClient();
    await _launch(
      tester,
      scanner: FakeQrScanner(payloads: [replacement.url]),
      auth: auth,
    );

    await tester.tap(find.byKey(LoginScreen.scanToConnectKey));
    await tester.pumpAndSettle();
    await _confirmScannedServer(tester);

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(auth.loginCallCount, 0);
    expect(find.byKey(WorkbenchNoProjectShell.rootKey), findsNothing);

    await tester.tap(find.byKey(LoginScreen.loginButtonKey));
    await tester.pumpAndSettle();
    expect(auth.loginCallCount, 1);
  });

  testWidgets('A cancelled scan changes nothing and shows no error', (
    tester,
  ) async {
    final scanner = FakeQrScanner(payloads: [null]);
    await _launch(tester, scanner: scanner, auth: FakeAuthClient());

    await tester.tap(find.byKey(LoginScreen.scanToConnectKey));
    await tester.pumpAndSettle();

    expect(scanner.scanCount, 1);
    expect(find.byKey(LoginScreen.scanErrorKey), findsNothing);
    expect(_shownUrl(tester), contains(_unreachable));
  });

  testWidgets('An unsupported scanner hides the action but keeps Sign in', (
    tester,
  ) async {
    await _launch(
      tester,
      scanner: FakeQrScanner(isSupported: false),
      auth: FakeAuthClient(),
    );

    expect(find.byKey(LoginScreen.scanToConnectKey), findsNothing);
    expect(find.byKey(LoginScreen.loginButtonKey), findsOneWidget);
  });
}
