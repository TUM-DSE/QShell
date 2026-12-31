#!/usr/bin/env python3
"""The A72's serial console (UART) of a board, for hardware tests.

  apu_console.py prompt TTY LOG PATTERN TIMEOUT_S
      send CR every two seconds until PATTERN appears (exit 0) or TIMEOUT_S
      passes (exit 2)
  apu_console.py run TTY LOG PROMPT TIMEOUT_S CMD
      wait for the shell PROMPT, send CMD and print everything until the
      prompt returns; exit 2 when it does not return within TIMEOUT_S

Every byte read is appended to LOG. Runs as root on the board's host.
"""

import os
import select
import sys
import termios
import time
import tty as ttymode


def open_console(path):
    """115200 baud, raw, no echo, no modem control or hang-up (stty raw -echo clocal -crtscts -hupcl)."""
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY)
    ttymode.setraw(fd)
    attrs = termios.tcgetattr(fd)
    attrs[2] = (attrs[2] | termios.CLOCAL) & ~(termios.CRTSCTS | termios.HUPCL)
    attrs[4] = attrs[5] = termios.B115200
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    return fd


def send(fd, line):
    # No flow control on the console: pace the characters.
    for ch in (line + "\r").encode():
        os.write(fd, bytes([ch]))
        time.sleep(0.002)


def read_until(fd, log, done, timeout):
    buf, end = b"", time.time() + timeout
    while time.time() < end:
        if select.select([fd], [], [], 0.2)[0]:
            chunk = os.read(fd, 4096)
            buf += chunk
            log.write(chunk)
            log.flush()
            if done(buf):
                return buf, True
    return buf, False


def at_prompt(prompt):
    def done(buf):
        # Only the end matters; long outputs arrive in many small reads.
        tail = buf[-512:].rstrip()
        lines = tail.splitlines()
        return bool(lines) and prompt in lines[-1] and tail.endswith(b"#")

    return done


def main(argv):
    mode = argv[0]
    if mode == "prompt" and len(argv) == 5:
        tty, log_path, pattern, timeout = (
            argv[1],
            argv[2],
            argv[3].encode(),
            float(argv[4]),
        )
        fd = open_console(tty)
        end = time.time() + timeout
        with open(log_path, "ab") as log:
            while time.time() < end:
                send(fd, "")
                _, found = read_until(fd, log, lambda b: pattern in b, 2)
                if found:
                    print(f"{tty}: {pattern.decode()} found")
                    return 0
        print(f"{tty}: no {pattern.decode()!r} within {timeout:.0f} s")
        return 2
    if mode == "run" and len(argv) == 6:
        tty, log_path, prompt, timeout, cmd = (
            argv[1],
            argv[2],
            argv[3].encode(),
            float(argv[4]),
            argv[5],
        )
        fd = open_console(tty)
        with open(log_path, "ab") as log:
            send(fd, "")
            _, ok = read_until(fd, log, at_prompt(prompt), 30)
            if not ok:
                print(f"CONSOLE_TIMEOUT no shell prompt on {tty}")
                return 2
            send(fd, cmd)
            out, ok = read_until(fd, log, at_prompt(prompt), timeout)
        sys.stdout.write(out.decode(errors="replace"))
        sys.stdout.flush()
        if not ok:
            print(f"\nCONSOLE_TIMEOUT after {timeout:.0f} s")
            return 2
        return 0
    print(__doc__, file=sys.stderr)
    return 64


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
