import 'dart:async';

import 'package:checks/checks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keepclone/core/util/latest_again_on.dart';

void main() {
  late StreamController<int> source;
  late StreamController<void> again;

  setUp(() {
    source = StreamController<int>();
    again = StreamController<void>.broadcast();
  });

  tearDown(() async {
    await again.close();
  });

  test('delivers what the source delivers', () async {
    final delivered = <int>[];
    final subscription = latestAgainOn(
      source.stream,
      again.stream,
    ).listen(delivered.add);
    addTearDown(subscription.cancel);

    source
      ..add(1)
      ..add(2);
    await pumpEventQueue();

    check(delivered).deepEquals([1, 2]);
  });

  test('delivers the latest value again each time it is told to', () async {
    final delivered = <int>[];
    final subscription = latestAgainOn(
      source.stream,
      again.stream,
    ).listen(delivered.add);
    addTearDown(subscription.cancel);
    source.add(7);
    await pumpEventQueue();

    again
      ..add(null)
      ..add(null);
    await pumpEventQueue();

    check(delivered).deepEquals([7, 7, 7]);
  });

  test('delivers nothing when told to before the source has', () async {
    final delivered = <int>[];
    final subscription = latestAgainOn(
      source.stream,
      again.stream,
    ).listen(delivered.add);
    addTearDown(subscription.cancel);

    again.add(null);
    await pumpEventQueue();
    source.add(3);
    await pumpEventQueue();

    check(delivered).deepEquals([3]);
  });

  test('passes the source ending through, and stops listening', () async {
    final done = Completer<void>();
    latestAgainOn(
      source.stream,
      again.stream,
    ).listen((_) {}, onDone: done.complete);

    await source.close();
    await done.future;

    check(again.hasListener).isFalse();
  });
}
