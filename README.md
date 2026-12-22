# Thrift

A personal and group finance manager that you host yourself, built and maintained by
[ulab24](https://ulab24.com): accounts, spending and caps, loans, savings goals, receipts, and costs
shared with friends or family. One server with a web app and a JSON API, backed by PostgreSQL.

This repository holds only the installer and the releases: signed binaries, checksums and signatures.
The source is proprietary and is not published here or anywhere public.

Thrift needs a licence key from ulab24. Without one the server runs, but only sign-in and the licence page
answer.

## Install

```
curl -fsSL https://raw.githubusercontent.com/ulab24/thrift/main/install.sh | sudo bash
```

This installs a Docker Compose deployment when Docker is running on the host, and a systemd service otherwise.
To choose one:

```
curl -fsSL https://raw.githubusercontent.com/ulab24/thrift/main/install.sh | sudo bash -s -- --mode=docker
curl -fsSL https://raw.githubusercontent.com/ulab24/thrift/main/install.sh | sudo bash -s -- --mode=systemd
```

Other options: `--version=vX.Y.Z` (default: the latest release), `--dir=PATH` (Docker, default `/opt/thrift`)
and `--db=bundled|external` (Docker: PostgreSQL in the stack, or your own). `--help` lists them all.

Supported: Linux, amd64.

- **Docker** writes `docker-compose.yml` and `.env`, and uses the image `ghcr.io/ulab24/thrift`.
- **systemd on Debian and Ubuntu** installs the signed `.deb`, with the service `thriftd` and its settings in
  `/etc/thriftd/thriftd.env`.
- **systemd elsewhere** installs the signed binary in `/usr/local/bin`, with the same service and settings.

## Before it starts

The installer never starts the server. It needs a database and a sign-in provider first.

1. **Database.** Create a PostgreSQL database and a user that owns it. Not needed with the one in the Docker stack.
2. **Sign-in.** Register Thrift with an OpenID Connect provider, such as
   [ulab24 Identity Server](https://github.com/ulab24/ids). The redirect address is
   `https://<your address>/auth/callback/ids`.
3. **Settings.** Fill in `THRIFT_DATABASE_URL`, `THRIFT_PUBLIC_URL`, `THRIFT_OIDC_ISSUER`, `THRIFT_OIDC_CLIENT_ID` and
   `THRIFT_OIDC_CLIENT_SECRET`, in `/opt/thrift/.env` (Docker) or `/etc/thriftd/thriftd.env` (systemd). Set
   `THRIFT_ALLOWED_EMAILS` to decide who may sign in.
4. **Start it:** `cd /opt/thrift && docker compose up -d`, or `systemctl enable --now thriftd`.
5. **Expose it** through a reverse proxy with TLS that points at `127.0.0.1:8080`. Let requests be at least 10 MB,
   for photos of receipts.
6. **Sign in first yourself.** The first person is the server's admin, and enters the licence key at `/licence`.
   The server must be able to reach `https://activate.ulab24.com`.

## Upgrading

Run the installer again. It never changes your settings, and it does not start the new version: back up the
database first, because migrations cannot be undone. The installer prints the steps. Migrations run when the
new version starts.

## Verifying downloads

Every release's `checksums.txt` is signed with ulab24's release key (`ulab24-release-signing-key.asc`, in this
repository). `install.sh` checks the signature when `gpg` is on the host, and the SHA-256 of every file in any case.

## Licence

Proprietary. Thrift may be downloaded and run under ulab24's terms, with a licence key. The source is not
included and may not be redistributed.
