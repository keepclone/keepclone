# How the Android app is built and run

The app is a Flutter shell around a Rust library. Three things have to
be true before it does anything at all: the library is cross-compiled
for the ABIs the app ships, Gradle packs it, and the TLS verifier is
handed a JVM before the first request. Two of the three fail at run time
rather than at build time, which is why each has a heading of its own
below.

```text
CD  what produces what

 core/bindings/flutter          cargo ndk        mobile/android/app/
   src/api.rs         ───────▶  (by hand,   ───▶   src/main/jniLibs/
   src/android.rs               a toolbox          arm64-v8a/…so
                                 row)              x86_64/…so
                                                        │
 rustls-platform-verifier-android/maven                 │ Gradle packs
   rustls:rustls-platform-verifier:0.1.1@aar ──┐        ▼
                                               └──▶ app-release.apk
                                                        │
 MainActivity.onCreate ─ System.loadLibrary ─ initRustlsVerifier(context)
 lib/main.dart ─ RustLib.init(ExternalLibrary.open('libkeepclone_flutter.so'))

 res/xml/network_security_config.xml ──▶ the platform's HTTP stack only:
                                          PictureUploadSender.kt (the job)
```

## What is pinned, and where

```yaml
flutter:     mobile/.fvmrc — 3.41.9; a bump re-checks the list below
rust:        core/rust-toolchain.toml — 1.98.1 with
             aarch64-linux-android and x86_64-linux-android
cargo-ndk:   4.1.2, installed outside the repository (doc/toolbox.md)
ndk:         the one flutter.ndkVersion names (app/build.gradle.kts),
             set as ANDROID_NDK_HOME in the shell rather than
             discovered — cargo-ndk otherwise takes the highest NDK under
             $ANDROID_HOME/ndk, which is the right answer by accident
abis:        arm64-v8a and x86_64. armeabi-v7a is neither pinned nor
             shipped: U007 cross-built it and nothing ever ran on it
abi filter:  defaultConfig's abiFilters in app/build.gradle.kts, and
             only that one — disable-abi-filtering in
             gradle.properties keeps Flutter's out; see the trap below
minSdk:      24, which is Flutter's own floor — see the trap below; a
             lower one cannot be held in this file
r8:          off, and explicitly so — see the trap below
verifier:    rustls:rustls-platform-verifier:0.1.1@aar, resolved out of
             the crate through `cargo metadata`, never from a repository
```

All of it is ADR-0010's rule — the toolchain travels with the repository
— and ADR-0042's choice of TLS.

## A bump of the Flutter pin builds clean and can still break the app

```yaml
trap:
  binds:
    - mobile/.fvmrc
```

Several facts hold only for the Flutter that `mobile/.fvmrc` pins: a
name its Gradle plugin reads, values it sets, and lines of its source
that pages cite. A bump that breaks one mostly still builds without an
error, and some fail only at run time. Each is written on the page
where it causes trouble, which a person editing the pin does not open;
this list names them all from the pin.

A bump is a hand edit of `.fvmrc`, then `cd mobile && fvm install`
(`doc/toolbox.md`), then every row below, in the commit that moves the
pin. In the checks, `<sdk>` is the SDK the build used — `flutter.sdk` in
`mobile/android/local.properties`, which each Android build rewrites, so
read it after the first build at the new pin — and `<old>` is the
version being left. The plugin's greps search
`<sdk>/packages/flutter_tools/gradle/src/main/` for a name, never a
file and line, because files move between versions.

