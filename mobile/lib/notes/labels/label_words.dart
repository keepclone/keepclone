/// The labels' refusals that more than one screen says: the labels
/// screen and the label sheet when a create is refused, and the
/// editor's `#` picker, which creates a label too.
///
/// A name in use is named by what the person typed, which is their own
/// text; nothing a `Failure` carries is rendered.
library;

const String labelNeedsName = 'A label needs a name.';

String labelNameInUse(String typed) => '"$typed" already exists';

const String labelIsGone = 'That label is no longer there.';

const String labelsNotChanged = 'Your labels could not be changed. Try again.';
