#!/usr/bin/env bash
# Thrift -- installer.
#
#   curl -fsSL https://raw.githubusercontent.com/ulab24/thrift/main/install.sh | sudo bash
#
# Installs either a systemd service (the signed .deb on Debian/Ubuntu, the
# signed binary elsewhere) or a Docker Compose deployment. Source is
# proprietary and stays on ulab24's own infrastructure -- this script only
# ever touches signed, checksummed build artifacts published to this
# repository's GitHub Releases and to ghcr.io/ulab24/thrift.
set -euo pipefail

# ---- defaults ----------------------------------------------------------

BASE_URL="${THRIFT_INSTALL_BASE_URL:-https://github.com/ulab24/thrift}"
IMAGE="${THRIFT_INSTALL_IMAGE:-ghcr.io/ulab24/thrift}"
PUBKEY_URL="${THRIFT_INSTALL_PUBKEY_URL:-https://raw.githubusercontent.com/ulab24/thrift/main/ulab24-release-signing-key.asc}"
VERSION="latest"
MODE=""
DB=""
INSTALL_DIR="/opt/thrift"

BIN_NAME="thriftd-linux-amd64"
DEB_NAME="thriftd-linux-amd64.deb"

# ---- output --------------------------------------------------------------

if [ -t 1 ]; then
  c_bold=$'\033[1m'; c_red=$'\033[31m'; c_yellow=$'\033[33m'; c_reset=$'\033[0m'
else
  c_bold=""; c_red=""; c_yellow=""; c_reset=""
fi

log()  { printf '%s\n' "$*"; }
warn() { printf '%s%s%s\n' "$c_yellow" "$*" "$c_reset" >&2; }
die()  { printf '%s%s%s\n' "$c_red" "$*" "$c_reset" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: install.sh [--mode=systemd|docker] [--version=vX.Y.Z] [--dir=PATH]
                  [--db=bundled|external] [--help]

  --mode=systemd|docker   Install as a systemd service or a Docker Compose
                          deployment. Default: docker if the Docker daemon
                          is reachable, else systemd.
  --version=vX.Y.Z        Version to install. Default: the latest release.
  --dir=PATH              Docker mode only: directory for docker-compose.yml
                          and .env. Default: /opt/thrift.
  --db=bundled|external   Docker mode only: run PostgreSQL inside the compose
                          stack, or use your own. Default: ask when there is
                          a terminal, else bundled; an existing install keeps
                          what it has.
  --help                  Show this help.
EOF
}

# ---- argument parsing ------------------------------------------------------

parse_args() {
  for arg in "$@"; do
    case "$arg" in
      --mode=*) MODE="${arg#*=}" ;;
      --version=*) VERSION="${arg#*=}" ;;
      --dir=*) INSTALL_DIR="${arg#*=}" ;;
      --db=*) DB="${arg#*=}" ;;
      --help) usage; exit 0 ;;
      *) die "unknown argument: $arg (see --help)" ;;
    esac
  done

  case "$MODE" in ""|systemd|docker) : ;; *) die "--mode must be 'systemd' or 'docker', got: $MODE" ;; esac
  case "$DB" in ""|bundled|external) : ;; *) die "--db must be 'bundled' or 'external', got: $DB" ;; esac
  if [ "$VERSION" != "latest" ] && ! [[ "$VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
    die "--version must look like v1.2.3 or v1.2.3-rc.1, got: $VERSION"
  fi
  if [ -z "$INSTALL_DIR" ]; then
    die "--dir must not be empty"
  fi
}

# ---- platform check ---------------------------------------------------

check_platform() {
  os="$(uname -s)"
  arch="$(uname -m)"
  [ "$os" = "Linux" ] || die "this installer supports Linux only (found: $os)"
  case "$arch" in
    x86_64|amd64) : ;;
    *) die "this installer supports amd64 only (found: $arch) -- arm64 builds aren't published yet" ;;
  esac
}

# ---- mode detection ------------------------------------------------------

detect_mode() {
  if [ -n "$MODE" ]; then
    printf '%s' "$MODE"
    return
  fi
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    printf 'docker'
  else
    printf 'systemd'
  fi
}

# ---- download + verification --------------------------------------------

