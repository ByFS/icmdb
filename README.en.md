# CMDB v2

CMDB (CMDB v2) - collection push, field-level diff conflict resolution, storage and display.

Pipeline: collection (iagent, in-repo `src/iagent/` subdirectory) → JSON → CMDB API → CMDB storage → UI display. This directory only handles storage and queries; the collection code lives in the `src/iagent/` subdirectory.

## Design Decisions

Core trade-offs, confirmed item by item:

- **Device identity**: hostname (the unique matching key; a host rename = a new device plus a leftover old device, the old one must be deleted manually)
- **Push format**: `agent` / `os` / `mgmt` / `hardware` four-section structure (v2.2); aligned with the real-world collection semantics of the iagent collector (v2.3): identity fields may be null, entries with a null identity are dropped automatically, `mgmt` / `hardware` / `ips` may be null; the legacy format containing only a top-level hostname is automatically normalized for compatibility
- **nics semantics**: explicit full sync in the push body (`agent.full_sync=true`; extras in the DB become diff candidates for deletion) / incremental (only what is pushed is stored)
- **Conflict resolution**: field-level diff; when the same device already has a pending change, the diff is recomputed from the latest push and replaces it wholesale (no accumulation); once a resolution takes effect it is written to change_history
- **Hardware extensions**: NICs (`name` as identity), memory/CPU (`slot` as identity), disks/PSUs (`serial_number` as identity), GPU (`uuid` as identity); OS includes virtualization type `os.virt`; fields are optional - a category not pushed is not updated
- **Suspected offline**: computed dynamically at query time, default threshold of 1 day (24 hours), editable online on the system settings page (`CMDB_OFFLINE_THRESHOLD_DAYS` only serves as the initial default); data is never deleted automatically
- **Write permissions**: the push API is the only data write entry point; the UI supports management operations such as resolution, deletion, tags and CSV import
- **Device metadata**: purpose is CMDB metadata (edited inline on the detail page, imported/exported via CSV, never changed by pushes); location/owner/tags have been removed from the UI and CSV
- **Operation audit**: management operations such as deletion/resolution/tags/metadata/user management/system settings are automatically recorded in the audit log, visible in the UI to admin only
- **Users and roles**: two-level roles - admin (can operate) / viewer (view only); admin can manage users and reset passwords; all users can change their own password; pushes require a session or a valid API key by default, anonymous push is allowed only with an explicit `CMDB_ALLOW_ANONYMOUS_PUSH=true`
- **API keys**: named keys (`cmdb_` prefix, viewable/copyable/revocable anytime), managed by admin; active once enabled in system settings, collectors set `token` (sent as the `X-API-Key` header); keys = push + read-only, blocking forged pushes
- **Deletion semantics**: DELETE hard-deletes a device and its NIC, memory, CPU, disk, PSU and GPU data; change_history is preserved (for traceability)

## Tech Stack

- Backend: Python FastAPI + SQLite (SQLModel ORM)
- Frontend: Vue 3 + TS + Element Plus (the build output is served by FastAPI - one service, one port)
- Collector: Go (single-file one-shot), in the `src/iagent/` subdirectory

## Quick Start

```bash
# Backend (run uv sync first to install dependencies on the first run)
uv sync
uv run uvicorn cmdb.main:app --port 8080

# Frontend dev (in another terminal, /api proxied to 8080)
cd src/web && npm install && npm run dev

# Collector (iagent, Go, in-repo src/iagent/ directory)
cd src/iagent && CGO_ENABLED=0 go build -ldflags "-X main.version=0.1.0" -o dist/iagent-0.1.0 ./cmd/iagent
```

Production deployment: after `npm run build`, the frontend output goes to `src/cmdb/static` and is served by FastAPI,
so only the backend service needs to be started.

Database backup: `src/scripts/backup_db.py` uses `VACUUM INTO` to produce a consistent snapshot into the repo-root `backups/`,
keeping the most recent 14 copies; it can be hooked into cron to run daily:

```cron
40 2 * * * mkdir -p /data/icmdb/backups && /usr/bin/python3 /data/icmdb/src/scripts/backup_db.py >> /data/icmdb/backups/backup.log 2>&1
```


## Docker Deployment

The image is published to GHCR, dual architecture (linux/amd64 + linux/arm64),
built automatically by GitHub Actions on pushes to `main` and `v*` tags:

```bash
docker pull ghcr.io/byfs/icmdb:latest

# SQLite data and the session key both live in the /data volume, safe across container upgrades
docker run -d --name cmdb -p 8080:8080 -v cmdb-data:/data ghcr.io/byfs/icmdb:latest

# The admin password is auto-generated on first startup and written to /data/admin_password.txt (0600); the log only prints the path
docker exec cmdb cat /data/admin_password.txt
# Delete it after reading: docker exec cmdb rm /data/admin_password.txt

# Or set a password explicitly
docker run -d -p 8080:8080 -v cmdb-data:/data -e CMDB_ADMIN_PASSWORD=PASSWORD ghcr.io/byfs/icmdb:latest
```

All environment variables ([Configuration](#configuration-environment-variables)) can be passed with `-e`,
but `CMDB_DB_PATH` / `CMDB_STATIC_DIR` are fixed inside the image (`/data/cmdb.db` and the built-in static dir),
no need to override them

Building the image locally (add `--platform linux/arm64` for the other architecture):

```bash
docker build -t icmdb:local .
```


## Testing

```bash
uv run pytest tests/ -v
```

## Configuration (Environment Variables)

| Environment Variable | Default | Description |
|---|---|---|
| `CMDB_DB_PATH` | `cmdb.db` | SQLite database file path |
| `CMDB_OFFLINE_THRESHOLD_DAYS` | `1` | Suspected-offline threshold (days), only the initial default for system settings |
| `CMDB_STATIC_DIR` | `src/cmdb/static` | Frontend build output directory |
| `CMDB_ADMIN_USER` | `admin` | Login username |
| `CMDB_ADMIN_PASSWORD` | none (auto-generated) | Login password; generated and written to `admin_password.txt` (0600) next to the database on first startup when unset |
| `CMDB_SECRET_KEY` | none (auto-generated) | Session cookie signing key; a random key is generated and persisted to secret.key when unset |
| `CMDB_SESSION_EXPIRE_DAYS` | `7` | Session lifetime (days) |
| `CMDB_ALLOW_ANONYMOUS_PUSH` | `false` | Explicitly set to `true` to allow anonymous pushes without a session or key; off by default |

## Documentation

- Overview (database/API/push JSON in detail with design review): [docs/OVERVIEW.md](docs/OVERVIEW.md)
- API usage guide: [docs/API.md](docs/API.md)
- Example data guide: [docs/EXAMPLE.md](docs/EXAMPLE.md)
- Changelog: [CHANGELOG.md](CHANGELOG.md)
