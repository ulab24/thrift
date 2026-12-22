#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/../install.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

gnupghome="$work/gnupghome"
mkdir -m 700 "$gnupghome"
GNUPGHOME="$gnupghome" gpg --batch --quick-generate-key --passphrase '' \
  'installer-test <test@example.invalid>' default default 2>/dev/null

echo "fake binary" > "$work/thriftd-linux-amd64"
( cd "$work" && sha256sum thriftd-linux-amd64 > checksums.txt )
GNUPGHOME="$gnupghome" gpg --batch --yes --detach-sign --armor \
  -o "$work/checksums.txt.asc" "$work/checksums.txt" 2>/dev/null
GNUPGHOME="$gnupghome" gpg --batch --armor --export > "$work/pubkey.asc"

mkdir -p "$work/releasedir/releases/latest/download"
cp "$work/checksums.txt" "$work/checksums.txt.asc" "$work/releasedir/releases/latest/download/"

BASE_URL="file://$work/releasedir"
PUBKEY_URL="file://$work/pubkey.asc"

dest="$work/dest"
mkdir -p "$dest"
cp "$work/thriftd-linux-amd64" "$dest/"

fakehome="$work/home"; mkdir -p "$fakehome"
HOME="$fakehome" verify_checksums "$dest" "thriftd-linux-amd64"
echo "verify_checksums (valid): ok"
# Verification must never create or use the invoker's own keyring.
[ ! -e "$fakehome/.gnupg" ] || { echo "FAIL: verify_checksums touched ~/.gnupg"; exit 1; }
echo "verify_checksums (invoker keyring untouched): ok"

echo "tampered" >> "$dest/thriftd-linux-amd64"
if ( verify_checksums "$dest" "thriftd-linux-amd64" ) 2>/dev/null; then
  echo "FAIL: tampered binary should fail checksum verification"
  exit 1
fi
echo "verify_checksums (tampered, rejected): ok"

# Test case: GPG signature verification fails
# Create a second key and sign the checksums with it (different from pubkey.asc)
gnupghome2="$work/gnupghome2"
mkdir -m 700 "$gnupghome2"
GNUPGHOME="$gnupghome2" gpg --batch --quick-generate-key --passphrase '' \
  'different-signer <other@example.invalid>' default default 2>/dev/null
GNUPGHOME="$gnupghome2" gpg --batch --yes --detach-sign --armor \
  -o "$work/bad_checksums.txt.asc" "$work/checksums.txt" 2>/dev/null

# Update the release directory with the bad signature
cp "$work/bad_checksums.txt.asc" "$work/releasedir/releases/latest/download/checksums.txt.asc"

dest_bad_sig="$work/dest-bad-sig"
mkdir -p "$dest_bad_sig"
cp "$work/thriftd-linux-amd64" "$dest_bad_sig/"

# This should fail because the signature was made with a different key
if ( verify_checksums "$dest_bad_sig" "thriftd-linux-amd64" ) 2>/dev/null; then
  echo "FAIL: bad signature should fail verification"
  exit 1
fi
echo "verify_checksums (bad signature, rejected): ok"

# Restore the good signature for further tests
cp "$work/checksums.txt.asc" "$work/releasedir/releases/latest/download/checksums.txt.asc"

# Test case: GPG is not available (verify checksum-only fallback)
# Create a fake-bin directory with all tools from /usr/bin except gpg
fake_bin="$work/fake-bin"
mkdir -p "$fake_bin"
# Copy all /usr/bin commands except gpg and gpg-related commands
for cmd in /usr/bin/*; do
  basename_cmd="$(basename "$cmd")"
  if [ "$basename_cmd" != "gpg" ] && [ "$basename_cmd" != "gpg-agent" ] && [ "$basename_cmd" != "gpg-connect-agent" ] && ! [[ "$basename_cmd" =~ ^gpg2 ]]; then
    ln -s "$cmd" "$fake_bin/$basename_cmd" 2>/dev/null || true
  fi
done

(
  export PATH="$fake_bin"
  export THRIFT_INSTALL_BASE_URL="file://$work/releasedir"
  export THRIFT_INSTALL_PUBKEY_URL="file://$work/pubkey.asc"

  # Source install.sh in this environment where gpg is not in PATH
  source "$here/../install.sh"

  dest_no_gpg="$work/dest-no-gpg"
  mkdir -p "$dest_no_gpg"
  cp "$work/thriftd-linux-amd64" "$dest_no_gpg/"

  # This should trigger the "gpg not found" path and still succeed with valid checksums
  output=$(verify_checksums "$dest_no_gpg" "thriftd-linux-amd64" 2>&1)
  if ! echo "$output" | grep -q "not found -- skipping signature verification"; then
    echo "FAIL: should warn that gpg is not found"
    echo "$output"
    exit 1
  fi
)
echo "verify_checksums (gpg absent, fallback): ok"

# Test case: GPG is available but pubkey fetch fails (nonexistent PUBKEY_URL)
# This tests the security fix: when gpg is present but we can't get the pubkey,
# we must die(), not warn and fallback. This prevents attackers from blocking
# just the pubkey URL to downgrade to unverified checksums.
dest_no_pubkey="$work/dest-no-pubkey"
mkdir -p "$dest_no_pubkey"
cp "$work/thriftd-linux-amd64" "$dest_no_pubkey/"

# Verify it actually exits non-zero with the right error
if ( PUBKEY_URL="file://$work/nonexistent/pubkey.asc" \
     BASE_URL="file://$work/releasedir" \
     verify_checksums "$dest_no_pubkey" "thriftd-linux-amd64" ) 2>/dev/null; then
  echo "FAIL: verify_checksums should exit non-zero when pubkey-fetch fails with gpg present"
  exit 1
fi
echo "verify_checksums (pubkey-fetch-fails, gpg present, rejected): ok"

echo "test_verify_checksums: ok"
