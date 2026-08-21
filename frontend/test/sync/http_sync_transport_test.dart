import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/sync/data/sync_api_client.dart';
import 'package:keepclone/sync/domain/http_sync_transport.dart';
import 'package:keepclone/sync/domain/record_kind.dart';
import 'package:keepclone/sync/domain/sync_codec.dart';
import 'package:keepclone/sync/domain/sync_transport.dart';
import 'package:keepclone/sync/domain/unreadable_record.dart';

/// Captures what the transport put on the wire, and replies with [responses]
/// keyed by path.
class _FakeServer {
  _FakeServer(this.responses);

  final Map<String, Object> responses;
  final List<http.BaseRequest> requests = [];
  int status = 200;

  http.Client get client => MockClient((request) async {
    requests.add(request);
    final body = responses[request.url.path] ?? const <String, Object?>{};
    return http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );
  });

  http.Request requestFor(String path) =>
      requests.firstWhere((r) => r.url.path == path) as http.Request;

  Map<String, Object?> bodyOf(String path) =>
      jsonDecode(requestFor(path).body) as Map<String, Object?>;

  Map<String, Object?> sentSnapshot() =>
      (bodyOf('/sync/push')['snapshots']! as List).single
          as Map<String, Object?>;
}

/// Wired with the plaintext codec on purpose: these tests are about what the
/// transport sends and how it handles a reply, and readable bodies are what
/// makes those assertions mean anything. The codec itself is covered in
/// `sync_codec_test.dart`.
HttpSyncTransport _transportFor(_FakeServer server, {String token = 'tkn'}) {
  return HttpSyncTransport(
    apiClient: SyncApiClient(
      ApiClient.authenticated(
        baseUrl: Uri.parse('http://example.test:8080'),
        token: token,
        httpClient: server.client,
      ),
    ),
    codec: const PlaintextSyncCodec(),
  );
}

const _snapshot = QueuedSnapshot(
  localId: 1,
  clientChangeId: '11111111-1111-4111-8111-111111111111',
  recordId: 'note-1',
  kind: RecordKind.note,
  contentJson: '{"title":"hi"}',
);

Map<String, Object?> _envelope(String payload) => {
  'v': 1,
  'enc': 'none',
  'data': payload,
};

