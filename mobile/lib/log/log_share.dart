import 'dart:io';

import 'package:flutter/services.dart';

import 'log_entry.dart';
import 'log_text.dart';

/// Hands the log to Android's share sheet. An interface so the screen
/// can be tested without a platform.
abstract interface class LogShare {
  /// Shares [oldestFirst] as one text file; answers once the share
  /// sheet has been asked for. Throws when the file cannot be written
  /// or the sheet cannot be opened.
  Future<void> share(List<LogEntry> oldestFirst);

  /// Removes the copy the last share wrote, if one is there. Called when
  /// the log is cleared, so a clear leaves no record on the phone. Not
  /// after a share: the target may still be reading the file. Throws
  /// when the copy is there and cannot be removed.
  Future<void> forgetCopy();
}

/// [LogShare] over the app's own channel, answered by `LogShare.kt`
/// beside `MainActivity.kt`.
///
/// **A text file, not the clipboard.** A whole log copied would sit in
/// the clipboard's history and a keyboard's suggestions, and a long one
/// is cut short there. The file is written under [directory] — the
/// app's cache, which the manifest's `FileProvider` names — and the
/// platform shares it by a `content://` link it grants the target alone.
final class ChannelLogShare implements LogShare {
  ChannelLogShare({
    required this.appVersion,
    required this.coreVersion,
    required this.directory,
    MethodChannel channel = const MethodChannel(channelName),
    DateTime Function() now = DateTime.now,
  }) : _channel = channel,
       _now = now;

  static const channelName = 'keepclone/log_share';

  /// The folder under [directory] the file goes in, as
  /// `res/xml/log_share_paths.xml` names it.
  static const folder = 'shared_log';

  static const fileName = 'keepclone-log.txt';

  final String appVersion;

  /// The core's own version, asked of the core when a log is shared.
  final Future<String> Function() coreVersion;

  /// The app's cache directory.
  final Future<Directory> Function() directory;

  final MethodChannel _channel;
  final DateTime Function() _now;

  @override
  Future<void> share(List<LogEntry> oldestFirst) async {
    final text = logText(
      entries: oldestFirst,
      appVersion: appVersion,
      coreVersion: await coreVersion(),
      madeAt: _now(),
    );
    final file = await _written(text);
    await _channel.invokeMethod<void>('share', {'path': file.path});
  }

  @override
  Future<void> forgetCopy() async {
    final copy = await _copy();
    if (await copy.exists()) await copy.delete();
  }

  Future<File> _written(String text) async {
    final copy = await _copy();
    await copy.parent.create(recursive: true);
    return copy.writeAsString(text, flush: true);
  }

  Future<File> _copy() async {
    final cache = await directory();
    return File('${cache.path}/$folder/$fileName');
  }
}
