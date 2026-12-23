"""A stand-in Ubuntu server for the client scripts. CI only, needs asyncssh.

fake_sshd.py <state dir> <port>
  Public key logins check <state>/home/.ssh/authorized_keys. A keyboard
  interactive login with no prompt stands for the Ubuntu password, so that CI
  can go through the first-run path without a terminal.
  Commands run in bash with fake tools first on PATH. The "web page" starts on
  127.0.0.1:8686 once the fake `izz-immich web install` has created panel.up.
"""
import asyncio
import logging
import os
import shutil
import sys
import warnings

warnings.filterwarnings("ignore")   # keep the log short: it goes into annotations
import asyncssh

STATE = os.path.abspath(sys.argv[1])
PORT = int(sys.argv[2])
HOME = os.path.join(STATE, "home")
BASH = r"C:\Program Files\Git\bin\bash.exe" if os.name == "nt" else shutil.which("bash")


# A redirected Windows console defaults to cp1252, which cannot print Vietnamese.
sys.stdout.reconfigure(encoding="utf-8", errors="replace")


class Files(asyncssh.SFTPServer):
    """asyncssh closes SFTP without an exit status, which a real sshd always
    sends. OpenSSH's scp then reports failure although every file arrived."""

    def __init__(self, chan):
        super().__init__(chan, chroot=HOME)
        self.session_channel = chan

    def exit(self):
        self.session_channel.exit(0)


def log(*words):
    print(*words, flush=True)


class Server(asyncssh.SSHServer):
    def begin_auth(self, username):
        return True

    def public_key_auth_supported(self):
        return True

    def validate_public_key(self, username, key):
        path = os.path.join(HOME, ".ssh", "authorized_keys")
        try:
            with open(path, encoding="utf-8") as f:
                lines = [l.split() for l in f if l.startswith("ssh-ed25519 ")]
        except FileNotFoundError:
            return False
        mine = key.export_public_key("openssh").split()[1]
        return any(l[1].encode() == mine for l in lines)

    def kbdint_auth_supported(self):
        return True

    def get_kbdint_challenge(self, username, lang, submethods):
        log("password-step login")
        return "", "", "", []

    def validate_kbdint_response(self, username, responses):
        return True

    def connection_requested(self, dest_host, dest_port, orig_host, orig_port):
        return True


async def pump(reader, writer, close):
    try:
        while True:
            data = await reader.read(65536)
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except (asyncssh.Error, OSError):
        pass
    if close:
        try:
            writer.close()
        except OSError:
            pass


async def handle(process):
    command = process.command or "true"
    log("exec", command[:100])
    env = dict(os.environ)
    env.update(HOME=HOME.replace("\\", "/"),
               IZZ_BIN=os.path.join(STATE, "bin", "izz-immich").replace("\\", "/"),
               IZZ_ROOT=os.path.join(STATE, "root").replace("\\", "/"))
    env["PATH"] = os.path.join(STATE, "fake") + os.pathsep + env["PATH"]
    proc = await asyncio.create_subprocess_exec(
        BASH, "-c", command, cwd=HOME, env=env, stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
    feed = asyncio.create_task(pump(process.stdin, proc.stdin, True))
    await asyncio.gather(pump(proc.stdout, process.stdout, False),
                         pump(proc.stderr, process.stderr, False))
    rc = await proc.wait()
    feed.cancel()
    log("exit", rc)
    process.exit(rc)


async def page(reader, writer):
    await reader.readline()
    writer.write(b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\nConnection: close\r\n\r\nizz-panel")
    await writer.drain()
    writer.close()


async def main():
    # File transfers are the part that differs between clients: log them.
    logging.basicConfig(stream=sys.stdout, level=logging.WARNING, format="%(name)s %(message)s")
    logging.getLogger("asyncssh.sftp").setLevel(logging.DEBUG)
    asyncssh.set_sftp_log_level(logging.DEBUG)
    await asyncssh.listen(
        "127.0.0.1", PORT, server_factory=Server,
        server_host_keys=[os.path.join(STATE, "hostkey")], encoding=None,
        process_factory=handle, allow_scp=True,
        sftp_factory=Files)
    log("listening")
    while not os.path.exists(os.path.join(STATE, "panel.up")):
        await asyncio.sleep(0.3)
    await asyncio.start_server(page, "127.0.0.1", 8686)
    log("panel up")
    await asyncio.Event().wait()


asyncio.run(main())
