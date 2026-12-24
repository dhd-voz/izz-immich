# shellcheck shell=bash
# build/build.sh fills the connect blocks (client/connect.*) of the release.
echo "== release: connect blocks"
R70="$HERE/.."
fresh; S70="$TT/src"; mkdir -p "$S70"
cp -rL "$R70/izz-immich.sh" "$R70/lib" "$R70/web" "$R70/client" "$S70/"
b70() { "$R70/build/build.sh" --root "$S70" --out "$TT/out" 2>&1; echo "rc=$?"; }
o=$(b70); has "the release builds" "rc=0" "$o"
v=$(sed -n '1,60s/^VERSION="\(.*\)"$/\1/p' "$S70/izz-immich.sh"); sum=$(sha256sum "$TT/out/izz-immich.sh" | cut -d' ' -f1)
for f in connect.sh connect.ps1; do
    c=$(cat "$TT/out/client/$f" 2>&1); has "$f: version" "'$v'" "$c"; has "$f: SHA-256 of the built file" "'$sum'" "$c"
    has "$f: address of exactly this release" "'https://raw.githubusercontent.com/dhd-voz/izz-immich/main/release/v$v/izz-immich.sh'" "$c"; hasnt "$f: nothing left to fill in" "@@" "$c"
done
for f in connect copy-photos disable-password; do
    [ "$(head -c 3 "$TT/out/client/$f.ps1" | od -An -tx1 | tr -d ' \n')" = efbbbf ] && ok "$f.ps1 keeps its BOM" || bad "$f.ps1 lost its BOM"
    [ -s "$TT/out/client/$f.sh" ] && ok "$f.sh is there" || bad "$f.sh is missing"
done
bash -n "$TT/out/client/connect.sh" && ok "connect.sh is valid" || bad "connect.sh has a syntax error"
cmp -s "$S70/client/connect.sh" "$R70/client/connect.sh" && ok "the templates are not changed" || bad "a template was changed"
echo "# @@NEW_FIELD@@" >> "$S70/client/copy-photos.sh"; o=$(b70); has "an unknown field stops the build" "rc=1" "$o"; has "and is named" "copy-photos.sh" "$o"
grep -qF "$(sha256sum "$TT/out/izz-immich.sh" | cut -d' ' -f1)" "$TT/out/client/connect.sh" && ok "the previous build stays whole" || bad "a failed build left a mixture"
sed -i '$d' "$S70/client/copy-photos.sh"; printf '%s\n' "$(tail -c +4 "$S70/client/connect.ps1")" > "$S70/client/connect.ps1"; o=$(b70); has "a .ps1 without BOM stops the build" "rc=1" "$o"
rm "$S70/client/connect.ps1"; o=$(b70); has "a missing connect block stops the build" "rc=1" "$o"
