import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waitinator/eta_state.dart';
import 'package:waitinator/observation.dart';
import 'package:waitinator/recordings.dart';

EtaState _queue(int target, List<(int, int)> entries) {
  final state = EtaState(target);
  for (final (position, timestamp) in entries) {
    state.add(
        Observation(DateTime.fromMillisecondsSinceEpoch(timestamp), position));
  }
  return state;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Record queues', () async {
    final directory = Directory.systemTemp.createTempSync("waitinator-test");
    addTearDown(() => directory.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel("plugins.flutter.io/path_provider"),
            (call) async => directory.path);
    await initStorage();

    expect(recordingsText(), "");
    finishOngoing();
    expect(recordingsText(), "");

    // The ongoing queue is included, and isn't duplicated when finished
    final first = _queue(0, [(10, 1000), (7, 2000), (7, 3001)]);
    saveOngoing(first);
    expect(recordingsText(), "0 10 1000 7 2000 7 3001\n");
    expect(loadOngoing(), first);
    finishOngoing();
    expect(recordingsText(), "0 10 1000 7 2000 7 3001\n");
    expect(loadOngoing(), null);

    // Finished queues are kept, oldest first, even with just one entry
    saveOngoing(_queue(123, [(53, 4000)]));
    finishOngoing();
    saveOngoing(_queue(5, [(1, 5000)]));
    expect(
        recordingsText(), "0 10 1000 7 2000 7 3001\n123 53 4000\n5 1 5000\n");
  });
}