| What the bump can change | Where it is explained | What shows it still holds |
| --- | --- | --- |
| Flutter's plugin still reads `disable-abi-filtering` by that name, and still asks only whether it exists | [the `abiFilters` trap](#flutters-gradle-plugin-widens-abifilters-and-gradle-takes-the-union) | Early warning: `grep -rn 'PROP_DISABLE_ABI_FILTERING' <sdk>/packages/flutter_tools/gradle/src/main/` prints the constant and the line that reads it. If that line reads the value rather than asking `hasProperty`, the trap's sentence that `false` does not bring the filters back changes in the bump's commit. Proof: the release row's `unzip -Z1 … 'lib/*'` listing (`doc/toolbox.md`) shows `arm64-v8a/` and `x86_64/` only — a constant can stay after nothing reads it |
| `flutter.minSdkVersion`, the app's floor, has not moved, or every place that states the floor moves with it | the `minSdk` trap below; the Android line of [`doc/prototype.md`](../../../doc/prototype.md) | `grep -rn 'val minSdkVersion:' <sdk>/packages/flutter_tools/gradle/src/main/`. If the floor moved, the trap's heading (and so its anchor), its prose, and `prototype.md`'s line and its link change in the bump's commit |
| The new Dart satisfies `environment: sdk` in `mobile/pubspec.yaml` and `mobile/packages/keepclone_core/pubspec.yaml`, and `flutter_rust_bridge`'s own constraint; the bridge's version does not move | [`flutter_rust_bridge` is one exact version on three sides](../../../core/doc/architecture/bindings.md#flutter_rust_bridge-is-one-exact-version-on-three-sides); the generator's install row (`doc/toolbox.md`) | `cd mobile && fvm flutter pub get` resolves, the core's package included; the three `cd mobile/packages/keepclone_core && fvm …` lines pass |
| Regenerating the binding with the new Dart's formatter changes nothing | the generator's `generate` row (`doc/toolbox.md`) | that row's generate line, then `git status`: no generated file changed. The generator strips `.fvmrc`'s trailing newline, so `.fvmrc` is committed as the generator leaves it |
| `flutter.ndkVersion`, the NDK the app builds with, has not moved, or `ANDROID_NDK_HOME` and `jniLibs/` follow it | the `ndk:` line of the pin table above; the `cargo ndk` rows (`doc/toolbox.md`) | `grep -rn 'val ndkVersion:' <sdk>/packages/flutter_tools/gradle/src/main/`. If it moved: install that NDK, point `ANDROID_NDK_HOME` at it, and run the `cargo ndk` build and clippy rows again |
| The release build still ends with R8 off: the plugin turns it on, the app turns it off after it | [the R8 trap](#a-flutter-release-build-turns-r8-on-and-r8-deletes-the-verifier) | that trap's `unzip -p … classes.dex \| strings \| grep platformverifier` line on the release APK prints the verifier's classes |
| Flutter's checks of the Gradle, Android Gradle plugin and Kotlin versions in `mobile/android/`, and its migrations, which rewrite Gradle files on disk printing only `Upgrading <file>` | this list | the release row's build output holds no `Warning: Flutter support for your project's` and no `Error: Your project's` line; `git status --short mobile/android/`, where every migration writes, shows no tracked file changed after the build. The two strings are Flutter's wording and can change with the bump; the `git status` half does not depend on them. Outside `mobile/android/` a bump does change files: `.fvmrc`, and both `pubspec.lock` files, which `pub get` rewrites because Flutter pins some packages exactly; they go into the bump's commit |
| Facts that pages, tests and settings read in the pinned SDK, and the version they name | each file the check prints | `git grep -lF -e '<old>' -e 'pinned SDK' -e 'pinned Flutter' -- ':!doc/design-notes' ':!frontend'` (a design note records its moment; `frontend/` is frozen): read each cited fact again in `<sdk>`, and write the new version where the file names one |
| The app still works | the toolbox's gate rows | `cd mobile && fvm flutter analyze`, `cd mobile && fvm flutter test` and `cd mobile && fvm flutter test tool/measure`, then `cd mobile && python3 tool/golden_path_check.py` on a device |

## Gradle does not drive cargo, and that is the trade

`cargo ndk` is a line somebody runs; Gradle only packs whatever is in
`jniLibs/` at that moment. The alternative — a Gradle task that shells
out to cargo — was measured in U007 and does not buy a shorter loop: the
Gradle step costs the same either way, and a cargo it drives adds a
second place where the NDK version and the ABI list are configured.

What it costs is that **`jniLibs/` is stale until the row is run**, and
the app will run happily on the previous `.so` and tell you nothing. An
edit in Rust reaches the device in about eleven seconds and restarts the
app; Flutter's hot reload is Dart-only and never carries a Rust change.

`jniLibs/` is `.gitignore`d. A committed `.so` is a six-megabyte binary
in the history that the next build contradicts.

## The release build is the one that proves anything

A debug build of the core is about ten times slower and nineteen times
larger than the release build, so a claim measured on one says nothing
about the other. The `--release` APK is also the only one whose manifest
is the shipped manifest: `flutter create` puts `INTERNET` in the *debug*
and *profile* manifests only, so a release build of a stock app has no
network at all and fails in a way that looks like a server problem. This
app declares it in `src/main/AndroidManifest.xml`, and
`aapt dump permissions` on the release APK is what answers whether the
*merged* manifest really carries it.

## A Flutter release build turns R8 on, and R8 deletes the verifier

```yaml
trap:
  binds:
    - mobile/android/app/build.gradle.kts
```

Flutter's own Gradle plugin sets `isMinifyEnabled = true` on the
`release` build type — the Android plugin's default is `false`, so
reading `build.gradle.kts` and finding no `isMinifyEnabled` line leads
to the wrong conclusion. R8 then removes
`org.rustls.platformverifier.**`, because nothing in Java or Kotlin
references it: it is reached only from JNI.

What that looks like is not a build failure. It is
`init_with_env` returning 0, followed by every handshake failing with
`Trust anchor for certification path not found`, with the AAR visibly
resolved in the Gradle cache and no trace of it in `classes.dex`.
`unzip -p app-release.apk classes.dex | strings | grep platformverifier`
is the one-line check.

This build type therefore sets `isMinifyEnabled = false` and
`isShrinkResources = false` deliberately. Turning R8 back on means
shipping `-keep, includedescriptorclasses class
org.rustls.platformverifier.**` with it, and that pair is a task of its
own.

## The Flutter tool rewrites a `minSdk` below 24 in this file

```yaml
trap:
  binds:
    - mobile/android/app/build.gradle.kts
```

`flutter build` runs a migration over `android/app/build.gradle` that
replaces any literal `minSdk` between 16 and 23 with
`flutter.minSdkVersion` — in the file, on disk, on every build, printing
only `Upgrading build.gradle.kts`. A floor below 24 cannot be held here:
committing 23 means the next build edits the working tree and the value
that ships is 24 anyway.

`flutter.minSdkVersion` is 24 on Flutter 3.41.9, and the Gradle plugin's
dependency checker errors below 23 and warns below 24. If this product
ever wants Android 6, it needs a way of setting the floor the migration
does not match, and a note saying why.

Which Android versions the app supports because of this is recorded
on the Android line of [`doc/prototype.md`](../../../doc/prototype.md).

## Flutter's Gradle plugin widens `abiFilters`, and Gradle takes the union

```yaml
trap:
  binds:
    - mobile/android/app/build.gradle.kts
    - mobile/android/gradle.properties
```

The app's `defaultConfig { ndk { abiFilters } }` names `arm64-v8a` and
`x86_64`, and reading it you would take that for the list of ABIs the
APK can carry. It is not, unless something switches the Flutter plugin
off. In its `apply()`, the plugin clears every build type's `ndk`
filter and puts `armeabi-v7a`, `arm64-v8a` and `x86_64` into it
(`profile`, created later from `debug`, inherits the same three). The
Android plugin then merges `defaultConfig`, flavours and build type by
**union**, never by narrowing, so the filter a variant packs with is
all three — whatever `defaultConfig` says.

What that lets through depends on who put a library in front of the
filter. The engine's `libflutter.so` and `libapp.so` arrive only for
the platforms `--target-platform` names, and the core only for the
ABIs `cargo ndk` built. A plugin with a native build of its own
compiles every ABI the NDK offers: `jni`, which `path_provider_android`
pulls in, does, and without the property the APK carries
`lib/armeabi-v7a/libdartjni.so` and nothing else under that ABI. Such
an APK installs on a 32-bit-only phone and crashes at start, where
without the slice the install is refused with
`INSTALL_FAILED_NO_MATCHING_ABIS` — the honest answer for an ABI that
is neither pinned nor shipped.

`disable-abi-filtering=true` in `mobile/android/gradle.properties` is
the plugin's own switch for this: with it the plugin adds nothing, and
`defaultConfig`'s filter is the only one, over every native library —
plugins', the engine's and the core's alike. The plugin asks only
whether the property exists, so setting it to `false` does not bring
its filters back; deleting the line does. A Flutter upgrade that
renames it brings the union back without a build error.

`--target-platform android-arm64,android-x64` stays on every row in
`doc/toolbox.md`: it does not decide what the APK carries, but
without it Flutter still compiles `libapp.so` for `armeabi-v7a` and
Gradle drops it. The tell is
`unzip -Z1 app-release.apk 'lib/*'` showing any `lib/<abi>/` other
than `arm64-v8a` and `x86_64`, or one of those missing the engine
(`libflutter.so`), the app (`libapp.so`, release only — a debug build
carries its Dart code as a kernel blob in `assets/`) or the core
(`libkeepclone_flutter.so`); a directory holding a single library is
the plugin case above.

## `rustls-platform-verifier` needs a Kotlin component and a JNI call

```yaml
trap:
  binds:
    - mobile/android/app/build.gradle.kts
    - core/bindings/flutter/src/android.rs
```

The crate reaches Android's `X509TrustManager` through
`org.rustls.platformverifier.CertificateVerifier`, shipped as an AAR
*inside the `rustls-platform-verifier-android` crate* rather than on
Maven Central. Gradle has to add a `maven` repository pointing at
`<crate>/maven`, located through `cargo metadata` — with
`--filter-platform aarch64-linux-android`, because the crate is a
dependency only under `cfg(target_os = "android")` and is otherwise not
in the graph at all — and `metadataSources { artifact() }`, and the
coordinate must end in `@aar`: without a POM to read packaging from,
Gradle looks for a `.jar` and reports "Could not find".

Then `android::init_with_env(&mut env, context)` has to run before any
networking, which means a JNI entry point called from
`Activity.onCreate` after `System.loadLibrary`. Neither half is a build
error when it is missing; both are a handshake failure at run time,
which is where somebody goes looking for a server or a certificate
problem instead.

## `rustls-platform-verifier` ignores `network_security_config`

```yaml
trap:
  binds:
    - mobile/android/app/src/main/AndroidManifest.xml
    - mobile/android/app/src/main/res/xml/network_security_config.xml
```

It builds its own `TrustManagerFactory` over a `KeyStore`, not the
config-aware default the framework installs, so the app's declared trust
anchors never reach it. Measured on API 36: with the app declaring
`<certificates src="system" />` only, `HttpURLConnection` refused a
user-installed CA and the core's rustls client accepted it.

So `res/xml/network_security_config.xml` governs one thing in this app:
the platform's own HTTP stack, which only the picture upload job uses
(`PictureUploadSender.kt`, RFC028). It declares system and user trust
anchors and cleartext for the whole app, which is what the core's client
accepts, so the job reaches every server the app reaches (ADR-0042,
ADR-0044). Narrowing it would narrow the job alone and leave the core as
it is: a pin, system roots only or a per-domain rule written there would
be a claim the core does not honour, and trust that has to hold for
every call is built inside rustls.

## A headless emulator boots with the user locked, and hides every app

```yaml
trap:
  binds:
    - mobile/android/app/src/main/AndroidManifest.xml
```

`emulator -no-window` on an API 36 image leaves user 0 in
`RUNNING_LOCKED`, and while the user is locked the package manager hides
every component that is not direct-boot-aware. `am start` then answers
`Error type 3 / Activity class {…} does not exist` and `monkey` answers
`No activities found to run`, although `dumpsys package` lists the
activity and its `MAIN`/`LAUNCHER` filter — which sends you looking for
a manifest bug that is not there.

`adb shell dumpsys user | grep State:` is the tell. A `KEYCODE_WAKEUP`
followed by keyevent 82 moves it to `RUNNING_UNLOCKED`, after which the
same command works. Nothing about this is specific to this app: a stock
`flutter create` app fails identically.

## Running it

```sh
cd core && cargo ndk -t arm64-v8a -t x86_64 \
    -o ../mobile/android/app/src/main/jniLibs \
    build --release -p keepclone-flutter
cd mobile && fvm flutter build apk --release \
  --target-platform android-arm64,android-x64
adb install -r mobile/build/app/outputs/flutter-apk/app-release.apk
adb logcat -d -s keepclone:*       # the verifier's init code
```

`arm64-v8a` is cross-built and its ELF checked; it is never executed
here, because there is no arm64 system image on this machine and no arm
device. `doc/toolbox.md` at the repository root carries each line with
the question it answers.
