import '../../sync/domain/blob_envelope.dart';

/// One blob a note holds: where its bytes live, what they are, and how big
/// the picture is.
///
/// A reference, never the content. The bytes are a content-addressed blob
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`) and this names
/// one of them; the list of these on a note is what a grid draws, and what a
/// write that takes one off compares to decide the blob is deleted
/// (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
///
/// **All of it is the payload's plaintext.** [mime] and the dimensions are
/// sealed under the record envelope with the title, so the server learns a
/// byte count and nothing else.
class NoteAttachment {
  const NoteAttachment({
    required this.ciphertextHash,
    required this.mime,
    this.width,
    this.height,
  });

  /// The blob's address: SHA-256 over the sealed bytes, lowercase hex.
  ///
  /// The name the server stores it under and the only handle a sibling has
  /// for fetching it. A note naming one the server has not got goes out
  /// anyway, and a sibling asks for the address again until the bytes arrive
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §6).
  final String ciphertextHash;

  /// What the bytes are, as an IANA media type.
  ///
  /// Required, because a reader that does not know what it fetched cannot
  /// decide whether to draw it, play it or offer it as a file.
  final String mime;

  /// The picture's width in pixels, or null for an attachment that is not
  /// one.
  ///
  /// **Required for an `image/` entry and optional for everything else.**
  /// ADR-0031 makes a card's height a declared function of its content,
  /// predicted exactly before any blob byte is fetched, so an image of
  /// unknown size is one the list cannot lay out. A kind that is not drawn
  /// to a size -- a voice memo -- is well-formed without them, which is what
  /// lets one land without a generation bump.
  final int? width;

  /// The picture's height in pixels, under the same rule as [width].
  final int? height;

  /// Whether this entry is a picture, and therefore one the dimensions are
  /// required of.
  bool get isImage => mime.startsWith('image/');

  Map<String, Object?> toJson() => {
    'hash': ciphertextHash,
    'mime': mime,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
  };

  /// A value, because a note's attachments are compared with the note.
  @override
  bool operator ==(Object other) =>
      other is NoteAttachment &&
      other.ciphertextHash == ciphertextHash &&
      other.mime == mime &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(ciphertextHash, mime, width, height);

  /// Reads the `attachments` list off a note payload, in the order it holds
  /// them.
  ///
  /// An absent key is a note with no attachments -- that is the whole
  /// reading, and it is what makes this field additive within generation 1
  /// (`doc/adr/0026-payload-format-versioning.md`).
  static List<NoteAttachment> listFromJson(Object? json) {
    if (json == null) return const [];
    if (json is! List) {
      throw FormatException('expected an attachment list, got $json');
    }
    return List.unmodifiable(json.map(fromJson));
  }

  /// The blob addresses an `attachments` list names, in its order, read
  /// without refusing anything.
  ///
  /// **Total, unlike [listFromJson].** It answers what a payload this device
  /// has not applied names -- a queued version, a held one -- and runs where
  /// a throw would stop work for records with nothing wrong with them. An
  /// entry that makes no sense contributes nothing; refusing it is the
  /// reader's job, where the cost is one held record
  /// (`doc/adr/0024-unapplicable-records-are-quarantined.md`).
  static Set<String> addressesIn(Object? json) {
    if (json is! List) return const {};
    return {
      for (final entry in json)
        if (entry case {'hash': final String hash} when isBlobAddress(hash))
          hash,
    };
  }

  /// Reads one entry, or refuses it.
  ///
  /// **Refused, never skipped.** A dropped entry is a reference that
  /// vanishes: the next save on this device pushes the note without the
  /// picture, every device loses it, and nothing ever deletes its blob,
  /// because deleting is an act and nothing looks for a blob no note names
  /// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5). A
  /// malformed one holds the whole record instead, which is ADR-0024's
  /// reading and reversible.
  static NoteAttachment fromJson(Object? json) {
    if (json is! Map) {
      throw FormatException('expected an attachment object, got $json');
    }
    final hash = json['hash'];
    if (hash is! String || !isBlobAddress(hash)) {
      throw FormatException('an attachment names a blob address: $json');
    }
    final mime = json['mime'];
    if (mime is! String || mime.trim().isEmpty) {
      throw FormatException('an attachment says what its bytes are: $json');
    }
    final width = json['width'];
    final height = json['height'];
    if (width is! int? || height is! int?) {
      throw FormatException('attachment dimensions are whole pixels: $json');
    }
    if (mime.startsWith('image/') && (width == null || height == null)) {
      throw FormatException(
        'an image attachment carries both dimensions, because the list '
        'reserves its space before fetching a byte: $json',
      );
    }
    return NoteAttachment(
      ciphertextHash: hash,
      mime: mime,
      width: width,
      height: height,
    );
  }
}
