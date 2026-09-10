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
  String? error;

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
    return http.Response.bytes(
      stored,
      downloadStatus,
      headers: {'content-type': 'application/octet-stream'},
    );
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

      for (final request in server.requests) {
        check(request.headers[apiVersionHeader]).equals('$apiVersion');
        check(request.headers['Authorization']).equals('Bearer tkn');
      }
    });

    test('reads a dedup hit as delivered, not as a failure', () async {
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
