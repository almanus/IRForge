"""Build the app's offline code database (codes.sqlite).

    python tools/build_db.py --flipper path/to/Flipper-IRDB [--irdb path/to/irdb] --out App/Resources/codes.sqlite

Sources
  * Flipper-IRDB (CC0). Its _Converted_/CSV folder is skipped: that conversion of irdb
    drops the inverted command byte (e.g. Samsung power is sent as 02 00 instead of 02 FD),
    so those codes never work. ACs are skipped too (not wanted in this app).
  * probonopd/irdb (optional, --irdb). Converted here with correct protocol rules.
    Its license requires an attribution notice and opening an issue on the irdb repo first.
"""
from __future__ import annotations

import argparse
import collections
import os
import re
import sqlite3
import sys

sys.path.insert(0, os.path.dirname(__file__))
from irproto import IRCode, decode, flipper_encode, irdb_encode, MIN_GAP_US  # noqa: E402

SCHEMA = """
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE brands(id INTEGER PRIMARY KEY, key TEXT UNIQUE, name TEXT);
CREATE TABLE remotes(
  id INTEGER PRIMARY KEY, category TEXT, brand_id INTEGER, model TEXT, comment TEXT, source TEXT);
CREATE TABLE signals(
  id INTEGER PRIMARY KEY, carrier INTEGER, repeats INTEGER, frame BLOB, repeat_frame BLOB,
  protocol TEXT, address INTEGER, command INTEGER, codeset TEXT);
CREATE TABLE buttons(remote_id INTEGER, signal_id INTEGER, button TEXT, label TEXT);
"""

INDEXES = """
CREATE INDEX buttons_button ON buttons(button, signal_id);
CREATE INDEX buttons_remote ON buttons(remote_id);
CREATE INDEX buttons_signal ON buttons(signal_id);
CREATE INDEX signals_codeset ON signals(codeset);
CREATE INDEX remotes_brand ON remotes(brand_id, category);
CREATE INDEX remotes_category ON remotes(category);
"""

# --- categories -----------------------------------------------------------------

FLIPPER_CATEGORIES = {
    "TVs": "tv", "Universal_TV_Remotes": "tv", "Monitors": "tv", "Touchscreen_Displays": "tv",
    "Digital_Signs": "tv", "Projectors": "projector", "SoundBars": "soundbar", "Speakers": "speaker",
    "Audio_and_Video_Receivers": "receiver", "Cable_Boxes": "settop", "Streaming_Devices": "settop",
    "DVB-T": "settop", "TV_Tuner": "settop", "Converters": "settop", "Blu-Ray": "player",
    "DVD_Players": "player", "VCR": "player", "Laserdisc": "player", "CD_Players": "player",
    "MiniDisc": "player", "Multimedia": "player", "Fans": "fan", "LED_Lighting": "lighting",
    "Heaters": "climate", "Humidifiers": "climate", "Air_Purifiers": "climate",
    "Fireplaces": "climate", "Dust_Collectors": "climate", "Cameras": "camera", "CCTV": "camera",
    "Toys": "toy",
}
SKIP_FLIPPER = {"ACs", ".git", ".github"}

CATEGORY_KEYWORDS = [
    ("skip", r"air ?con|a/?c\b|aircon|climat"),
    ("settop", r"satellite|cable|set ?top|\bstb\b|dvr|pvr|tivo|iptv|dvb|freeview|sky|streamer|"
               r"media ?player|roku|apple ?tv|fire ?tv|decoder|converter"),
    ("projector", r"projector|beamer"),
    ("soundbar", r"sound ?bar"),
    ("receiver", r"receiver|amplifier|\bamp\b|tuner|preamp|surround|home ?theat"),
    ("player", r"dvd|blu-?ray|vcr|video ?disc|laser ?disc|\bcd\b|cassette|tape|minidisc|"
               r"mini ?system|hifi|hi-fi|stereo|\bmd\b|video ?recorder|\bbd\b"),
    ("speaker", r"speaker"),
    ("tv", r"\btv\b|television|tft|lcd|plasma|monitor|display|\bled\b ?tv"),
    ("fan", r"\bfan\b"),
    ("lighting", r"light|lamp|led strip|bulb"),
    ("camera", r"camera|camcorder"),
]


