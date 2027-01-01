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

// REQ-SERVER-039 AC-005: the offline demo service serves 27 executions of one
// node across three definition hashes; filtering by hash narrows the list and
// opening one execution shows its turn breakdown.

import 'package:artalized_ui/artalized_ui.dart';
import 'package:artalized_ui/src/demo/demo_services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('node history filters by definition hash and opens turns', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1400, 2400);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: NodeHistoryScreen(
          source: DemoPipelineMonitorApiService(),
          identity: 'demo:demo-pipeline/draft',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(NodeHistoryScreen.rowKey('demo-nr-24')), findsOneWidget);
    expect(find.byKey(NodeHistoryScreen.rowKey('demo-nr-1')), findsOneWidget);

    await tester.enterText(
      find.byKey(NodeHistoryScreen.filterFieldKey('definition_hash')),
      'demo-hash-a',
    );
    await tester.tap(find.byKey(NodeHistoryScreen.applyKey));
    await tester.pumpAndSettle();

    expect(find.byKey(NodeHistoryScreen.rowKey('demo-nr-1')), findsOneWidget);
    expect(find.byKey(NodeHistoryScreen.rowKey('demo-nr-24')), findsNothing);

    await tester.tap(find.byKey(NodeHistoryScreen.rowKey('demo-nr-1')));
    await tester.pumpAndSettle();

    expect(find.byKey(NodeHistoryScreen.detailKey), findsOneWidget);
    expect(find.byKey(NodeHistoryScreen.turnTableKey), findsOneWidget);

    final turnTable = tester.widget<DataTable>(
      find.byKey(NodeHistoryScreen.turnTableKey),
    );
    // Three turns of the node itself and two of the sub-agent it dispatched
    // (REQ-PIPELINE-119).
    expect(turnTable.rows, hasLength(5));
    final turnCells = [
      for (final cell in turnTable.rows.first.cells) (cell.child as Text).data,
    ];
    // Turn, kind, source, input, output, cache read, cache write.
    expect(turnCells, ['0', 'human_prompt', 'node_prompt', '12', '310', '0', '640']);

    // REQ-PIPELINE-111 AC-005: the prefix composition sits under the turn
    // table and shows an unobtainable component as unknown, never 0.
    final composition = tester.widget<DataTable>(
      find.byKey(NodeHistoryScreen.prefixCompositionKey),
    );
    final compositionRows = {
      for (final row in composition.rows)
        (row.cells[0].child as Text).data: (row.cells[1].child as Text).data,
    };
    expect(compositionRows['Total'], '652');
    expect(compositionRows['MCP tool schemas'], 'unknown');
  });
}
