#!/usr/bin/env python3
"""Validate the CDC-ACM descriptor blob from hal/usb_descriptors.S (#58).

Called by tests/unit/test_usb_descriptors.sh with the raw bytes of the
``.rodata.usbdescr`` section, extracted from the built kernel with objcopy.
This checks the parts of device-mode USB that are fixed by the specs, so a
descriptor typo cannot survive to the one place it would be hardest to
debug: a host refusing to enumerate the phone.

Exit codes: 0 all checks pass, 1 a check failed, 2 usage/read error.
"""
import sys

CFG_OFFSET = 18
EXPECTED_VID = 0x1209
EXPECTED_PID = 0x0001
EXPECTED_MPS0 = 64


def u16(buf, off):
    return buf[off] | (buf[off + 1] << 8)


class Checker:
    def __init__(self, data):
        self.data = data
        self.failures = 0

    def ok(self, msg):
        print("  ok: " + msg)

    def fail(self, msg):
        print("  FAIL: " + msg)
        self.failures += 1


def check_device(c, data):
    if len(data) < CFG_OFFSET:
        c.fail("blob shorter than a device descriptor")
        return False
    if data[0] != 18 or data[1] != 0x01:
        c.fail("device descriptor is not bLength=18/DEVICE (got %d/%d)"
               % (data[0], data[1]))
        return False
    c.ok("device descriptor bLength=18, type=DEVICE")
    if u16(data, 2) != 0x0200:
        c.fail("bcdUSB != 2.00")
    else:
        c.ok("device bcdUSB 2.00")
    if data[4] != 0x02:
        c.fail("bDeviceClass != CDC (0x02)")
    else:
        c.ok("device class CDC")
    if data[7] != EXPECTED_MPS0:
        c.fail("bMaxPacketSize0 != %d" % EXPECTED_MPS0)
    else:
        c.ok("EP0 max packet %d" % EXPECTED_MPS0)
    vid, pid = u16(data, 8), u16(data, 10)
    if vid != EXPECTED_VID or pid != EXPECTED_PID:
        c.fail("VID/PID != %04x:%04x (got %04x:%04x)"
               % (EXPECTED_VID, EXPECTED_PID, vid, pid))
    else:
        c.ok("VID/PID %04x:%04x" % (vid, pid))
    if data[17] != 1:
        c.fail("bNumConfigurations != 1")
    else:
        c.ok("one configuration")
    return True


def walk_config(c, data):
    cfg = CFG_OFFSET
    if len(data) < cfg + 9 or data[cfg] != 9 or data[cfg + 1] != 0x02:
        c.fail("configuration descriptor missing")
        return None
    total = u16(data, cfg + 2)
    if data[cfg + 4] != 2:
        c.fail("bNumInterfaces != 2 (got %d)" % data[cfg + 4])
    else:
        c.ok("configuration declares 2 interfaces")
    end = cfg + total
    if end > len(data):
        c.fail("wTotalLength %d runs past the blob (%d bytes)"
               % (total, len(data)))
        return None

    descs, off = [], cfg
    while off < end:
        ln = data[off]
        if ln < 2 or off + ln > end:
            c.fail("descriptor at +%d has bad bLength %d" % (off - cfg, ln))
            return None
        descs.append((data[off + 1], ln, off))
        off += ln
    if off != end:
        c.fail("descriptor chain ends at +%d, wTotalLength says +%d"
               % (off - cfg, total))
        return None
    c.ok("descriptor chain fills wTotalLength (%d bytes)" % total)

    want = [0x02, 0x04, 0x24, 0x24, 0x24, 0x24, 0x04, 0x05, 0x05, 0x05]
    got = [d[0] for d in descs]
    if got != want:
        c.fail("descriptor types %s != expected %s"
               % (["0x%02x" % t for t in got], ["0x%02x" % t for t in want]))
        return None
    c.ok("descriptor order config, 2 interfaces, 4 CDC functional, 3 endpoints")

    subtypes = [data[off + 2] for t, _, off in descs if t == 0x24]
    if subtypes != [0x00, 0x01, 0x02, 0x06]:
        c.fail("CDC functional subtypes %s != header, call-mgmt, ACM, union"
               % subtypes)
    else:
        c.ok("CDC functional descriptors: header, call mgmt, ACM, union")
    return descs


def check_interfaces_and_endpoints(c, data, descs):
    ifaces = [(off, ln) for t, ln, off in descs if t == 0x04]
    if0, if1 = ifaces[0][0], ifaces[1][0]
    if (data[if0 + 2], data[if0 + 5], data[if0 + 6], data[if0 + 7]) != \
            (0, 0x02, 0x02, 0x01):
        c.fail("interface 0 is not CDC/ACM (AT commands)")
    else:
        c.ok("interface 0 CDC/ACM, protocol 0x01")
    if (data[if1 + 2], data[if1 + 5], data[if1 + 4]) != (1, 0x0A, 2):
        c.fail("interface 1 is not CDC data with 2 endpoints")
    else:
        c.ok("interface 1 CDC data, 2 endpoints")

    eps = {data[off + 2]: (data[off + 3], u16(data, off + 4))
           for t, _, off in descs if t == 0x05}
    expect = {0x81: (0x03, 16), 0x02: (0x02, 64), 0x82: (0x02, 64)}
    if eps != expect:
        c.fail("endpoint map %s != %s"
               % ({hex(k): v for k, v in sorted(eps.items())},
                  {hex(k): v for k, v in sorted(expect.items())}))
    else:
        c.ok("endpoints 0x81 int/16, 0x02 bulk-out/64, 0x82 bulk-in/64")


def check_strings(c, data, start):
    off = start
    if off + 4 > len(data) or data[off] != 4 or data[off + 1] != 0x03 \
            or u16(data, off + 2) != 0x0409:
        c.fail("langid descriptor is not 0409 (US English)")
        return
    off += 4
    names = ["manufacturer", "product", "serial"]
    decoded = []
    for name in names:
        if off + 2 > len(data):
            c.fail("missing %s string descriptor" % name)
            return
        length, kind = data[off], data[off + 1]
        if kind != 0x03 or length < 2 or length % 2 or off + length > len(data):
            c.fail("%s string descriptor malformed" % name)
            return
        raw = data[off + 2:off + length]
        text = raw.decode("utf-16-le", errors="replace")
        if not text or any(ord(ch) < 0x20 or ord(ch) > 0x7E for ch in text):
            c.fail("%s string is not printable ASCII" % name)
            return
        decoded.append(text)
        off += length
    c.ok("string descriptors langid + %s"
         % ", ".join('"%s"' % s for s in decoded))

    trailing = data[off:]
    if any(trailing):
        c.fail("%d unexpected non-zero bytes after the last descriptor"
               % len(trailing))
    else:
        c.ok("no stray descriptor bytes (%d bytes of alignment padding)"
             % len(trailing))


def main(argv):
    if len(argv) != 1:
        print("usage: check_usb_descriptors.py <descriptor-blob>", file=sys.stderr)
        return 2
    try:
        with open(argv[0], "rb") as f:
            data = f.read()
    except OSError as exc:
        print("check_usb_descriptors: %s: %s" % (argv[0], exc.strerror),
              file=sys.stderr)
        return 2

    print("  blob: %d bytes" % len(data))
    c = Checker(data)
    if not check_device(c, data):
        return 1
    descs = walk_config(c, data)
    if descs is None:
        return 1
    check_interfaces_and_endpoints(c, data, descs)
    check_strings(c, data, CFG_OFFSET + u16(data, CFG_OFFSET + 2))
    return 0 if c.failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
