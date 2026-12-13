#!/usr/bin/env python3
"""在真实终端里跑 Neovim：pty + 固定窗口尺寸，持续读输出，超时后清理整个会话。

用法：python3 tuiRestart.py <nvim 及参数...>
环境：TUI_COLS/TUI_ROWS 终端尺寸，TUI_TIMEOUT 硬超时秒数，TUI_LOG 终端输出存档。
退出码：0 子进程自己退出（含 :restart），124 超时被杀。
"""
import contextlib
import fcntl
import os
import pty
import select
import signal
import struct
import subprocess
import sys
import termios
import time

READ_SIZE = 65536


def write_log(path, chunk):
    if not path:
        return
    with open(path, "ab") as handle:
        handle.write(chunk)


def drain(master, log_path, seconds):
    end = time.time() + seconds
    while time.time() < end:
        ready, _, _ = select.select([master], [], [], 0.05)
        if not ready:
            continue
        try:
            chunk = os.read(master, READ_SIZE)
        except OSError:
            return
        if not chunk:
            return
        write_log(log_path, chunk)


def stop_group(child):
    """按进程组清理子进程，避免 :restart 留下的终端会话。"""
    for signum, wait in ((signal.SIGTERM, 0.7), (signal.SIGKILL, 0.7)):
        with contextlib.suppress(OSError):
            os.killpg(child.pid, signum)
        end = time.time() + wait
        while time.time() < end:
            if child.poll() is not None:
                return
            time.sleep(0.02)


def main():
    argv = sys.argv[1:]
    if not argv:
        print("缺少要运行的命令", file=sys.stderr)
        return 2
    cols = int(os.environ.get("TUI_COLS", "120"))
    rows = int(os.environ.get("TUI_ROWS", "32"))
    timeout = float(os.environ.get("TUI_TIMEOUT", "30"))
    log_path = os.environ.get("TUI_LOG")

    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    environment = dict(os.environ)
    environment.setdefault("TERM", "xterm-256color")
    # start_new_session 让子进程自成会话，超时时可以整组清理
    child = subprocess.Popen(argv, stdin=slave, stdout=slave, stderr=slave,
                             env=environment, start_new_session=True, close_fds=True)
    os.close(slave)

    start = time.time()
    exited = False
    while time.time() - start < timeout:
        ready, _, _ = select.select([master], [], [], 0.2)
        if ready:
            try:
                chunk = os.read(master, READ_SIZE)
            except OSError:
                break
            if not chunk:
                break
            write_log(log_path, chunk)
        if child.poll() is not None:
            exited = True
            drain(master, log_path, 0.2)
            break

    with contextlib.suppress(OSError):
        os.close(master)
    if exited or child.poll() is not None:
        with contextlib.suppress(subprocess.TimeoutExpired):
            child.wait(timeout=2)
        code = 0
    else:
        stop_group(child)
        print("超时：终端会话被清理", file=sys.stderr)
        code = 124
    with contextlib.suppress(subprocess.TimeoutExpired):
        child.wait(timeout=2)
    return code


if __name__ == "__main__":
    sys.exit(main())