# resolve_latest pins VERSION=latest to the concrete tag GitHub's
# /releases/latest redirects to, so every file comes from the same release
# and the compose file names a real tag. Leaves "latest" in place (and the
# /releases/latest/download/ URLs work the same way) if it can't tell.
resolve_latest() {
  [ "$VERSION" = "latest" ] || return 0
  case "$BASE_URL" in https://*) : ;; *) return 0 ;; esac
  effective="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$BASE_URL/releases/latest" 2>/dev/null || true)"
  tag="${effective##*/tag/}"
  if [ "$tag" != "$effective" ] && [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+ ]]; then
    VERSION="$tag"
  else
    warn "could not resolve the latest release tag -- using the 'latest' alias"
  fi
}

# download_url NAME -> echoes the URL to fetch asset NAME at $VERSION.
download_url() {
  name="$1"
  if [ "$VERSION" = "latest" ]; then
    printf '%s/releases/latest/download/%s' "$BASE_URL" "$name"
  else
    printf '%s/releases/download/%s/%s' "$BASE_URL" "$VERSION" "$name"
  fi
}

fetch() {
  curl -fsSL "$1" -o "$2"
}

# verify_checksums DIR NAME... -- downloads checksums.txt(+.asc) into DIR,
# GPG-verifies it when gpg is available, then sha256sum-checks every NAME
# (each of which must already exist in DIR). With gpg present, a signing key
# that cannot be fetched is fatal: blocking that one URL must not downgrade
# the install to checksum-only.
verify_checksums() {
  dir="$1"; shift
  fetch "$(download_url checksums.txt)" "$dir/checksums.txt"
  fetch "$(download_url checksums.txt.asc)" "$dir/checksums.txt.asc"

  # A throwaway --homedir, not `--no-default-keyring --keyring`: GnuPG 2.4
  # set up with use-keyboxd (Fedora's default) silently ignores --keyring
  # and then finds no key, and either way the invoker's ~/.gnupg must not be
  # touched. The home holds only the release key, so any good signature is
  # one made by it.
  if command -v gpg >/dev/null 2>&1; then
    keyring="$(mktemp -d)"
    if fetch "$PUBKEY_URL" "$dir/ulab24-release-signing-key.asc"; then
      gpg --batch --homedir "$keyring" \
        --import "$dir/ulab24-release-signing-key.asc" >/dev/null 2>&1 || true
      verified=0
      if gpg --batch --homedir "$keyring" \
          --verify "$dir/checksums.txt.asc" "$dir/checksums.txt" >/dev/null 2>&1; then
        verified=1
      fi
      gpgconf --homedir "$keyring" --kill all >/dev/null 2>&1 || true
      if [ "$verified" -eq 1 ]; then
        log "checksums.txt signature: OK"
      else
        rm -rf "$keyring"
        die "checksums.txt failed GPG signature verification -- refusing to install"
      fi
    else
      rm -rf "$keyring"
      die "could not fetch the release signing key -- refusing to install without signature verification"
    fi
    rm -rf "$keyring"
  else
    warn "gpg not found -- skipping signature verification, checking sha256 only"
  fi

  for name in "$@"; do
    line="$(awk -v f="$name" '$2==f {print}' "$dir/checksums.txt")"
    [ -n "$line" ] || die "checksums.txt has no entry for $name"
    ( cd "$dir" && printf '%s\n' "$line" | sha256sum -c - ) \
      || die "checksum mismatch for $name -- refusing to install"
  done
}

# ---- shared templates -----------------------------------------------------

