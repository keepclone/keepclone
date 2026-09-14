import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/sync/data/account_storage_api_client.dart';
import 'package:keepclone/sync/domain/account_storage.dart';
import 'package:keepclone/sync/domain/account_storage_transport.dart';

import '../support/test_storage.dart';

const _gigabyte = 1024 * 1024 * 1024;

/// Where the faked clock starts.
final _epoch = DateTime.utc(2026, 9, 14, 12);

AccountStorageFigure _used(int totalBytes, {int? limit = _gigabyte}) =>
    AccountStorageFigure(totalBytes: totalBytes, limitBytes: limit);

void main() {
  group('whether the account is full', () {
    late FakeAccountStorageServer server;
    late DateTime now;
    late AccountStorage storage;
    late List<bool> published;

    setUp(() {
      server = FakeAccountStorageServer();
      now = _epoch;
      published = [];
      storage = AccountStorage(
        transport: server,
        now: () => now,
        onChanged: (changed) => published.add(changed.isFull),
      );
    });

    /// The account refused a write while the server counted [atRefusal].
    Future<void> refusedAt(AccountStorageFigure atRefusal) async {
      server.figure = atRefusal;
      await storage.refused();
    }

    /// A read a minute after the last one, finding [figure].
    Future<bool> aMinuteLaterFinding(AccountStorageFigure figure) {
      server.figure = figure;
      now = now.add(AccountStorage.readWhileFullEvery);
      return storage.mayAddBytes();
    }

    test('starts with room, and asks nothing to say so', () async {
      check(await storage.mayAddBytes()).isTrue();

      check(storage.isFull).isFalse();
      check(server.reads).equals(0);
    });

    test('a refusal makes it full and reads storage once', () async {
      await refusedAt(_used(_gigabyte));

      check(storage.isFull).isTrue();
      check(server.reads).equals(1);
      check(storage.figure).equals(_used(_gigabyte));
      check(published).deepEquals([true, true]);
    });

    test('the first read after the refusal is the baseline, never room, even '
        'when it already finds less stored', () async {
      // Another device freed space between the refusal and the read: the
      // baseline includes that room, and this device waits for more.
      await refusedAt(_used(100));

      check(storage.isFull).isTrue();
      check(await storage.mayAddBytes()).isFalse();
    });

    test('less stored than the baseline is room', () async {
      await refusedAt(_used(_gigabyte));

      check(await aMinuteLaterFinding(_used(_gigabyte - 1))).isTrue();
      check(storage.isFull).isFalse();
    });

    test('a higher limit is room', () async {
      await refusedAt(_used(_gigabyte));

      final raised = _used(_gigabyte, limit: 2 * _gigabyte);
      check(await aMinuteLaterFinding(raised)).isTrue();
    });

    test('no limit at all is room', () async {
      await refusedAt(_used(_gigabyte));

      check(await aMinuteLaterFinding(_used(_gigabyte, limit: null))).isTrue();
    });

    test('as much stored or more under the same limit stays full', () async {
      // A picture that does not fit would otherwise go up and be refused
      // again at every check.
      await refusedAt(_used(_gigabyte - 10));

      check(await aMinuteLaterFinding(_used(_gigabyte - 10))).isFalse();
      check(await aMinuteLaterFinding(_used(_gigabyte))).isFalse();
      check(storage.isFull).isTrue();
    });

    test('a limit where the baseline had none is not a higher one', () async {
      await refusedAt(_used(500, limit: null));

      check(await aMinuteLaterFinding(_used(500, limit: 400))).isFalse();
    });

    test('while full, asking reads at most once a minute', () async {
      await refusedAt(_used(_gigabyte));

      for (var second = 0; second < 59; second += 5) {
        now = _epoch.add(Duration(seconds: second));
        check(await storage.mayAddBytes()).isFalse();
      }
      check(server.reads).equals(1);

      now = _epoch.add(AccountStorage.readWhileFullEvery);
      await storage.mayAddBytes();
      check(server.reads).equals(2);
    });

    test('while not full, asking never reads', () async {
      for (var minute = 0; minute < 5; minute++) {
        now = _epoch.add(Duration(minutes: minute));
        check(await storage.mayAddBytes()).isTrue();
      }

      check(server.reads).equals(0);
    });

    test('a free while full reads at once, and one with room clears '
        'it', () async {
      await refusedAt(_used(_gigabyte));
      server.figure = _used(_gigabyte - 2048);

      await storage.freed();

      check(server.reads).equals(2);
      check(storage.isFull).isFalse();
    });

    test('a free while not full reads nothing', () async {
      await storage.freed();

      check(server.reads).equals(0);
    });

    test('a read that does not come back changes nothing and throws '
        'nothing', () async {
      await refusedAt(_used(_gigabyte));
      for (final failure in const [
        ApiException(message: 'no route to host'),
        ApiException(message: 'timed out', timedOutIn: RequestPhase.headers),
        ApiException(message: 'bad gateway', statusCode: 502),
      ]) {
        server.failWith = failure;
        server.figure = _used(0, limit: null);

        check(await aMinuteLaterFinding(_used(0, limit: null))).isFalse();
        await storage.freed();
      }

      check(storage.isFull).isTrue();
      check(storage.figure).equals(_used(_gigabyte));
    });

    test('a refused session is rethrown', () async {
      await refusedAt(_used(_gigabyte));
      server.failWith = const SessionRejected(message: 'revoked');

      await check(storage.freed()).throws<SessionRejected>();
      await check(storage.refused()).throws<SessionRejected>();
    });

    test('but not out of a read nobody waits on', () async {
      server.failWith = const SessionRejected(message: 'revoked');

      await storage.read();
    });

    test('trying once clears it, and a refusal after that takes a new '
        'baseline', () async {
      await refusedAt(_used(_gigabyte));

      storage.tryOnce();
      check(storage.isFull).isFalse();
      check(await storage.mayAddBytes()).isTrue();
      check(server.reads).equals(1);

      // Refused again at the lower figure: room is now measured from there.
      await refusedAt(_used(_gigabyte - 4096));
      check(await aMinuteLaterFinding(_used(_gigabyte - 4096))).isFalse();
      check(await aMinuteLaterFinding(_used(_gigabyte - 4097))).isTrue();
    });

    test('a read that set out before a refusal decides nothing', () async {
      server.figure = _used(10);
      final earlier = storage.read();

      server.figure = _used(_gigabyte);
      await storage.refused();
      await earlier;

      // The refusal's own read is the baseline, not the older figure.
      check(await aMinuteLaterFinding(_used(_gigabyte - 1))).isTrue();
    });
  });

  group('reading it over the wire', () {
    AccountStorageTransport transportAnswering(Map<String, Object?> body) =>
        HttpAccountStorageTransport(
          apiClient: AccountStorageApiClient(
            ApiClient.authenticated(
              baseUrl: Uri.parse('http://example.test:8080'),
              token: 'tkn',
              httpClient: MockClient((request) async {
                check(request.url.path).equals('/account/storage');
                return http.Response(
                  jsonEncode(body),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }),
            ),
          ),
        );

    test('an account nothing bounds answers no limit', () async {
      final transport = transportAnswering({
        'snapshots': {'count': 12, 'bytes': 34567},
        'blobs': {'count': 3, 'bytes': 900000},
        'total_bytes': 934567,
      });

      check(
        await transport.read(),
      ).equals(const AccountStorageFigure(totalBytes: 934567));
    });

    test('an answer in another shape is unreadable, and changes nothing '
        'about a full account', () async {
      final transport = transportAnswering({'status': 'UP'});
      await check(transport.read()).throws<UnreadableStorageFigure>();

      final storage = AccountStorage(transport: transport);
      await storage.refused();
      await storage.read();
      check(storage.isFull).isTrue();
      check(storage.figure).isNull();
    });

    test('a bounded one answers its limit', () async {
      final transport = transportAnswering({
        'snapshots': {'count': 12, 'bytes': 34567},
        'blobs': {'count': 3, 'bytes': 900000},
        'total_bytes': 934567,
        'limit_bytes': _gigabyte,
        'limit_until': '2026-10-12T00:00:00Z',
      });

      check(await transport.read()).equals(
        const AccountStorageFigure(totalBytes: 934567, limitBytes: _gigabyte),
      );
    });
  });
}
