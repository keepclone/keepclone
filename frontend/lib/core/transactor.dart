import 'dart:async';

import '../database/app_database.dart';

/// The zone value that says a transaction is open.
///
/// A symbol rather than a private object so that the whole app agrees on one
/// key without anything having to be handed around.
const _openTransaction = #keepcloneOpenTransaction;

/// Runs a unit of work so that everything it writes commits together.
///
/// A service owns the transaction boundary for its feature
/// (`doc/adr/0022-features-are-modules.md`), and takes one of these rather
/// than [AppDatabase]: business logic that can reach the database can also
/// reach any table in the app, and a test that wants to prove a rollback
/// should not have to own a database to do it.
abstract class Transactor {
  /// Runs [work] as one transaction, returning whatever it returns.
  ///
  /// Anything [work] throws rolls the transaction back and propagates, so a
  /// caller that wants a partial result has to catch inside.
  ///
  /// Reentrant: a service calling another service's method nests rather than
  /// deadlocking, and the inner block commits with the outer one.
  Future<T> run<T>(Future<T> Function() work);

  /// Whether the caller is somewhere inside [run].
  ///
  /// On the zone rather than passed down as an argument, because the code
  /// that has to ask is several calls below the service that opened the
  /// transaction and none of the calls in between has any other reason to
  /// carry it — which is also how drift resolves its own statements.
  ///
  /// `RecordGateway.markDirty` reads this: a change and the promise to sync
  /// it have to commit together
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`), and making a record
  /// dirty outside the transaction that wrote the change is a silent way to
  /// lose an edit. Being able to see the boundary from below is what turns
  /// that convention into a rail.
  static bool get inTransaction => Zone.current[_openTransaction] == true;
}

/// The real one, over drift.
class DatabaseTransactor implements Transactor {
  const DatabaseTransactor(this._db);

  final AppDatabase _db;

  /// The marker zone is forked *inside* drift's transaction zone, never
  /// around it, so drift still resolves the statements [work] runs to the
  /// transaction's executor rather than to the database.
  @override
  Future<T> run<T>(Future<T> Function() work) => _db.transaction(
    () => runZoned(work, zoneValues: const {_openTransaction: true}),
  );
}
