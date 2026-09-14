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

/// A blob store that records what it was asked and answers what a test tells
/// it to.
class _Server {
  final List<http.BaseRequest> requests = [];
  final List<List<int>> bodies = [];

  int uploadStatus = 201;
  int downloadStatus = 200;
  List<int> stored = const [7, 8, 9];

  /// The code every call is refused with, and the status it comes with.
  String? error;
  int errorStatus = 404;

  http.Client get client => MockClient((request) async {
    requests.add(request);
    bodies.add(request.bodyBytes);
    if (error != null) {
      return http.Response(
        jsonEncode({'error': error}),
        errorStatus,
        headers: {'content-type': 'application/json'},
      );
    }
    return switch (request.method) {
      'PUT' => http.Response(
        jsonEncode({'ciphertext_hash': _address, 'size_bytes': 3}),
        uploadStatus,
        headers: {'content-type': 'application/json'},
      ),
      'DELETE' => http.Response('', 204),
      _ => http.Response.bytes(
        stored,
        downloadStatus,
        headers: {'content-type': 'application/octet-stream'},
      ),
    };
  });
}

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
      await _transport(server).delete(_address);

      check(server.requests).length.equals(3);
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

      final answer = await _transport(server).download(_address);

      check(answer)
          .isA<BlobArrived>()
          .has((arrived) => arrived.bytes, 'bytes')
          .deepEquals([7, 8, 9]);
    });

    test('answers "not yet" for an address the account holds nothing '
        'at', () async {
      final server = _Server()..error = blobNotFound;

      check(
        await _transport(server).download(_address),
      ).isA<BlobNotYetOnAccount>();
    });

    test('answers "deleted" for an address a device deleted, which is not '
        '"not yet"', () async {
      final server = _Server()
        ..error = blobDeleted
        ..errorStatus = 410;

      check(
        await _transport(server).download(_address),
      ).isA<BlobDeletedOnAccount>();
    });

    test('deletes the blob at its address', () async {
      final server = _Server();

      await _transport(server).delete(_address);

      check(server.requests.single.method).equals('DELETE');
      check(
        server.requests.single.url.path,
      ).equals('/attachment/blobs/$_address');
    });

    test('lets a delete the server could not take through as a '
        'failure', () async {
      final server = _Server()
        ..error = 'internal'
        ..errorStatus = 503;

      await check(_transport(server).delete(_address)).throws<ApiException>();
    });

    test('lets every other refusal through', () async {
      final server = _Server()
        ..error = blobHashMismatch
        ..errorStatus = 400;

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
      final server = _Server()
        ..error = 'invalid_token'
        ..errorStatus = 401;

      await check(
        _transport(server).download(_address),
      ).throws<SessionRejected>();
      await check(
        _transport(server).delete(_address),
      ).throws<SessionRejected>();
    });

    test('does not decode an attachment as text', () async {
      // Bytes that are not valid UTF-8, which is what an encrypted blob
      // looks like and what a JSON path would have thrown on.
      final server = _Server()..stored = const [0xff, 0xfe, 0x00, 0x80];

      final answer = await _transport(server).download(_address);

      check(answer)
          .isA<BlobArrived>()
          .has((arrived) => arrived.bytes, 'bytes')
          .deepEquals(Uint8List.fromList(const [0xff, 0xfe, 0x00, 0x80]));
    });
  });
}
