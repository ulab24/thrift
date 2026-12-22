#!/usr/bin/env bash
# install_deb against a local fake release: the verified file goes to apt-get, and a tampered one does not.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/../install.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
rel="$work/releasedir/releases/download/v1.2.3"
mkdir -p "$rel"
echo "fake deb" > "$rel/thriftd-linux-amd64.deb"
( cd "$rel" && sha256sum thriftd-linux-amd64.deb > checksums.txt )
touch "$rel/checksums.txt.asc"
BASE_URL="file://$work/releasedir"
VERSION="v1.2.3"

# Without gpg: signatures are the subject of test_verify_checksums.
fakebin="$work/fakebin"; mkdir -p "$fakebin"
calls="$work/calls.log"; : > "$calls"
for c in /usr/bin/* /bin/*; do
  n="$(basename "$c")"
  case "$n" in gpg*|apt-get) continue ;; esac
  [ -e "$fakebin/$n" ] || ln -s "$c" "$fakebin/$n" 2>/dev/null || true
done
printf '#!/usr/bin/env bash\necho "apt-get $*" >> "%s"\n' "$calls" > "$fakebin/apt-get"
chmod +x "$fakebin/apt-get"
PATH="$fakebin"

install_deb >/dev/null 2>&1
grep -q '^apt-get install -y --no-install-recommends /.*/thriftd-linux-amd64.deb$' "$calls" \
  || { echo "FAIL: not installed through apt-get with a local path"; cat "$calls"; exit 1; }

: > "$calls"
echo "tampered" >> "$rel/thriftd-linux-amd64.deb"
if ( install_deb ) >/dev/null 2>&1; then echo "FAIL: a tampered .deb was accepted"; exit 1; fi
[ ! -s "$calls" ] || { echo "FAIL: a tampered .deb reached apt-get"; cat "$calls"; exit 1; }

echo "test_deb_mode: ok"