def category_from_text(text: str) -> str:
    t = text.lower().replace("_", " ")
    for cat, pattern in CATEGORY_KEYWORDS:
        if re.search(pattern, t):
            return cat
    return "other"


# --- buttons ----------------------------------------------------------------------

_BUTTON_SYNONYMS = {
    "power": ["power", "pwr", "power toggle", "on off", "onoff", "on/off", "standby", "power standby",
              "power onoff", "power on off", "stby", "tv power", "power tv", "pow"],
    "power_on": ["power on", "poweron", "on", "pwr on", "discrete on", "power on discrete"],
    "power_off": ["power off", "poweroff", "off", "pwr off", "discrete off", "power off discrete"],
    "vol_up": ["vol up", "volup", "vol+", "vol +", "volume up", "volume+", "volume +", "v+", "vol plus",
               "vol_up", "vup", "vol right", "volume plus", "vol u"],
    "vol_down": ["vol dn", "vol down", "voldown", "voldn", "vol-", "vol -", "volume down", "volume-",
                 "volume -", "v-", "vol minus", "vdown", "vol left", "volume minus", "vol d"],
    "mute": ["mute", "muting", "audio mute", "sound off"],
    "ch_up": ["ch next", "ch up", "chup", "ch+", "ch +", "channel up", "channel+", "channel +", "p+",
              "prog+", "prog up", "program up", "page up", "chan up", "ch plus", "cup"],
    "ch_down": ["ch prev", "ch down", "chdown", "ch dn", "ch-", "ch -", "channel down", "channel-",
                "channel -", "p-", "prog-", "prog down", "program down", "page down", "chan down",
                "ch minus", "cdown"],
    "input": ["input", "source", "src", "tv/av", "av", "input select", "tv av", "av/tv", "inputs"],
    "menu": ["menu", "setup"],
    "home": ["home", "smart hub", "smarthub", "smart"],
    "back": ["back", "return", "ret", "previous", "prev menu"],
    "exit": ["exit", "close"],
    "ok": ["ok", "enter", "select", "confirm", "sel"],
    "up": ["up", "cursor up", "arrow up", "nav up"],
    "down": ["down", "cursor down", "arrow down", "nav down"],
    "left": ["left", "cursor left", "arrow left", "nav left"],
    "right": ["right", "cursor right", "arrow right", "nav right"],
    "info": ["info", "display", "disp", "information"],
    "guide": ["guide", "epg"],
    "play": ["play"],
    "pause": ["pause"],
    "play_pause": ["play pause", "play/pause", "playpause"],
    "stop": ["stop"],
    "rewind": ["rewind", "rew", "fr", "fast rewind", "<<"],
    "forward": ["fast forward", "ff", "fwd", "forward", ">>", "fast fwd"],
    "next": ["next", "skip next", "skip+", ">>|"],
    "prev": ["prev", "skip prev", "skip-", "|<<", "previous track"],
    "record": ["record", "rec"],
    "netflix": ["netflix"],
    "youtube": ["youtube"],
    "sleep": ["sleep", "timer"],
    "red": ["red"], "green": ["green"], "yellow": ["yellow"], "blue": ["blue"],
    "subtitle": ["subtitle", "subtitles", "sub", "cc", "subt"],
    "settings": ["settings", "tools", "options"],
}
_BUTTON_LOOKUP: dict[str, str] = {}
for canon, names in _BUTTON_SYNONYMS.items():
    for n in names:
        _BUTTON_LOOKUP[re.sub(r"[\s_]+", " ", n.lower()).strip()] = canon


