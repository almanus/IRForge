"""Run: python -m pytest tools/  (or python tools/test_irproto.py)"""
import random

from irproto import decode, flipper_encode, irdb_encode, pronto_decode


def test_nec_matches_textbook_frame():
    # LG TV power: NEC address 0x04, command 0x08 -> bytes 04 FB 08 F7, LSB first.
    code = flipper_encode("NEC", 0x04, 0x08)
    f = code.frame
    assert f[:2] == [9000, 4500]
    bits = [1 if f[i] > 1000 else 0 for i in range(3, 3 + 64, 2)]
    value = sum(b << i for i, b in enumerate(bits))
    assert value == 0xF708FB04
    assert f[2 + 64] == 560                      # stop mark
    assert sum(f) == 110_000                     # padded to the NEC repeat period
    d = decode(f)
    assert (d.protocol, d.address, d.command) == ("NEC", 0x04, 0x08)


def test_samsung_and_irdb_necx2_are_the_same_signal():
    # Flipper "Samsung32 07/02" and irdb "NECx2 7,7,2" are both Samsung TV power.
    a = decode(flipper_encode("Samsung32", 0x07, 0x02).frame)
    b = decode(irdb_encode("NECx2", 7, 7, 2).frame)
    assert a.key == b.key
    assert (a.protocol, a.address, a.command) == ("Samsung32", 7, 2)


def test_nec_flipper_and_irdb_dedupe():
    a = decode(flipper_encode("NEC", 0x20, 0x10).frame)
    b = decode(irdb_encode("NEC1", 0x20, -1, 0x10).frame)
    assert a.key == b.key


def test_necext_from_irdb_subdevice():
    d = decode(irdb_encode("NEC1", 0x01, 0x08, 0x27).frame)
    assert (d.protocol, d.address, d.command) == ("NECext", 0x0801, 0xD827)


def test_jittered_raw_capture_dedupes_with_parsed():
    rnd = random.Random(1)
    clean = flipper_encode("NECext", 0xBF00, 0xF20D).frame
    for _ in range(20):
        noisy = [max(50, t + rnd.randint(-120, 120)) for t in clean]
        assert decode(noisy).key == decode(clean).key


def test_sony_widths():
    f = flipper_encode("SIRC", 0x01, 0x15).frame
    assert f[0] == 2400 and sum(f) == 45_000
    d = decode(f)
    assert d.key.startswith("Yw12:")
    assert d.codeset == "Y12:1"
    assert flipper_encode("SIRC", 1, 0x15).repeats == 3
    assert decode(irdb_encode("Sony12", 1, -1, 0x15).frame).key == d.key


def test_rc5_manchester():
    f = flipper_encode("RC5", 0x00, 0x0C).frame
    # starts with a mark, all durations are 1 or 2 half-bits, padded to 114 ms
    assert all(t in (889, 1778) for t in f[:-1])
    assert sum(f) == 114_000
    assert decode(f).key == decode(irdb_encode("RC5", 0, -1, 0x0C).frame).key


def test_rc6_header_and_toggle():
    f = flipper_encode("RC6", 0x00, 0x0C).frame
    assert f[0] == 2666 and f[1] == 889
    assert set(f[2:-1]) <= {444, 888, 889, 1333, 1777}


def test_kaseikyo_checksum_layout():
    # Panasonic TV power: vendor 0x2002, genre 0x80? -> encode/decode consistency only
    f = flipper_encode("Kaseikyo", 0x00200280, 0x3D).frame
    d = decode(f)
    assert d.key.startswith("Kd48:")
    v = int(d.key.split(":")[1], 16)
    bs = [(v >> (8 * i)) & 0xFF for i in range(6)]
    assert bs[0] == 0x02 and bs[1] == 0x20
    assert bs[5] == bs[2] ^ bs[3] ^ bs[4]


def test_panasonic_irdb_checksum():
    f = irdb_encode("Panasonic", 128, 0, 61).frame
    d = decode(f)
    v = int(d.key.split(":")[1], 16)
    bs = [(v >> (8 * i)) & 0xFF for i in range(6)]
    assert bs == [0x02, 0x20, 128, 0, 61, 128 ^ 0 ^ 61]


def test_pronto_learned():
    # NEC-ish learned code, carrier word 0x006D -> ~38 kHz
    p = "0000 006D 0002 0000 0157 00AC 0015 0689"
    c = pronto_decode(p)
    assert 37_500 < c.carrier < 38_500
    assert abs(c.frame[0] - 9000) < 60


def test_every_frame_alternates_and_ends_with_gap():
    codes = [flipper_encode(p, 0x12, 0x34) for p in
             ("NEC", "NECext", "NEC42", "Samsung32", "SIRC", "SIRC15", "SIRC20", "RC5", "RC5X",
              "RC6", "Kaseikyo", "RCA", "Pioneer")]
    codes += [irdb_encode(p, 5, -1, 9) for p in
              ("NEC1", "NEC2", "NECx2", "Sony20", "JVC", "Panasonic", "Denon", "Sharp", "RCA",
               "Mitsubishi", "Aiwa")]
    for c in codes:
        assert c is not None
        assert len(c.frame) % 2 == 0, c
        assert all(t > 0 for t in c.frame)
        assert c.frame[-1] >= 20_000


if __name__ == "__main__":
    import sys
    failures = 0
    for name, fn in list(globals().items()):
        if name.startswith("test_"):
            try:
                fn()
                print("ok  ", name)
            except Exception as e:  # noqa: BLE001
                failures += 1
                print("FAIL", name, repr(e))
    sys.exit(1 if failures else 0)
