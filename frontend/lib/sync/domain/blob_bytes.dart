/// Where an attachment's bytes actually sit on this device.
///
/// A port rather than a direct call to the filesystem, and the first thing it
/// buys is a test: a unit test hands an in-memory implementation and proves
/// what the store does with a blob without a directory anywhere. It is also
/// where an IndexedDB implementation would go, if the local database ever
/// grows one -- `AppDatabase` opens through `dart:io` today, so that is not
/// this pipeline's to answer.
///
/// Addresses only: nothing here knows what a blob is for, what opened it, or
/// whether the server has it.
abstract interface class BlobBytes {
  /// Puts [bytes] at [ciphertextHash], replacing whatever was there.
  ///
  /// A blob is immutable at its address, so a replacement is the same bytes
  /// arriving twice; an implementation is free to make the write cheap but
  /// must never leave a partial one readable.
  Future<void> write(String ciphertextHash, List<int> bytes);

  /// The bytes at [ciphertextHash], or null when this device does not hold
  /// them.
  Future<List<int>?> read(String ciphertextHash);

  /// Drops the bytes at [ciphertextHash], and does nothing when there are
  /// none.
  Future<void> remove(String ciphertextHash);
}
