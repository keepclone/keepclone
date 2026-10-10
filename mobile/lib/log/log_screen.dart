import 'package:flutter/material.dart';

import '../shared/confirm_step.dart';
import 'log_entry.dart';
import 'log_file.dart';
import 'log_level_choice.dart';
import 'log_share.dart';

/// The log on this phone, newest first: how much it records, and the
/// two things a person does with it — share it with whoever they report
/// a problem to, and clear it.
///
/// It is read once when the screen opens and again after a clear; a
/// record written while the screen is open shows the next time it
/// opens, as a log viewer that does not follow its file does.
class LogScreen extends StatefulWidget {
  const LogScreen({
    required this.store,
    required this.choice,
    required this.share,
    super.key,
  });

  final LogStore store;
  final LogLevelChoice choice;
  final LogShare share;

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  /// Oldest first, as the store answers; null until read.
  List<LogEntry>? _entries;
  var _couldNotRead = false;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final entries = await widget.store.entries();
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _couldNotRead = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() => _couldNotRead = true);
    }
  }

  Future<void> _chooseLevel() async {
    final option = await showModalBottomSheet<LogLevelOption>(
      context: context,
      builder: (context) =>
          SafeArea(child: _LevelChoices(selected: widget.choice.value)),
    );
    if (option == null) return;
    final kept = await widget.choice.choose(option);
    if (!kept) _say('Your choice could not be kept on this device.');
  }

  Future<void> _share() async {
    setState(() => _busy = true);
    try {
      await widget.share.share(await widget.store.entries());
    } on Object {
      _say('The log could not be shared.');
    }
    if (!mounted) return;
    setState(() => _busy = false);
  }

  Future<void> _clear() async {
    final yes = await confirmStep(
      context,
      title: 'Clear the log?',
      message:
          'Everything recorded on this phone so far is removed. If you '
          'are about to report a problem, share the log first.',
      action: 'Clear',
    );
    if (!yes || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.store.clear();
      await widget.share.forgetCopy();
    } on Object {
      _say('The log could not be cleared.');
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _read();
  }

  void _say(String sentence) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(sentence)));
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final idle = !_busy && entries != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('App log'),
        actions: [
          IconButton(
            tooltip: 'Share',
            onPressed: idle && entries.isNotEmpty ? _share : null,
            icon: const Icon(Icons.share_outlined, semanticLabel: 'Share'),
          ),
          IconButton(
            tooltip: 'Clear',
            onPressed: idle && entries.isNotEmpty ? _clear : null,
            icon: const Icon(Icons.delete_outline, semanticLabel: 'Clear'),
          ),
        ],
      ),
      body: Column(
        children: [
          _LevelRow(choice: widget.choice, onTap: _chooseLevel),
          const Divider(height: 1),
          Expanded(
            child: _Body(
              entries: entries,
              couldNotRead: _couldNotRead,
              onRetry: _read,
            ),
          ),
        ],
      ),
    );
  }
}

/// The words for each option, as the row and the sheet say them.
String levelLabel(LogLevelOption option) => switch (option) {
  LogLevelOption.everything => 'Everything',
  LogLevelOption.information => 'Information',
  LogLevelOption.warningsAndErrors => 'Warnings and errors',
  LogLevelOption.errorsOnly => 'Errors only',
  LogLevelOption.off => 'Off',
};

class _LevelRow extends StatelessWidget {
  const _LevelRow({required this.choice, required this.onTap});

  final LogLevelChoice choice;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LogLevelOption>(
      valueListenable: choice,
      builder: (context, option, _) => ListTile(
        leading: const Icon(Icons.tune),
        title: const Text('Records'),
        subtitle: Text(levelLabel(option)),
        onTap: onTap,
      ),
    );
  }
}

/// The sheet the level is picked from; pops the option tapped.
class _LevelChoices extends StatelessWidget {
  const _LevelChoices({required this.selected});

  final LogLevelOption selected;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Records',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          RadioGroup<LogLevelOption>(
            groupValue: selected,
            onChanged: (value) => Navigator.of(context).pop(value),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in LogLevelOption.values)
                  RadioListTile<LogLevelOption>(
                    value: option,
                    title: Text(levelLabel(option)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The entries newest first, or why there are none to show.
class _Body extends StatelessWidget {
  const _Body({
    required this.entries,
    required this.couldNotRead,
    required this.onRetry,
  });

  final List<LogEntry>? entries;
  final bool couldNotRead;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final entries = this.entries;
    if (couldNotRead) {
      return _Sentence(
        sentence: 'The log could not be read.',
        action: TextButton(onPressed: onRetry, child: const Text('Try again')),
      );
    }
    if (entries == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (entries.isEmpty) {
      return const _Sentence(sentence: 'Nothing recorded yet.');
    }
    return SafeArea(
      top: false,
      child: ListView.builder(
        itemCount: entries.length,
        itemBuilder: (context, index) =>
            _EntryRow(entry: entries[entries.length - 1 - index]),
      ),
    );
  }
}

class _Sentence extends StatelessWidget {
  const _Sentence({required this.sentence, this.action});

  final String sentence;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final action = this.action;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(sentence, textAlign: TextAlign.center),
            ?action,
          ],
        ),
      ),
    );
  }
}

/// One entry: when, how much it matters and who wrote it on one line,
/// the message under it, and an error's first line under that.
class _EntryRow extends StatelessWidget {
  const _EntryRow({required this.entry});

  final LogEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final severe = entry.level == 'SEVERE';
    final heading = theme.textTheme.labelSmall?.copyWith(
      color: severe
          ? theme.colorScheme.error
          : theme.colorScheme.onSurfaceVariant,
    );
    final error = entry.error;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_shownTime(entry)}  ${entry.level}  ${entry.logger}',
            style: heading,
          ),
          Text(entry.message, style: theme.textTheme.bodySmall),
          if (error != null)
            Text(
              error.split('\n').first,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

/// The entry's time in this phone's time zone, to the second; the
/// stamp as written where it does not read.
String _shownTime(LogEntry entry) {
  final instant = entry.instant?.toLocal();
  if (instant == null) return entry.time;
  String two(int value) => '$value'.padLeft(2, '0');
  return '${instant.year}-${two(instant.month)}-${two(instant.day)} '
      '${two(instant.hour)}:${two(instant.minute)}:${two(instant.second)}';
}
