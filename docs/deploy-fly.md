# Deploying the MetroGo backend to Fly.io

Phase 2 of the deployment plan. The container from [deploy-linux.md](deploy-linux.md) runs on **one** Fly.io machine in
Singapore (`sin`), with the SQLite database on a 1 GB Fly volume mounted at `/data`. Fly provides HTTPS in front of it.
The configuration is [`fly.toml`](../fly.toml).

> **Region.** Mumbai (`bom`) would be closer to Delhi, but Fly appears to have closed it to new machines (it is missing
> from Fly's price table, and flyctl and Fly's docs treat it as deprecated, with `sin` as the replacement). Step 2 below
> checks this. If `bom` is offered, you may use it, but change it in **both** `fly.toml` and the volume command.

## How the data is protected

| Protection | Where |
|---|---|
| The database is created **only** if `/data/metro.db` does not exist, and built in a temporary file first | `docker/entrypoint.sh` |
| An existing database is only ever upgraded with `metro_db migrate` (all-or-nothing). `init --force` is never run | `docker/entrypoint.sh` |
| The container refuses to start if `/data` is not a mounted volume (so it can never run on throw-away storage) | `docker/entrypoint.sh` |
| It refuses to create a database if another `*.db` is already in `/data` (a wrong `METRO_DB` cannot hide the real one) | `docker/entrypoint.sh` |
| The image contains no database, session file or secrets | `.dockerignore`; checked in the image |
| A new Fly volume is owned by root. The entrypoint makes it writable, then runs as the unprivileged `metro` user | `docker/entrypoint.sh` |
| A Fly volume can be attached to only one machine at a time, so two servers can never share one database file | Fly.io |

What Fly cannot stop for you: **adding a second machine** (for example `fly scale count 2`) gives that machine a
**new, empty volume**, which means a second, separate database. Users would see different data depending on which
machine answered. Fly never does this automatically (`auto_start_machines` only restarts the existing machine), but a
manual command can. Keep exactly one machine.

## Settings the container understands

| Variable | Default | Meaning |
|---|---|---|
| `PORT` | `8080` | Port `metro_web` listens on inside the container |
| `METRO_DB` | `/data/metro.db` | The database; must be on the volume |
| `METRO_SECURE_COOKIES` | `0` | `1`: the session cookie is marked `Secure` (set in `fly.toml`, because Fly forces HTTPS) |
| `METRO_ALLOWED_ORIGINS` | empty | Space-separated origins (e.g. `https://<app>.vercel.app`) whose pages may send changes. Needed in Phase 3. |
| `METRO_ALLOW_EPHEMERAL` | `0` | `1`: allow running without a volume. **Never set this on Fly.** |

None of these are secrets. MetroGo needs **no secrets** at all: no API keys, no database password. Do not add any to
`fly.toml`. If one is ever needed, use `fly secrets set`.

## One-time setup (you)

1. Create a Fly.io account and add a payment method. Check current prices at <https://fly.io/pricing/>, and set a
   spending alert in the Fly dashboard if one is offered.
2. Install `flyctl`, open a **new** PowerShell window, and log in:

```powershell
powershell -Command "iwr https://fly.io/install.ps1 -useb | iex"
```

```powershell
fly auth login
```

## Deploy (from the project folder)

1. Create the app without deploying. If the name in `fly.toml` is taken, choose another and update `app = ...` there.
   If you belong to several Fly organisations, add `--org personal` (or your org).

```powershell
fly apps create metrogo-backend
```

2. Check that the region accepts new machines (look for `sin`, and whether `bom` is still listed):

```powershell
fly platform regions
```

3. Create the volume in the same region as `primary_region`. Fly warns that a single volume has no redundancy:
   that is expected here, so answer yes.

```powershell
fly volumes create metrogo_data --region sin --size 1
```

4. Deploy **one** machine. `--local-only` builds with Docker Desktop on this computer (the same build that was tested,
   including the 12 test programs) instead of Fly's remote builder. Without `--ha=false`, Fly may create two machines.

```powershell
fly deploy --ha=false --local-only
```

5. Make sure there is exactly one machine and one volume, attached to each other:

```powershell
fly machine list
```

```powershell
fly volumes list
```

```powershell
fly ips list
```

`fly ips list` should show a shared IPv4 and an IPv6 address. If it is empty, run `fly ips allocate-v6` and
`fly ips allocate-v4 --shared` (the shared IPv4 is free; a dedicated one costs money, so do not choose that).

## Check it

Replace `metrogo-backend` with your app's name.

```powershell
curl.exe -s https://metrogo-backend.fly.dev/api/status
```

```powershell
fly logs
```

The first start logs `No database at /data/metro.db: creating it...`, the import report, `RESULT: database is healthy.`,
`MetroGo is running...` and `Session cookies are marked Secure.` Then, in a browser at `https://metrogo-backend.fly.dev/`:

- plan Dilshad Garden to Hauz Khas (about 54 min, 1 change, ₹54);
- create an account, log in, save the journey;
- run `fly machine restart <machine id>` (the id is in `fly machine list`). The log must now say
  `Using the existing database`, and after a reload you are still logged in and the journey is still saved;
- open `/admin.html`: it must say the admin tools can only be used from the computer that runs MetroGo. If it does not,
  **stop and report it**: Fly's proxy would then look like a local address.

## Admins

Admin accounts are created on the machine, as the `metro` user (so no file in `/data` ends up owned by root).
`--pty` lets you type the password without it being shown:

```powershell
fly ssh console --pty -C "setpriv --reuid=metro --regid=metro --init-groups /app/bin/metro_user register alice --db /data/metro.db"
```

```powershell
fly ssh console -C "setpriv --reuid=metro --regid=metro --init-groups /app/bin/metro_user make-admin alice --db /data/metro.db"
```

The admin web pages (pause, rename, suspend, announcements) **cannot be used on the Fly deployment yet**. Requests
reach the server through Fly's proxy, so none count as "this computer". Allowing admin over the internet is a
separate decision for a later phase.

## Updating the server later

```powershell
fly deploy --ha=false --local-only
```

The volume is kept; the new machine version runs `metro_db migrate` on the existing database. There are a few seconds
of downtime while the one machine is replaced. To go back to an earlier version, find its image in `fly releases --image`
and run `fly deploy --ha=false --image <that image>`.

## Backups

Fly takes snapshots of volumes automatically (check how often and how long they are kept in Fly's volume docs).
The first 10 GB of snapshots a month are free; this database is under 1 MB.

```powershell
fly volumes list
```

```powershell
fly volumes snapshots list <volume id>
```

Before risky changes, take one yourself (check `fly volumes snapshots --help` for your flyctl version):

```powershell
fly volumes snapshots create <volume id>
```

A Fly volume lives on one physical server and is **not replicated**. If that server fails, anything written since the
last snapshot can be lost.

## Rules that keep the data safe

- Exactly **one** machine: never `fly scale count 2`, `fly machine clone`, or `fly deploy` without `--ha=false`.
- Never delete the `metrogo_data` volume. **`fly apps destroy` deletes the app's volumes too.**
- Never set `METRO_ALLOW_EPHEMERAL` on Fly.
- Run admin commands as the `metro` user (see *Admins*).
- The entrypoint never runs `metro_db init --force`. Schema upgrades happen with `metro_db migrate` on start-up.
