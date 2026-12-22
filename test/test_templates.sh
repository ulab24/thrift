#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/../install.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

write_env_template "$work/env"
for want in '^THRIFT_DATABASE_URL=$' '^THRIFT_PUBLIC_URL=https://' '^THRIFT_OIDC_ISSUER=$' '^THRIFT_OIDC_CLIENT_ID=$' \
            '^THRIFT_OIDC_CLIENT_SECRET=$' '^THRIFT_ALLOWED_EMAILS=$' '^THRIFT_LISTEN=127.0.0.1:8080$'; do
  grep -q "$want" "$work/env" || fail "the settings lack $want"
done

write_systemd_unit "$work/unit"
for want in '^ExecStartPre=/usr/local/bin/thriftd migrate$' '^ExecStart=/usr/local/bin/thriftd serve$' \
            '^EnvironmentFile=/etc/thriftd/thriftd.env$' '^User=thriftd$' '^ProtectSystem=strict$'; do
  grep -q "$want" "$work/unit" || fail "the unit lacks $want"
done

echo "test_templates: ok"
