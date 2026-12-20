# Running the MetroGo backend on Linux (Docker)

Phase 1 of the deployment plan: the C++ backend (`metro_web` and the command-line tools) built and tested on Linux,
inside a Docker container. Nothing here deploys anything; it is all on your own computer.

## What the image does

| Step | Where |
|---|---|
| Downloads cpp-httplib at commit `67b8803` and checks its SHA-256. That file is byte-for-byte the local `third_party/httplib/httplib.h` (it says 0.62.0, but it is two fix commits after the `v0.62.0` tag) | `Dockerfile`, build stage |
| Builds every target with CMake and g++ on Debian 12, using the bundled SQLite (`third_party/sqlite3`) | `Dockerfile`, build stage |
| Runs all 12 CTest programs; **the image is not built if any test fails** | `Dockerfile`, build stage |
| Unpacks `data/dmrc_gtfs.zip` (without its `__MACOSX` folder) | `Dockerfile`, build stage |
| On first start, creates `/data/metro.db` and imports the feed; on later starts, runs `metro_db migrate` | `docker/entrypoint.sh` |
| Runs `metro_web --bind 0.0.0.0 --port $PORT --db /data/metro.db` as a non-root user | `docker/entrypoint.sh` |

The database is **only** in `/data`. Mount a volume there, or every restart starts with an empty database (no
accounts, no saved journeys). The entrypoint never runs `metro_db init --force`.

## What you need

- **Docker Desktop for Windows** (it uses WSL 2). Install it from Docker's website, restart if asked, and start it.
  Check it works:

```powershell
docker version
```

## 1. Build (this also runs the tests)

From the project folder:

```powershell
docker build --progress=plain -t metrogo-backend .
```

Look for `100% tests passed` in the output. If the build stops at `sha256sum: WARNING: 1 computed checksum did NOT match`, the
downloaded `httplib.h` is not byte-for-byte the file you developed with. Compare the versions before you go on (see
*Updating cpp-httplib* below). Do not just delete the check.

## 2. Run

```powershell
docker run --rm --name metrogo -p 8080:8080 -v metrogo-data:/data metrogo-backend
```

The first start prints the import report (262 stations, 13 services, 327 segments, 174 transfers, plus the expected
warnings), then `MetroGo is running at ...`. Open <http://localhost:8080/>.

## 3. Check it from a second terminal

```powershell
curl.exe -s http://localhost:8080/api/status
```

```powershell
curl.exe -s "http://localhost:8080/api/search?q=dilshad"
```

The first should report `"algorithm":"bellman-ford"` and 262 stations. The second should find *Dilshad Garden*. The route
API takes station ids (`/api/route?from=<id>&to=<id>`), so the simplest end-to-end check is the planner page itself:
Dilshad Garden to Hauz Khas should give about 54 min, 1 change and ₹54 (the README's figures).

The command-line router can also be run inside the container:

```powershell
docker exec -u metro metrogo bin/metro_route --db /data/metro.db --from "Dilshad Garden" --to "Hauz Khas"
```

## 4. Check that data survives a restart

1. Register an account at <http://localhost:8080/login.html#register> and save a journey.
2. Stop the container (`Ctrl+C` in its terminal, or `docker stop metrogo`) and run step 2 again.
3. The log now says `Using the existing database`, and the account and journey are still there.

## Useful commands

Create an admin (the password is typed into the container's terminal):

```powershell
docker exec -u metro -it metrogo bin/metro_user register alice --db /data/metro.db
```

```powershell
docker exec -u metro -it metrogo bin/metro_user make-admin alice --db /data/metro.db
```

Admin pages answer only requests from the same machine as `metro_web`. From your browser the request comes through
Docker's network, so `/admin.html` will say the admin tools are not available here. That is the intended safe default.

Check the database:

```powershell
docker exec -u metro metrogo bin/metro_db check --db /data/metro.db
```

Start again with an empty database (**erases accounts and saved journeys in the volume**):

```powershell
docker volume rm metrogo-data
```

Use another port inside the container (hosts like Fly.io, Railway or Render set `PORT`):

```powershell
docker run --rm -p 9000:9000 -e PORT=9000 -v metrogo-data:/data metrogo-backend
```

> Run these `docker exec` commands from **PowerShell**. Git Bash rewrites `/data/...` into a Windows path
> (`C:/Program Files/Git/data/...`) before Docker sees it; there, put `MSYS_NO_PATHCONV=1` in front of the command.

Optional settings for a public deployment (both off by default; see [deploy-fly.md](deploy-fly.md)):

```powershell
docker run --rm -p 8080:8080 -v metrogo-data:/data -e METRO_SECURE_COOKIES=1 -e METRO_ALLOWED_ORIGINS="https://example.vercel.app" metrogo-backend
```

## Updating cpp-httplib

The commit and checksum are build arguments. To try another version on purpose (a tag such as `v0.62.0` or a commit hash):

```powershell
docker build --build-arg HTTPLIB_COMMIT=<tag or commit> --build-arg HTTPLIB_SHA256=<sha256 of that httplib.h> -t metrogo-backend .
```

Then run the whole test suite again (the build does this) before using it.

## Verified on 20 Dec 2026 (Docker Desktop 29.10.2, linux/amd64, Debian 12 build image)

- Build: every target compiled with `-Wall -Wextra -Wpedantic` and no warnings; **12/12 CTest programs passed**.
- First start on an empty volume: database created, feed imported (262 / 13 / 327 / 174), `RESULT: database is healthy`.
- `/` served with the CSP and `X-Frame-Options` headers; `/api/status` reports `bellman-ford` and 262 stations.
- Dilshad Garden to Hauz Khas: 54 min, 1 change, ₹54 (web API and `metro_route`), as on Windows.
- Register, log in, save and list a journey: work. A POST without `X-Requested-With` gets 403. `/api/admin/*` from the host
  gets 403 ("only from the computer that runs MetroGo").
- `docker stop` took 0.4 s. After a restart on the same volume: `already up to date (schema version 7)`, and the
  session and saved journey were still there.

## Known limits (still true inside Docker)

- Plain HTTP only; HTTPS comes from the host or proxy in front (Fly.io provides it).
- The container starts as root only to make `/data` writable, then runs as the `metro` user. Run `docker exec` with `-u metro` (as above) so no file in `/data` ends up owned by root.
- It refuses to start if `/data` is not a mounted volume (set `METRO_ALLOW_EPHEMERAL=1` to test without one on purpose).
- One container only: SQLite and the in-memory network mean the backend must not be scaled to several copies.
- Requests are handled one at a time; a login (600,000-round password hash) briefly holds up other requests.
