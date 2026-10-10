import 'package:flutter/material.dart';

import 'kept_log.dart';
import 'log_file.dart';
import 'log_level_choice.dart';
import 'log_screen.dart';
import 'log_share.dart';

/// The log on this phone, wired: the file, the level the person chose,
/// the share sheet, and the screen over the three. The composition root
/// builds one, hands [kept] to the root logger and [show] to settings'
/// row.
final class AppLog {
  AppLog({required this.file, required this.choice, required this.share});

  final LogFile file;
  final LogLevelChoice choice;
  final LogShare share;

  /// What the root logger's listener writes through.
  late final KeptLog kept = KeptLog(choice: choice, file: file);

  /// Pushes the log screen over [context].
  Future<void> show(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => LogScreen(store: file, choice: choice, share: share),
    ),
  );
}