# The two templates are the ones in the .deb.
write_env_template() {
  cat > "$1" <<'EOF'
# Settings of the thriftd service. thriftd refuses to start on anything invalid; check them with
#   sudo sh -c 'set -a; . /etc/thriftd/thriftd.env; thriftd config-check'
# An upgrade never changes this file.

# -- Required ----------------------------------------------------------------

# postgres://user:password@host:5432/thrift?sslmode=verify-full (sslmode=disable only on the same host)
THRIFT_DATABASE_URL=

# The address people open, without a path. The sign-in provider's redirect address is this plus
# /auth/callback/ids
THRIFT_PUBLIC_URL=https://thrift.example.com

# Sign-in: register Thrift with your OpenID Connect provider, such as ids.
THRIFT_OIDC_NAME=ids
THRIFT_OIDC_ISSUER=
THRIFT_OIDC_CLIENT_ID=
THRIFT_OIDC_CLIENT_SECRET=

# -- Recommended -------------------------------------------------------------

# Who may sign in, as comma lists. The first person who signs in is the admin. When both are empty, anyone
# the provider signs in may use this server.
THRIFT_ALLOWED_EMAILS=
THRIFT_ALLOWED_DOMAINS=

# Keep it on this host, behind a reverse proxy with TLS.
THRIFT_LISTEN=127.0.0.1:8080

# The reverse proxy's address, so that each client has its own rate limit.
THRIFT_TRUSTED_PROXIES=127.0.0.1/32

# -- Optional ----------------------------------------------------------------

# The lics_key_... key from ulab24. Leave it out to enter it in the web app, at /licence.
#THRIFT_LICENCE_KEY=

# A second way to sign in. Both or neither.
#THRIFT_GOOGLE_CLIENT_ID=
#THRIFT_GOOGLE_CLIENT_SECRET=

# A model that reads photos of receipts (OpenAI chat completions format). Photos go there and nowhere else.
#THRIFT_VISION_URL=
#THRIFT_VISION_MODEL=
#THRIFT_VISION_KEY=

#THRIFT_SESSION_TTL=720h
#THRIFT_LOG_LEVEL=info
#THRIFT_LOG_FORMAT=json
EOF
}

write_systemd_unit() {
  cat > "$1" <<'EOF'
[Unit]
Description=thriftd - Thrift, a personal and group finance manager
Documentation=https://github.com/ulab24/thrift
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
Type=simple
User=thriftd
Group=thriftd
EnvironmentFile=/etc/thriftd/thriftd.env

# Applies pending migrations first. Each runs in one transaction, and a failed one stops the start.
ExecStartPre=/usr/local/bin/thriftd migrate
ExecStart=/usr/local/bin/thriftd serve
KillSignal=SIGTERM
TimeoutStopSec=30
Restart=on-failure
RestartSec=5

# All state is in PostgreSQL: the service writes nothing to this host.
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectKernelLogs=true
ProtectControlGroups=true
ProtectClock=true
ProtectHostname=true
RestrictSUIDSGID=true
RestrictRealtime=true
RestrictNamespaces=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
LockPersonality=true
MemoryDenyWriteExecute=true
SystemCallArchitectures=native
CapabilityBoundingSet=
UMask=0077

[Install]
WantedBy=multi-user.target
EOF
}

# ---- systemd install path -------------------------------------------------

install_systemd() {
  command -v systemctl >/dev/null 2>&1 || die "systemd not found on this host -- use --mode=docker instead"
  [ "$(id -u)" -eq 0 ] || die "systemd install must run as root (try: curl ... | sudo bash)"

  if command -v dpkg >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    install_deb
  else
    install_binary
  fi
}

# install_deb installs the signed .deb. The package makes the system user, keeps an edited
# /etc/thriftd/thriftd.env, and says what to do next. On an upgrade it stops the service and leaves it stopped,
# so that the database can be backed up before the new version migrates it.
install_deb() {
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' RETURN
  # apt's download sandbox (user _apt) must be able to read the file.
  chmod 0755 "$work"

  log "downloading the thriftd .deb ($VERSION)..."
  fetch "$(download_url "$DEB_NAME")" "$work/$DEB_NAME"
  verify_checksums "$work" "$DEB_NAME"
  chmod 0644 "$work/$DEB_NAME"

  # apt-get, not dpkg -i, so that the few packages it needs come with it. The package lists are refreshed only
  # when the first attempt cannot find them.
  if ! DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$work/$DEB_NAME"; then
    log "retrying after apt-get update..."
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$work/$DEB_NAME"
  fi
}

