#!/usr/bin/env bash
# Build the release: ONE bash file that carries its modules and the web files.
#
#   build/build.sh [--root DIR] [--out DIR]      default: this repository, dist/
#
# Result: OUT/izz-immich.sh, OUT/SHA256SUMS and OUT/client/ (the blocks people
# paste, filled in for this very file). The same source always gives
# the same bytes: no dates, no host names, fixed order. Anyone can therefore
# rebuild a release and compare it with the published one.
#
# Web files are embedded as readable text, each with its SHA-256. The tool
# checks that hash when it unpacks them.
set -uo pipefail
export LC_ALL=C
umask 022

die() { echo "build: $*" >&2; exit 1; }

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd) || exit 1
OUT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --root) [ -d "${2:-}" ] || die "--root needs a folder"; ROOT=$(cd "$2" && pwd) || exit 1; shift 2 ;;
        --out)  [ -n "${2:-}" ] || die "--out needs a folder"; OUT="$2"; shift 2 ;;
        *) die "unknown option: $1" ;;
    esac
done
OUT="${OUT:-$ROOT/dist}"
SRC="$ROOT/izz-immich.sh"
[ -f "$SRC" ] || die "missing $SRC"

W=$(mktemp -d) || exit 1
trap 'rm -rf -- "$W"' EXIT

# ---- the script itself -------------------------------------------------------
VERSION=$(sed -n '1,60s/^VERSION="\([0-9]*\.[0-9]*\.[0-9]*\)"$/\1/p' "$SRC")
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "VERSION is not X.Y.Z in the first 60 lines"
grep -q "^#  Version : ${VERSION//./\\.}\$" "$SRC" || die "the header does not say $VERSION"
for m in BEGIN END; do
    [ "$(grep -c "^# @@MODULES-$m@@" "$SRC")" = 1 ] || die "need exactly one @@MODULES-$m@@ line"
done
[ "$(tail -n 1 "$SRC")" = 'main "$@"' ] || die 'the last line must be: main "$@"'

MODULES=()
for f in "$ROOT"/lib/*.sh; do
    [ -f "$f" ] || die "no modules in lib/"
    grep -q '@@MODULES-' "$f" && die "$f contains a build marker"
    [ -z "$(tail -c 1 "$f")" ] || die "$f does not end with a newline"
    bash -n "$f" || die "syntax error in $f"
    MODULES+=("$f")
done

# ---- web files -> staging folder ----------------------------------------------
P="$W/payload"
mkdir -p "$P/web/ui" "$P/units" || die "cannot create the staging folder"
for f in "$ROOT"/web/*.py; do
    [ -f "$f" ] || die "no Python files in web/"
    cp -- "$f" "$P/web/" || die "cannot copy $f"
done
for f in "$ROOT"/web/units/*; do
    [ -f "$f" ] || die "no units in web/units/"
    cp -- "$f" "$P/units/" || die "cannot copy $f"
done
python3 -I "$ROOT/web/ui/build_ui.py" live "$P/web/ui/index.html" > "$W/ui.log" 2>&1 \
    || { cat "$W/ui.log" >&2; die "build_ui.py failed"; }
# The page builder only warns about a missing picture; a release must not.
grep -i 'missing' "$W/ui.log" >&2 && die "the page is incomplete"
# The fonts inside the page are under the OFL, which must travel with them.
[ -f "$ROOT/web/ui/fonts/OFL.txt" ] && { cp -- "$ROOT/web/ui/fonts/OFL.txt" "$P/web/ui/OFL.txt" || die "cannot copy OFL.txt"; }

for f in web/server.py web/helper.py web/collector.py web/job_runner.py web/history.py web/telegram_bot.py web/ui/index.html \
         units/izz-immich-web.socket units/izz-immich-web-taken.service units/izz-immich-web.service units/izz-immich-helper.service \
         units/izz-immich-collector.service units/izz-immich-job@.service units/izz-immich-plan@.service units/izz-immich-telegram.service; do
    [ -s "$P/$f" ] || die "missing $f"
done
# Parsed, not run and not cached: a syntax error or a module that nobody packed
# must stop the release here, not the service on somebody's machine.
python3 -I - "$P/web" <<'PY' || die "the Python files are not complete"
import ast, pathlib, sys
root = pathlib.Path(sys.argv[1])
own = {p.stem for p in root.glob("*.py")}
bad = 0
for p in sorted(root.glob("*.py")):
    try:
        tree = ast.parse(p.read_bytes(), str(p))
    except SyntaxError as e:
        print(f"build: syntax error in web/{p.name}: {e}", file=sys.stderr); bad = 1; continue
    names = set()
    for n in ast.walk(tree):
        if isinstance(n, ast.Import):
            names |= {a.name.split(".")[0] for a in n.names}
        elif isinstance(n, ast.ImportFrom):
            names.add(n.module.split(".")[0] if n.module and not n.level else "." + (n.module or ""))
    for m in sorted(names - own - set(sys.stdlib_module_names)):
        print(f"build: web/{p.name} imports {m}, which is neither in web/ nor in the standard library", file=sys.stderr); bad = 1
sys.exit(bad)
PY

# ---- web files -> one bash function ---------------------------------------------
G="$W/payload.sh"; LIST="$W/list"; BODY="$W/body"
: > "$LIST"; : > "$BODY"
while IFS= read -r f; do
    [[ "$f" =~ ^[A-Za-z0-9_@-][A-Za-z0-9_@./-]*$ && "$f" != *..* ]] || die "unusual file name: $f"
    # A here-document cannot hold a NUL byte and always ends with a newline.
    [ "$(tr -d '\000' < "$P/$f" | wc -c)" = "$(wc -c < "$P/$f")" ] || die "$f is not text"
    [ -z "$(tail -c 1 "$P/$f")" ] || echo >> "$P/$f"
    h=$(sha256sum < "$P/$f") && h="${h%% *}" || die "cannot hash $f"
    mark="IZZ_FILE_${h:0:24}"
    grep -qxF -- "$mark" "$P/$f" && die "$f contains its own end mark"
    printf '%s  %s\n' "$h" "$f" >> "$LIST" || die "disk full?"
    { printf "    '%s') cat <<'%s'\n" "$f" "$mark"; cat -- "$P/$f"; printf '%s\n    ;;\n' "$mark"; } >> "$BODY" || die "disk full?"
done < <(cd "$P" && find . -type f -printf '%P\n' | sort)
id=$(sha256sum < "$LIST") && id="${id:0:12}" || die "cannot hash the list"
{
    echo "# ---- web files, embedded by build/build.sh ------------------------------------"
    echo "WEB_PAYLOAD_ID=\"$id\""
    echo "WEB_PAYLOAD_LIST='$(cat "$LIST")'"
    echo 'web_payload_cat() {'
    echo '    case "$1" in'
    cat "$BODY"
    echo '    *) return 1 ;;'
    echo '    esac'
    echo '}'
} > "$G" || die "disk full?"

# ---- join ----------------------------------------------------------------------
N="$W/izz-immich.sh"
{
    sed '/^# @@MODULES-BEGIN@@/,$d' "$SRC"
    echo "# @@MODULES-BEGIN@@  (joined by build/build.sh; edit lib/*.sh, not this file)"
    for f in "${MODULES[@]}"; do echo "# ---- lib/${f##*/} ----"; cat -- "$f"; done
    cat "$G"
    echo "# @@MODULES-END@@"
    sed '1,/^# @@MODULES-END@@/d' "$SRC"
} > "$N" || die "disk full?"
chmod 755 "$N"

