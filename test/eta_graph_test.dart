import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waitinator/compute_estimate.dart';
import 'package:waitinator/eta_graph.dart';
import 'package:waitinator/eta_state.dart';
import 'package:waitinator/observation.dart';

/// Returns the number of sample marks in the graph, after checking that all of
/// them are inside of it
Future<int> _countMarks(
    WidgetTester tester, int target, List<int> positions) async {
  final start = DateTime(2026, 12, 30, 12);
  final state = EtaState(target);
  for (final (i, position) in positions.indexed) {
    state.add(Observation(start.add(Duration(minutes: 5 * i)), position));
  }

  await tester.pumpWidget(MaterialApp(
      home: SizedBox.expand(child: EtaGraph(state, computeEstimate(state)!))));

  final lines = <(Offset, Offset, double)>[];
  expect(
      find.descendant(
          of: find.byType(EtaGraph), matching: find.byType(CustomPaint)),
      paints
        ..everything((Symbol method, List<dynamic> arguments) {
          if (method == #drawLine) {
            lines.add((
              arguments[0] as Offset,
              arguments[1] as Offset,
              (arguments[2] as Paint).strokeWidth
            ));
          }
          return true;
        }));

  // The axes are painted first, X and then Y
  final yAxis = lines[1];
  final marks = lines.where((line) => line.$3 == 4.0).toList();
  for (final (from, to, _) in marks) {
    for (final y in [from.dy, to.dy]) {
      expect(y, inInclusiveRange(yAxis.$1.dy - 0.01, yAxis.$2.dy + 0.01));
    }
  }
  return marks.length;
}

void main() {
  testWidgets('All observations before the target are marked', (tester) async {
    expect(await _countMarks(tester, 0, [3, 2, 1]), 3);
    expect(await _countMarks(tester, 13, [10, 11, 12]), 3);
  });

  testWidgets('Arriving at the target is not marked', (tester) async {
    expect(await _countMarks(tester, 0, [3, 2, 0]), 2);
    expect(await _countMarks(tester, 13, [10, 11, 13]), 2);
  });

  testWidgets('Passing the target is not marked', (tester) async {
    expect(await _countMarks(tester, 13, [10, 11, 15]), 2);
  });
}
