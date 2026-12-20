# MetroGo backend: builds the C++ programs on Linux, runs the test suite, and packages metro_web.
#
#   docker build -t metrogo-backend .
#   docker run --rm -p 8080:8080 -v metrogo-data:/data metrogo-backend
#
# The image holds code and read-only inputs only. The SQLite database (accounts, sessions, saved journeys, admin
# changes) lives in /data, which must be a persistent volume. See docs/deploy-linux.md.

# ---------------------------------------------------------------------------------------------------------------------
# Stage 1: build and test
# ---------------------------------------------------------------------------------------------------------------------
FROM debian:12-slim AS build

# cpp-httplib is not in the repository. Pinned to the exact upstream commit whose httplib.h is byte-for-byte the copy the
# project was developed and tested with (it reports version 0.62.0 but is two commits of fixes after the v0.62.0 tag).
# The build stops if the downloaded file does not match the checksum.
ARG HTTPLIB_COMMIT=67b88030e81435af38b6bb05703f62b1e96d5d08
ARG HTTPLIB_SHA256=4133b0a91b239e4b9f70da9357e9da6d357a0876f230e3025e2695a93cb77bb4

RUN apt-get update \
 && apt-get install -y --no-install-recommends g++ make cmake ca-certificates curl unzip \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY CMakeLists.txt ./
COPY third_party/sqlite3 third_party/sqlite3
COPY src src
COPY tests tests
COPY db db

RUN mkdir -p third_party/httplib \
 && curl -fsSL -o third_party/httplib/httplib.h \
      "https://raw.githubusercontent.com/yhirose/cpp-httplib/${HTTPLIB_COMMIT}/httplib.h" \
 && echo "${HTTPLIB_SHA256}  third_party/httplib/httplib.h" | sha256sum -c -

RUN cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
 && cmake --build build -j"$(nproc)" \
 && test -x build/metro_web

# Every C++ test must pass, or the image is not built.
RUN ctest --test-dir build --output-on-failure

# The GTFS feed, unpacked once at build time (the zip carries a __MACOSX junk folder, left out here).
COPY data/dmrc_gtfs.zip /tmp/dmrc_gtfs.zip
RUN mkdir -p /gtfs && unzip -q /tmp/dmrc_gtfs.zip -d /gtfs -x '__MACOSX/*' \
 && test -f /gtfs/stops.txt && test -f /gtfs/stop_times.txt

# ---------------------------------------------------------------------------------------------------------------------
# Stage 2: run
# ---------------------------------------------------------------------------------------------------------------------
FROM debian:12-slim

# tini runs as PID 1 so that "docker stop" (SIGTERM) actually stops metro_web.
RUN apt-get update \
 && apt-get install -y --no-install-recommends tini \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --home-dir /app --shell /usr/sbin/nologin metro

WORKDIR /app
COPY --from=build /src/build/metro_web /src/build/metro_db /src/build/metro_import /src/build/metro_user /src/build/metro_route /app/bin/
COPY --from=build /gtfs /app/gtfs
COPY db/schema.sql /app/db/schema.sql
COPY config /app/config
COPY web /app/web
COPY docker/entrypoint.sh /app/entrypoint.sh

# Strip Windows line endings in case the script was checked out with CRLF, then make it runnable.
RUN sed -i 's/\r$//' /app/entrypoint.sh && chmod 0755 /app/entrypoint.sh \
 && mkdir -p /data /app/data && chown metro:metro /data /app/data

ENV PORT=8080 \
    METRO_DB=/data/metro.db
VOLUME ["/data"]
EXPOSE 8080
# No USER line on purpose: the entrypoint starts as root only to make /data writable (new Fly.io volumes are owned by
# root), then switches to the unprivileged "metro" user with setpriv before running anything else.

ENTRYPOINT ["/usr/bin/tini", "--", "/app/entrypoint.sh"]
