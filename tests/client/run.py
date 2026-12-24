"""End-to-end test of client/ against fake_sshd.py.

run.py <powershell|pwsh|bash|zsh> [--default-dir] [--paste]
  --default-dir  use the real ~/.ssh (throw-away CI runners only)
  --paste        PowerShell: evaluate the block as text, not as a script file
"""
import hashlib
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import traceback
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
CLIENT = os.path.join(HERE, "..", "..", "client")
SHELL = sys.argv[1]
DEFAULT_DIR = "--default-dir" in sys.argv
PASTE = "--paste" in sys.argv
PS = SHELL in ("powershell", "pwsh")
WIN = os.name == "nt"
PORT, PANEL, PHOTO = 22219, 18686, 12283
PAGE = f"http://127.0.0.1:{PANEL}/"
T = tempfile.mkdtemp(prefix="izzci")
ST = os.path.join(T, "server")
failures = []
server = None
# A redirected Windows console defaults to cp1252, which cannot print Vietnamese.
sys.stdout.reconfigure(encoding="utf-8", errors="replace")


def annotate(kind, text):
    """One GitHub annotation: readable without access to the raw job log."""
    text = text[-3800:].replace("%", "%25").replace("\r", "").replace("\n", "%0A")
    print(f"::{kind} title={SHELL} default_dir={DEFAULT_DIR} paste={PASTE}::{text}", flush=True)


def crashed(kind, value, tb):
    log = read(os.path.join(ST, "server.log"))[-1200:]
    annotate("error", "".join(traceback.format_exception(kind, value, tb))[-2400:] + "--- server\n" + log)


sys.excepthook = crashed


def read(path):
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", "replace")
    except FileNotFoundError:
        return ""


def write(path, text, mode=0o644, bom=False):
    with open(path, "w", encoding="utf-8-sig" if bom else "utf-8", newline="\n") as f:
        f.write(text)
    os.chmod(path, mode)


def check(name, good, detail=""):
    print(("  ok   " if good else "  FAIL ") + name, flush=True)
    if not good:
        failures.append(name + " | " + (detail if detail.startswith("rc=") else detail[-400:]))


def posix(path):
    return path.replace("\\", "/")


def setup():
    for d in ("home", "bin", "fake", "root/etc/ssh/sshd_config.d", "root/etc/systemd/system",
              "root/usr/local/sbin"):
        os.makedirs(os.path.join(ST, d), exist_ok=True)
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", os.path.join(ST, "hostkey")], check=True)
    write(os.path.join(ST, "release"),
          '#!/bin/sh\nVERSION="4.0.0"\n[ "$1 $2" = "web install" ] || exit 0\necho WEB-INSTALL\n'
          f': > "{posix(ST)}/panel.up"\n', 0o755)
    fake = os.path.join(ST, "fake")
    write(os.path.join(fake, "sudo"),
          '#!/bin/sh\nif [ "$1" = install ]; then shift 7; exec install -m 755 "$@"; fi\nexec "$@"\n', 0o755)
    write(os.path.join(fake, "systemctl"), f'#!/bin/sh\necho "$*" >> "{posix(ST)}/systemctl.log"\n', 0o755)
    write(os.path.join(fake, "sshd"),
          f'#!/bin/sh\n[ "$1" = -T ] || exit 0\ncase "$3" in user=tam,*) if [ -f "{posix(ST)}/match" ]; then echo "passwordauthentication yes"; exit 0; fi ;; esac\nif [ -f "{posix(ST)}/root/etc/ssh/sshd_config.d/10-izz-immich.conf" ]; '
          'then v=no; else v=yes; fi\necho "passwordauthentication $v"\necho "kbdinteractiveauthentication $v"\n', 0o755)
    write(os.path.join(fake, "getent"), '#!/bin/sh\necho "root:x:0:0::/root:/bin/bash"\necho "tam:x:1001:1001::/home/tam:/bin/bash"\necho "svc:x:99:99::/:/usr/sbin/nologin"\n', 0o755)
    write(os.path.join(ST, "root", "etc", "ssh", "sshd_config"), "Include /etc/ssh/sshd_config.d/*.conf\n")
    if not WIN and not shutil.which("sha256sum"):
        write(os.path.join(fake, "sha256sum"), '#!/bin/sh\nexec shasum -a 256 "$@"\n', 0o755)
    if WIN:
        write(os.path.join(T, "browser.cmd"), f'@echo %1>>"{T}\\browser.log"\r\n')
    else:
        write(os.path.join(T, "browser"), f'#!/bin/sh\necho "$1" >> "{T}/browser.log"\n', 0o755)


def start_server():
    global server
    out = open(os.path.join(ST, "server.log"), "ab")
    server = subprocess.Popen([sys.executable, os.path.join(HERE, "fake_sshd.py"), ST, str(PORT)],
                              stdout=out, stderr=out, start_new_session=True)
    for _ in range(60):
        time.sleep(0.5)
        if "listening" in read(os.path.join(ST, "server.log")):
            return
    raise RuntimeError("fake server did not start:\n" + read(os.path.join(ST, "server.log")))