void main() {
  group('push', () {
    test('sends snake_case fields the backend understands', () async {
      final server = _FakeServer({
        '/sync/push': {
          'seq_by_client_change_id': {_snapshot.clientChangeId: 7},
          'first_seq': 7,
          'last_seq': 7,
        },
      });

      final ack = await _transportFor(
        server,
      ).push([_snapshot], expectedSeqByRecordId: const {});

      final sent = server.sentSnapshot();
      check(sent['client_change_id']).equals(_snapshot.clientChangeId);
      check(sent['record_id']).equals('note-1');
      check(ack.seqByClientChangeId[_snapshot.clientChangeId]).equals(7);
      check(ack.firstSeq).equals(7);
      check(ack.lastSeq).equals(7);
    });

    test('sends no device id and no timestamp', () async {
      final server = _FakeServer({
        '/sync/push': {'seq_by_client_change_id': <String, Object?>{}},
      });

      await _transportFor(
        server,
      ).push([_snapshot], expectedSeqByRecordId: const {});

      // The server records neither, and sending them anyway would quietly
      // re-establish the metadata the log was stripped of.
      check(
        server.sentSnapshot().keys.toSet(),
      ).deepEquals({'client_change_id', 'record_id', 'content_json'});
    });

    test('names the version each record supersedes', () async {
      // The claim the server checks under its account lock. Sent as a map
      // beside the snapshots rather than per snapshot: it is a fact about
      // the record, and a chain would otherwise repeat it.
      final server = _FakeServer({
        '/sync/push': {'seq_by_client_change_id': <String, Object?>{}},
      });

      await _transportFor(
        server,
      ).push([_snapshot], expectedSeqByRecordId: const {'note-1': 12});

      final claimed =
          server.bodyOf('/sync/push')['expected_seq_by_record_id']
              as Map<String, Object?>;
      check(claimed).deepEquals({'note-1': 12});
    });

    test('an absent sequence range means nothing new was stored', () async {
      // The backend omits null fields, so a push that was entirely a replay
      // comes back with no range at all rather than a zero.
      final server = _FakeServer({
        '/sync/push': {
          'seq_by_client_change_id': {_snapshot.clientChangeId: 3},
        },
      });

      final ack = await _transportFor(
        server,
      ).push([_snapshot], expectedSeqByRecordId: const {});

      check(ack.firstSeq).isNull();
      check(ack.lastSeq).isNull();
      check(ack.seqByClientChangeId[_snapshot.clientChangeId]).equals(3);
    });

    test('wraps content in a sync envelope', () async {
      final server = _FakeServer({
        '/sync/push': {'seq_by_client_change_id': <String, Object?>{}},
      });

      await _transportFor(
        server,
      ).push([_snapshot], expectedSeqByRecordId: const {});

      final envelope =
          jsonDecode(server.sentSnapshot()['content_json']! as String)
              as Map<String, Object?>;
      check(envelope['enc']).equals('none');
      check(envelope['data']).equals('{"title":"hi"}');
    });

    test('attaches the bearer token', () async {
      final server = _FakeServer({
        '/sync/push': {'seq_by_client_change_id': <String, Object?>{}},
      });

      await _transportFor(
        server,
        token: 'secret-token',
      ).push([_snapshot], expectedSeqByRecordId: const {});

      check(
        server.requestFor('/sync/push').headers['Authorization'],
      ).equals('Bearer secret-token');
    });

    // There is no "without a token" case to test any longer. The token is
    // fixed when the client is built, so a transport that has one cannot
    // stop having one -- which is what the old test, and the fabricated 401
    // behind it, existed to cover.

    test('surfaces a rejected push as a refused session', () async {
      final server = _FakeServer({
        '/sync/push': {'error': 'invalid_credentials'},
      })..status = 401;

      await check(
        _transportFor(server).push(const [], expectedSeqByRecordId: const {}),
      ).throws<SessionRejected>((failure) {
        failure.has((e) => e.error, 'error').equals('invalid_credentials');
      });
    });
  });

  group('pull', () {
    test('unwraps envelopes and carries the cursor through', () async {
      final server = _FakeServer({
        '/sync/pull': {
          'snapshots': [
            {
              'seq': 4,
              'record_id': 'note-9',
              'deleted': false,
              'client_change_id': 'change-4',
              'content_json': jsonEncode(_envelope('{"title":"remote"}')),
            },
          ],
          'next_cursor': {'value': '42'},
        },
      });

      final result = await _transportFor(
        server,
      ).pull(const SyncCursor(value: '7'));

      check(result.snapshots).single
        ..has((s) => s.seq, 'seq').equals(4)
        ..has((s) => s.recordId, 'recordId').equals('note-9')
        ..has(
          (s) => (s.content! as ReadableContent).payloadJson,
          'payloadJson',
        ).equals('{"title":"remote"}');
      check(result.nextCursor.value).equals('42');
      check(
        (server.bodyOf('/sync/pull')['cursor']! as Map)['value'],
      ).equals('7');
    });

    test('reads a tombstone without trying to decode content', () async {
      // A tombstone carries no `content_json` key at all, so anything that
      // assumed the field was present would throw on every delete.
      final server = _FakeServer({
        '/sync/pull': {
          'snapshots': [
            {
              'seq': 9,
              'record_id': 'note-1',
              'deleted': true,
              'client_change_id': 'change-9',
            },
          ],
          'next_cursor': {'value': '9'},
        },
      });

      final result = await _transportFor(server).pull(const SyncCursor());

      check(result.snapshots).single
        ..has((s) => s.deleted, 'deleted').isTrue()
        ..has((s) => s.content, 'content').isNull();
    });

    test('hands on a payload it cannot read rather than dropping it', () async {
      final server = _FakeServer({
        '/sync/pull': {
          'snapshots': [
            {
              'seq': 1,
              'record_id': 'encrypted-note',
              'deleted': false,
              'client_change_id': 'change-1',
              'content_json': jsonEncode({
                'v': 1,
                'enc': 'age-x25519',
                'data': 'ciphertext',
              }),
            },
            {
              'seq': 2,
              'record_id': 'readable-note',
              'deleted': false,
              'client_change_id': 'change-2',
              'content_json': jsonEncode(_envelope('plain')),
            },
          ],
          'next_cursor': {'value': '2'},
        },
      });

      final result = await _transportFor(server).pull(const SyncCursor());

      // Both cross the boundary. Dropping the one that would not open is
      // what lost it for good: the cursor moves past it either way
      // (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
      check(result.snapshots).length.equals(2);
      final held = result.snapshots.first;
      check(held.recordId).equals('encrypted-note');
      check(held.content).isA<UnreadableContent>()
        ..has((c) => c.errorType, 'errorType').equals(undecryptableEnvelope)
        // The envelope survives, because opening it is what a later pass
        // with a keyring has to be able to try again.
        ..has((c) => c.envelope, 'envelope').contains('ciphertext');
      check(result.snapshots.last.content).isA<ReadableContent>();
    });

    test('reopens an envelope it kept, once it can be opened', () async {
      // No request is made: the payload is one this device already holds,
      // and the only question is whether the codec can open it now.
      final server = _FakeServer({});
      final envelope = jsonEncode(_envelope('plain'));

      final content = await _transportFor(
        server,
      ).reopen(envelope, recordId: 'note-1');

      check(content).isA<ReadableContent>()
        ..has((c) => c.payloadJson, 'payloadJson').equals('plain')
        ..has((c) => c.envelope, 'envelope').equals(envelope);
    });

    test('sends a null cursor on a first pull', () async {
      final server = _FakeServer({
        '/sync/pull': {
          'snapshots': <Object?>[],
          'next_cursor': {'value': null},
        },
      });

      final result = await _transportFor(server).pull(const SyncCursor());

      check(result.snapshots).isEmpty();
      check((server.bodyOf('/sync/pull')['cursor']! as Map)['value']).isNull();
    });
  });

  group('purgeRecord', () {
    test('issues an authenticated DELETE for the note', () async {
      final server = _FakeServer({'/sync/records/note-1': <String, Object?>{}});

      await _transportFor(server).purgeRecord('note-1');

      final request = server.requestFor('/sync/records/note-1');
      check(request.method).equals('DELETE');
      check(request.headers['Authorization']).equals('Bearer tkn');
    });
  });
}
