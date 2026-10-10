import 'package:checks/checks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/core/secure_store_adapter.dart';
import 'package:keepclone/log/log_entry.dart';
import 'package:keepclone/log/log_file.dart';
import 'package:keepclone/log/log_level_choice.dart';
import 'package:keepclone/log/log_screen.dart';
import 'package:keepclone/log/log_share.dart';

/// The log screen over an in-memory store and a share that records
/// what it was handed.
void main() {
  testWidgets('the newest record is first', (tester) async {
    final log = _Log([_entry('oldest'), _entry('middle'), _entry('newest')]);

    await log.pump(tester);

    final newest = tester.getTopLeft(find.text('newest')).dy;
    final oldest = tester.getTopLeft(find.text('oldest')).dy;
    check(newest).isLessThan(tester.getTopLeft(find.text('middle')).dy);
    check(newest).isLessThan(oldest);
  });

  testWidgets('share hands over every record, oldest first', (tester) async {
    final log = _Log([_entry('oldest'), _entry('newest')]);
    await log.pump(tester);

    await tester.tap(find.byTooltip('Share'));
    await tester.pumpAndSettle();

    check(
      log.shared.single.map((it) => it.message).toList(),
    ).deepEquals(['oldest', 'newest']);
  });

  testWidgets('a share that fails is said', (tester) async {
    final log = _Log([_entry('only')])..shareFails = true;
    await log.pump(tester);

    await tester.tap(find.byTooltip('Share'));
    await tester.pumpAndSettle();

    expect(find.text('The log could not be shared.'), findsOneWidget);
  });

  testWidgets('clear asks first, and a no keeps the log', (tester) async {
    final log = _Log([_entry('kept')]);
    await log.pump(tester);

    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Clear the log?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    check(log.held).length.equals(1);
    expect(find.text('kept'), findsOneWidget);
  });

  testWidgets('a yes empties the log and removes the shared copy', (
    tester,
  ) async {
    final log = _Log([_entry('gone')]);
    await log.pump(tester);

    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Clear'));
    await tester.pumpAndSettle();

    check(log.held).isEmpty();
    check(log.copiesForgotten).equals(1);
    expect(find.text('Nothing recorded yet.'), findsOneWidget);
  });

  testWidgets('the level is chosen from the screen and kept', (tester) async {
    final log = _Log([]);
    await log.pump(tester);
    expect(find.text('Information'), findsOneWidget);

    await tester.tap(find.text('Records'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Errors only'));
    await tester.pumpAndSettle();

    check(log.choice.value).equals(LogLevelOption.errorsOnly);
    check(log.keystore.entries['shell.log_level']).equals('errorsOnly');
    expect(find.text('Errors only'), findsOneWidget);
  });

  testWidgets('a log that could not be read is said, and read again', (
    tester,
  ) async {
    final log = _Log([_entry('back')])..readFails = true;
    await log.pump(tester);
    expect(find.text('The log could not be read.'), findsOneWidget);

    log.readFails = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();

    expect(find.text('back'), findsOneWidget);
  });
}

LogEntry _entry(String message) => LogEntry(
  time: stampOf(DateTime.utc(2026, 10, 10, 12)),
  level: 'INFO',
  logger: 'test',
  message: message,
);

/// The log as the screen sees it: what the store holds and what the
/// share was handed.
final class _Log implements LogStore, LogShare {
  _Log(List<LogEntry> entries) : held = [...entries];

  /// What the store holds, oldest first.
  final List<LogEntry> held;
  final shared = <List<LogEntry>>[];
  final keystore = _Keystore();
  late final choice = LogLevelChoice(LogLevelStore(keystore));
  var shareFails = false;
  var readFails = false;
  var copiesForgotten = 0;

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LogScreen(store: this, choice: choice, share: this),
      ),
    );
    await tester.pumpAndSettle();
  }

  @override
  Future<List<LogEntry>> entries() async {
    if (readFails) throw StateError('unreadable');
    return [...held];
  }

  @override
  Future<void> clear() async => held.clear();

  @override
  Future<void> share(List<LogEntry> oldestFirst) async {
    if (shareFails) throw StateError('no share sheet');
    shared.add(oldestFirst);
  }

  @override
  Future<void> forgetCopy() async => copiesForgotten++;
}

final class _Keystore implements ShellSecureStore {
  final entries = <String, String>{};

  @override
  Future<StoreEntry> read(String name) async =>
      StoreEntry.value(value: entries[name]);

  @override
  Future<StoreWrite> write(String name, String value) async {
    entries[name] = value;
    return const StoreWrite.done();
  }

  @override
  Future<StoreWrite> remove(String name) async {
    entries.remove(name);
    return const StoreWrite.done();
  }
}
