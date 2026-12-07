"""Writes test WAVs: play them on the iPhone (Files app) with the dongle plugged in, at full volume,
pointed at the TV. If the TV reacts, the audio approach and that waveform mode are confirmed
before any app is installed.

    python tools/make_test_wavs.py [outdir]
"""
import math
import os
import struct
import sys
import wave

sys.path.insert(0, os.path.dirname(__file__))
from irproto import flipper_encode  # noqa: E402

RATE = 48_000

CODES = {
    "Samsung_power": ("Samsung32", 0x07, 0x02),
    "Samsung_volup": ("Samsung32", 0x07, 0x07),
    "LG_power": ("NEC", 0x04, 0x08),
    "LG_volup": ("NEC", 0x04, 0x02),
    "Sony_power": ("SIRC", 0x01, 0x15),
    "Sony_volup": ("SIRC", 0x01, 0x12),
    "Philips_power": ("RC6", 0x00, 0x0C),
    "Panasonic_power": ("Kaseikyo", 0x00200280, 0x3D0),
    "TCL_power": ("NECext", 0xC7EA, 0xE817),
    "TCL_RCA_power": ("RCA", 0x0F, 0x54),
    "Hisense_power": ("NECext", 0xBF00, 0xF20D),
}

MODES = ["antiphase", "same", "left"]


def render(timings, carrier, mode):
    tone = carrier / 2
    inc = 2 * math.pi * tone / RATE
    frames = bytearray()
    elapsed, pos, on = 0, 0, True
    total = round(sum(timings) * RATE / 1e6)
    for t in timings:
        elapsed += t
        end = min(total, round(elapsed * RATE / 1e6))
        phase = 0.0
        for _ in range(pos, end):
            s = int(math.sin(phase) * 32000) if on else 0
            if mode == "antiphase":
                left, right = s, -s
            elif mode == "same":
                left, right = s, s
            else:
                left, right = s, 0
            frames += struct.pack("<hh", left, right)
            phase += inc
        pos = max(pos, end)
        on = not on
    return frames


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "test-wavs")
    os.makedirs(out, exist_ok=True)
    silence = bytes(4 * RATE // 2)
    for name, (proto, addr, cmd) in CODES.items():
        code = flipper_encode(proto, addr, cmd)
        for mode in MODES:
            pcm = bytearray(silence)
            for _ in range(3):  # three presses, half a second apart
                pcm += render(code.press(), code.carrier, mode) + silence
            path = os.path.join(out, f"{name}_{mode}.wav")
            with wave.open(path, "wb") as w:
                w.setnchannels(2)
                w.setsampwidth(2)
                w.setframerate(RATE)
                w.writeframes(bytes(pcm))
    print(f"wrote {len(CODES) * len(MODES)} files to {os.path.normpath(out)}")


if __name__ == "__main__":
    main()
