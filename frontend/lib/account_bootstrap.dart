import 'sync/domain/before_first_pull.dart';
import 'sync/domain/record_fetch.dart';
import 'sync/domain/record_gateway.dart';

/// How an account is reconstituted on a device that has only just enrolled.
///
/// **The order is the entire content, and it is here so that it can be read
/// in one place.** The settings record is the only one whose address a device
/// can derive from the account's keys; every other address is inside it, so
/// nothing else is reachable until it has landed
/// (`doc/adr/0018-records-on-the-wire.md`). Two steps, in the order they are
/// written.
///
/// It sits above sync rather than inside it because it is a startup concern,
/// not a record crossing: `RecordGateway` moves records between a domain and
/// the wire and has no opinion about when an app is ready. What sync
/// contributes is the *when* — it is the only layer that knows there is
/// connectivity, so it runs this and runs it again if it fails
/// (`BeforeFirstPull`).
///
/// **Which records belong to which step is not decided here.** Each feature's
/// `RecordHandler` answers that with [RecordFetch], and cannot decline to,
/// so a domain added later is asked the question at the moment it joins
/// record-based sync rather than by someone remembering to edit this file.
///
/// The cursor is untouched, so everything fetched here arrives again during
/// the pull and is applied idempotently. This is about *when* records land,
/// not whether.
class AccountBootstrap implements BeforeFirstPull {
  const AccountBootstrap(this._gateway);

  final RecordGateway _gateway;

  @override
  Future<void> run(FetchRecords fetch) async {
    final entryPoint = await _gateway.addressesFor(
      RecordFetch.accountEntryPoint,
    );
    await fetch(entryPoint);

    // Only knowable now: these addresses were inside the record above, and on
    // a device that has just enrolled they did not exist a moment ago.
    final named = await _gateway.addressesFor(RecordFetch.afterEntryPoint);
    await fetch(named);
  }
}