# install_binary is the fallback for hosts without dpkg: the same signed
# binary, with the user, directories and unit written here instead.
install_binary() {
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' RETURN

  log "downloading thriftd ($VERSION)..."
  fetch "$(download_url "$BIN_NAME")" "$work/$BIN_NAME"
  verify_checksums "$work" "$BIN_NAME"

  # Stopped and left stopped, as with the .deb: the backup comes before the migration.
  upgrade=0
  if [ -x /usr/local/bin/thriftd ]; then
    upgrade=1
    systemctl stop thriftd >/dev/null 2>&1 || true
  fi
  install -m 0755 "$work/$BIN_NAME" /usr/local/bin/thriftd

  if ! getent group thriftd >/dev/null 2>&1; then
    groupadd --system thriftd 2>/dev/null || addgroup --system thriftd
  fi
  if ! getent passwd thriftd >/dev/null 2>&1; then
    useradd --system --gid thriftd --no-create-home --home-dir /nonexistent \
      --shell /usr/sbin/nologin --comment "Thrift server" thriftd 2>/dev/null \
      || adduser --system --ingroup thriftd --no-create-home --home /nonexistent \
           --shell /usr/sbin/nologin --disabled-login --gecos "Thrift server" thriftd
  fi

  mkdir -p /etc/thriftd
  if [ ! -f /etc/thriftd/thriftd.env ]; then
    write_env_template /etc/thriftd/thriftd.env
    chown root:thriftd /etc/thriftd/thriftd.env
    chmod 0640 /etc/thriftd/thriftd.env
  else
    log "/etc/thriftd/thriftd.env already exists -- leaving it untouched"
  fi

  write_systemd_unit /etc/systemd/system/thriftd.service
  systemctl daemon-reload || warn "systemctl daemon-reload failed -- run it yourself once systemd is running"

  log ""
  if [ "$upgrade" -eq 1 ]; then
    log "${c_bold}thriftd is upgraded and is stopped.${c_reset} Before you start it:"
    log "  1. Back up the database with pg_dump. Migrations cannot be undone."
    log "  2. systemctl start thriftd"
  else
    log "${c_bold}thriftd is installed.${c_reset} Before it will start:"
    log "  1. Create a PostgreSQL database and a user that owns it."
    log "  2. Register Thrift with your sign-in provider. The redirect address is"
    log "     <your Thrift address>/auth/callback/ids"
    log "  3. Edit /etc/thriftd/thriftd.env"
    log "  4. systemctl enable --now thriftd"
    log "  5. Sign in first yourself (the first person is the admin) and enter the"
    log "     licence key at <your Thrift address>/licence"
  fi
}

# ---- docker install path ---------------------------------------------------

random_hex() {
  head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n'
}

# choose_db sets DB when --db wasn't given: an existing .env keeps its
# choice, a terminal is asked, anything else gets the bundled database.
choose_db() {
  [ -z "$DB" ] || return 0
  if [ -f "$INSTALL_DIR/.env" ]; then
    if grep -q '^POSTGRES_PASSWORD=.' "$INSTALL_DIR/.env"; then DB=bundled; else DB=external; fi
    return 0
  fi
  DB=bundled
  if { true </dev/tty; } 2>/dev/null; then
    printf 'Run PostgreSQL inside the compose stack? [Y/n] ' >/dev/tty
    read -r answer </dev/tty || answer=""
    case "$answer" in n|N|no|NO) DB=external ;; esac
  fi
}

write_docker_env() {
  dest="$1"
  # Private before anything is written to it: it will hold passwords.
  ( umask 077; : > "$dest" )
  write_env_template "$dest"
  if [ "$DB" = "bundled" ]; then
    pw="$(random_hex)"
    sed -i "s|^THRIFT_DATABASE_URL=\$|THRIFT_DATABASE_URL=postgres://thrift:${pw}@postgres:5432/thrift?sslmode=disable|" "$dest"
  fi
  # Inside the container thriftd listens on every address; compose publishes it on this host only. The reverse
  # proxy reaches it over the Docker bridge. The first lines of the template are about the systemd service.
  sed -i -e 's|^THRIFT_LISTEN=.*|THRIFT_LISTEN=:8080|' \
    -e 's|^THRIFT_TRUSTED_PROXIES=.*|THRIFT_TRUSTED_PROXIES=172.16.0.0/12|' \
    -e 's|^# Settings of the thriftd service\.|# Settings of Thrift.|' \
    -e 's|^#   sudo sh -c .*|#   docker compose run --rm --no-deps thriftd config-check|' "$dest"
  cat >> "$dest" <<EOF

# -- Docker ------------------------------------------------------------------

# Where this host publishes Thrift. Put the reverse proxy with TLS in front of it.
BIND_ADDR=127.0.0.1
BIND_PORT=8080
EOF
  if [ "$DB" = "bundled" ]; then
    cat >> "$dest" <<EOF

# The password of the PostgreSQL in this stack (made by the installer; also in THRIFT_DATABASE_URL).
POSTGRES_PASSWORD=${pw}
EOF
  fi
}

