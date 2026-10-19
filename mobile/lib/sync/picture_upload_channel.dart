import 'dart:async';

import 'package:flutter/services.dart';

import '../core/core_bindings.dart';

/// One answer the platform read for one order, as it read it.
typedef PlatformAnswer = ({String address, UploadAnswer answer});

/// An order as the platform sends it: the core's order, and its
/// `Authorization` value revealed for the request.
///
/// **No `toString` of its own on purpose**: Dart's default names the
/// type and nothing it holds, so neither the token nor a header can
/// reach a log line through it.
final class RevealedOrder {
  const RevealedOrder(this.order, this.authorization);

  final UploadOrder order;

  /// The whole `Authorization` value, the device token in it.
  final String authorization;
}

/// The platform's half of a picture upload: whatever keeps the process
/// and its network after the person leaves the app, and sends.
///
/// It carries bytes and brings back what came, and decides nothing
/// about either: which answer is a success, a failure or a retry is the
/// core's. An interface so the relay is tested without a platform.
abstract interface class PictureUploadPlatform {
  /// The directory the core writes each order's file copy into: one
  /// the platform never backs up or moves to another device.
  Future<String> outgoingDirectory();

  /// An attach is on its way to the core while the app is visible, and
  /// its order may come only once the picture is sealed, after the
  /// person has left the app. The platform gets ready to send it now,
  /// while it still may, and waits a bounded time for it.
  Future<void> expect();

  /// Takes [orders] to send, in order, after any it already holds.
  /// Answers once they are queued, not sent.
  Future<void> handOut(List<RevealedOrder> orders);

  /// Drops the orders [cancelled] names, or every one, without an
  /// answer; one being sent is stopped.
  Future<void> cancel(CancelledUploads cancelled);

  /// Every order the platform still holds, each with its answer if one
  /// came and was not [taken].
  Future<List<HeldUpload>> held();

  /// The core has what the answer for [address] said: forget the order.
  Future<void> taken(String address);

  /// Shows [words] as the one notice about uploads that need the
  /// person, replacing any notice shown before.
  Future<void> showFailure(String words);

  /// Each answer once, as it comes; one that came while nothing
  /// listened is in [held] instead.
  Stream<PlatformAnswer> get answers;
}

/// [PictureUploadPlatform] over the app's own channel, answered by
/// `PictureUploadChannel.kt` beside `MainActivity.kt`.
///
/// The token crosses the channel in the order, in memory; the Kotlin
/// side writes it nowhere (`mobile/doc/architecture/sync.md`).
final class ChannelPictureUploads implements PictureUploadPlatform {
  ChannelPictureUploads({
    MethodChannel channel = const MethodChannel(channelName),
  }) : _channel = channel {
    _channel.setMethodCallHandler(_called);
  }

  static const channelName = 'keepclone/picture_uploads';

  final MethodChannel _channel;
  final _answers = StreamController<PlatformAnswer>.broadcast();

  @override
  Stream<PlatformAnswer> get answers => _answers.stream;

  @override
  Future<String> outgoingDirectory() async {
    final directory = await _channel.invokeMethod<String>('outgoingDirectory');
    if (directory == null) {
      throw StateError('the platform named no directory for file copies');
    }
    return directory;
  }

  @override
  Future<void> expect() => _channel.invokeMethod<void>('expect');

  @override
  Future<void> handOut(List<RevealedOrder> orders) =>
      _channel.invokeMethod<void>('handOut', {
        'orders': [for (final order in orders) orderOnTheChannel(order)],
      });

  @override
  Future<void> cancel(CancelledUploads cancelled) =>
      _channel.invokeMethod<void>('cancel', {
        'addresses': switch (cancelled) {
          CancelledUploads_Listed(:final addresses) => addresses,
          CancelledUploads_Every() => null,
        },
      });

  @override
  Future<List<HeldUpload>> held() async {
    final held = await _channel.invokeListMethod<Object?>('held') ?? const [];
    return [for (final entry in held) heldFromTheChannel(entry)];
  }

  @override
  Future<void> taken(String address) =>
      _channel.invokeMethod<void>('taken', {'address': address});

  @override
  Future<void> showFailure(String words) =>
      _channel.invokeMethod<void>('showFailure', {'words': words});

  Future<Object?> _called(MethodCall call) async {
    if (call.method != 'answered') {
      throw MissingPluginException('no method ${call.method}');
    }
    final arguments = call.arguments as Map<Object?, Object?>;
    _answers.add((
      address: arguments['address']! as String,
      answer: answerFromTheChannel(arguments['answer']),
    ));
    return null;
  }
}

/// An order as the channel carries it to Kotlin: every field of the
/// core's order, the headers in their order, the token revealed.
Map<String, Object?> orderOnTheChannel(RevealedOrder revealed) {
  final order = revealed.order;
  return {
    'address': order.address,
    'url': order.url,
    'headers': [
      for (final header in order.headers)
        {'name': header.name, 'value': header.value},
    ],
    'authorization': revealed.authorization,
    'filePath': order.filePath,
    'length': order.length,
    'connectMillis': order.bounds.connectMillis,
    'headersMillis': order.bounds.headersMillis,
    'bodyMillis': order.bounds.bodyMillis,
  };
}

/// One entry of Kotlin's `held` answer.
HeldUpload heldFromTheChannel(Object? entry) {
  final fields = entry! as Map<Object?, Object?>;
  final answer = fields['answer'];
  return HeldUpload(
    address: fields['address']! as String,
    answer: answer == null ? null : answerFromTheChannel(answer),
  );
}

/// An answer as Kotlin's sender read it: a status and at most 64 KiB of
/// body, or which kind of no answer. A kind this file does not know is
/// a defect on one side of the channel, thrown rather than guessed.
UploadAnswer answerFromTheChannel(Object? answer) {
  final fields = answer! as Map<Object?, Object?>;
  return switch (fields['kind']) {
    'response' => UploadAnswer.response(
      status: fields['status']! as int,
      body: fields['body']! as Uint8List,
    ),
    'notConnected' => const UploadAnswer.notConnected(),
    'beforeHeaders' => const UploadAnswer.beforeHeaders(),
    'afterHeaders' => const UploadAnswer.afterHeaders(),
    final kind => throw ArgumentError.value(kind, 'kind', 'no such answer'),
  };
}
