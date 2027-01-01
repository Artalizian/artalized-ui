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

// REQ-BUG-011 -- the no-project workbench (REQ-UI-120 moved this contract
// off the deleted Projects screen) must not misrepresent a down server: no
// Add project action and no loading skeleton while the connection is
// unreachable/disconnected, and the project list reloads on its own when the
// server comes back, handing over to the workbench. Driven through the real
// ArtalizedApp with `/health` mocked at the HTTP boundary.

import 'dart:async';

import 'package:artalized_ui/artalized_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'helpers/fake_auth_client.dart';
import 'helpers/fake_incidents_api_service.dart';
import 'helpers/fake_packs_api_service.dart';
import 'helpers/fake_pipeline_api_service.dart';
import 'helpers/fake_pipeline_monitor_api_service.dart';
import 'helpers/fake_pipeline_overview_api_service.dart';
import 'helpers/fake_project_api_service.dart';
import 'helpers/fake_running_pipelines_api_service.dart';
import 'helpers/mock_server.dart';
import 'helpers/pump_helpers.dart';
import 'helpers/shell_navigation.dart';

const _disconnectedText = 'Disconnected — retrying';
const _unreachablePrefix = 'No Artalized server reachable';

MockResponse _okHealth(MockRequest _) =>
    const MockResponse(body: '{"status":"ok"}');

MockResponse _downHealth(MockRequest _) =>
    const MockResponse(statusCode: 503, body: 'unavailable');

/// Fake whose `loadProjects` can be held open until [gate] completes.
class _GatedProjectApiService extends FakeProjectApiService {
  Completer<void>? gate;

  @override
  Future<List<Project>> loadProjects() async {
    final pending = gate;
    if (pending != null) {
      await pending.future;
    }
    return super.loadProjects();
  }
}

Future<MockServer> _startServer(MockHandler health) async {
  final server = await MockServer.start();
  server.respondTo('/health', health);
  addTearDown(server.stop);
  return server;
}

