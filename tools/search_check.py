"""Python mirror of App/Data/ModelSearch.swift for checking search quality on the real database.

    python tools/search_check.py App/Resources/codes.sqlite "samsung tv" "KD-65X85J" "samsng"
"""
import re, sqlite3, sys
from collections import Counter

def alnum(s): return re.sub(r'[^A-Z0-9]', '', s.upper())

def family(m):
    s = alnum(m)
    if re.match(r'^[0-9]{2}(?=[A-Z])', s): s = s[2:]
    else:
        mm = re.match(r'^([A-Z]{2,4})[0-9]{2}(?=[A-Z])', s)
        if mm: s = mm.group(1) + s[len(mm.group(0)):]
    return re.sub(r'(?<=[0-9])[A-Z]{1,4}$', '', s)

CATEGORY_WORDS = {
    'tv': 'tv', 'tvs': 'tv', 'television': 'tv', 'telly': 'tv', 'monitor': 'tv', 'fernseher': 'tv',
    'projector': 'projector', 'beamer': 'projector', 'soundbar': 'soundbar', 'speaker': 'speaker',
    'speakers': 'speaker', 'receiver': 'receiver', 'amp': 'receiver', 'amplifier': 'receiver', 'avr': 'receiver',
    'box': 'settop', 'stb': 'settop', 'cable': 'settop', 'satellite': 'settop', 'streamer': 'settop',
    'dvd': 'player', 'bluray': 'player', 'blu-ray': 'player', 'player': 'player', 'vcr': 'player', 'cd': 'player',
    'fan': 'fan', 'light': 'lighting', 'lights': 'lighting', 'lamp': 'lighting', 'heater': 'climate',
    'purifier': 'climate', 'humidifier': 'climate', 'camera': 'camera', 'remote': None, 'control': None,
}
PREFIX_BRANDS = {'QN': 'samsung', 'UN': 'samsung', 'UE': 'samsung', 'GQ': 'samsung', 'BN59': 'samsung',
                 'KD': 'sony', 'KDL': 'sony', 'XR': 'sony', 'XBR': 'sony', 'OLED': 'lg', 'AKB': 'lg'}

def lev(a, b, cap):
    if abs(len(a) - len(b)) > cap: return cap + 1
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i] + [0] * len(b)
        for j, cb in enumerate(b, 1):
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb))
        if min(cur) > cap: return cap + 1
        prev = cur
    return prev[-1]

