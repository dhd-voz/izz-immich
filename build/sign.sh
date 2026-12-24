#!/usr/bin/env bash
# Sign a release on the owner's OFFLINE machine. See docs/SIGNING.md.
#   build/sign.sh <private key> [folder with izz-immich.sh, default dist/]
# Writes izz-immich.sh.sig, then checks it with the public keys that are INSIDE
# the release: a signature users cannot verify must not leave this machine.
set -uo pipefail
die() { echo "sign: $*" >&2; exit 1; }
[ $# -ge 1 ] || die "usage: build/sign.sh <private key> [folder]"
[ -z "${CI:-}${GITHUB_ACTIONS:-}" ] || die "never sign on a build server: the key must stay offline"
KEY="$1"; DIR="${2:-$(cd "$(dirname "$0")/.." && pwd)/dist}"
F="$DIR/izz-immich.sh"; S="$F.sig"
ID="release@izz-immich"; NS="izz-immich-release"
[ -f "$KEY" ] || die "no such key: $KEY"
[ -f "$F" ] || die "no such file: $F (run build/build.sh first)"
(cd "$DIR" && sha256sum -c --quiet SHA256SUMS) || die "SHA256SUMS does not match; build again"

W=$(mktemp -d) || exit 1; trap 'rm -rf -- "${W:?}"' EXIT
sed -n '/^SU_PUBLIC_KEYS="/,/"$/p' "$F" | sed 's/^SU_PUBLIC_KEYS="//; s/"$//' \
    | grep -E '^(ssh-ed25519|sk-ssh-ed25519@openssh\.com) ' | sed "s/^/$ID namespaces=\"$NS\" /" > "$W/signers"
[ -s "$W/signers" ] || die "this release contains no public key; fill SU_PUBLIC_KEYS in lib/60-selfupdate.sh and build again"

ssh-keygen -Y sign -f "$KEY" -n "$NS" < "$F" > "$W/sig" || die "signing failed"
ssh-keygen -Y verify -f "$W/signers" -I "$ID" -n "$NS" -s "$W/sig" < "$F" \
    || die "the key does not belong to the public keys in this release; nothing written"
install -m 644 "$W/sig" "$S" && cmp -s "$W/sig" "$S" || die "cannot write $S"
echo "signed: $S"
sha256sum "$F"
