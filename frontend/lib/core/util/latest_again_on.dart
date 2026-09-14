import 'dart:async';

/// [source], with its latest value delivered again every time [again] fires.
///
/// For a read model that depends on something outside the query behind it:
/// the query re-runs when its tables change, and [again] is how the other
/// fact says it changed. A value read in a `map` after this is read at the
/// moment of each delivery, so it is never older than the news.
///
/// Nothing is delivered before [source] has delivered once, and an [again]
/// that fires before then is dropped rather than remembered: there is
/// nothing yet to deliver twice. Errors and the end of [source] pass
/// through; [again] ending changes nothing.
Stream<T> latestAgainOn<T>(Stream<T> source, Stream<void> again) {
  late final StreamController<T> delivered;
  StreamSubscription<T>? values;
  StreamSubscription<void>? repeats;
  late T latest;
  var arrived = false;

  void deliverLatest() {
    if (arrived) delivered.add(latest);
  }

  delivered = StreamController<T>(
    onListen: () {
      repeats = again.listen((_) => deliverLatest());
      values = source.listen(
        (value) {
          latest = value;
          arrived = true;
          deliverLatest();
        },
        onError: delivered.addError,
        onDone: delivered.close,
      );
    },
    onPause: () => values?.pause(),
    onResume: () => values?.resume(),
    onCancel: () async {
      await repeats?.cancel();
      await values?.cancel();
    },
  );
  return delivered.stream;
}