def canonical_button(label: str) -> str:
    t = re.sub(r"[\s_\-]+", " ", label.lower()).strip()
    t = re.sub(r"^(key|btn|button|kp|ir|tv|remote) ", "", t)
    if t in _BUTTON_LOOKUP:
        return _BUTTON_LOOKUP[t]
    t2 = t.replace(" ", "")
    for k, v in _BUTTON_LOOKUP.items():
        if k.replace(" ", "") == t2:
            return v
    m = re.fullmatch(r"(?:num|digit|number|no|n)? ?(\d)", t)
    if m:
        return "digit_" + m.group(1)
    return "other"


# --- storage helpers -----------------------------------------------------------------

def varints(values: list[int]) -> bytes:
    out = bytearray()
    for v in values:
        v = max(0, int(v))
        while True:
            b = v & 0x7F
            v >>= 7
            if v:
                out.append(b | 0x80)
            else:
                out.append(b)
                break
    return bytes(out)


class Builder:
    def __init__(self, path: str) -> None:
        if os.path.exists(path):
            os.remove(path)
        self.db = sqlite3.connect(path)
        self.db.executescript(SCHEMA)
        self.brands: dict[str, int] = {}
        self.brand_names: dict[str, collections.Counter] = collections.defaultdict(collections.Counter)
        self.sig_ids: dict[str, int] = {}
        self.stats = collections.Counter()

    def brand_id(self, name: str) -> int:
        name = name.strip().replace("_", " ")
        key = re.sub(r"[^a-z0-9]", "", name.lower()) or "unknown"
        self.brand_names[key][name] += 1
        if key not in self.brands:
            cur = self.db.execute("INSERT INTO brands(key, name) VALUES(?, ?)", (key, name))
            self.brands[key] = cur.lastrowid
        return self.brands[key]

    def remote(self, category: str, brand: str, model: str, comment: str, source: str) -> int:
        cur = self.db.execute(
            "INSERT INTO remotes(category, brand_id, model, comment, source) VALUES(?,?,?,?,?)",
            (category, self.brand_id(brand), model, comment, source))
        self.stats["remotes"] += 1
        return cur.lastrowid

    def signal(self, code: IRCode, protocol: str | None = None, address: int | None = None,
               command: int | None = None) -> int | None:
        frame = list(code.frame)
        if len(frame) % 2:
            frame.append(MIN_GAP_US)
        frame[-1] = max(frame[-1], MIN_GAP_US)
        if len(frame) < 4 or sum(frame) * code.repeats > 1_500_000 or min(frame) <= 0:
            self.stats["rejected"] += 1
            return None
        d = decode(frame)
        sid = self.sig_ids.get(d.key)
        if sid is not None:
            self.stats["deduped"] += 1
            return sid
        if protocol is None and d.protocol:
            protocol, address, command = d.protocol, d.address, d.command
        cur = self.db.execute(
            "INSERT INTO signals(carrier, repeats, frame, repeat_frame, protocol, address, command, codeset)"
            " VALUES(?,?,?,?,?,?,?,?)",
            (int(code.carrier), code.repeats, varints(frame),
             varints(code.repeat_frame) if code.repeat_frame else None,
             protocol, address, command, d.codeset))
        self.sig_ids[d.key] = cur.lastrowid
        self.stats["signals"] += 1
        return cur.lastrowid

    def button(self, remote_id: int, signal_id: int, label: str) -> None:
        self.db.execute("INSERT INTO buttons(remote_id, signal_id, button, label) VALUES(?,?,?,?)",
                        (remote_id, signal_id, canonical_button(label), label.strip()[:40]))
        self.stats["buttons"] += 1

    def infer_categories(self) -> None:
        """Give uncategorised remotes the category of the remotes they share codes with."""
        self.db.execute("CREATE INDEX tmp_bs ON buttons(signal_id, remote_id)")
        rows = self.db.execute("""
            SELECT b1.remote_id, r2.category, COUNT(DISTINCT b1.signal_id)
            FROM remotes r1
            JOIN buttons b1 ON b1.remote_id = r1.id
            JOIN buttons b2 ON b2.signal_id = b1.signal_id AND b2.remote_id <> b1.remote_id
            JOIN remotes r2 ON r2.id = b2.remote_id AND r2.category <> 'other'
            WHERE r1.category = 'other'
            GROUP BY 1, 2""").fetchall()
        votes: dict[int, collections.Counter] = collections.defaultdict(collections.Counter)
        for rid, cat, n in rows:
            votes[rid][cat] += n
        changed = 0
        for rid, c in votes.items():
            (cat, n), total = c.most_common(1)[0], sum(c.values())
            if n >= 3 and n >= 0.6 * total:
                self.db.execute("UPDATE remotes SET category=? WHERE id=?", (cat, rid))
                changed += 1
        self.db.execute("DROP INDEX tmp_bs")
        self.stats["categories_inferred"] = changed

    def finish(self, sources: list[str]) -> None:
        for key, bid in self.brands.items():
            names = self.brand_names[key]
            # Prefer a mixed-case spelling ("Samsung") over all caps ("SAMSUNG").
            best = sorted(names.items(), key=lambda kv: (kv[0].isupper(), -kv[1]))[0][0]
            self.db.execute("UPDATE brands SET name=? WHERE id=?", (best, bid))
        # Remotes that ended up with no usable signals are noise in search results.
        self.db.execute("DELETE FROM remotes WHERE id NOT IN (SELECT DISTINCT remote_id FROM buttons)")
        self.infer_categories()
        self.db.executescript(INDEXES)
        self.db.execute("ALTER TABLE remotes ADD COLUMN button_count INTEGER")
        self.db.execute("UPDATE remotes SET button_count = "
                        "(SELECT COUNT(*) FROM buttons WHERE buttons.remote_id = remotes.id)")
        self.db.execute("INSERT INTO meta VALUES('sources', ?)", (", ".join(sources),))
        self.db.execute("INSERT INTO meta VALUES('schema', '2')")
        self.db.commit()
        self.db.execute("VACUUM")
        self.db.close()


