import 'dart:convert';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keepclone/core/network/api_client.dart';
import 'package:keepclone/core/network/api_version.dart';
import 'package:keepclone/sync/data/attachment_api_client.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';

const _address =
    '1111111111111111111111111111111111111111111111111111111111111111';

/// An address of the shape the server enforces, so a paging test walks real
/// ones rather than short labels.
String _addressOf(int seed) => seed.toRadixString(16).padLeft(64, '0');

/// A blob store that records what it was asked and answers what a test tells
/// it to.
class _Server {
  final List<http.BaseRequest> requests = [];
  final List<List<int>> bodies = [];

  int uploadStatus = 201;
  int downloadStatus = 200;
  List<int> stored = const [7, 8, 9];
  String? error;

  /// The listing, a page at a time, keyed by the `after` the caller sent --
  /// null for the first. A page whose entry carries a `next_after` is a full
  /// page with more behind it; the last one omits the field, exactly as the
  /// backend does with `non_null` inclusion.
  Map<String?, Map<String, Object?>> pages = const {};

  /// What `:collect` answers with, for a test that does not care.
  Map<String, Object?> collectAnswer = const {
    'collected': <String>[],
    'kept': <Object?>[],
  };

  http.Client get client => MockClient((request) async {
    requests.add(request);
    bodies.add(request.bodyBytes);
    if (error != null) {
      return http.Response(
        jsonEncode({'error': error}),
        request.method == 'PUT' ? 400 : 404,
        headers: {'content-type': 'application/json'},
      );
    }
    if (request.method == 'PUT') {
      return http.Response(
        jsonEncode({'ciphertext_hash': _address, 'size_bytes': 3}),
        uploadStatus,
        headers: {'content-type': 'application/json'},
      );
    }
    if (request.method == 'POST') {
      return http.Response(
        jsonEncode(collectAnswer),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    // The listing and a download differ by path, not by method: `/blobs` is
    // the set and `/blobs/<hash>` is one blob's bytes.
    if (request.url.path == '/attachment/blobs') {
      final after = request.url.queryParameters['after'];
      return http.Response(
        jsonEncode(pages[after] ?? const {'blobs': <Object?>[]}),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response.bytes(
      stored,
      downloadStatus,
      headers: {'content-type': 'application/octet-stream'},
    );
  });
}

/// One page of a listing, as the backend shapes it.
Map<String, Object?> _page(List<int> seeds, {String? nextAfter}) => {
  'blobs': [
    for (final seed in seeds)
      {'ciphertext_hash': _addressOf(seed), 'size_bytes': seed * 10},
  ],
  if (nextAfter != null) 'next_after': nextAfter,
};

BlobTransport _transport(_Server server) => HttpBlobTransport(
  apiClient: AttachmentApiClient(
    ApiClient.authenticated(
      baseUrl: Uri.parse('http://example.test:8080'),
      token: 'tkn',
      httpClient: server.client,
    ),
  ),
);

void main() {
  group('the blob transport', () {
    test('puts the raw bytes at the address they belong to', () async {
      final server = _Server();

      await _transport(server).upload(_address, const [1, 2, 3]);

      check(server.requests.single.method).equals('PUT');
      check(
        server.requests.single.url.path,
      ).equals('/attachment/blobs/$_address');
      check(server.bodies.single).deepEquals([1, 2, 3]);
    });

    test('declares octet-stream rather than JSON for a blob body', () async {
      final server = _Server();

      await _transport(server).upload(_address, const [1, 2, 3]);

      check(
        server.requests.single.headers['Content-Type'],
      ).equals('application/octet-stream');
    });

    test('carries the version header and the token, like every other '
        'call', () async {
      final server = _Server();

      await _transport(server).upload(_address, const [1, 2, 3]);
      await _transport(server).download(_address);

      for (final request in server.requests) {
        check(request.headers[apiVersionHeader]).equals('$apiVersion');
        check(request.headers['Authorization']).equals('Bearer tkn');
      }
    });

    test('reads bytes the server already held as delivered, not as a '
        'failure', () async {
      final server = _Server()..uploadStatus = 200;

      await _transport(server).upload(_address, const [1, 2, 3]);
    });

    test('hands back the bytes the server stored', () async {
      final server = _Server()..stored = const [7, 8, 9];

      final bytes = await _transport(server).download(_address);

      check(bytes).isNotNull().deepEquals([7, 8, 9]);
    });

    test('answers with nothing for a blob the account no longer '
        'holds', () async {
      final server = _Server()..error = blobNotFound;

      check(await _transport(server).download(_address)).isNull();
    });

    test('lets every other refusal through', () async {
      final server = _Server()..error = blobHashMismatch;

      Object? thrown;
      try {
        await _transport(server).upload(_address, const [1, 2, 3]);
      } on Object catch (error) {
        thrown = error;
      }

      check(thrown)
          .isA<ApiException>()
          .has((failure) => failure.error, 'error')
          .equals(blobHashMismatch);
    });

    test('reports a refused session rather than an empty answer', () async {
      final server = _Server();
      final client = MockClient((request) async {
        server.requests.add(request);
        return http.Response(
          jsonEncode({'error': 'invalid_token'}),
          401,
          headers: {'content-type': 'application/json'},
        );
      });
      final transport = HttpBlobTransport(
        apiClient: AttachmentApiClient(
          ApiClient.authenticated(
            baseUrl: Uri.parse('http://example.test:8080'),
            token: 'tkn',
            httpClient: client,
          ),
        ),
      );

      await check(transport.download(_address)).throws<SessionRejected>();
    });

    test('walks the listing until the server names no continuation', () async {
      final server = _Server()
        ..pages = {
          null: _page([1, 2], nextAfter: _addressOf(2)),
          _addressOf(2): _page([3, 4], nextAfter: _addressOf(4)),
          _addressOf(4): _page([5]),
        };

      final stored = await _transport(server).storedSet();

      check(
        stored.map((blob) => blob.ciphertextHash).toList(),
      ).deepEquals([1, 2, 3, 4, 5].map(_addressOf).toList());
      check(
        stored.map((blob) => blob.sizeBytes).toList(),
      ).deepEquals([10, 20, 30, 40, 50]);
      check(server.requests).length.equals(3);
    });

    test('asks for the first page without a cursor', () async {
      final server = _Server()
        ..pages = {
          null: _page([1]),
        };

      await _transport(server).storedSet();

      check(server.requests.single.url.queryParameters).isEmpty();
      check(server.requests.single.url.path).equals('/attachment/blobs');
    });

    test('an empty account lists nothing rather than failing', () async {
      final server = _Server();

      check(await _transport(server).storedSet()).isEmpty();
    });

    test('proposes hashes against the position it observed', () async {
      final server = _Server();

      await _transport(server).collect(
        observedSeq: 42,
        ciphertextHashes: [_addressOf(1), _addressOf(2)],
      );

      final sent =
          jsonDecode(utf8.decode(server.bodies.single)) as Map<String, Object?>;
      check(
        server.requests.single.url.path,
      ).equals('/attachment/blobs:collect');
      check(sent['observed_seq']).equals(42);
      check(
        sent['ciphertext_hashes'],
      ).isA<List<Object?>>().deepEquals([_addressOf(1), _addressOf(2)]);
    });

    test('separates what the server collected from what it kept', () async {
      final server = _Server()
        ..collectAnswer = {
          'collected': [_addressOf(1)],
          'kept': [
            {'ciphertext_hash': _addressOf(2), 'reason': blobTooYoung},
          ],
        };

      final outcome = await _transport(server).collect(
        observedSeq: 1,
        ciphertextHashes: [_addressOf(1), _addressOf(2)],
      );

      check(outcome.collected).deepEquals({_addressOf(1)});
      check(outcome.kept).deepEquals({_addressOf(2)});
    });

    test('names a stale position as its own refusal', () async {
      final server = _Server();
      final client = MockClient((request) async {
        server.requests.add(request);
        return http.Response(
          jsonEncode({'error': accountSeqMoved}),
          409,
          headers: {'content-type': 'application/json'},
        );
      });
      final transport = HttpBlobTransport(
        apiClient: AttachmentApiClient(
          ApiClient.authenticated(
            baseUrl: Uri.parse('http://example.test:8080'),
            token: 'tkn',
            httpClient: client,
          ),
        ),
      );

      await check(
        transport.collect(observedSeq: 1, ciphertextHashes: [_addressOf(1)]),
      ).throws<BlobProposalStale>();
    });

    test('does not decode an attachment as text', () async {
      // Bytes that are not valid UTF-8, which is what an encrypted blob
      // looks like and what a JSON path would have thrown on.
      final server = _Server()..stored = const [0xff, 0xfe, 0x00, 0x80];

      final bytes = await _transport(server).download(_address);

      check(bytes).isNotNull().deepEquals(
        Uint8List.fromList(const [0xff, 0xfe, 0x00, 0x80]),
      );
    });
  });
}