class Search:
    def __init__(self, remotes):
        self.r = remotes
        self.mk = [alnum(x['model']) for x in remotes]
        self.fk = [family(x['model']) for x in remotes]
        self.hay = [alnum(x['comment']) for x in remotes]
        self.bykey = {}
        for x in remotes: self.bykey.setdefault(alnum(x['brand']).lower(), set()).add(x['bid'])
        self.brand_rank = [k for k, _ in Counter(alnum(x['brand']).lower() for x in remotes).most_common()]

    def parse(self, query):
        toks = [t for t in re.split(r'[\s,/]+', query.strip()) if t]
        used, bids, cat, guessed = set(), set(), None, False
        for i, t in enumerate(toks):
            k = t.lower()
            if k in CATEGORY_WORDS:
                used.add(i)
                if CATEGORY_WORDS[k] and cat is None: cat = CATEGORY_WORDS[k]
            elif k == 'sound' and i + 1 < len(toks) and toks[i + 1].lower() == 'bar':
                used |= {i, i + 1}; cat = cat or 'soundbar'
        for L in (3, 2, 1):
            for st in range(0, len(toks) - L + 1):
                rng = set(range(st, st + L))
                if used & rng: continue
                key = alnum(''.join(toks[st:st + L])).lower()
                if key in self.bykey: bids |= self.bykey[key]; used |= rng
        if not bids:  # typo or still typing: prefix / fuzzy on letter-only tokens
            for i, t in enumerate(toks):
                k = alnum(t).lower()
                if i in used or len(k) < 3 or not k.isalpha(): continue
                cap = 1 if len(k) <= 6 else 2
                best = next((key for key in self.brand_rank if key.startswith(k)), None)
                if best is None and len(k) >= 4:
                    best = next((key for key in self.brand_rank if lev(k, key, cap) <= cap), None)
                if best:
                    bids |= self.bykey[best]; used.add(i); guessed = True
        model = [t for i, t in enumerate(toks) if i not in used]
        return bids, cat, model, guessed

    def score(self, i, q, qf, brand=False):
        m = self.mk[i]
        if not q: return 0, None
        if m == q: return 100, 'exact'
        best = (0, None)
        if len(q) >= 2 and m.startswith(q): best = max(best, (min(95, 50 + 3 * len(q)), 'contains'))
        if len(q) >= 3 and q in m: best = max(best, (max(45, 80 * len(q) / len(m)), 'contains'))
        if len(m) >= 4 and m in q: best = max(best, (max(45, 80 * len(m) / len(q)), 'contains'))
        if best[0]: return best
        if len(qf) >= 3 and self.fk[i] == qf: return 70, 'family'
        if len(q) >= 4 and q in self.hay[i]: return 55, 'contains'
        c = 0
        for a, b in zip(m, q):
            if a != b: break
            c += 1
        if c >= 4: return 30 + c, 'partial'
        if c >= 2 and brand: return 10 + c, 'partial'
        return 0, None

    def search(self, query, category=None, limit=60):
        bids, cat, model, guessed = self.parse(query)
        category = category or cat
        q = alnum(''.join(model)); qf = family(''.join(model))
        tokens = [alnum(t) for t in model if len(alnum(t)) >= 3]
        if not q and not bids and not category: return []
        inferred = set()
        if not bids and q:
            alpha = re.match(r'^[A-Z]+', q)
            if alpha:
                pre = alpha.group(0)
                for n in (4, 3, 2):
                    if len(pre) >= n and pre[:n] in PREFIX_BRANDS:
                        inferred = self.bykey.get(PREFIX_BRANDS[pre[:n]], set()); break
        res = []
        for i, r in enumerate(self.r):
            if category and r['cat'] not in (category, 'other'): continue
            bm = r['bid'] in bids
            if bids and not bm: continue
            sc, match = self.score(i, q, qf, bm)
            if len(tokens) > 1:
                for t in tokens:
                    s2, m2 = self.score(i, t, family(t), bm)
                    if s2 * 0.9 > sc: sc, match = s2 * 0.9, m2
            if match is None and (bm or r['bid'] in inferred or (not q and not bids)):
                match = 'brand'
                sc = 1 + (1 if r['cat'] == (category or 'tv') else 0) + min(r['buttons'], 60) / 100
            if match is None: continue
            if bm: sc += 5
            if r['bid'] in inferred: sc += 3
            if category and r['cat'] == 'other': sc -= 3
            res.append((sc, match, r, i))
        res.sort(key=lambda x: (-x[0], -x[2]['buttons'], x[2]['model']))
        seen, out = set(), []
        for x in res:
            key = (x[2]['bid'], self.mk[x[3]])
            if key in seen: continue
            seen.add(key); out.append(x)
            if len(out) >= limit: break
        return out

def load(path):
    db = sqlite3.connect(path)
    brands = {i: n for i, n in db.execute("select id,name from brands")}
    rows = db.execute("""select r.id, r.category, r.brand_id, r.model, r.comment,
                         r.button_count from remotes r""").fetchall()
    return [dict(id=a, cat=b, bid=c, brand=brands[c], model=d, comment=e, buttons=f) for a, b, c, d, e, f in rows]

if __name__ == '__main__':
    s = Search(load(sys.argv[1]))
    for q in sys.argv[2:]:
        out = s.search(q)
        print(f"\n### {q!r}  parse={s.parse(q)[1:]}  total={len(out)}")
        for sc, m, r, _ in out[:6]:
            print(f"   {sc:6.1f} {m:8s} {r['cat']:9s} {r['brand']} | {r['model']} | {r['buttons']} btns")
