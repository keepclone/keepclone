/// The browser's half: a picture measured by the element that would draw
/// it, which is the browser's own codec and not this app's.
///
/// The contract, and what selects between this and `picture_size_native.dart`,
/// is on `AttachableImage._measure`.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'attachable_image.dart';

/// The picture's size, as the browser reads it from the picture's own
/// header.
///
/// An element that is never put in a document is never painted, and a
/// browser decodes a picture to paint it — so the size arrives without a
/// frame anywhere. **Nothing here may call `decode()`**: that is the
/// promise to paint, and the whole allocation this path exists to avoid.
///
/// [mime] is the sniffed type and not the device's claim about the file. It
/// is what a blob URL serves as its `Content-Type`, so it is what the
/// element reads.
///
/// Bytes the browser will not have arrive as `error`, and are refused for
/// the reason a zero size is: either way there is no picture to lay out.
///
/// Throws [ImageRefused], and nothing else.
Future<({int width, int height})> measurePictureSize(
  Uint8List bytes,
  String mime,
) async {
  final blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: mime),
  );
  final url = web.URL.createObjectURL(blob);
  final element = web.HTMLImageElement();
  final loaded = Completer<void>();
  // Converted once each, because `.toJS` hands back a **new** JavaScript
  // function on every call: removing through a second conversion removes
  // nothing (`dart:js_interop`).
  final onLoad = ((web.Event event) => loaded.complete()).toJS;
  final onError = ((web.Event event) {
    loaded.completeError(const ImageRefused(ImageRefusal.cannotBeDrawn));
  }).toJS;
  element.addEventListener('load', onLoad);
  element.addEventListener('error', onError);
  try {
    element.src = url;
    await loaded.future;
    final size = (width: element.naturalWidth, height: element.naturalHeight);
    if (size.width <= 0 || size.height <= 0) {
      throw const ImageRefused(ImageRefusal.cannotBeDrawn);
    }
    return size;
  } finally {
    element.removeEventListener('load', onLoad);
    element.removeEventListener('error', onError);
    web.URL.revokeObjectURL(url);
  }
}
