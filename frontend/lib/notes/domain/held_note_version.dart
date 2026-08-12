/// A version of a note the account has moved on to, waiting for the person
/// typing into that note to stop
/// (`doc/adr/0030-versions-arriving-under-a-live-editor.md`).
///
/// [payload] is the arriving record exactly as it was received, not a parsed
/// snapshot: nothing this build does not understand is dropped while it
/// waits.
///
/// [supersedes] names the version the two sides last agreed on — the local
/// text's fork point, and what the conflict copy will point at. Null when
/// this device had no version of the note at all, which is a note it minted
/// and has never pushed.
class HeldNoteVersion {
  const HeldNoteVersion({
    required this.noteId,
    required this.payload,
    required this.supersedes,
  });

  final String noteId;
  final Map<String, Object?> payload;
  final String? supersedes;
}