# --- Flipper .ir files -----------------------------------------------------------------

def parse_ir_file(text: str) -> tuple[list[str], list[dict[str, str]]]:
    comments: list[str] = []
    blocks: list[dict[str, str]] = []
    cur: dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("#"):
            c = line.lstrip("#").strip()
            if not blocks and not cur and c and not c.lower().startswith(("autogenerated", "http")):
                comments.append(c)
            if cur:
                blocks.append(cur)
                cur = {}
            continue
        if ":" not in line:
            continue
        k, v = line.split(":", 1)
        k, v = k.strip().lower(), v.strip()
        if k == "name" and cur:
            blocks.append(cur)
            cur = {}
        cur[k] = v
    if cur:
        blocks.append(cur)
    return comments, [b for b in blocks if "name" in b and "type" in b]


def le_int(hexbytes: str) -> int:
    bs = [int(x, 16) for x in hexbytes.split()]
    return sum(b << (8 * i) for i, b in enumerate(bs))


def code_from_block(b: dict[str, str]) -> tuple[IRCode | None, str | None, int | None, int | None]:
    if b["type"] == "parsed":
        try:
            proto, addr, cmd = b["protocol"], le_int(b["address"]), le_int(b["command"])
        except (KeyError, ValueError):
            return None, None, None, None
        return flipper_encode(proto, addr, cmd), proto, addr, cmd
    if b["type"] == "raw":
        try:
            data = [int(x) for x in b["data"].split()]
            freq = int(float(b.get("frequency", "38000")))
        except (KeyError, ValueError):
            return None, None, None, None
        if not data:
            return None, None, None, None
        return IRCode(freq, data), None, None, None
    return None, None, None, None