# ---- the result must work, not only exist -----------------------------------------
bash -n "$N" || die "the joined file has a syntax error"
[ "$(tail -n 1 "$N")" = 'main "$@"' ] || die "the joined file lost its last line"
[ "$(bash "$N" --version)" = "$VERSION" ] || die "the joined file does not report $VERSION"
bash "$N" web self-check > "$W/self.log" 2>&1 || { cat "$W/self.log" >&2; die "the embedded files are damaged"; }

# ---- connect blocks ----------------------------------------------------------------
# Filled in for the file built above, and for nothing else: they install the tool
# on a server only when its SHA-256 is this one. Done before OUT is touched, so a
# failure leaves the previous build whole.
SHA=$(sha256sum < "$N") && SHA="${SHA%% *}" && [[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || die "cannot hash the result"
REPO=$(sed -n '1,60s/^REPO_URL="\(https:\/\/github\.com\/[A-Za-z0-9._\/-]*\)"$/\1/p' "$SRC")
[ -n "$REPO" ] || die "no REPO_URL in the first 60 lines"
URL="https://raw.githubusercontent.com/${REPO#https://github.com/}/main/release/v$VERSION/izz-immich.sh"
mkdir "$W/client" || die "cannot create the client folder"
for f in connect.ps1 connect.sh; do [ -s "$ROOT/client/$f" ] || die "missing client/$f"; done
for f in "$ROOT"/client/*.ps1 "$ROOT"/client/*.sh; do
    c="$W/client/${f##*/}"
    sed -e "s|@@VERSION@@|$VERSION|g" -e "s|@@SHA256@@|$SHA|g" -e "s|@@URL@@|$URL|g" "$f" > "$c" || die "cannot fill in ${f##*/}"
    grep -n '@@' "$c" >&2 && die "client/${f##*/} still has a field to fill in"
    case "$f" in
        # Without the mark Windows PowerShell 5.1 reads the Vietnamese text as garbage.
        *.ps1) [ "$(head -c 3 "$c" | od -An -tx1 | tr -d ' \n')" = efbbbf ] || die "client/${f##*/} has no UTF-8 byte order mark" ;;
        *) bash -n "$c" || die "client/${f##*/} has a syntax error" ;;
    esac
done
for f in connect.ps1 connect.sh; do
    for x in "'$VERSION'" "'$SHA'" "'$URL'"; do grep -qF -- "$x" "$W/client/$f" || die "client/$f lacks $x"; done
done

mkdir -p "$OUT" || die "cannot create $OUT"
install -m 755 "$N" "$OUT/izz-immich.sh.new" && mv -f "$OUT/izz-immich.sh.new" "$OUT/izz-immich.sh" || die "cannot write to $OUT"
# A signature of an earlier build is worthless now and must not be published.
rm -f -- "$OUT/izz-immich.sh.sig"
(cd "$OUT" && sha256sum izz-immich.sh > SHA256SUMS && sha256sum -c --quiet SHA256SUMS) || die "SHA256SUMS is wrong"
rm -rf -- "${OUT:?}/client" && cp -r -- "$W/client" "$OUT/client" && diff -r "$W/client" "$OUT/client" >&2 || die "cannot write $OUT/client"
echo "built $OUT/izz-immich.sh  v$VERSION  web $id  $(wc -c < "$OUT/izz-immich.sh") bytes"
echo "SHA-256 $(cut -d' ' -f1 "$OUT/SHA256SUMS")"
[ "$(cut -d' ' -f1 "$OUT/SHA256SUMS")" = "$SHA" ] || die "the connect blocks belong to another file"
