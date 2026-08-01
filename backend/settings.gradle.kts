plugins {
    // Resolves and downloads the JDK declared by the Java toolchain below, so
    // a contributor only needs *some* JDK to launch Gradle -- the build pins
    // the real one itself (the JVM equivalent of `fvm` in frontend/).
    id("org.gradle.toolchains.foojay-resolver-convention") version "1.0.0"
}

rootProject.name = "keepclone-backend"
