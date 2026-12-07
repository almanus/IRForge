"""Writes Tests/IRForgeTests/golden.json: Python encoder output the Swift encoder must match."""
import json
import os
import random
import sys

sys.path.insert(0, os.path.dirname(__file__))
from irproto import flipper_encode, pronto_decode  # noqa: E402

PROTOCOLS = ["NEC", "NECext", "NEC42", "NEC42ext", "Samsung32", "SIRC", "SIRC15", "SIRC20",
             "RC5", "RC5X", "RC6", "Kaseikyo", "RCA", "Pioneer"]


def main() -> None:
    rnd = random.Random(42)
    cases = []
    for p in PROTOCOLS:
        for _ in range(6):
            address = rnd.getrandbits(32 if p == "Kaseikyo" else 16)
            command = rnd.getrandbits(16)
            code = flipper_encode(p, address, command)
            cases.append({"protocol": p, "address": address, "command": command,
                          "carrier": code.carrier, "frame": code.frame, "repeats": code.repeats,
                          "repeat_frame": code.repeat_frame})
    pronto = "0000 006D 0022 0002 0157 00AC 0015 0016 0015 0041 0015 0016 0015 0016 0015 0016 " \
             "0015 0016 0015 0016 0015 0016 0015 0041 0015 0016 0015 0041 0015 0041 0015 0041 " \
             "0015 0041 0015 0041 0015 0041 0015 0016 0015 0016 0015 0041 0015 0016 0015 0016 " \
             "0015 0016 0015 0016 0015 0016 0015 0041 0015 0041 0015 0016 0015 0041 0015 0041 " \
             "0015 0041 0015 0041 0015 0041 0015 0689 0157 0056 0015 0E94"
    p = pronto_decode(pronto)
    out = {"flipper": cases,
           "pronto": {"text": pronto, "carrier": p.carrier, "frame": p.frame, "repeat_frame": p.repeat_frame}}
    path = os.path.join(os.path.dirname(__file__), "..", "Tests", "IRForgeTests", "golden.json")
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        json.dump(out, fh, indent=1)
    print(f"wrote {len(cases)} cases to {os.path.normpath(path)}")


if __name__ == "__main__":
    main()
