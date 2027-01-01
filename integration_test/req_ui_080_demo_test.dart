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

// Integration test for REQ-UI-080 AC-008: the offline demo build offers the
// "Scan to connect" flow through `DemoQrScanner`.

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/pump_helpers.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets(
    'demo: unrelated QR is rejected, demo server QR sets the address, '
    'sign-in proceeds -- AC-003/AC-004/AC-008',
    (tester) async {
      await tester.pumpWidget(buildDemoApp());
      await tester.pumpAndSettle();

      expect(find.byKey(LoginScreen.scanToConnectKey), findsOneWidget);
      final initialLabel = tester.widget<Text>(
        find.byKey(LoginScreen.serverUrlLabelKey),
      );

      await tester.tap(find.byKey(LoginScreen.scanToConnectKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('demo-qr-malformed')));
      await tester.pumpAndSettle();

      expect(find.byKey(LoginScreen.scanErrorKey), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(LoginScreen.serverUrlLabelKey)).data,
        initialLabel.data,
      );

      await tester.tap(find.byKey(LoginScreen.scanToConnectKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('demo-qr-valid')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(LoginScreen.confirmScannedServerKey));
      await tester.pumpAndSettle();

      expect(find.byKey(LoginScreen.scanErrorKey), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(LoginScreen.serverUrlLabelKey)).data,
        'Server: http://192.168.1.50:8765',
      );

      await tester.tap(find.byKey(LoginScreen.loginButtonKey));
      await pumpUntil(
        tester,
        () => find.byKey(LoginScreen.loginButtonKey).evaluate().isEmpty,
        description: 'demo sign-in proceeding past the login screen',
      );
    },
  );
}
