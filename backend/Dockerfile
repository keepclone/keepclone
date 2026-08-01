# Build with the wrapper so the image uses the same Gradle and JDK the
# project pins, rather than whatever the base image happens to ship.
FROM eclipse-temurin:25-jdk AS build
WORKDIR /build

# Copy the wrapper and build scripts first so dependency resolution is cached
# independently of source changes.
COPY gradlew ./
COPY gradle ./gradle
COPY settings.gradle.kts build.gradle.kts ./
RUN ./gradlew --no-daemon dependencies --quiet || true

COPY src ./src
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

EXPOSE 8080
ENV SPRING_PROFILES_ACTIVE=docker

ENTRYPOINT ["java", "-jar", "/app/app.jar"]
