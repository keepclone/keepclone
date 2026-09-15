# Typography: one bundled face, on every platform

The app names no font family anywhere. `lib/core/theme/app_theme.dart`
decides colours and shapes and stops there, so what every string is drawn
with is `ThemeData`'s default typography — Material's, which asks for
**Roboto** on Android, on Linux and in a browser alike.

That family is bundled: `fonts/Roboto-{Regular,Medium,Bold}.ttf`, declared
in `pubspec.yaml` and recorded in `fonts/fonts.lock` with the release and
the digest each file came from. `test/bundled_fonts_test.dart` is what
fails when one of them stops matching, or when the declaration goes away.

**Android and Linux use the bundled face rather than the system's**, which
is the point: one drawing everywhere, and a self-hosted browser that asks
nobody for it. Only the three upright weights are bundled, so italic is
drawn by slanting one of them rather than from a face designed italic.

## A family named Roboto in the asset manifest is what stops the web engine fetching one

```yaml
trap:
  binds:
    - frontend/pubspec.yaml
    - frontend/fonts/**
    - frontend/lib/core/theme/**
```

Flutter's web engine draws text itself and ships no font, so it needs one
face registered before it can lay out a paragraph at all. It gets that face
by looking through `FontManifest.json` for a family called exactly
`Roboto`, and downloading
`https://fonts.gstatic.com/s/roboto/v32/…woff2` when it does not find one —
`SkiaFontCollection.loadAssetFonts`, in the pinned SDK's
`flutter_web_sdk/lib/_engine/engine/canvaskit/fonts.dart`.

The consequences are all in that sentence, and none of them is obvious:

- The check is on the **family name in the manifest**, not on what the
  theme asks for. Bundling the same faces under `Roboto Flex`, or a typo in
  the family, leaves the download in place and changes nothing else that
  any test or build can see.
- `--no-web-resources-cdn` does not cover it. That flag governs where
  CanvasKit itself comes from; the font is fetched by the engine afterwards
  and was still arriving from Google on a build that carried the flag.
- It is a real request to a third party from a self-hosted install, and on
  a network with no route out the face never arrives at all.

**What remains a fetch**: a code point no registered face covers is looked
up from the same host by the engine's fallback manager, which is how emoji,
CJK and Devanagari get drawn. It is not only exotic scripts — `→` (U+2192)
and `☑` (U+2611) are outside Roboto too, so a note carrying one still
reaches Google for the glyph. Bundling Noto for that is megabytes and is
deliberately not done; `doc/security.md` says so as well, because it is the
one request a cold load can still make.
