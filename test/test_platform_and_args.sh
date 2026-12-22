#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/../install.sh"

check_platform  # this test runner is Linux/amd64; must not exit.

out="$(usage)"
[[ "$out" == *"Usage: install.sh"* ]] || { echo "FAIL: usage() missing expected text"; exit 1; }

MODE=""
parse_args --mode=docker --version=v1.2.3 --dir=/tmp/x --db=external
[ "$MODE" = "docker" ] || { echo "FAIL: --mode not parsed"; exit 1; }
[ "$VERSION" = "v1.2.3" ] || { echo "FAIL: --version not parsed"; exit 1; }
[ "$INSTALL_DIR" = "/tmp/x" ] || { echo "FAIL: --dir not parsed"; exit 1; }
[ "$DB" = "external" ] || { echo "FAIL: --db not parsed"; exit 1; }

( parse_args --version=v1.2.3-rc.1 ) || { echo "FAIL: prerelease version rejected"; exit 1; }

# Each of these must be refused before anything is downloaded. A --version
# with a slash or dots would otherwise walk the release download URL.
for bad in --mode=bogus --db=sqlite --version=1.2.3 --version=v1.2 \
           '--version=v1.2.3/../../x' --dir= --nope; do
  if ( MODE=""; DB=""; parse_args "$bad" ) 2>/dev/null; then
    echo "FAIL: $bad was accepted"
    exit 1
  fi
done

echo "test_platform_and_args: ok"
