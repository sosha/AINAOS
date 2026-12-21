#!/usr/bin/env python3
# tools/usb_pushpull.py — framed bulk push/pull over CDC-ACM serial (/dev/ttyACM*).
#
# Framing protocol (kernel side: kernel/shell/shell.S + hal/usb_cdc.S):
#   text mode:   ordinary bytes go to shell readline (unchanged behaviour).
#   binary mode: ESC (0x1b) enters binary mode; then:
#       1 byte  payload length N (0..255)
#       4 bytes CRC32 (zlib crc32, little-endian u32) over payload bytes
#       N bytes payload (byte-stuffed: a payload byte == 0x1b is written as
#           0x1b 0x00; the 0x00 stuff byte is skipped when decoding)
#   after processing the frame the device returns to text mode.
#
# Payload first byte = command op:
#   0x01 PUSH <path_len 1B> <path bytes> <data...>   write data to AINA-FS path
#   0x02 PULL <path_len 1B> <path bytes>             read file from AINA-FS path
#   0x03 LIST <path_len 1B> <path bytes>             list directory entries
#
# Response frames carry op + result:
#   0x01 PUSH result: 0x00 ok / 0xff errno
#   0x02 PULL result: file data bytes
#   0x03 LIST result: directory entries
#
# Usage:
#   python3 tools/usb_pushpull.py --dev /dev/ttyACM0 push local.txt /remote
#   python3 tools/usb_pushpull.py --dev /dev/ttyACM0 pull /remote local.txt
#   python3 tools/usb_pushpull.py --dev /dev/ttyACM0 list /
#
# Only Python stdlib (termios, tty, os, select, zlib, struct) is used.

import argparse
import os
import select
import struct
import sys
import termios
import tty
import zlib

ESCAPE = 0x1B   # binary-mode entry marker
STUFF = 0x00    # stuff byte inserted before ESCAPE in payload

OP_PUSH = 0x01
OP_PULL = 0x02
OP_LIST = 0x03


def frame(payload: bytes) -> bytes:
    """ESCAPE -> length(1) -> crc32(4LE) -> stuffed(payload)."""
    crc = zlib.crc32(payload) & 0xFFFFFFFF
    header = bytes([ESCAPE, len(payload)]) + struct.pack("<I", crc)
    # byte-stuff: any payload byte == ESCAPE gets a STUFF byte before it.
    stuffed = bytearray()
    for b in payload:
        if b == ESCAPE:
            stuffed.append(ESCAPE)
            stuffed.append(STUFF)
        else:
            stuffed.append(b)
    return header + bytes(stuffed)


def unframe(data: bytes):
    """Parse one frame from data: (payload, rest). Returns (None, rest) if
    incomplete or malformed."""
    if not data or data[0] != ESCAPE:
        return None, data
    i = 1
    if i >= len(data):
        return None, data
    length = data[i]
    i += 1
    if i + 4 > len(data):
        return None, data
    crc = struct.unpack("<I", data[i:i + 4])[0]
    i += 4
    # destuff payload: ESC followed by a STUFF byte decodes to one ESC byte.
    payload = bytearray()
    while i < len(data) and len(payload) < length:
        b = data[i]
        i += 1
        if b == ESCAPE:
            if i >= len(data):
                return None, data  # incomplete escape pair
            i += 1  # skip the STUFF byte
            payload.append(ESCAPE)
            continue
        payload.append(b)
    if len(payload) != length:
        return None, data
    if (zlib.crc32(bytes(payload)) & 0xFFFFFFFF) != crc:
        return None, data  # CRC mismatch
    return bytes(payload), data[i:]


