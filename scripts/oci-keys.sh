#!/usr/bin/env bash
# Makes the API key pairs of a project's OCI CI users, for stacks/oci-spaces, on your laptop.
#   Usage: oci-keys.sh PROJECT [--rotate]
#
# Writes ~/.config/platform/oci-keys/<project>-ci.{pem,pub} and <project>-ci-read.{pem,pub} (0600, folder 0700).
# Existing pairs are kept unless --rotate. Then: make plan STACK=oci-spaces, make apply STACK=oci-spaces. The apply
# registers the public keys with OCI and writes the private keys to kv/<project>/platform/oci_ci and oci_read
# (write-only: never in state). After a rotation the old key stays registered until the apply replaces it.
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PROJECT="${1:-}"
[[ -n "$PROJECT" && "$PROJECT" != -* ]] || die "usage: oci-keys.sh PROJECT [--rotate]"
ROTATE=0
[[ "${2:-}" == "--rotate" ]] && ROTATE=1
[[ -f "$PLATFORM_ROOT/projects/$PROJECT.yaml" ]] || die "no projects/$PROJECT.yaml"
grep -q '^oci:' "$PLATFORM_ROOT/projects/$PROJECT.yaml" || die "projects/$PROJECT.yaml declares no oci: space"
need openssl

KEY_DIR="$PLATFORM_CONFIG_DIR/oci-keys"
mkdir -p "$KEY_DIR"
chmod 700 "$KEY_DIR"

for user in "$PROJECT-ci" "$PROJECT-ci-read"; do
  if [[ -s "$KEY_DIR/$user.pem" && -s "$KEY_DIR/$user.pub" ]] && ((!ROTATE)); then
    ok "$user: key pair exists"
    continue
  fi
  # OCI API keys: RSA 2048 in PEM, the public half as SubjectPublicKeyInfo.
  openssl genrsa 2048 2>/dev/null | write_secret_file "$KEY_DIR/$user.pem"
  openssl rsa -in "$KEY_DIR/$user.pem" -pubout 2>/dev/null | write_secret_file "$KEY_DIR/$user.pub"
  [[ -s "$KEY_DIR/$user.pub" ]] || die "openssl could not make the key for $user"
  ok "$user: new key pair in $KEY_DIR"
done
info "next: make plan STACK=oci-spaces (review), then make apply STACK=oci-spaces"
