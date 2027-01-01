import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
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

base class _FullStorage extends InMemorySharedPreferencesAsync {
  _FullStorage() : super.empty();

  @override
  Future<bool> setString(
      String key, String value, SharedPreferencesOptions options) async {
    throw Exception("Storage full");
  }
}

DateTime _closedAt(int timestamp) =>
    DateTime.fromMillisecondsSinceEpoch(1798650000000 + timestamp);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;

  setUpAll(() async {
    directory = Directory.systemTemp.createTempSync("waitinator-test");
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel("plugins.flutter.io/path_provider"),
            (call) async => directory.path);
    await initStorage();
  });

  tearDownAll(() => directory.deleteSync(recursive: true));

  setUp(() async {
    // Forget any ongoing queue
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    await finishOngoing(_closedAt(0));

    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('Nothing to record', () async {
    await finishOngoing(_closedAt(1));
    expect(await recordingsText(), "");
  });

  test('The ongoing queue is included, and not duplicated when finished',
      () async {
    final queue = _queue(0, [(10, 1000), (7, 2000), (7, 3001)]);
    saveOngoing(queue);
    expect(await recordingsText(), "0 10 1000 7 2000 7 3001\n");
    expect(loadOngoing(), queue);

    await finishOngoing(_closedAt(1));
    expect(await recordingsText(), "0 10 1000 7 2000 7 3001\n");
    expect(loadOngoing(), null);
  });

  test('Queues are listed in the order they were closed', () async {
    saveOngoing(_queue(123, [(53, 4000)]));
    await finishOngoing(_closedAt(2));
    saveOngoing(_queue(0, [(10, 1000)]));
    await finishOngoing(_closedAt(1));
    saveOngoing(_queue(5, [(1, 5000)]));
    expect(await recordingsText(), "0 10 1000\n123 53 4000\n5 1 5000\n");
  });

  test('Recordings from other tabs are kept, other data is not shared',
      () async {
    saveOngoing(_queue(0, [(10, 1000)]));
    await finishOngoing(_closedAt(1));

    final otherTab = SharedPreferencesAsync();
    await otherTab.setString(
        "waitinator-recording-${_closedAt(2).millisecondsSinceEpoch}",
        "0 20 2000");
    await otherTab.setString("some-other-site", "secret");

    saveOngoing(_queue(0, [(30, 3000)]));
    await finishOngoing(_closedAt(3));
    expect(await recordingsText(), "0 10 1000\n0 20 2000\n0 30 3000\n");
  });

  test('Only the recordings parse in the shared text', () {
    final lines =
        shareText("0 10 1000 7 2000\n123 53 4000\n").trimRight().split("\n");
    expect(lines.first, startsWith("Here are my recorded queues"));
    expect(lines.map(EtaState.deserialize).nonNulls, [
      _queue(0, [(10, 1000), (7, 2000)]),
      _queue(123, [(53, 4000)]),
    ]);
  });

  test('The queue is still ongoing if saving the recording fails', () async {
    SharedPreferencesAsyncPlatform.instance = _FullStorage();
    final queue = _queue(0, [(10, 1000), (7, 2000)]);
    saveOngoing(queue);

    await expectLater(finishOngoing(_closedAt(1)), throwsException);
    expect(loadOngoing(), queue);
    expect(await recordingsText(), "0 10 1000 7 2000\n");
  });
}
