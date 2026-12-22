#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/../install.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

fakebin="$work/fakebin"; mkdir -p "$fakebin"
calls="$work/docker-calls.log"
printf '#!/usr/bin/env bash\necho "$*" >> "%s"\n' "$calls" > "$fakebin/docker"
chmod +x "$fakebin/docker"
PATH="$fakebin:$PATH"
IMAGE="ghcr.io/ulab24/thrift"
VERSION="v1.2.3"

# -- the database in the stack -------------------------------------------------
INSTALL_DIR="$work/bundled"; DB="bundled"
install_docker </dev/null >/dev/null
env="$INSTALL_DIR/.env"; compose="$INSTALL_DIR/docker-compose.yml"
[ "$(stat -c %a "$env")" = "600" ] || fail ".env is not mode 0600"
pw="$(sed -n 's/^POSTGRES_PASSWORD=//p' "$env")"
[[ "$pw" =~ ^[0-9a-f]{48}$ ]] || fail "POSTGRES_PASSWORD is not 48 hex digits"
grep -qx "THRIFT_DATABASE_URL=postgres://thrift:$pw@postgres:5432/thrift?sslmode=disable" "$env" \
  || fail "THRIFT_DATABASE_URL does not use the generated password"
grep -qx 'THRIFT_LISTEN=:8080' "$env" || fail "thriftd would not listen inside the container"
# Checking the settings must not start the migration first.
grep -q 'run --rm --no-deps thriftd config-check' "$env" || fail "the way to check the settings would migrate the database"
if grep -q 'systemd\|/etc/thriftd' "$env"; then fail ".env speaks of the systemd service"; fi
[ "$(grep -c 'image: ghcr.io/ulab24/thrift:v1.2.3' "$compose")" = "2" ] || fail "wrong image"
grep -q 'condition: service_healthy' "$compose" || fail "migrate does not wait for postgres"
grep -q 'condition: service_completed_successfully' "$compose" || fail "thriftd does not wait for migrate"
grep -qF '"${BIND_ADDR:-127.0.0.1}:${BIND_PORT:-8080}:8080"' "$compose" || fail "wrong port mapping"
grep -qx 'compose pull' "$calls" || fail "docker compose pull was not called"
if grep -q 'compose up' "$calls"; then fail "the installer started the service"; fi

# Running it again, an upgrade, keeps .env and moves the compose file to the new version. It must not switch the
# running server: the backup comes first.
VERSION="v1.3.0"; DB=""
out="$(install_docker </dev/null)"
[ "$(sed -n 's/^POSTGRES_PASSWORD=//p' "$env")" = "$pw" ] || fail "an upgrade replaced the password"
grep -q 'image: ghcr.io/ulab24/thrift:v1.3.0' "$compose" || fail "an upgrade did not move to the new version"
grep -q '^  postgres:$' "$compose" || fail "an upgrade dropped the database from the stack"
[[ "$out" == *"pg_dump"* ]] || fail "an upgrade does not speak of a backup"
if grep -q 'compose up' "$calls"; then fail "an upgrade started the new version"; fi

# -- your own database ---------------------------------------------------------
INSTALL_DIR="$work/external"; DB="external"; VERSION="v1.2.3"
install_docker </dev/null >/dev/null
grep -q '^THRIFT_DATABASE_URL=$' "$INSTALL_DIR/.env" || fail "THRIFT_DATABASE_URL should be blank"
if grep -q 'POSTGRES_PASSWORD' "$INSTALL_DIR/.env"; then fail ".env has POSTGRES_PASSWORD"; fi
DB=""; install_docker </dev/null >/dev/null
if grep -q 'postgres:\|^volumes:' "$INSTALL_DIR/docker-compose.yml"; then fail "an upgrade added a database"; fi

# -- without the compose plugin nothing is written -----------------------------
printf '#!/usr/bin/env bash\n[ "$1" = "compose" ] && exit 1\nexit 0\n' > "$fakebin/docker"
if ( INSTALL_DIR="$work/nocompose"; install_docker ) 2>/dev/null; then fail "installed without the compose plugin"; fi
[ ! -e "$work/nocompose" ] || fail "files were written without the compose plugin"

echo "test_docker_mode: ok"
