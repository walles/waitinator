import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get_storage/get_storage.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:waitinator/eta_state.dart';

const _etaStateKey = "etaState";

/// Each recording has its own key, ending with when the queue was closed, in
/// milliseconds since the epoch. Saving a recording never touches any other
/// recordings, including those made in other browser tabs.
///
/// Local storage is shared between all sites on the same host, so the prefix
/// has to be specific to us.
const _recordingKeyPrefix = "waitinator-recording-";

/// Must finish before any of the other functions in this file are called
Future<void> initStorage() async {
  await GetStorage.init();
}

EtaState? loadOngoing() {
  final String? serialized = GetStorage().read(_etaStateKey);
  return serialized == null ? null : EtaState.deserialize(serialized);
}

void saveOngoing(EtaState state) {
  GetStorage().write(_etaStateKey, state.serialize());
}

/// Move the ongoing queue, if any, to the recordings.
///
/// Throws if the recording can't be saved, and then the queue is still ongoing.
Future<void> finishOngoing(DateTime now) async {
  final String? serialized = GetStorage().read(_etaStateKey);
  if (serialized == null) {
    return;
  }

  await SharedPreferencesAsync().setString(
      "$_recordingKeyPrefix${now.millisecondsSinceEpoch}", serialized);
  GetStorage().remove(_etaStateKey);
}

/// Finished queues, in the order they were closed
Future<List<String>> _finished() async {
  final stored = await SharedPreferencesAsync().getAll();
  final keys = stored.keys
      .where((key) => key.startsWith(_recordingKeyPrefix))
      .toList()
    ..sort();
  return keys.map((key) => stored[key]).whereType<String>().toList();
}

/// One line per queue, in the order they were closed, with any ongoing queue
/// last. See `EtaState.serialize()` for the line format.
Future<String> recordingsText() async {
  final String? ongoing = GetStorage().read(_etaStateKey);
  return [...await _finished(), if (ongoing != null) ongoing]
      .map((recording) => "$recording\n")
      .join();
}

const _shareSubject = "Waitinator queue recordings";

/// What to share, starting with an explanation for the human sharing it.
///
/// `EtaState.deserialize()` must return null for all lines in the explanation,
/// so that they can be told apart from the recordings.
@visibleForTesting
String shareText(String recordings) {
  return """
Here are my recorded queues, for improving Waitinator's forecasts.

Each line below is one queue: the number I was waiting for, then each number I entered and when, in milliseconds since 1970.

$recordings""";
}

/// Share using the system's share sheet, or copy to the clipboard if there is
/// none.
Future<void> shareRecordings(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  void show(String message) {
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  final recordings = await recordingsText();
  if (recordings.isEmpty) {
    show("Nothing recorded yet");
    return;
  }
  final text = shareText(recordings);

  try {
    await SharePlus.instance.share(ShareParams(
        subject: _shareSubject, text: text, mailToFallbackEnabled: false));
    return;
  } catch (e) {
    developer.log("Sharing failed, copying to the clipboard", error: e);
  }

  try {
    await Clipboard.setData(ClipboardData(text: text));
    show("Recordings copied to the clipboard");
  } catch (e) {
    developer.log("Copying failed", error: e);
    show("Unable to share or copy the recordings");
  }
}
