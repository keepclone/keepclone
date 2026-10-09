import 'package:flutter/services.dart';

/// The app's own channel to Android's clipboard. `MainActivity.kt`
/// registers its handler, `SensitiveClipboard.kt`; the two names are
/// the contract between them.
const _channel = MethodChannel('keepclone/sensitive_clipboard');

/// Puts [text] on the clipboard marked sensitive, which Flutter's
/// `Clipboard.setData` cannot do: it sends the text and nothing else.
///
/// The mark is `ClipDescription.EXTRA_IS_SENSITIVE`, set on every
/// Android version. Android 13 and later hide a marked clip in the
/// system's copy preview; a keyboard or a clipboard history hides or
/// skips it only if that app reads the mark. It does not stop a paste,
/// here or in any other app, and it cannot take back a plain copy a
/// history kept earlier (`mobile/doc/architecture/auth.md`).
///
/// Completes once Android has the clip. Throws [PlatformException] when
/// Android refuses it, and [MissingPluginException] when no handler is
/// registered. Neither carries [text]. There is deliberately no
/// fallback to `Clipboard.setData`: that would land the text unmarked.
Future<void> copySensitive(String text) =>
    _channel.invokeMethod<void>('copy', {'text': text});
