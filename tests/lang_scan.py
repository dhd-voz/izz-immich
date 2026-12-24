"""Text that a reader of English would see in Vietnamese.

    lang_scan.py FILE...    one line per finding, exit 1 when there is any

The rule of the sources: Vietnamese is written first and the English text comes
right after it (t 'vi' 'en', "vi" "en", T("vi", "en"), "vi" if vi else "en"). So
every literal with Vietnamese letters must be followed by one without. Shell,
Python inside shell, and PowerShell are close enough for one small reader.
"""
import re
import sys

VI = re.compile("[àáảãạăằắẳẵặâầấẩẫậèéẻẽẹêềếểễệìíỉĩịòóỏõọôồốổỗộơờớởỡợùúủũụưừứửữựỳýỷỹỵđ]", re.I)
ALLOWED = ("Tiếng Việt", "Đổi ngôn ngữ / Change language", "Chọn ngôn ngữ / Choose language",
           "chưa từng có ảnh")      # an answer the tool accepts, not a text it shows
# Between a Vietnamese text and its English twin.
GAP = re.compile(r"""(?:\s|\\\n|,|\)|\(|\bif\b[^"']{0,40}\belse\b|\bf(?=["']))*["']""")
# x_vi="..."; x_en="..."  (also +=, and with something short in between)
NAMED = re.compile(r"(\w*?)(vi|VI)\+?=$")


def literals(s, shell):
    """(start, end, text) of quoted strings; end is past the closing quote. $( ) inside "" is part of the text."""
    out, i, n = [], 0, len(s)

    def dq(i):
        i += 1
        while i < n and s[i] != '"':
            if s[i] == ("\\" if shell else "`"):
                i += 2
            elif shell and s.startswith("$(", i):
                i = sub(i + 2)
            else:
                i += 1
        return i + 1

    def sub(i):
        depth = 1
        while i < n and depth:
            c = s[i]
            if c == "\\":
                i += 2
            elif c == "'":
                i = s.find("'", i + 1) + 1 or n
            elif c == '"':
                i = dq(i)
            else:
                depth += (c == "(") - (c == ")")
                i += 1
        return i

    while i < n:
        c = s[i]
        if c == "\\" and shell:
            i += 2
        elif c == "#" and (i == 0 or s[i - 1] in " \t\n;"):
            i = s.find("\n", i) if "\n" in s[i:] else n
        elif c == "'":
            j = s.find("'", i + 1) + 1 or n
            out.append((i, j, s[i + 1:j - 1])); i = j
        elif c == '"':
            j = dq(i)
            out.append((i, j, s[i + 1:j - 1])); i = j
        else:
            i += 1
    return out


def paired(s, lits, k):
    """A run of Vietnamese texts ("a" if x else "b") must be followed by as many English ones."""
    lo = hi = k
    joined = lambda i: 0 <= i and i + 1 < len(lits) and GAP.fullmatch(s, lits[i][1], lits[i + 1][0] + 1)
    vi = lambda i: bool(VI.search(lits[i][2]))
    while joined(lo - 1) and vi(lo - 1):
        lo -= 1
    while joined(hi) and vi(hi + 1):
        hi += 1
    need, i = hi - lo + 1, hi
    while need and joined(i) and not vi(i + 1):
        need, i = need - 1, i + 1
    if not need:
        return True
    name = NAMED.search(s[max(0, lits[k][0] - 40):lits[k][0]])
    if not name:
        return False
    twin = re.compile(re.escape(name[1]) + ("en" if name[2] == "vi" else "EN") + r"""\+?=["']""")
    return any(twin.search(s[max(0, l[0] - 40):l[0] + 1]) and not VI.search(l[2]) for l in lits[k + 1:k + 5])


def clean(text):
    for w in ALLOWED:
        text = text.replace(w, "")
    return text


def split(text, shell):
    """A double-quoted text without its $( ), and the insides of those."""
    outer, subs, i = "", [], 0
    while (j := text.find("$(", i)) >= 0:
        depth, k = 1, j + 2
        lits = {a: b for a, b, _ in literals(text[k:], shell)}
        while k < len(text) and depth:
            if k - j - 2 in lits:
                k = j + 2 + lits[k - j - 2]
                continue
            depth += (text[k] == "(") - (text[k] == ")")
            k += 1
        outer += text[i:j]
        subs.append(text[j + 2:k - 1])
        i = k
    return outer + text[i:], subs


def findings(s, shell):
    lits, bad, covered = literals(s, shell), [], []
    for k, (a, b, text) in enumerate(lits):
        covered.append((a, b))
        if not VI.search(clean(text)):
            continue
        if paired(s, lits, k):
            continue
        # "$(t 'vi' 'en') more": the text around the pieces, then each piece by itself.
        outer, subs = split(text, shell)
        if subs and not VI.search(clean(outer)) and not any(findings(x, shell) for x in subs):
            continue
        bad.append((s.count("\n", 0, a) + 1, " ".join(text.split())[:110]))
    # Bare text outside quotes: here-documents, unquoted words.
    out, pos = [], 0
    for a, b in covered:
        out.append(s[pos:a]); out.append(re.sub(r"[^\n]", " ", s[a:b])); pos = b
    out.append(s[pos:])
    for no, line in enumerate("".join(out).split("\n"), 1):
        line = re.sub(r"(^|\s)#.*", "", line)
        if VI.search(clean(line)):
            bad.append((no, line.strip()[:110]))
    return sorted(bad)


def scan(path):
    with open(path, encoding="utf-8-sig") as f:
        s = f.read()
    if not path.endswith(".ps1"):
        return findings(s, True)
    # A here-string holds the script for the server, which is bash.
    out = []
    keep = lambda m: "\n" * m[0].count("\n")
    for m in re.finditer(r"(?<== )@'\n(.*?)\n'@", s, re.S):
        out += [(no + s.count("\n", 0, m.start(1)), text) for no, text in findings(m[1], True)]
    return sorted(out + findings(re.sub(r"(?<== )@'\n(.*?)\n'@", keep, s, flags=re.S), False))


if __name__ == "__main__":
    found = [(p, *x) for p in sys.argv[1:] for x in scan(p)]
    for p, no, text in found:
        print(f"{p}:{no}: {text}")
    sys.exit(bool(found))
