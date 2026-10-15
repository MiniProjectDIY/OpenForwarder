"""SMS-DELIVER PDU encoder used to generate test vectors for the ucode decoder."""
import calendar
import datetime
import random

BASIC = ("@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞ\x1bÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?"
         "¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà")
EXT = {"\x0c": 0x0A, "^": 0x14, "{": 0x28, "}": 0x29, "\\": 0x2F, "[": 0x3C,
       "~": 0x3D, "]": 0x3E, "|": 0x40, "€": 0x65}
assert len(BASIC) == 128


def gsm7_septets(text):
    out = []
    for ch in text:
        if ch in EXT:
            out += [0x1B, EXT[ch]]
        else:
            out.append(BASIC.index(ch))
    return out


def pack7(septets, fill_bits=0):
    bits = 0
    nbits = fill_bits
    acc = 0
    out = []
    for s in septets:
        acc |= s << nbits
        nbits += 7
        while nbits >= 8:
            out.append(acc & 0xFF)
            acc >>= 8
            nbits -= 8
    if nbits > 0:
        out.append(acc & 0xFF)
    return out


def bcd_swap(digits):
    if len(digits) % 2:
        digits += "F"
    out = []
    for i in range(0, len(digits), 2):
        out.append(int(digits[i + 1], 16) << 4 | int(digits[i], 16))
    return out


def address(addr):
    if addr.startswith("+"):
        d = addr[1:]
        return [len(d), 0x91] + bcd_swap(d)
    if addr.isdigit():
        return [len(addr), 0x81] + bcd_swap(addr)
    # alphanumeric
    sept = gsm7_septets(addr)
    return [(len(sept) * 7 + 3) // 4, 0xD0] + pack7(sept)


def scts(dt_local, tz_quarters):
    def sw(v):
        return (v % 10) << 4 | (v // 10)
    tz = abs(tz_quarters)
    tzb = (tz % 10) << 4 | (tz // 10)
    if tz_quarters < 0:
        tzb |= 0x08
    return [sw(dt_local.year % 100), sw(dt_local.month), sw(dt_local.day), sw(dt_local.hour),
            sw(dt_local.minute), sw(dt_local.second), tzb]


def deliver(sender, payload_units, enc, dt_local, tz_quarters, udh=None, smsc="+8613800210500"):
    """payload_units: septets (gsm7) or octets (ucs2/8bit), without UDH."""
    pdu = []
    if smsc:
        a = address(smsc)
        pdu += [len(a) - 1] + a[1:]
    else:
        pdu += [0]
    fo = 0x04 | (0x40 if udh else 0)
    pdu.append(fo)
    pdu += address(sender)
    pdu.append(0x00)  # PID
    pdu.append({"gsm7": 0x00, "8bit": 0x04, "ucs2": 0x08}[enc])
    pdu += scts(dt_local, tz_quarters)
    udh_bytes = []
    if udh:
        udh_bytes = [len(udh)] + udh
    if enc == "gsm7":
        hdr_sept = (len(udh_bytes) * 8 + 6) // 7 if udh_bytes else 0
        fill = hdr_sept * 7 - len(udh_bytes) * 8
        udl = hdr_sept + len(payload_units)
        body = udh_bytes + pack7(payload_units, fill)
        pdu.append(udl)
        pdu += body
    else:
        body = udh_bytes + list(payload_units)
        pdu.append(len(body))
        pdu += body
    return "".join("%02X" % b for b in pdu)


def epoch(dt_local, tz_quarters):
    return calendar.timegm(dt_local.timetuple()) - tz_quarters * 15 * 60


def ucs2_units(text):
    return list(text.encode("utf-16-be"))


def split_units(units, size):
    return [units[i:i + size] for i in range(0, len(units), size)]


def concat_udh(ref, total, seq, ref16=False):
    if ref16:
        return [0x08, 4, ref >> 8, ref & 0xFF, total, seq]
    return [0x00, 3, ref, total, seq]
