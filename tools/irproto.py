"""IR protocol encoders and a generic frame decoder.

This module is the single source of truth for the timings stored in codes.sqlite:
every database signal is encoded here, so the app only has to play timings.

Timings are microseconds, alternating mark/space, starting with a mark and
ending with a space (the gap before the next frame may start).
"""
from __future__ import annotations

from dataclasses import dataclass

MIN_GAP_US = 20_000


@dataclass
class IRCode:
    carrier: int                 # Hz
    frame: list[int]             # one frame, ends with its trailing gap
    repeats: int = 1             # frames sent per button press
    repeat_frame: list[int] | None = None  # sent while a button is held (None = resend frame)

    def press(self) -> list[int]:
        return self.frame * self.repeats


class _Builder:
    """Collects signed durations (+mark / -space), merging neighbours of the same level."""

    def __init__(self) -> None:
        self.d: list[int] = []

    def mark(self, t: int) -> "_Builder":
        return self._add(t)

    def space(self, t: int) -> "_Builder":
        return self._add(-t)

    def _add(self, t: int) -> "_Builder":
        if t == 0:
            return self
        if self.d and (self.d[-1] > 0) == (t > 0):
            self.d[-1] += t
        else:
            self.d.append(t)
        return self

    def pulse_distance(self, bits: list[int], mark: int, one: int, zero: int) -> "_Builder":
        for b in bits:
            self.mark(mark).space(one if b else zero)
        return self

    def frame(self, period: int = 0, gap: int = 0) -> list[int]:
        d = self.d[:]
        while d and d[0] < 0:
            d.pop(0)
        trailing = -d.pop() if d and d[-1] < 0 else 0
        body = [abs(x) for x in d]
        total = sum(body)
        return body + [max(trailing, gap, period - total if period else 0, MIN_GAP_US)]


def lsb(value: int, n: int) -> list[int]:
    return [(value >> i) & 1 for i in range(n)]


def msb(value: int, n: int) -> list[int]:
    return [(value >> (n - 1 - i)) & 1 for i in range(n)]


def bytes_lsb(bs: list[int]) -> list[int]:
    out: list[int] = []
    for b in bs:
        out += lsb(b & 0xFF, 8)
    return out


def inv(v: int, bits: int = 8) -> int:
    return ~v & ((1 << bits) - 1)


# --- NEC family -------------------------------------------------------------