write_compose_file() {
  dest="$1"
  {
    cat <<EOF
# Written by install.sh. Running it again rewrites this file, never .env.
name: thrift

services:
EOF
    if [ "$DB" = "bundled" ]; then
      cat <<'EOF'
  postgres:
    image: postgres:17-alpine
    environment:
      POSTGRES_USER: thrift
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set POSTGRES_PASSWORD in .env}
      POSTGRES_DB: thrift
      POSTGRES_INITDB_ARGS: "--encoding=UTF8 --locale=C"
    volumes:
      - pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U thrift -d thrift"]
      interval: 5s
      timeout: 3s
      retries: 30
    restart: unless-stopped

EOF
    fi
    cat <<EOF
  # Applies pending migrations on every "up"; thriftd starts only when it has succeeded.
  migrate:
    image: ${IMAGE}:${VERSION}
    command: ["migrate"]
    env_file: .env
    restart: "no"
EOF
    if [ "$DB" = "bundled" ]; then
      cat <<'EOF'
    depends_on:
      postgres:
        condition: service_healthy
EOF
    fi
    cat <<EOF

  thriftd:
    image: ${IMAGE}:${VERSION}
    command: ["serve"]
    env_file: .env
    depends_on:
      migrate:
        condition: service_completed_successfully
    ports:
      - "\${BIND_ADDR:-127.0.0.1}:\${BIND_PORT:-8080}:8080"
    restart: unless-stopped
EOF
    if [ "$DB" = "bundled" ]; then
      printf '\nvolumes:\n  pgdata:\n'
    fi
  } > "$dest"
}

install_docker() {
  command -v docker >/dev/null 2>&1 || die "docker not found -- use --mode=systemd instead"
  docker info >/dev/null 2>&1 || die "docker daemon not reachable (try running with sudo, or check the docker service)"
  docker compose version >/dev/null 2>&1 \
    || die "the docker compose plugin is required (package docker-compose-plugin) -- or use --mode=systemd"

  mkdir -p "$INSTALL_DIR"
  choose_db
  log "database: $DB"

  fresh=0
  if [ ! -f "$INSTALL_DIR/.env" ]; then
    write_docker_env "$INSTALL_DIR/.env"
    fresh=1
  else
    log "$INSTALL_DIR/.env already exists -- leaving it untouched"
  fi

  write_compose_file "$INSTALL_DIR/docker-compose.yml"
  ( cd "$INSTALL_DIR" && docker compose pull )

  log ""
  if [ "$fresh" -eq 0 ]; then
    log "${c_bold}thriftd $VERSION is pulled; the old version still runs.${c_reset} To switch to it:"
    log "  1. cd $INSTALL_DIR && docker compose stop thriftd"
    if [ "$DB" = "bundled" ]; then
      log "  2. docker compose exec -T postgres pg_dump -U thrift -Fc thrift > thrift-\$(date +%F).dump"
    else
      log "  2. Back up the database with pg_dump. Migrations cannot be undone."
    fi
    log "  3. docker compose up -d"
    return
  fi
  log "${c_bold}thriftd is installed in $INSTALL_DIR.${c_reset} Before it will start:"
  if [ "$DB" = "external" ]; then
    log "  1. Create a PostgreSQL database and a user that owns it, and set THRIFT_DATABASE_URL in $INSTALL_DIR/.env"
  else
    log "  1. PostgreSQL runs in the stack; its password is already in $INSTALL_DIR/.env"
  fi
  log "  2. Register Thrift with your sign-in provider. The redirect address is"
  log "     <your Thrift address>/auth/callback/ids"
  log "  3. Set THRIFT_PUBLIC_URL and THRIFT_OIDC_* in $INSTALL_DIR/.env"
  log "  4. cd $INSTALL_DIR && docker compose up -d"
  log "  5. Put a reverse proxy with TLS in front of 127.0.0.1:8080"
  log "  6. Sign in first yourself (the first person is the admin) and enter the"
  log "     licence key at <your Thrift address>/licence"
}

# ---- entry point ------------------------------------------------------

main() {
  parse_args "$@"
  check_platform
  resolve_latest
  MODE="$(detect_mode)"
  log "mode: $MODE, version: $VERSION"
  case "$MODE" in
    systemd) install_systemd ;;
    docker) install_docker ;;
  esac
}

if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  main "$@"
fi
