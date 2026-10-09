import groovy.json.JsonSlurper

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and
    // Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

/**
 * Where the TLS verifier's Kotlin half is.
 *
 * `rustls-platform-verifier` reaches Android's trust manager through a
 * class shipped as an AAR *inside the `rustls-platform-verifier-android`
 * crate* — it is not on Maven Central, so the only way to find it is to
 * ask cargo where the crate was unpacked. The platform filter is what
 * makes the crate visible at all: it is a dependency only under
 * `cfg(target_os = "android")`.
 */
fun rustlsVerifierMavenRepository(): java.net.URI {
    val coreWorkspace = rootProject.file("../../core")
    val metadata =
        providers
            .exec {
                workingDir = coreWorkspace
                commandLine(
                    "cargo",
                    "metadata",
                    "--format-version",
                    "1",
                    "--filter-platform",
                    "aarch64-linux-android",
                    "--manifest-path",
                    coreWorkspace.resolve("Cargo.toml").absolutePath,
                )
            }.standardOutput
            .asText
            .get()

    @Suppress("UNCHECKED_CAST")
    val packages =
        (JsonSlurper().parseText(metadata) as Map<String, Any>)["packages"]
            as List<Map<String, Any>>
    val crate =
        packages.firstOrNull {
            it["name"] == "rustls-platform-verifier-android"
        }
            ?: error(
                "rustls-platform-verifier-android is not in the core's " +
                    "graph for aarch64-linux-android. The AAR this app " +
                    "packs lives inside that crate; without it the first " +
                    "TLS handshake fails at run time.",
            )
    return file(crate["manifest_path"] as String)
        .parentFile
        .resolve("maven")
        .toURI()
}

repositories {
    maven {
        url = rustlsVerifierMavenRepository()
        // There is no POM beside the AAR to read packaging from, so
        // Gradle has to be told to take the artifact as it finds it —
        // and the coordinate below has to end in `@aar`, or Gradle looks
        // for a .jar and reports "Could not find".
        metadataSources { artifact() }
    }
}

dependencies {
    implementation("rustls:rustls-platform-verifier:0.1.1@aar")
}

android {
    namespace = "dev.keepclone.keepclone"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "dev.keepclone.keepclone"
        // 24, and not a literal. The Flutter tool rewrites any literal
        // between 16 and 23 in this file to exactly this expression, on
        // every build, so a floor of 23 cannot be held here — see the
        // trap in doc/architecture/android-build.md.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // The ABIs the core is built for, and no others. This is the
        // only ABI filter, and so governs every native library the APK
        // packs — the core's, the engine's and any plugin's — but only
        // because `disable-abi-filtering` in gradle.properties keeps
        // Flutter's plugin from adding armeabi-v7a, arm64-v8a and
        // x86_64 to every build type, which Gradle would union with
        // this list. See the trap in doc/architecture/android-build.md.
        ndk {
            abiFilters += listOf("arm64-v8a", "x86_64")
        }
    }

    buildTypes {
        release {
            // Signing with the debug keys for now, so `flutter run
            // --release` and the release checks work. A signing config of
            // its own comes with the first real release.
            signingConfig = signingConfigs.getByName("debug")

            // Flutter's Gradle plugin turns R8 on for every release
            // build; this turns it back off. The verifier's Kotlin class
            // is only ever reached from JNI, so R8 cannot see it used
            // and removes it — and the removal is a handshake failure at
            // run time, not a build error. Turning R8 on means shipping
            // `-keep class org.rustls.platformverifier.**` with it, and
            // that pair is its own task.
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

flutter {
    source = "../.."
}
