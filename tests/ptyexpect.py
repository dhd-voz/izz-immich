#!/usr/bin/env python3
"""ptyexpect.py <seconds> <json [[pattern, answer], ...]> <cmd...>: run cmd on its own terminal and
answer each question when it appears, however often. Copies the output, returns the exit code."""
import json, os, pty, re, select, signal, sys, time
until, pairs = time.time() + float(sys.argv[1]), [(re.compile(p), a) for p, a in json.loads(sys.argv[2])]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[3], sys.argv[3:])
seen = b""
while True:
    if time.time() > until:
        os.kill(pid, signal.SIGKILL)
        print("ptyexpect: out of time", file=sys.stderr)
        break
    if not select.select([fd], [], [], 1)[0]:
        continue
    try:
        d = os.read(fd, 65536)
    except OSError:
        break
    if not d:
        break
    sys.stdout.buffer.write(d)
    sys.stdout.buffer.flush()
    seen += d
    text = seen.decode("utf-8", "ignore")
    for p, a in pairs:
        if p.search(text):
            time.sleep(0.3)             # the question is printed before the terminal stops echoing
            os.write(fd, a.encode() + b"\n")
            seen = b""
            break
_, st = os.waitpid(pid, 0)
sys.exit(137 if os.WIFSIGNALED(st) else os.waitstatus_to_exitcode(st))
