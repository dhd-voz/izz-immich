#!/usr/bin/env bash
# Run before every release; refuses, never repairs.
set -uo pipefail; cd "$(dirname "$0")/.." || exit 1; rc=0
no() { echo "FAIL $1"; rc=1; }
bash -n izz-immich.sh || no "syntax"
shellcheck -S error izz-immich.sh tests/*.sh || no "shellcheck"
grep -nP '\xC2\xA0|\r|\xE2\x80\x8B' izz-immich.sh && no "invisible characters"
v=$(sed -n 's/^VERSION="\(.*\)"$/\1/p' izz-immich.sh)
grep -q "^#  Version : $v$" izz-immich.sh || no "header version is not $v"
for f in README.md README.vi.md CHANGELOG.md TECHNICAL-SPECIFICATION.md TECHNICAL-SPECIFICATION.vi.md; do grep -qF "$v" "$f" || no "$f does not mention $v"; done
sha256sum -c --quiet SHA256SUMS || no "checksums"
for f in izz-immich.sh LICENSE README.md README.vi.md CHANGELOG.md TECHNICAL-SPECIFICATION.md TECHNICAL-SPECIFICATION.vi.md; do grep -q "  $f$" SHA256SUMS || no "SHA256SUMS lacks $f"; done
# The published build must be what these sources give, byte for byte.
if [ -d "release/v$v" ]; then
    b=$(mktemp -d); build/build.sh --out "$b" >/dev/null && diff -r "$b" "release/v$v" || no "release/v$v is not this source; run: build/build.sh --out release/v$v"; rm -rf "$b"
else no "release/v$v is missing"; fi
[ $rc -eq 0 ] && echo "release check OK: v$v"; exit $rc