def kill(proc):
    if proc.poll() is not None:
        return
    if WIN:
        subprocess.run(["taskkill", "/F", "/T", "/PID", str(proc.pid)], capture_output=True)
    else:
        os.killpg(proc.pid, signal.SIGINT)
        try:
            proc.wait(5)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
    proc.wait(10)


def build(name, sha):
    ext = "ps1" if PS else "sh"
    with open(os.path.join(CLIENT, f"{name}.{ext}"), encoding="utf-8-sig") as f:
        text = f.read().replace("\r", "")
    url = "file:///" + posix(os.path.join(ST, "release")).lstrip("/")
    text = text.replace("@@VERSION@@", "4.0.0").replace("@@SHA256@@", sha).replace("@@URL@@", url)
    out = os.path.join(T, f"{name}.{ext}")
    write(out, text, bom=PS)
    return out


def client(script, answers, log):
    """Starts a client script, feeding the answers; output goes to <log>."""
    if PS:
        head = [shutil.which(SHELL, path=ENV["PATH"]), "-NoProfile", "-ExecutionPolicy", "Bypass"]
        argv = head + (["-Command", f"iex (Get-Content -Raw -Encoding UTF8 -LiteralPath '{script}')"]
                       if PASTE else ["-File", script])
    else:
        argv = ["/bin/zsh" if SHELL == "zsh" else "/bin/bash", script]
    out = open(log, "wb")
    proc = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=out, stderr=out, env=ENV,
                            start_new_session=True)
    proc.stdin.write("".join(a + "\n" for a in answers).encode())
    proc.stdin.close()
    return proc


def run(script, answers, label, timeout=90):
    log = os.path.join(T, label + ".log")
    proc = client(script, answers, log)
    try:
        rc = proc.wait(timeout)
    except subprocess.TimeoutExpired:
        kill(proc)
        rc = "timeout"
    text = read(log)
    print(f"--- {label}: rc={rc}\n{text}", flush=True)
    return rc, text


def flat(text):   # both PowerShells wrap error text; 7 also colours it and prefixes "|"
    text = re.sub(r"\x1b\[[0-9;]*m", "", text).replace("\r", "")
    return re.sub(r"\n\s*\| ", " ", text).replace("\n", "")


def wait_for(log, marker, timeout=75):
    for _ in range(timeout * 2):
        if marker in flat(read(log)):
            return True
        time.sleep(0.5)
    return False


def page_ok():
    try:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        return opener.open(PAGE, timeout=3).read() == b"izz-panel"
    except OSError:
        return False


setup()
ENV = dict(os.environ, IZZ_LANG="en", IZZ_SSH_PORT=str(PORT), IZZ_LOCAL_PANEL=str(PANEL), IZZ_LOCAL_PHOTO=str(PHOTO),
           IZZ_BROWSER=os.path.join(T, "browser.cmd" if WIN else "browser"))
if WIN:   # test the OpenSSH that ships with Windows, not the one from Git
    ENV["PATH"] = r"C:\Windows\System32\OpenSSH;" + ENV["PATH"]
    ENV.pop("PSMODULEPATH", None)   # upper case here; pwsh's value breaks Windows PowerShell 5.1
