import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/core_bindings.dart';
import 'package:keepclone/notes/pictures/picture_arrivals.dart';
import 'package:keepclone/notes/pictures/picture_source.dart';
import 'package:keepclone/sync/sync_presence.dart';

import '../../support/fake_core_client.dart';
import '../../sync/status_fixture.dart';

/// A PNG three pixels wide and two tall, red: the smallest picture the
/// platform's decoder reads, for the tests that need a real frame.
final threeByTwoPng = Uint8List.fromList(const [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, //
  0, 3, 0, 0, 0, 2, 8, 2, 0, 0, 0, 18, 22, 241, 77, 0, 0, 0, 16, 73, //
  68, 65, 84, 120, 156, 99, 248, 207, 192, 0, 65, 12, 112, 22, 0, 65, //
  210, 5, 251, 135, 240, 185, 72, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, //
  96, 130,
]);

/// A JPEG stored six pixels wide and two tall, with the EXIF tag that
/// says to turn it a quarter clockwise: a phone photo taken upright, as
/// Android's picker hands it back (it copies the tag, and turns no
/// pixel).
final sidewaysJpeg = Uint8List.fromList(const [
  255, 216, 255, 224, 0, 16, 74, 70, 73, 70, 0, 1, 1, 0, 0, 1, //
  0, 1, 0, 0, 255, 225, 0, 34, 69, 120, 105, 102, 0, 0, 77, 77, //
  0, 42, 0, 0, 0, 8, 0, 1, 1, 18, 0, 3, 0, 0, 0, 1, //
  0, 6, 0, 0, 0, 0, 0, 0, 255, 219, 0, 67, 0, 8, 6, 6, //
  7, 6, 5, 8, 7, 7, 7, 9, 9, 8, 10, 12, 20, 13, 12, 11, //
  11, 12, 25, 18, 19, 15, 20, 29, 26, 31, 30, 29, 26, 28, 28, 32, //
  36, 46, 39, 32, 34, 44, 35, 28, 28, 40, 55, 41, 44, 48, 49, 52, //
  52, 52, 31, 39, 57, 61, 56, 50, 60, 46, 51, 52, 50, 255, 219, 0, //
  67, 1, 9, 9, 9, 12, 11, 12, 24, 13, 13, 24, 50, 33, 28, 33, //
  50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, //
  50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, //
  50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, 50, //
  50, 50, 255, 192, 0, 17, 8, 0, 2, 0, 6, 3, 1, 34, 0, 2, //
  17, 1, 3, 17, 1, 255, 196, 0, 31, 0, 0, 1, 5, 1, 1, 1, //
  1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 5, //
  6, 7, 8, 9, 10, 11, 255, 196, 0, 181, 16, 0, 2, 1, 3, 3, //
  2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125, 1, 2, 3, 0, 4, //
  17, 5, 18, 33, 49, 65, 6, 19, 81, 97, 7, 34, 113, 20, 50, 129, //
  145, 161, 8, 35, 66, 177, 193, 21, 82, 209, 240, 36, 51, 98, 114, 130, //
  9, 10, 22, 23, 24, 25, 26, 37, 38, 39, 40, 41, 42, 52, 53, 54, //
  55, 56, 57, 58, 67, 68, 69, 70, 71, 72, 73, 74, 83, 84, 85, 86, //
  87, 88, 89, 90, 99, 100, 101, 102, 103, 104, 105, 106, 115, 116, 117, 118, //
  119,
  120,
  121,
  122,
  131,
  132,
  133,
  134,
  135,
  136,
  137,
  138,
  146,
  147,
  148,
  149, //
  150,
  151,
  152,
  153,
  154,
  162,
  163,
  164,
  165,
  166,
  167,
  168,
  169,
  170,
  178,
  179, //
  180,
  181,
  182,
  183,
  184,
  185,
  186,
  194,
  195,
  196,
  197,
  198,
  199,
  200,
  201,
  202, //
  210,
  211,
  212,
  213,
  214,
  215,
  216,
  217,
  218,
  225,
  226,
  227,
  228,
  229,
  230,
  231, //
  232,
  233,
  234,
  241,
  242,
  243,
  244,
  245,
  246,
  247,
  248,
  249,
  250,
  255,
  196,
  0, //
  31, 1, 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, //
  0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 255, 196, //
  0, 181, 17, 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, //
  1, 2, 119, 0, 1, 2, 3, 17, 4, 5, 33, 49, 6, 18, 65, 81, //
  7, 97, 113, 19, 34, 50, 129, 8, 20, 66, 145, 161, 177, 193, 9, 35, //
  51, 82, 240, 21, 98, 114, 209, 10, 22, 36, 52, 225, 37, 241, 23, 24, //
  25, 26, 38, 39, 40, 41, 42, 53, 54, 55, 56, 57, 58, 67, 68, 69, //
  70, 71, 72, 73, 74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, //
  102,
  103,
  104,
  105,
  106,
  115,
  116,
  117,
  118,
  119,
  120,
  121,
  122,
  130,
  131,
  132, //
  133,
  134,
  135,
  136,
  137,
  138,
  146,
  147,
  148,
  149,
  150,
  151,
  152,
  153,
  154,
  162, //
  163,
  164,
  165,
  166,
  167,
  168,
  169,
  170,
  178,
  179,
  180,
  181,
  182,
  183,
  184,
  185, //
  186,
  194,
  195,
  196,
  197,
  198,
  199,
  200,
  201,
  202,
  210,
  211,
  212,
  213,
  214,
  215, //
  216,
  217,
  218,
  226,
  227,
  228,
  229,
  230,
  231,
  232,
  233,
  234,
  242,
  243,
  244,
  245, //
  246, 247, 248, 249, 250, 255, 218, 0, 12, 3, 1, 0, 2, 17, 3, 17, //
  0, 63, 0, 224, 168, 162, 138, 240, 207, 213, 15, 255, 217, //
]);

