import 'package:keepclone/core/core_bindings.dart';

import 'scalar_offsets.dart';
import 'text_delta.dart';

/// The operations one title delta becomes, in the order they are sent.
///
/// The title is a single line of plain text: there is no mark operation
/// on it, no split, and no backspace — `TitleDelete` over a one-scalar
/// range is the whole of a backspace there, because the title has no
/// marker to take back and no previous line to join to.
List<Operation> titleOperations(TextDelta delta, {required String before}) {
  if (delta.isEmpty) {
    return const [];
  }
  final startScalar = scalarsBefore(before, delta.start);
  final endScalar = scalarsBefore(before, delta.removedEnd);
  return [
    if (endScalar > startScalar)
      Operation.titleDelete(at: startScalar, end: endScalar),
    if (delta.inserted.isNotEmpty)
      Operation.titleInsert(at: startScalar, text: delta.inserted),
  ];
}
