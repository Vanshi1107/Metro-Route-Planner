#!/bin/sh
# Container start-up for the MetroGo backend.
#  - First start (no database on the volume): create it and import the GTFS feed into a temporary file, then move it
#    into place, so a failed import never leaves a half-made database behind.
#  - Later starts: upgrade the existing database in place (metro_db migrate keeps accounts and saved journeys).
#    It NEVER runs "metro_db init --force", which would erase accounts.
#  - Then run metro_web on all interfaces of the container, on $PORT.
# It starts as root only to make the data folder writable (a new Fly.io volume is owned by root), then runs everything
# else, including metro_web, as the unprivileged "metro" user.
set -eu

DB="${METRO_DB:-/data/metro.db}"
PORT="${PORT:-8080}"
DATA_DIR="$(dirname "$DB")"
cd /app

if [ "$(id -u)" = "0" ]; then
    # Refuse to run without a real volume: a database in the container's own filesystem would vanish on the next restart,
    # and users would silently lose their accounts. (Docker's VOLUME line makes /data a volume even without -v.)
    if [ "${METRO_ALLOW_EPHEMERAL:-0}" != "1" ] && ! mountpoint -q "$DATA_DIR"; then
        echo "ERROR: $DATA_DIR is not a mounted volume. Attach a persistent volume there (fly.toml [mounts])." >&2
        echo "       To test without one on purpose, set METRO_ALLOW_EPHEMERAL=1." >&2
        exit 1
    fi
    chown -R metro:metro "$DATA_DIR"
    exec setpriv --reuid=metro --regid=metro --init-groups "$0" "$@"
fi

if [ ! -f "$DB" ]; then
    # A database file under another name here almost certainly means METRO_DB points at the wrong file:
    # stop rather than start a second, empty database next to the real one.
    for other in "$DATA_DIR"/*.db; do
        if [ -e "$other" ] && [ "$other" != "$DB" ]; then
            echo "ERROR: $DB does not exist, but $other does. Check METRO_DB; not creating a new database." >&2
            exit 1
        fi
    done
    echo "No database at $DB: creating it and importing the GTFS feed."
    TMP="$DB.new"
    rm -f "$TMP" "$TMP-journal"
    bin/metro_db init --db "$TMP" --schema db/schema.sql
    bin/metro_import --gtfs gtfs --config config --db "$TMP"
    mv "$TMP" "$DB"
else
    echo "Using the existing database at $DB."
    bin/metro_db migrate --db "$DB"
fi

# Optional settings for a public deployment, all off by default:
#   METRO_SECURE_COOKIES=1                  users reach the site over HTTPS: mark the session cookie Secure
#   METRO_ALLOWED_ORIGINS="https://a https://b"  pages on these origins (e.g. the Vercel site) may send changes
set -- --db "$DB" --web web --bind 0.0.0.0 --port "$PORT"
if [ "${METRO_SECURE_COOKIES:-0}" = "1" ]; then
    set -- "$@" --secure-cookies
fi
for origin in ${METRO_ALLOWED_ORIGINS:-}; do
    set -- "$@" --allow-origin "$origin"
done

exec bin/metro_web "$@"