/// The core as a picture sees it: each hash answered with its bytes or
/// a refusal, and every `AttachmentBytes` it was asked counted.
///
/// A hash nobody set is answered `blobNotYetStored`, which is what the
/// real core says for a note that arrived before its picture.
final class PictureCore {
  PictureCore({this.accountState = AccountState.ok}) {
    client = FakeCoreClient(answering: _answer);
  }

  late final FakeCoreClient client;

  AccountState accountState;
  final bytes = <String, Uint8List>{};
  final refusals = <String, Failure>{};

  /// The pictures the status names as stalled: what a tile in the note
  /// offers to try again.
  List<String> stalled = const [];

  /// What `TryPictureAgain` is answered with instead of `Done`.
  Failure? tryRefusal;

  int asked(String hash) => client.commands
      .whereType<Command_AttachmentBytes>()
      .where((command) => command.hash == hash)
      .length;

  /// How many times a tile asked to try [hash] again.
  int tried(String hash) => client.commands
      .whereType<Command_TryPictureAgain>()
      .where((command) => command.hash == hash)
      .length;

  Reply _answer(Command command) => switch (command) {
    Command_AttachmentBytes(:final hash) => _bytesOf(hash),
    Command_TryPictureAgain() when tryRefusal != null => Reply.refused(
      failure: tryRefusal!,
    ),
    Command_Status() => Reply.status(
      status: aStatus(accountState: accountState, stalledPictures: stalled),
    ),
    _ => const Reply.done(),
  };

  Reply _bytesOf(String hash) {
    final held = bytes[hash];
    if (held != null) return Reply.bytes(bytes: held);
    return Reply.refused(
      failure: refusals[hash] ?? Failure.blobNotYetStored(hash: hash),
    );
  }

  /// A presence that has read its status once, as `SyncRunning`'s has.
  Future<SyncPresence> presence() async {
    final presence = SyncPresence(core: client, syncNow: () async {});
    await presence.readStatus();
    return presence;
  }
}

/// Pumps [child] under a [PictureSource] over [core], with the
/// arrivals and the presence a screen would mount.
Future<void> pumpUnderSource(
  WidgetTester tester,
  PictureCore core,
  Widget child, {
  SyncPresence? presence,
}) async {
  final arrivals = PictureArrivals(core.client);
  addTearDown(arrivals.dispose);
  addTearDown(imageCache.clear);
  await tester.pumpWidget(
    MaterialApp(
      home: PictureSource(
        core: core.client,
        arrivals: arrivals,
        presence: presence,
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );
  await tester.pump();
}

/// A picture on a note, as the core answers one.
CardAttachment picture(
  String hash, {
  Delivery delivery = Delivery.delivered,
  int width = 400,
  int height = 300,
}) => CardAttachment(
  hash: hash,
  mime: 'image/png',
  isImage: true,
  width: width,
  height: height,
  delivery: delivery,
);
