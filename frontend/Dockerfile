# The web client as an image of its own, beside the backend rather than
# inside it (`doc/adr/0037-web-is-a-supported-target.md` r4). The build
# context is this directory: nothing here reads the server's sources, and a
# backend-only developer never builds a Flutter SDK.

# Build the client with the SDK the repository pins, rather than an image
# tag that would be a second copy of that pin
# (`doc/adr/0010-toolchains-pinned-in-repo.md`). `fvm` cannot be used to
# read it here: it is itself a Dart program, and there is no Dart in this
# image until the SDK it names has been fetched.
FROM debian:bookworm-slim AS build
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
COPY .fvmrc ./
RUN flutter_version="$(sed -n 's/.*"flutter"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' .fvmrc)" \
    && git clone --depth 1 --branch "$flutter_version" \
        https://github.com/flutter/flutter.git /flutter \
    && git config --global --add safe.directory /flutter
ENV PATH="/flutter/bin:${PATH}"
RUN flutter precache --web

# Resolution is cached independently of the sources. The lockfile travels
# with the manifest so the image resolves the versions the checkout did.
COPY pubspec.yaml pubspec.lock ./
RUN flutter pub get

COPY . ./
# The drift, freezed and json parts are generated, not committed (`_gen/` is
# gitignored), so a clean context has none of them and the build below
# would not compile. Generated here, from the sources just copied, rather
# than taken from whatever a working checkout happened to hold.
RUN dart run build_runner build --delete-conflicting-outputs
# --no-web-resources-cdn keeps CanvasKit in the origin. Without it the
# page fetches it from gstatic, which a private network with no internet
# cannot reach and `Cross-Origin-Embedder-Policy: require-corp` would
# refuse anyway (`doc/toolbox.md`).
RUN flutter build web --no-web-resources-cdn

FROM nginx:1.29-alpine AS runtime

# Where the isolation and cache headers are set, now that no Spring
# configuration sets them (`doc/architecture/deployment.md`).
COPY nginx.conf /etc/nginx/conf.d/default.conf

# The image's own entrypoint runs every executable script it finds here
# before nginx starts, which is what lets one image serve any deployment:
# the address of the API is written at start-up, not at build time.
COPY render-config-json.sh /docker-entrypoint.d/40-render-config-json.sh
RUN chmod +x /docker-entrypoint.d/40-render-config-json.sh

COPY --from=build /client/build/web /usr/share/nginx/html

EXPOSE 80
