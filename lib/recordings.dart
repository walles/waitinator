import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get_storage/get_storage.dart';
import 'package:share_plus/share_plus.dart';
import 'package:waitinator/eta_state.dart';

const _etaStateKey = "etaState";
const _recordingsKey = "recordings";

/// GetStorage caches each container in memory and always writes all of it.
/// With the recordings in their own container, adding an observation in one
/// browser tab can't overwrite recordings made in another.
const _recordingsContainer = "recordings";

/// Must finish before any of the other functions in this file are called
Future<void> initStorage() async {
  await GetStorage.init();
  await GetStorage.init(_recordingsContainer);
}

EtaState? loadOngoing() {
  final String? serialized = GetStorage().read(_etaStateKey);
  return serialized == null ? null : EtaState.deserialize(serialized);
}

void saveOngoing(EtaState state) {
  GetStorage().write(_etaStateKey, state.serialize());
}

/// Move the ongoing queue, if any, to the recordings
void finishOngoing() {
  final String? serialized = GetStorage().read(_etaStateKey);
  if (serialized == null) {
    return;
  }

  GetStorage(_recordingsContainer)
      .write(_recordingsKey, [..._finished(), serialized]);
  GetStorage().remove(_etaStateKey);
}

List<String> _finished() {
  final List<dynamic>? recordings =
      GetStorage(_recordingsContainer).read(_recordingsKey);
  return recordings?.cast<String>() ?? [];
}

/// One line per queue, oldest first, with any ongoing queue last. See
/// `EtaState.serialize()` for the line format.
String recordingsText() {
  final String? ongoing = GetStorage().read(_etaStateKey);
  return [..._finished(), if (ongoing != null) ongoing]
      .map((recording) => "$recording\n")
      .join();
}

/// Share using the system's share sheet, or copy to the clipboard if there is
/// none.
Future<void> shareRecordings(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  void show(String message) {
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  final text = recordingsText();
  if (text.isEmpty) {
    show("Nothing recorded yet");
    return;
  }

  try {
    await SharePlus.instance
        .share(ShareParams(text: text, mailToFallbackEnabled: false));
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
