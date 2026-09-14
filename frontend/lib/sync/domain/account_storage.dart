import 'package:logging/logging.dart';

import '../../core/network/api_client.dart';
import 'account_storage_transport.dart';

/// The server's code for a write the account has no room for
/// (`doc/adr/0035-an-accounts-storage-is-bounded.md` §3).
///
/// One constant for both places it arrives: a push names it per record in
/// `rejected`, and an upload answers it with a 507. Kept spelled as the
/// server spells it, because it is matched on rather than read.
const String accountFull = 'account_full';

/// What the account holds, and what it is held to, as the server counted
/// them at one moment.
///
/// [limitBytes] is null when nothing bounds the account, which is the
/// self-hosted default. Compared by value, because the sync screen redraws
/// only when a read found something different.
class AccountStorageFigure {
  const AccountStorageFigure({required this.totalBytes, this.limitBytes});

  final int totalBytes;
  final int? limitBytes;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AccountStorageFigure &&
          other.totalBytes == totalBytes &&
          other.limitBytes == limitBytes;

  @override
  int get hashCode => Object.hash(totalBytes, limitBytes);

  @override
  String toString() =>
      'AccountStorageFigure($totalBytes of ${limitBytes ?? 'unbounded'})';
}

/// The default [AccountStorage.onChanged]: a state nobody is watching.
void _saysNothing(AccountStorage storage) {}

/// Whether the account is full, for one session, and when that is found out
/// again (`doc/adr/0028-outbox-gate.md` §3).
///
/// **One state of the account, not of each row.** While it stands, nothing
/// that adds bytes goes out -- no push, because a push adds a version, and
/// no upload -- and everything that frees space still does, because the
/// server never refuses it (`doc/adr/0035-an-accounts-storage-is-bounded.md`
/// §4). The engine and the transfer pass share one instance and ask it
/// before each; neither holds a row for it.
///
/// **Entered by a refusal and left by a read.** The read right after the
/// refusal is the baseline: the figure the account was full at. Room is a
/// later read that finds less stored than that, a higher limit, or no limit
/// at all. "Any room below the limit" would not do: a picture that does not
/// fit would go up and be refused again at every check.
///
/// **In memory, per session.** A new session starts not full, and finds out
/// on its first refused write: one refused push or upload per launch on a
/// full account, against a flag that would need a rule for when it is stale.
///
/// No clock of its own: when a read is due is measured on [now], and the
/// reads happen when somebody asks.
class AccountStorage {
  AccountStorage({
    required AccountStorageTransport transport,
    void Function(AccountStorage storage) onChanged = _saysNothing,
    DateTime Function() now = DateTime.now,
    Logger? logger,
  }) : _transport = transport,
       _onChanged = onChanged,
       _now = now,
       _logger = logger ?? Logger('AccountStorage');

  /// How often a full account is read when nothing else asks: often enough
  /// to notice space freed on another device soon, and twelve times less
  /// than a read every tick would be.
  static const Duration readWhileFullEvery = Duration(minutes: 1);

  final AccountStorageTransport _transport;

  /// Told after each change of [isFull] and each read that came back, for
  /// the module that publishes both.
  final void Function(AccountStorage storage) _onChanged;

  final DateTime Function() _now;
  final Logger _logger;

  bool _full = false;

  /// The figure read right after the refusal that made the account full, or
  /// null until a read has come back.
  AccountStorageFigure? _baseline;

  AccountStorageFigure? _figure;

  /// When storage was last asked for, answered or not.
  DateTime? _lastReadAt;

  /// Moved on by every refusal and every "Sync now", so a read that set out
  /// before either publishes its figure and decides nothing: what it counted
  /// predates the state it would be judging.
  int _generation = 0;

  /// Whether nothing that adds bytes may go out now.
  bool get isFull => _full;

  /// What the last read that came back found, or null before one has.
  AccountStorageFigure? get figure => _figure;

  /// A push or an upload was refused as [accountFull]: the account is full
  /// from now on, and storage is read for the baseline.
  ///
  /// A refused session is rethrown, as everywhere else in a flush or a pass.
  Future<void> refused() async {
    _full = true;
    _baseline = null;
    _generation++;
    _logger.info('the account is full; nothing that adds bytes goes out');
    _onChanged(this);
    await _read(rethrowSession: true);
  }

  /// Whether a push or an upload may go out now.
  ///
  /// Reads nothing while the account is not full. While it is, reads first
  /// when [readWhileFullEvery] has passed since the last read, which is what
  /// notices room freed somewhere else.
  Future<bool> mayAddBytes() async {
    if (!_full) return true;
    if (_readIsDue) await _read(rethrowSession: true);
    return !_full;
  }

  /// This device freed something on the server: reads now, while the
  /// account is full, so the same flush's push sees the room.
  Future<void> freed() async {
    if (!_full) return;
    await _read(rethrowSession: true);
  }

  /// "Sync now": what waits goes out once whether or not there is room.
  ///
  /// A write it lets through that is refused again starts over at [refused],
  /// with a new baseline. Reads nothing itself: the caller reads once the
  /// attempt it lets through is over ([read]).
  void tryOnce() {
    _full = false;
    _baseline = null;
    _generation++;
    _onChanged(this);
  }

  /// Reads storage for a surface that shows it, or for "Sync now" once its
  /// attempt is over.
  ///
  /// Never throws: nobody waits on it, and a refused session is already
  /// reported by the client that met it.
  Future<void> read() => _read(rethrowSession: false);

  bool get _readIsDue {
    final last = _lastReadAt;
    return last == null || !_now().isBefore(last.add(readWhileFullEvery));
  }

  /// Asks the server, publishes what came back, and judges it if nothing has
  /// moved the state on meanwhile.
  ///
  /// **A read that does not come back changes nothing and never throws**: it
  /// runs inside the flush and the pass, and a server that could not be
  /// reached, timed out, failed or answered in a shape this build cannot read
  /// would otherwise fail them for a reason that is not theirs. A refused
  /// session is the exception, where [rethrowSession] says so.
  Future<void> _read({required bool rethrowSession}) async {
    final generation = _generation;
    _lastReadAt = _now();
    final AccountStorageFigure figure;
    try {
      figure = await _transport.read();
    } on SessionRejected {
      if (rethrowSession) rethrow;
      return;
    } on ApiException catch (error) {
      _logger.info('could not read the account storage (${error.message})');
      return;
    } on UnreadableStorageFigure catch (error) {
      _logger.warning('$error');
      return;
    }
    _figure = figure;
    if (generation == _generation) _judge(figure);
    _onChanged(this);
  }

  /// The first read after a refusal becomes the baseline and is never room;
  /// a later one with room clears the state.
  void _judge(AccountStorageFigure figure) {
    if (!_full) return;
    final baseline = _baseline;
    if (baseline == null) {
      _baseline = figure;
      return;
    }
    if (!_hasRoom(figure, since: baseline)) return;
    _full = false;
    _baseline = null;
    _logger.info('the account has room again; what waited goes out');
  }

  /// Less stored than when it was full, a higher limit, or no limit at all.
  ///
  /// A limit where the baseline had none is not higher: none is unbounded.
  static bool _hasRoom(
    AccountStorageFigure figure, {
    required AccountStorageFigure since,
  }) {
    final limit = figure.limitBytes;
    if (limit == null) return true;
    if (figure.totalBytes < since.totalBytes) return true;
    final limitThen = since.limitBytes;
    return limitThen != null && limit > limitThen;
  }
}
