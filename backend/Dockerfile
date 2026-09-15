# The build context is the repository root, not `backend/`: this image
# carries the server and the client it serves, and the two are siblings
# (`doc/adr/0037-web-is-a-supported-target.md` r4). Every COPY below is
# therefore written from the root, and `.dockerignore` lives there too.

# Build the client with the SDK the repository pins, rather than an image
# tag that would be a second copy of that pin
# (`doc/adr/0010-toolchains-pinned-in-repo.md`). `fvm` cannot be used to
# read it here: it is itself a Dart program, and there is no Dart in this
# image until the SDK it names has been fetched.
FROM debian:bookworm-slim AS web
WORKDIR /client

RUN apt-get update \
    && apt-get install --no-install-recommends -y \
        ca-certificates curl git unzip xz-utils \
    && rm -rf /var/lib/apt/lists/*

# The SDK is the slowest layer and the one that changes least, so it is
# keyed on `.fvmrc` alone: a client edit re-runs the build below it and
# nothing above.
#
# `safe.directory` because this stage runs as root: git refuses a
# repository it does not think it owns, and every `flutter` command runs
# git inside the SDK.
COPY frontend/.fvmrc ./
RUN flutter_version="$(sed -n 's/.*"flutter"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' .fvmrc)" \
    && git clone --depth 1 --branch "$flutter_version" \
        https://github.com/flutter/flutter.git /flutter \
    && git config --global --add safe.directory /flutter
ENV PATH="/flutter/bin:${PATH}"
RUN flutter precache --web

# Resolution is cached independently of the sources, the way the Gradle
# stage below caches its own. The lockfile travels with the manifest so
# the image resolves the versions the checkout did.
COPY frontend/pubspec.yaml frontend/pubspec.lock ./
RUN flutter pub get

COPY frontend/ ./
# --no-web-resources-cdn keeps CanvasKit in the origin. Without it the
# page fetches it from gstatic, which a private network with no internet
# cannot reach and `Cross-Origin-Embedder-Policy: require-corp` would
# refuse anyway (`doc/toolbox.md`).
RUN flutter build web --no-web-resources-cdn

# Build with the wrapper so the image uses the same Gradle and JDK the
# project pins, rather than whatever the base image happens to ship.
FROM eclipse-temurin:25-jdk AS build
WORKDIR /build

# Copy the wrapper and build scripts first so dependency resolution is cached
# independently of source changes.
COPY backend/gradlew ./
COPY backend/gradle ./gradle
COPY backend/settings.gradle.kts backend/build.gradle.kts ./
RUN ./gradlew --no-daemon dependencies --quiet || true

COPY backend/src ./src
RUN ./gradlew --no-daemon bootJar --quiet

FROM eclipse-temurin:25-jre AS runtime
WORKDIR /app

# curl is here for the compose healthcheck; the JRE image ships without it.
RUN apt-get update \
    && apt-get install --no-install-recommends -y curl \
    && rm -rf /var/lib/apt/lists/*

# Run unprivileged: nothing here needs root.
RUN useradd --system --create-home --uid 10001 keepclone
USER keepclone

COPY --from=build /build/build/libs/*.jar app.jar
# Where `spring.web.resources.static-locations` points. A server started
# any other way has no such directory and simply serves no client.
COPY --from=web /client/build/web ./web

EXPOSE 8080
ENV SPRING_PROFILES_ACTIVE=docker

ENTRYPOINT ["java", "-jar", "/app/app.jar"]