class CdcDevice:
    def __init__(self, dev: str, baud: int = 921600, timeout: float = 5.0):
        self.dev = dev
        self.baud = baud
        self.timeout = timeout
        self.fd = None
        self.old_attrs = None
        self.buf = bytearray()

    def __enter__(self):
        self.open()
        return self

    def __exit__(self, *exc):
        self.close()

    def open(self):
        self.fd = os.open(self.dev, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        self.old_attrs = termios.tcgetattr(self.fd)
        new_attrs = termios.tcgetattr(self.fd)
        # Raw mode: no echo, no line discipline, no CR/LF translation.
        new_attrs[0] = new_attrs[0] & ~(termios.IGNBRK | termios.BRKINT |
                                        termios.PARMRK | termios.ISTRIP |
                                        termios.INLCR | termios.IGNCR |
                                        termios.ICRNL | termios.IXON)
        new_attrs[1] = new_attrs[1] & ~termios.OPOST
        new_attrs[3] = new_attrs[3] & ~(termios.ECHO | termios.ECHONL |
                                        termios.ICANON | termios.ISIG |
                                        termios.IEXTEN)
        new_attrs[6][termios.VMIN] = 0
        new_attrs[6][termios.VTIME] = 0
        import fcntl
        try:
            termios.tcsetattr(self.fd, termios.TCSANOW, new_attrs)
        except termios.error:
            pass  # some CDC-ACM devices reject termios changes
        os.fcntl(self.fd, fcntl.F_SETFL,
                 os.fcntl(self.fd, fcntl.F_GETFL) | os.O_NONBLOCK)

    def close(self):
        if self.fd is not None:
            if self.old_attrs is not None:
                try:
                    termios.tcsetattr(self.fd, termios.TCSANOW, self.old_attrs)
                except termios.error:
                    pass
            os.close(self.fd)
            self.fd = None

    def write(self, data: bytes):
        if self.fd is None:
            raise IOError("device not open")
        os.write(self.fd, data)

    def read_frame(self, want_op: int | None = None):
        """Read exactly one complete frame from the device, returning its
        payload bytes. Blocks until a frame is received or timeout."""
        import time
        deadline = time.monotonic() + self.timeout
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("timeout waiting for frame")
            rlist, _, _ = select.select([self.fd], [], [], min(remaining, 0.2))
            if not rlist:
                continue
            try:
                chunk = os.read(self.fd, 4096)
            except BlockingIOError:
                continue
            if not chunk:
                continue
            self.buf.extend(chunk)
            payload, rest = unframe(bytes(self.buf))
            if payload is not None:
                self.buf = bytearray(rest)
                if want_op is not None and payload and payload[0] != want_op:
                    # Unexpected op — keep looking but don't lose bytes.
                    raise ValueError(f"unexpected response op 0x{payload[0]:02x}")
                return payload
            # Not a complete frame yet; keep buffering.
            if len(self.buf) > 65536:
                self.buf = bytearray()  # prevent runaway growth


def send_and_recv(dev: CdcDevice, payload: bytes, want_op: int | None = None,
                  timeout: float | None = None) -> bytes:
    if timeout is not None:
        old = dev.timeout
        dev.timeout = timeout
    try:
        dev.write(frame(payload))
        return dev.read_frame(want_op)
    finally:
        if timeout is not None:
            dev.timeout = old


def cmd_push(dev: CdcDevice, local_path: str, remote_path: str):
    with open(local_path, "rb") as f:
        data = f.read()
    path_b = remote_path.encode("utf-8")
    if len(path_b) > 255:
        raise ValueError("remote path too long")
    payload = bytes([OP_PUSH, len(path_b)]) + path_b + data
    resp = send_and_recv(dev, payload)
    if not resp or resp[0] != OP_PUSH:
        raise RuntimeError(f"unexpected PUSH response: {resp!r}")
    if len(resp) < 2:
        raise RuntimeError("short PUSH response")
    if resp[1] != 0:
        raise RuntimeError(f"device rejected PUSH (errno {resp[1]})")
    print(f"ok: pushed {len(data)} bytes to {remote_path}")


def cmd_pull(dev: CdcDevice, remote_path: str, local_path: str):
    path_b = remote_path.encode("utf-8")
    if len(path_b) > 255:
        raise ValueError("remote path too long")
    payload = bytes([OP_PULL, len(path_b)]) + path_b
    resp = send_and_recv(dev, payload)
    if not resp or resp[0] != OP_PULL:
        raise RuntimeError(f"unexpected PULL response: {resp!r}")
    data = resp[1:]
    with open(local_path, "wb") as f:
        f.write(data)
    print(f"ok: pulled {len(data)} bytes from {remote_path} to {local_path}")


def cmd_list(dev: CdcDevice, remote_path: str):
    path_b = remote_path.encode("utf-8")
    if len(path_b) > 255:
        raise ValueError("remote path too long")
    payload = bytes([OP_LIST, len(path_b)]) + path_b
    resp = send_and_recv(dev, payload)
    if not resp or resp[0] != OP_LIST:
        raise RuntimeError(f"unexpected LIST response: {resp!r}")
    data = resp[1:]
    # Kernel returns raw afs_read_dir records: name[56] NUL-padded,
    # inode u32 @56, file_type u32 @60 (1=file 2=dir 3=symlink).
    for off in range(0, len(data) - 63, 64):
        rec = data[off:off + 64]
        name = rec[:56].split(b"\x00")[0].decode("utf-8", "replace")
        ftype = struct.unpack("<I", rec[60:64])[0]
        kind = "d" if ftype == 2 else "-"
        size = struct.unpack("<I", rec[56:60])[0]
        print(f"{kind}  size={size:<8d}  {name}")


def main():
    ap = argparse.ArgumentParser(
        description="Framed bulk push/pull over CDC-ACM serial (/dev/ttyACM*).")
    ap.add_argument("--dev", default="/dev/ttyACM0",
                    help="CDC-ACM device (default: /dev/ttyACM0)")
    ap.add_argument("--baud", type=int, default=921600,
                    help="baud rate (default: 921600)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_push = sub.add_parser("push", help="upload a local file to AINA-FS")
    p_push.add_argument("local")
    p_push.add_argument("remote")

    p_pull = sub.add_parser("pull", help="download an AINA-FS file to host")
    p_pull.add_argument("remote")
    p_pull.add_argument("local")

    p_list = sub.add_parser("list", help="list an AINA-FS directory")
    p_list.add_argument("remote", default="/", nargs="?")

    args = ap.parse_args()

    with CdcDevice(args.dev, args.baud) as dev:
        if args.cmd == "push":
            cmd_push(dev, args.local, args.remote)
        elif args.cmd == "pull":
            cmd_pull(dev, args.remote, args.local)
        elif args.cmd == "list":
            cmd_list(dev, args.remote)


if __name__ == "__main__":
    main()