Future<void> _pumpApp(
  WidgetTester tester, {
  required String serverUrl,
  required ProjectApiService projectApiService,
}) async {
  await tester.pumpWidget(
    ArtalizedApp(
      runningPipelinesApiServiceFactory: () => FakeRunningPipelinesApiService(),
      authClient: FakeAuthClient(),
      initialServerUrl: serverUrl,
      connectionPollInterval: const Duration(milliseconds: 150),
      connectionRequestTimeout: const Duration(milliseconds: 500),
      projectApiService: projectApiService,
      // The reconnect cases hand over to the workbench, whose activity sources
      // must not reach for a real WebSocket.
      pipelineApiService: FakePipelineApiService(),
      monitorServiceFactory: (_, _) => FakePipelineMonitorApiService(),
      pipelineOverviewApiServiceFactory: () => FakePipelineOverviewApiService(),
      packsApiServiceFactory: () => FakePacksApiService(),
      incidentsApiServiceFactory: () => FakeIncidentsApiService(),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(LoginScreen.loginButtonKey));
  await tester.pumpAndSettle();
}

Future<void> _waitForBannerText(
  WidgetTester tester,
  String text,
  String description,
) {
  return pumpUntil(
    tester,
    () => find.textContaining(text).evaluate().isNotEmpty,
    description: description,
  );
}

Future<void> _waitForConnected(WidgetTester tester) {
  return pumpUntil(
    tester,
    () =>
        find.textContaining(_disconnectedText).evaluate().isEmpty &&
        find.textContaining(_unreachablePrefix).evaluate().isEmpty &&
        find.text('Connecting to server...').evaluate().isEmpty,
    description: 'connected state',
  );
}

/// Lets any exit animation finish before asserting the add action is gone.
Future<void> _expectNoAddAffordanceOrSkeleton(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 1));
  expect(find.byKey(WorkbenchNoProjectShell.addProjectKey), findsNothing);
  expect(find.byKey(WorkbenchNoProjectShell.loadingKey), findsNothing);
  expect(find.byType(SkeletonList), findsNothing);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'TC-001 unreachable server shows no Add project and no skeleton, even '
    'while a retried load is in flight',
    (tester) async {
      final server = await _startServer(_downHealth);
      // The list fails on launch (the server is down), so launch resolves to
      // no project and the no-project workbench shows.
      final service = _GatedProjectApiService()..shouldFail = true;

      await _pumpApp(tester, serverUrl: server.url, projectApiService: service);
      await _waitForBannerText(
        tester,
        _unreachablePrefix,
        'unreachable banner',
      );
      expect(find.byKey(WorkbenchNoProjectShell.rootKey), findsOneWidget);
      expect(
        find.byKey(WorkbenchNoProjectShell.disconnectedKey),
        findsOneWidget,
      );
      await _expectNoAddAffordanceOrSkeleton(tester);

      // Retry with the next load held open: the in-flight load must not
      // surface a skeleton or an Add action while the server is unreachable.
      // The gate is never released: a pending future holds no timer, and
      // completing it after teardown would notify a disposed controller.
      service
        ..shouldFail = false
        ..gate = Completer<void>();
      await tester.tap(find.byKey(WorkbenchNoProjectShell.retryKey));
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.byKey(WorkbenchNoProjectShell.disconnectedKey),
        findsOneWidget,
      );
      await _expectNoAddAffordanceOrSkeleton(tester);
    },
  );

  testWidgets(
    'TC-002 disconnect after connect hides Add project; TC-003 reconnect '
    'reloads the list and opens the workbench on the new project',
    (tester) async {
      final server = await _startServer(_okHealth);
      final service = _GatedProjectApiService();

      await _pumpApp(tester, serverUrl: server.url, projectApiService: service);
      await _waitForConnected(tester);
      expect(
        find.byKey(WorkbenchNoProjectShell.addProjectKey),
        findsOneWidget,
      );

      server.respondTo('/health', _downHealth);
      await _waitForBannerText(tester, _disconnectedText, 'disconnected banner');
      await _expectNoAddAffordanceOrSkeleton(tester);
      expect(
        find.byKey(WorkbenchNoProjectShell.disconnectedKey),
        findsOneWidget,
      );

      // Server-side change while the client could not see it.
      await service.addProject('Created While Down', '/tmp/created-while-down');
      server.respondTo('/health', _okHealth);

      await waitForWorkbench(tester);
      expect(find.byType(WorkbenchNoProjectShell), findsNothing);
      expect(find.text('Created While Down'), findsWidgets);
    },
  );

  testWidgets(
    'TC-003 unreachable -> connected via Settings URL change reloads the '
    'projects and opens the workbench',
    (tester) async {
      final down = await _startServer(_downHealth);
      final healthy = await _startServer(_okHealth);
      final service = _GatedProjectApiService();
      await service.addProject('Healthy Project', '/tmp/healthy-project');
      // The list fails while the server is down; it recovers with the server.
      service.shouldFail = true;

      await _pumpApp(tester, serverUrl: down.url, projectApiService: service);
      await _waitForBannerText(
        tester,
        _unreachablePrefix,
        'unreachable banner',
      );
      await _expectNoAddAffordanceOrSkeleton(tester);

      service.shouldFail = false;
      await tester.tap(find.byKey(WorkbenchNoProjectShell.settingsKey));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(SettingsScreen.serverUrlFieldKey),
        healthy.url,
      );
      await tester.tap(find.byKey(SettingsScreen.saveButtonKey));
      await tester.pumpAndSettle();

      await pumpUntil(
        tester,
        () => healthy.requestsFor('/health').isNotEmpty,
        description: 'healthy /health request',
      );
      if (find.byType(SettingsScreen).evaluate().isNotEmpty) {
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      // A sign-in belongs to one address, so the new one asks for its own.
      await tester.tap(find.byKey(LoginScreen.loginButtonKey));
      await tester.pumpAndSettle();

      await waitForWorkbench(tester);
      expect(find.byType(WorkbenchNoProjectShell), findsNothing);
      expect(find.text('Healthy Project'), findsWidgets);
    },
  );
}