else:
    ENV["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"   # macOS: the system bash 3.2, not Homebrew's
if DEFAULT_DIR:
    sshdir = os.path.join(os.path.expanduser("~"), ".ssh")
    ENV.pop("IZZ_SSH_DIR", None)
else:
    sshdir = os.path.join(T, "khoá của tôi")   # spaces and Vietnamese in the path
    ENV["IZZ_SSH_DIR"] = sshdir
    if not WIN:
        ENV["HOME"] = os.path.join(T, "clienthome")
        os.makedirs(ENV["HOME"])
os.makedirs(sshdir, mode=0o700, exist_ok=True)
for name in ("izz-immich.conf", "izz-immich.known_hosts", "izz_immich_ed25519", "izz_immich_ed25519.pub"):
    if os.path.exists(os.path.join(sshdir, name)):
        os.remove(os.path.join(sshdir, name))
subprocess.run([shutil.which("ssh-keygen", path=ENV["PATH"]), "-q", "-t", "ed25519", "-N", "", "-C", "izz-immich",
                "-f", os.path.join(sshdir, "izz_immich_ed25519")], check=True)
user_config = os.path.join(sshdir, "config")
if not os.path.exists(user_config):
    write(user_config, "# the user's own file\n", 0o600)
before = read(user_config)

sha = hashlib.sha256(open(os.path.join(ST, "release"), "rb").read()).hexdigest()
fp = subprocess.run(["ssh-keygen", "-lf", os.path.join(ST, "hostkey.pub")], capture_output=True, text=True,
                    check=True).stdout.split()[1]
authorized = os.path.join(ST, "home", ".ssh", "authorized_keys")
binary = os.path.join(ST, "bin", "izz-immich")
known = os.path.join(sshdir, "izz-immich.known_hosts")

try:
    start_server()
    unbuilt = os.path.join(T, "unbuilt." + ("ps1" if PS else "sh"))
    shutil.copy(os.path.join(CLIENT, "connect." + ("ps1" if PS else "sh")), unbuilt)
    rc, text = run(unbuilt, ["127.0.0.1", "immich"], "unbuilt")
    check("an unbuilt block refuses", rc != 0 and "Unbuilt script" in flat(text), text)

    rc, text = run(build("connect", sha), ["127.0.0.1", "immich", fp[-6:], fp[:-1], fp.swapcase()], "fingerprint")
    check("wrong fingerprint stops", rc != 0 and "Fingerprint mismatch" in flat(text), text)
    check("wrong fingerprint: nothing saved or sent", not os.path.exists(known) and not os.path.exists(authorized), text)

    rc, text = run(build("connect", "0" * 64), ["127.0.0.1", "immich", "256 " + fp + " root@box (ED25519)"], "badhash")
    check("wrong SHA-256 stops", rc != 0 and "Checksum mismatch" in flat(text), text)
    check("wrong SHA-256: nothing installed", not os.path.exists(binary), text)
    check("the password step copied the key", read(authorized).count("ssh-ed25519 ") == 1, read(authorized))

    good = build("connect", sha)
    log = os.path.join(T, "good.log")
    proc = client(good, ["", ""], log)
    check("connects, Enter Enter reuses the address", wait_for(log, "connected: " + PAGE), read(log))
    check("page is reachable through the tunnel", page_ok(), read(log))
    time.sleep(2)
    check("browser was asked to open the page", PAGE in read(os.path.join(T, "browser.log")), read(log))
    check("the tool was installed and web install ran", os.path.exists(binary) and "WEB-INSTALL" in read(log), read(log))
    kill(server)
    check("notices the network drop", wait_for(log, "Connection lost"), read(log))
    os.remove(os.path.join(ST, "panel.up"))
    write(os.path.join(ST, "panel.up"), "")
    start_server()
    check("reconnects by itself", wait_for(log, "reconnected", 120) and page_ok(), read(log))
    print(read(log))
    kill(proc)
    time.sleep(2)
    check("closing the client closes the tunnel", not page_ok())

    log = os.path.join(T, "again.log")
    proc = client(good, ["", ""], log)
    check("second run connects", wait_for(log, "connected: " + PAGE), read(log))
    check("second run: no fingerprint, no install", "Fingerprint:" not in read(log) and "WEB-INSTALL" not in read(log), read(log))
    check("key was not added twice", read(authorized).count("ssh-ed25519 ") == 1, read(authorized))
    kill(proc)
    check("the user's ~/.ssh/config is untouched", read(user_config) == before)

    photos = os.path.join(T, "photo folder")
    os.makedirs(os.path.join(photos, "con nhỏ"))
    write(os.path.join(photos, "một.jpg"), "one")
    write(os.path.join(photos, "con nhỏ", "hai ảnh.jpg"), "two")
    rc, text = run(build("copy-photos", sha), [photos], "photos", 180)
    copied = [f for _, _, files in os.walk(os.path.join(ST, "home", "izz-inbox")) for f in files]
    why = " / ".join(l for l in re.sub(r"\x1b\[[0-9;]*m", "", text).splitlines() if re.search("scp|remote|sftp", l, re.I))
    sftp = " / ".join(l for l in read(os.path.join(ST, "server.log")).splitlines() if "sftp" in l.lower())
    check("photos are copied and verified", rc == 0 and "OK: 2 " in flat(text) and len(copied) == 2,
          f"rc={rc} copied={copied} CLIENT: {why[:700]} SERVER: {sftp[-900:]} END: {text[-300:]}")

    drop = os.path.join(ST, "root", "etc", "ssh", "sshd_config.d", "10-izz-immich.conf")
    extra = os.path.join(ST, "root", "etc", "ssh", "sshd_config.d", "50-x.conf")
    write(os.path.join(ST, "match"), "")
    write(extra, "Match User tam\n  PasswordAuthentication yes\n")
    rc, text = run(build("disable-password", sha), [], "match")
    check("a Match block that allows passwords is not called off", rc != 0 and "NOT fully off" in flat(text)
          and "50-x.conf:2" in flat(text) and "password login is off" not in flat(text), text)
    rc, text = run(build("disable-password", sha), [], "match-again")
    check("nor on the second run", rc != 0 and "NOT fully off" in flat(text) and "already off" not in flat(text), text)
    os.remove(os.path.join(ST, "match")), os.remove(extra), os.remove(drop)
    rc, text = run(build("disable-password", sha), [], "lock")
    check("disable-password applies and confirms", rc == 0 and os.path.exists(drop)
          and not os.path.exists(os.path.join(ST, "root", "etc", "systemd", "system", "izz-ssh-rollback.timer")), text)
finally:
    if server:
        kill(server)
    print("--- server log\n" + read(os.path.join(ST, "server.log"))[-5000:])

if failures:
    annotate("error", "\n".join(failures) + "\n--- server\n" + read(os.path.join(ST, "server.log"))[-1200:])
    sys.exit(1)
versions = subprocess.run([shutil.which("ssh", path=ENV["PATH"]), "-V"], capture_output=True, text=True).stderr.strip()
annotate("notice", "passed with " + versions)