def _nec_like(bits: list[int], hdr_mark: int, hdr_space: int, unit: int, period: int,
              carrier: int = 38_000, repeat_code: bool = False) -> IRCode:
    b = _Builder().mark(hdr_mark).space(hdr_space)
    b.pulse_distance(bits, unit, 3 * unit, unit).mark(unit)
    rep = None
    if repeat_code:
        rep = _Builder().mark(hdr_mark).space(hdr_mark // 4).mark(unit).frame(period=period)
    return IRCode(carrier, b.frame(period=period), 1, rep)


# --- Flipper protocols (address/command semantics match Flipper .ir files) ---

def flipper_encode(protocol: str, address: int, command: int) -> IRCode | None:
    p = protocol
    if p in ("NEC", "NECext"):
        if p == "NEC":
            bs = [address, inv(address), command, inv(command)]
        else:
            bs = [address, address >> 8, command, command >> 8]
        b = _Builder().mark(9000).space(4500)
        b.pulse_distance(bytes_lsb(bs), 560, 1690, 560).mark(560)
        rep = _Builder().mark(9000).space(2250).mark(560).frame(period=110_000)
        return IRCode(38_000, b.frame(period=110_000), 1, rep)
    if p in ("NEC42", "NEC42ext"):
        if p == "NEC42":
            v = (address & 0x1FFF) | (inv(address, 13) << 13) | ((command & 0xFF) << 26) | (inv(command) << 34)
        else:
            v = (address & 0x3FFFFFF) | ((command & 0xFFFF) << 26)
        b = _Builder().mark(9000).space(4500)
        b.pulse_distance(lsb(v, 42), 560, 1690, 560).mark(560)
        rep = _Builder().mark(9000).space(2250).mark(560).frame(period=110_000)
        return IRCode(38_000, b.frame(period=110_000), 1, rep)
    if p == "Samsung32":
        bs = [address, address, command, inv(command)]
        b = _Builder().mark(4500).space(4500)
        b.pulse_distance(bytes_lsb(bs), 550, 1650, 550).mark(550)
        return IRCode(38_000, b.frame(gap=46_000))
    if p in ("SIRC", "SIRC15", "SIRC20"):
        n, amask = {"SIRC": (12, 0x1F), "SIRC15": (15, 0xFF), "SIRC20": (20, 0x1FFF)}[p]
        return _sony(lsb((command & 0x7F) | ((address & amask) << 7), n))
    if p in ("RC5", "RC5X"):
        field = 1 if p == "RC5" else 0
        return _rc5(field, address & 0x1F, command & 0x3F)
    if p == "RC6":
        return _rc6(address & 0xFF, command & 0xFF)
    if p == "Kaseikyo":
        ident = (address >> 24) & 3
        vendor = (address >> 8) & 0xFFFF
        genre1 = (address >> 4) & 0xF
        genre2 = address & 0xF
        d0, d1 = vendor & 0xFF, vendor >> 8
        par = d0 ^ d1
        par = (par & 0xF) ^ (par >> 4)
        d2 = (par & 0xF) | (genre1 << 4)
        d3 = (genre2 & 0xF) | ((command & 0xF) << 4)
        d4 = ((ident << 6) | ((command >> 4) & 0x3F)) & 0xFF
        d5 = d2 ^ d3 ^ d4
        b = _Builder().mark(3456).space(1728)
        b.pulse_distance(bytes_lsb([d0, d1, d2, d3, d4, d5]), 432, 1296, 432).mark(432)
        return IRCode(38_000, b.frame(period=130_000))
    if p == "RCA":
        v = (address & 0xF) | ((command & 0xFF) << 4) | (inv(address, 4) << 12) | (inv(command) << 16)
        b = _Builder().mark(4000).space(4000)
        b.pulse_distance(lsb(v, 24), 500, 2000, 1000).mark(500)
        return IRCode(38_000, b.frame(gap=8_000))
    if p == "Pioneer":
        bs = [address, inv(address), command, inv(command)]
        b = _Builder().mark(8500).space(4225)
        b.pulse_distance(bytes_lsb(bs), 500, 1500, 500).mark(500)
        return IRCode(40_000, b.frame(gap=26_000), repeats=2)
    return None


def _sony(bits: list[int], period: int = 45_000) -> IRCode:
    b = _Builder().mark(2400).space(600)
    for i, bit in enumerate(bits):
        b.mark(1200 if bit else 600)
        if i < len(bits) - 1:
            b.space(600)
    return IRCode(40_000, b.frame(period=period), repeats=3)


def _rc5(field: int, address: int, command: int, toggle: int = 0) -> IRCode:
    b = _Builder()
    for bit in [1, field, toggle] + msb(address, 5) + msb(command, 6):
        # RC5: 1 = space then mark, 0 = mark then space
        if bit:
            b.space(889).mark(889)
        else:
            b.mark(889).space(889)
    return IRCode(36_000, b.frame(period=114_000))


def _rc6(address: int, command: int, toggle: int = 0) -> IRCode:
    b = _Builder().mark(2666).space(889)

    def bit(v: int, half: int = 444) -> None:
        # RC6: 1 = mark then space, 0 = space then mark
        if v:
            b.mark(half).space(half)
        else:
            b.space(half).mark(half)

    bit(1)
    for m in (0, 0, 0):
        bit(m)
    bit(toggle, 889)
    for v in msb(address, 8) + msb(command, 8):
        bit(v)
    return IRCode(36_000, b.frame(period=107_000, gap=2666))


# --- irdb protocols (probonopd/irdb CSV: protocol, device, subdevice, function) ---

def irdb_encode(protocol: str, d: int, s: int, f: int) -> IRCode | None:
    p = protocol.strip()
    if p.lower() in ("nec", "nec1", "nec2", "nec1-f16"):
        if s < 0:
            s = inv(d)
        if p.lower() == "nec1-f16":
            bs = [d, s, f & 0xFF, (f >> 8) & 0xFF]
        else:
            bs = [d, s, f, inv(f)]
        return _nec_like(bytes_lsb(bs), 9024, 4512, 564, 108_000,
                         repeat_code=p.lower() != "nec2")
    if p in ("NECx1", "NECx2"):
        if s < 0:
            s = d
        return _nec_like(bytes_lsb([d, s, f, inv(f)]), 4512, 4512, 564, 108_000)
    if p == "Pioneer":
        if s < 0:
            s = inv(d)
        code = _nec_like(bytes_lsb([d, s, f, inv(f)]), 9024, 4512, 564, 108_000, carrier=40_000)
        code.repeats = 2
        return code
    if p == "Sony12":
        return _sony(lsb(f & 0x7F, 7) + lsb(d & 0x1F, 5))
    if p == "Sony15":
        return _sony(lsb(f & 0x7F, 7) + lsb(d & 0xFF, 8))
    if p == "Sony20":
        return _sony(lsb(f & 0x7F, 7) + lsb(d & 0x1F, 5) + lsb(max(s, 0) & 0xFF, 8))
    if p == "RC5":
        return _rc5(1 - ((f >> 6) & 1), d & 0x1F, f & 0x3F)
    if p == "RC6":
        return _rc6(d & 0xFF, f & 0xFF)
    if p in ("JVC", "JVC{2}"):
        b = _Builder().mark(8400).space(4200)
        b.pulse_distance(bytes_lsb([d, f]), 525, 1575, 525).mark(525)
        return IRCode(38_000, b.frame(period=59_080), repeats=2 if p == "JVC{2}" else 1)
    if p == "Panasonic":
        if s < 0:
            s = 0
        bs = [0x02, 0x20, d, s, f, (d ^ s ^ f) & 0xFF]
        b = _Builder().mark(3456).space(1728)
        b.pulse_distance(bytes_lsb(bs), 432, 1296, 432).mark(432)
        return IRCode(37_000, b.frame(gap=173 * 432))
    if p in ("Denon", "Sharp"):
        e1, e2 = (0, 3) if p == "Denon" else (1, 2)
        b = _Builder()
        b.pulse_distance(lsb(d, 5) + lsb(f, 8) + lsb(e1, 2), 264, 1848, 792).mark(264).space(165 * 264)
        b.pulse_distance(lsb(d, 5) + lsb(inv(f), 8) + lsb(e2, 2), 264, 1848, 792).mark(264)
        return IRCode(38_000, b.frame(gap=165 * 264))
    if p in ("RCA", "RCA-38"):
        b = _Builder().mark(8 * 460).space(8 * 460)
        b.pulse_distance(msb(d, 4) + msb(f, 8) + msb(inv(d, 4), 4) + msb(inv(f), 8), 460, 1840, 920).mark(460)
        return IRCode(58_000 if p == "RCA" else 38_700, b.frame(gap=16 * 460))
    if p == "Mitsubishi":
        b = _Builder()
        b.pulse_distance(lsb(d, 8) + lsb(f, 8), 300, 2100, 900).mark(300)
        return IRCode(32_600, b.frame(gap=80 * 300))
    if p == "Aiwa":
        if s < 0:
            s = 0
        bits = lsb(d, 8) + lsb(s, 5) + lsb(inv(d), 8) + lsb(inv(s, 5), 5) + lsb(f, 8) + lsb(inv(f), 8)
        return _aiwa(bits)
    return None


def _aiwa(bits: list[int]) -> IRCode:
    b = _Builder().mark(16 * 550).space(8 * 550)
    b.pulse_distance(bits, 550, 1650, 550).mark(550)
    return IRCode(38_000, b.frame(gap=42 * 550))


IRDB_PROTOCOLS = {
    "NEC", "NEC1", "nec1", "NEC2", "NEC1-f16", "NECx1", "NECx2", "Pioneer", "Sony12", "Sony15",
    "Sony20", "RC5", "RC6", "JVC", "JVC{2}", "Panasonic", "Denon", "Sharp", "RCA", "RCA-38",
    "Mitsubishi", "Aiwa",
}


# --- Pronto hex ---------------------------------------------------------------

def pronto_decode(text: str) -> IRCode | None:
    """Learned Pronto (0000 format) to timings. Returns None for other formats."""
    try:
        words = [int(w, 16) for w in text.split()]
    except ValueError:
        return None
    if len(words) < 6 or words[0] != 0:
        return None
    freq_word, n1, n2 = words[1], words[2], words[3]
    if freq_word == 0:
        return None
    period_us = freq_word * 0.241246
    carrier = round(1_000_000 / period_us)
    pairs = words[4:]
    if len(pairs) < 2 * (n1 + n2):
        return None
    seq = [round(w * period_us) for w in pairs[: 2 * (n1 + n2)]]
    once, rep = seq[: 2 * n1], seq[2 * n1:]
    frame = once if once else rep
    frame = frame[:]
    frame[-1] = max(frame[-1], MIN_GAP_US)
    return IRCode(carrier, frame, 1, rep or None)


# --- Generic decoder used for de-duplication and grouping ---------------------

KNOWN_HEADERS = [
    (9000, 4500, "N"), (4500, 4500, "S"), (3456, 1728, "K"), (2400, 600, "Y"),
    (8500, 4250, "P"), (4000, 4000, "R"), (8400, 4200, "J"), (3680, 3680, "A"),
]


def _close(a: float, b: float, tol: float = 0.18) -> bool:
    return abs(a - b) <= tol * b


@dataclass
class Decoded:
    key: str              # identical for equivalent signals regardless of capture jitter
    codeset: str | None   # protocol+address: same physical device family
    protocol: str | None = None
    address: int | None = None
    command: int | None = None


def first_frame(t: list[int]) -> list[int]:
    for i in range(1, len(t), 2):
        if t[i] >= 15_000 and i >= 3:
            return t[: i + 1]
    return t


def decode(timings: list[int]) -> Decoded:
    f = first_frame(timings)
    if f and len(f) % 2 == 1:
        f = f + [MIN_GAP_US]
    marks, spaces = f[0::2], f[1::2]
    if len(marks) < 6:
        return _quantized(f)

    hdr = "-"
    body_m, body_s = marks, spaces
    unit = min(marks)
    if marks[0] > 2.5 * unit:
        hdr = None
        for hm, hs, name in KNOWN_HEADERS:
            if _close(marks[0], hm) and _close(spaces[0], hs):
                hdr = name
                break
        if hdr is None:
            hdr = f"{round(marks[0] / 250)}:{round(spaces[0] / 250)}"
        body_m, body_s = marks[1:], spaces[1:]

    # A pulse-distance frame ends with a stop mark whose "space" is the gap.
    pd_s = body_s[:-1]
    if len(body_m) >= 5 and _uniform(body_m) and pd_s and _bimodal_or_uniform(pd_s):
        bits = _threshold(pd_s, 2 * _median(body_m))
        return _make(hdr, "d", bits)
    # Pulse width (Sony): data in the marks, spaces uniform (ignore final gap).
    if len(body_m) >= 5 and _uniform(body_s[:-1]) and _bimodal_or_uniform(body_m):
        bits = _threshold(body_m, 1.5 * _median(body_s[:-1]))
        return _make(hdr, "w", bits)
    return _quantized(f)


def _uniform(xs: list[int]) -> bool:
    return max(xs) <= min(xs) * 1.8 and _split(xs) is None


def _split(xs: list[int]) -> float | None:
    """Threshold between two width clusters, or None when the widths form one cluster."""
    s = sorted(xs)
    best, cut = 1.0, None
    for a, b in zip(s, s[1:]):
        if a > 0 and b / a > best:
            best, cut = b / a, (a + b) / 2
    return cut if best >= 1.6 else None


def _bimodal_or_uniform(xs: list[int]) -> bool:
    cut = _split(xs)
    if cut is None:
        return max(xs) <= min(xs) * 1.8
    lo = [x for x in xs if x < cut]
    hi = [x for x in xs if x > cut]
    return max(lo) <= min(lo) * 1.8 and max(hi) <= min(hi) * 1.8 and max(hi) < min(lo) * 8


def _median(xs: list[int]) -> float:
    s = sorted(xs)
    return s[len(s) // 2]


def _threshold(xs: list[int], uniform_cut: float) -> list[int]:
    cut = _split(xs)
    if cut is None:
        # Every bit has the same width, so compare against the other half of the pulse.
        bit = 1 if _median(xs) > uniform_cut else 0
        return [bit] * len(xs)
    return [1 if x > cut else 0 for x in xs]


def _make(hdr: str, mode: str, bits: list[int]) -> Decoded:
    n = len(bits)
    val = sum(b << i for i, b in enumerate(bits))
    key = f"{hdr}{mode}{n}:{val:x}"
    codeset = None
    protocol = address = command = None
    if mode == "d" and n == 32 and hdr in ("N", "S", "P"):
        bs = [(val >> (8 * i)) & 0xFF for i in range(4)]
        codeset = f"{hdr}:{bs[0]:02x}{bs[1]:02x}"
        if hdr == "N":
            if bs[1] == inv(bs[0]) and bs[3] == inv(bs[2]):
                protocol, address, command = "NEC", bs[0], bs[2]
            else:
                protocol, address, command = "NECext", bs[0] | bs[1] << 8, bs[2] | bs[3] << 8
        elif hdr == "S" and bs[0] == bs[1] and bs[3] == inv(bs[2]):
            protocol, address, command = "Samsung32", bs[0], bs[2]
    elif mode == "d" and n == 48 and hdr == "K":
        codeset = f"K:{val & 0xFFFFF:05x}"
    elif mode == "w" and hdr == "Y" and n in (12, 15, 20):
        codeset = f"Y{n}:{val >> 7:x}"
    elif mode == "d" and hdr == "J" and n == 16:
        codeset = f"J:{val & 0xFF:02x}"
    elif mode == "d" and hdr == "-" and n in (15, 16):
        codeset = f"-{n}:{val & (0x1F if n == 15 else 0xFF):x}"
    elif mode == "d" and n >= 16:
        codeset = f"{hdr}{n}:{val & 0xFFFF:04x}"
    return Decoded(key, codeset, protocol, address, command)


def _quantized(f: list[int]) -> Decoded:
    body = f[:-1] if len(f) > 1 else f
    if not body:
        return Decoded("q:", None)
    unit = max(100, min(body))
    q = ".".join(str(round(t / unit)) for t in body[:120])
    return Decoded(f"q{round(unit / 50)}:{q}", None)