def import_flipper(bld: Builder, root: str) -> None:
    for dirpath, dirnames, filenames in os.walk(root):
        rel = os.path.relpath(dirpath, root).replace(os.sep, "/")
        parts = [] if rel == "." else rel.split("/")
        if parts and (parts[0] in SKIP_FLIPPER or parts[:2] == ["_Converted_", "CSV"]):
            dirnames[:] = []
            continue
        for fn in filenames:
            if not fn.endswith(".ir"):
                continue
            path = os.path.join(dirpath, fn)
            with open(path, encoding="utf-8", errors="replace") as fh:
                comments, blocks = parse_ir_file(fh.read())
            if not blocks:
                continue
            stem = fn[:-3]
            if parts and parts[0] == "_Converted_":
                # _Converted_/<Pronto|IR_Plus|Other>/<letter>/<Brand>/.../<model>.ir
                brand = parts[3] if len(parts) > 3 else stem.split("_")[0]
                category = category_from_text(" ".join(parts[4:] + [stem] + comments))
                source = "flipper-" + parts[1].lower() if len(parts) > 1 else "flipper"
            elif parts:
                brand = parts[1] if len(parts) > 1 else stem.split("_")[0]
                category = FLIPPER_CATEGORIES.get(parts[0]) or category_from_text(
                    " ".join(parts + [stem] + comments))
                source = "flipper"
            else:
                continue
            if category == "skip":
                continue
            model = stem
            if model.lower().startswith(brand.lower()):
                model = model[len(brand):].lstrip("_- ")
            model = model.replace("_", " ").strip() or brand
            rid = bld.remote(category, brand, model, " / ".join(comments)[:200], source)
            for b in blocks:
                code, proto, addr, cmd = code_from_block(b)
                if code is None:
                    bld.stats["unsupported"] += 1
                    continue
                sid = bld.signal(code, proto, addr, cmd)
                if sid is not None:
                    bld.button(rid, sid, b["name"])


# --- probonopd/irdb CSV --------------------------------------------------------------------

def import_irdb(bld: Builder, root: str) -> None:
    codes = os.path.join(root, "codes")
    for dirpath, _, filenames in os.walk(codes):
        rel = os.path.relpath(dirpath, codes).replace(os.sep, "/").split("/")
        if len(rel) < 2:
            continue
        brand, devtype = rel[0], rel[1]
        for fn in filenames:
            if not fn.endswith(".csv"):
                continue
            if devtype.startswith("Unknown_"):
                model = devtype[len("Unknown_"):]
                category = category_from_text(model)
            else:
                model, category = f"{devtype} {fn[:-4]}", category_from_text(devtype)
            if category == "skip":
                continue
            rows = []
            with open(os.path.join(dirpath, fn), encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    cols = line.rstrip("\n").split(",")
                    if len(cols) < 5 or cols[0] == "functionname":
                        continue
                    # functionname may contain commas; the last four columns are fixed.
                    name, proto, d, s, f = ",".join(cols[:-4]), *cols[-4:]
                    rows.append((name, proto, d, s, f))
            if not rows:
                continue
            rid = bld.remote(category, brand, model, devtype.replace("_", " "), "irdb")
            for name, proto, d, s, f in rows:
                try:
                    code = irdb_encode(proto, int(d), int(s), int(f))
                except ValueError:
                    code = None
                if code is None:
                    bld.stats["unsupported"] += 1
                    continue
                sid = bld.signal(code)
                if sid is not None:
                    bld.button(rid, sid, name)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--flipper", required=True)
    ap.add_argument("--irdb")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    bld = Builder(args.out)
    sources = ["Flipper-IRDB (CC0)"]
    import_flipper(bld, args.flipper)
    if args.irdb:
        import_irdb(bld, args.irdb)
        sources.append("irdb by Simon Peter and contributors")
    bld.finish(sources)
    size = os.path.getsize(args.out) / 1e6
    print(dict(bld.stats), f"{size:.1f} MB")


if __name__ == "__main__":
    main()
