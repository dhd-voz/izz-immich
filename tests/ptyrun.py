#!/usr/bin/env python3
"""ptyrun.py <typed-text> <cmd...>: run cmd on its own terminal, type the text
(\\n = Enter), copy the output, return its exit code."""
import os, pty, sys
text = sys.argv[1].encode().decode("unicode_escape").encode("utf-8")
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])
if text:
    os.write(fd, text)
while True:
    try:
        d = os.read(fd, 65536)
    except OSError:
        break
    if not d:
        break
    sys.stdout.buffer.write(d); sys.stdout.buffer.flush()
_, st = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(st) if not os.WIFSIGNALED(st) else 137)
