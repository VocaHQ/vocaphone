#!/usr/bin/env python3
"""Writes the keyboards' word list and next-word tables:

    assets/keyboard/en.txt            words, most common first
    assets/keyboard/en-bigrams.txt    what follows a word
    assets/keyboard/en-trigrams.txt   what follows two words, where that changes the answer

    uv run --with-requirements tools/suggestions/requirements.txt python tools/suggestions/build.py
    ... build.py --check                         # rebuild and fail if a file is stale
    python3 tools/suggestions/build.py --lint    # offline, standard library: CI runs this

A build downloads about 900 MB once, into ~/.cache/vocaphone/suggestions, and
every download must match its SHA-256 in `CORPORA`. See README.md for the
sources, their licences and what is filtered out.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import itertools
import json
import os
import re
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
KEYBOARD = ROOT / "assets" / "keyboard"
WORDS, BIGRAMS, TRIGRAMS = (KEYBOARD / n for n in ("en.txt", "en-bigrams.txt", "en-trigrams.txt"))
CACHE = Path.home() / ".cache" / "vocaphone" / "suggestions"

CORPORA = {
    # Everyday sentences written by Tatoeba contributors, CC BY 2.0 FR, as packaged by OPUS.
    "tatoeba-en.txt.gz": ("https://object.pouta.csc.fi/OPUS-Tatoeba/v2023-04-12/mono/en.txt.gz",
                         "a32c5500cd76b9479859764fb78537a4b9b53fab8fa3bdc0fc04dd70f28bf29b"),
    # SODA: everyday conversations, written by a language model. CC BY 4.0, Allen Institute for AI.
    "soda-train.parquet": (
        "https://huggingface.co/datasets/allenai/soda/resolve/"
        "fdc848ab0183208ea7808206c91c724414d0a071/train.parquet",
        "b21314575fdc4cbf9fc74f7af4854d55fba8cc9ba72f2f3791ae2df8b23032c4"),
    # Taskmaster 1 and 2: people ordering food, booking travel, talking films. CC BY 4.0, Google.
    **{f"taskmaster-{Path(name).name}.json": (
        "https://raw.githubusercontent.com/google-research-datasets/Taskmaster/"
        f"d92cb6af3005f1dc09c39e75e7daf4a04905e00b/{name}.json", digest) for name, digest in {
        "TM-1-2019/self-dialogs": "1e590ed0ccee279e40c2fb9e083d3b9417477c6bfe35ce5b2277167698dd858d",
        "TM-1-2019/woz-dialogs": "cd3bc4e968487315d412c044d30af2bf0a4b33c3ef8b74c589f1e1fa832bf72f",
        "TM-2-2020/data/flights": "86b37b5ae25f530fd18ced78800d30c3b54f7b34bb208ecb51842718f04e760b",
        "TM-2-2020/data/food-ordering": "0a042e566a816a5d0abebe6f7e8cfd6abaa89729ffc42f433d327df7342b12f8",
        "TM-2-2020/data/hotels": "975b0242f1e37ea1ab94ccedd7e0d6ee5831599d5df1f16143e71110d6c6006a",
        "TM-2-2020/data/movies": "6f67c9a1f04abc111186e5bcfbe3050be01d0737fd6422901402715bc1f3dd0d",
        "TM-2-2020/data/music": "e5db60d6576fa010bef87a70a8b371d293d48cde8524c1d3ed7c3022f079d95d",
        "TM-2-2020/data/restaurant-search": "fb9735f89e7ebc7c877f976da4c30391af6a6277991b597c0755564657ff8f47",
        "TM-2-2020/data/sports": "8191531bfa5a8426b1508c396ab9886a19c7c620b443c436ec10d8d4708d0eac",
    }.items()},
}
# How much each source counts, as a share of all words.
WEIGHTS = {"tatoeba": 0.45, "soda": 0.45, "taskmaster": 0.1}

LIST_SIZE = 20_000
# A word's place in the list is its share of the conversations above, mixed
# with wordfreq's (books, news, web, subtitles and social media).
CONVERSATION_SHARE = 0.7
BIGRAM_CONTEXTS, BIGRAM_NEXT = 6_000, 10
TRIGRAM_CONTEXTS, TRIGRAM_NEXT = 15_000, 3
# A follower less likely than this is noise.
MIN_SHARE = 0.004
START, ANY = "<s>", "<*>"

CONTRACTIONS = """
i'm i'll i've i'd you're you'll you've you'd he's he'll he'd she's she'll she'd it's it'll it'd we're we'll we've we'd
they're they'll they've they'd that's that'll that'd there's there'll here's what's what're what'll who's who'll who'd
where's when's why's how's let's don't doesn't didn't can't couldn't won't wouldn't shouldn't isn't aren't wasn't weren't
hasn't haven't hadn't mustn't needn't ain't y'all could've would've should've might've o'clock ma'am
""".split()
# Spellings without the apostrophe that are words of their own; the rest of
# them never enter the list.
ALSO_WORDS = {"ill", "id", "well", "were", "wed", "hell", "shell", "its", "lets"}
# A slip away from an ordinary word, and typed on purpose: listed last if they
# are not common enough to be listed anyway, so space leaves them alone. The
# chat and tech words of en-spelling.txt ("omw", "hehe") join them.
TYPED_ON_PURPOSE = "hes shes theres heres hows whos itll thatll shouldve couldve wouldve yall anyways sry txt tonite".split()

# Names the next-word tables may offer, as they are written.
OFFERED_NAMES = {w.lower(): w for w in """
Monday Tuesday Wednesday Thursday Friday Saturday Sunday January February April June July August September October
November December Christmas Easter Halloween Thanksgiving English French Spanish German Italian Chinese Japanese Indian
American British European Mexican Thai Korean Greek America England London Paris Europe India Japan China Canada Australia
Germany France Italy Spain Mexico Boston Chicago York Angeles Francisco Vegas California Texas Florida Google Facebook
Netflix Uber Zoom Instagram YouTube WhatsApp Spotify iPhone iPad Android Amazon Internet
""".split()} | {"internet": "internet"}
# Pairs whose next word in a text message is not the one in the corpora
# (stories, tasks, example sentences). Ordered by hand; keep this short.
CHAT_ROWS = {
    "see you": "later soon tomorrow there",
    "how are": "you things they",
    "on my": "way own phone",
    "be there": "soon in for",
}

I_FORMS = {"i": "I", "i'm": "I'm", "i'll": "I'll", "i've": "I've", "i'd": "I'd"}

# Words a keyboard should not volunteer after somebody's sentence. They are
# listed, so typing them works as for any word.
NOT_VOLUNTEERED = set("""
kill kills killed killing killer murder murdered murderer suicide suicidal die dies dying dead death corpse rape raped
rapist sex sexual sexually sexy porn nude naked virgin breast breasts penis vagina abortion hitler nazi nazis terrorist
terrorists terrorism bomb bombs shoot shooting gun guns cocaine heroin drug drugs jew jews jewish muslim muslims islam
islamic christian christians hindu hindus catholic catholics gay gays lesbian lesbians homosexual homosexuals transgender
racist racists racism deaths fat ugly stupid idiot idiots slave slaves whore damn hell ass bastard crap cancer hang hanged
""".split())

# Speaker names of the corpora, after a greeting only: "dental assistant" is fine.
SPEAKER_PAIRS = {f"{a} {b}" for a in ("hello", "hi", "hey") for b in ("user", "assistant")}

TOKEN = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)*|[.!?\n]+|[^\sA-Za-z]")


# --- Offline: reading what is in the repository --------------------------------

def spelling() -> tuple[set[str], set[str], set[str]]:
    """Ordinary words, chat words and names of en-spelling.txt (SCOWL), lower case."""
    ordinary, chat, names, section = set(), set(), set(), ""
    for line in (KEYBOARD / "en-spelling.txt").read_text(encoding="utf-8").splitlines():
        if line.startswith("#"):
            continue
        if line.startswith("@"):
            section = line
        else:
            {"@proper": names, "@accept": chat}.get(section, ordinary).add(line.lower())
    return ordinary, chat, names


def typed_on_purpose() -> list[str]:
    sys.path.insert(0, str(ROOT / "tools" / "writing-rules"))
    from build_spelling import ACCEPT
    chat = {w for w in ACCEPT if len(w) > 2 and w.isalpha()} - {c.replace("'", "") for c in CONTRACTIONS}
    return TYPED_ON_PURPOSE + sorted(chat - set(TYPED_ON_PURPOSE))


def never_suggest() -> tuple[set[str], set[str]]:
    slurs, swears = set(), set()
    for line in (KEYBOARD / "never-suggest.tsv").read_text(encoding="utf-8").splitlines():
        parts = line.split("\t")
        if not line.startswith("#") and len(parts) == 3 and parts[0] in ("*", "en"):
            (slurs if parts[1] == "slur" else swears).add(parts[2])
    return slurs, swears


def lint() -> list[str]:
    """What must hold of the shipped files whoever wrote them."""
    ordinary, chat, names = spelling()
    slurs, swears = never_suggest()
    errors = []
    raw = WORDS.read_text(encoding="utf-8").splitlines()
    listed = set(raw)
    if len(listed) != len(raw):
        errors.append("en.txt: a word is listed twice")
    bare = {c.replace("'", "") for c in CONTRACTIONS} - ALSO_WORDS - set(TYPED_ON_PURPOSE)
    known = ordinary | chat | names | set(CONTRACTIONS) | set(TYPED_ON_PURPOSE)
    for w in raw:
        if not re.fullmatch(r"[a-z]+(?:'[a-z]+)?", w):
            errors.append(f"en.txt: {w!r} is not a lower-case word")
        elif w not in known:
            errors.append(f"en.txt: {w!r} is not in en-spelling.txt; listing it stops its correction")
        elif w in bare:
            errors.append(f"en.txt: {w!r} lacks its apostrophe")
        elif w in slurs:
            errors.append(f"en.txt: {w!r} is on the never-suggest list")
    typos = (Path(__file__).parent / "typos.tsv").read_text(encoding="utf-8").splitlines()
    errors += [f"en.txt: {t!r} is a typo" for t in (l.split("\t")[0] for l in typos) if t in listed]
    for path, size in ((BIGRAMS, 1), (TRIGRAMS, 2)):
        if not path.exists():
            continue
        seen = set()
        for line in path.read_text(encoding="utf-8").splitlines():
            if line.startswith("#"):
                continue
            key, _, rest = line.partition("\t")
            following = rest.split(",")
            if key in seen or len(key.split(" ")) != size or not rest:
                errors.append(f"{path.name}: bad or repeated line for {key!r}")
            seen.add(key)
            for w in following:
                lower = w.lower()
                if lower not in listed:
                    errors.append(f"{path.name}: {w!r} after {key!r} is not in en.txt")
                if lower in slurs | swears | NOT_VOLUNTEERED or f"{key.split(' ')[-1]} {lower}" in slurs | swears | SPEAKER_PAIRS:
                    errors.append(f"{path.name}: {w!r} after {key!r} should not be offered")
            if len({w.lower() for w in following}) != len(following):
                errors.append(f"{path.name}: a word is repeated after {key!r}")
    return errors


# --- Corpora -------------------------------------------------------------------

def fetch(name: str) -> Path:
    url, digest = CORPORA[name]
    path = CACHE / name
    if not path.exists():
        CACHE.mkdir(parents=True, exist_ok=True)
        print(f"downloading {name}", file=sys.stderr)
        partial = path.with_suffix(".partial")
        # The URL is one of the constants above, and its bytes are checked below.
        # nosemgrep: python.lang.security.audit.dynamic-urllib-use-detected.dynamic-urllib-use-detected
        urllib.request.urlretrieve(url, partial)
        partial.rename(path)
    with path.open("rb") as f:
        actual = hashlib.file_digest(f, "sha256").hexdigest()
    if actual != digest:
        sys.exit(f"{path} is not the pinned file (SHA-256 {actual}); delete it, or review and update CORPORA")
    return path


def texts(source: str):
    """The source's corpora in batches of text, a line per utterance."""
    for path in [fetch(name) for name in CORPORA if name.startswith(source)]:
        if source == "tatoeba":
            with gzip.open(path, "rt", encoding="utf-8") as lines:
                while batch := "".join(itertools.islice(lines, 50_000)):
                    yield batch
        elif source == "soda":
            import pyarrow.parquet as pq
            for batch in pq.ParquetFile(path).iter_batches(batch_size=10_000, columns=["dialogue"]):
                yield "\n".join("\n".join(d) for d in batch.column(0).to_pylist())
        else:
            dialogs = json.loads(path.read_text(encoding="utf-8"))
            yield "\n".join(u["text"] for d in dialogs for u in d["utterances"] if u.get("text"))


def _count(text: str, ids: dict[str, int]):
    """Word, pair and triple counts of a batch, and how often each word was a name.

    0 is a sentence start, -1 breaks a run.
    """
    import numpy as np
    out, named = [0], []
    for token in TOKEN.findall(text.replace("’", "'")):
        c = token[0]
        if not c.isalpha():
            out.append(0 if c in ".!?\n" else -1)
            continue
        lower = token.lower()
        # A capital inside a sentence is a name: "Rose", "Mark", "Will".
        name = c.isupper() and out[-1] != 0 and lower not in I_FORMS and lower not in OFFERED_NAMES
        word = ids.get(lower, -1)
        if name and word > 0:
            named.append(word)
        out.append(-1 if name else word)
    a = np.array(out, dtype=np.int64)
    n = len(ids) + 1
    ones = a[a > 0]
    x, y = a[:-1], a[1:]
    twos = (x * n + y)[(x >= 0) & (y > 0)]
    x, y, z = a[:-2], a[1:-1], a[2:]
    threes = ((x * n + y) * n + z)[(x >= 0) & (y > 0) & (z > 0)]
    return [np.unique(v, return_counts=True) for v in (ones, twos, threes, np.array(named, dtype=np.int64))]


def merge(parts):
    import numpy as np
    keys = np.concatenate([k for k, _ in parts])
    counts = np.concatenate([c for _, c in parts]).astype(np.float64)
    unique, inverse = np.unique(keys, return_inverse=True)
    return unique, np.bincount(inverse, weights=counts, minlength=len(unique))


def count(ids: dict[str, int], weights: dict[str, float]):
    """Counts over all corpora, each scaled to its weight per million words. Cached: it is the slow part."""
    import numpy as np
    stamp = hashlib.sha256("\n".join([*ids, *I_FORMS, *sorted(OFFERED_NAMES), TOKEN.pattern, repr(sorted(CORPORA.items())), '4']).encode()).hexdigest()[:12]
    totals = [[], [], [], []]
    for name, weight in weights.items():
        if not weight:
            continue
        saved = CACHE / f"{name}.{stamp}.npz"
        if not saved.exists():
            print(f"counting {name}", file=sys.stderr)
            held = [[], [], [], []]
            for text in texts(name):
                for h, part in zip(held, _count(text, ids)):
                    h.append(part)
                    if len(h) >= 40:
                        h[:] = [merge(h)]
            arrays = {}
            for i, h in enumerate(held):
                keys, counts = merge(h)
                if i == 2:  # a triple seen once or twice says nothing
                    keys, counts = keys[counts > 2], counts[counts > 2]
                arrays[f"k{i}"], arrays[f"c{i}"] = keys, counts
            part = saved.with_suffix(f".{os.getpid()}.part")
            with part.open("wb") as f:  # renamed when whole: an interrupted run leaves no half cache
                np.savez(f, **arrays)
            part.replace(saved)
        with np.load(saved) as f:
            scale = weight * 1e6 / f["c0"].sum()
            for i in range(4):
                totals[i].append((f[f"k{i}"], f[f"c{i}"] * scale))
    return [merge(t) for t in totals]


# --- The files -----------------------------------------------------------------

def build(options) -> dict[Path, str]:
    import numpy as np
    from wordfreq import word_frequency

    ordinary, chat, names = spelling()
    slurs, swears = never_suggest()
    bare = {c.replace("'", "") for c in CONTRACTIONS} - ALSO_WORDS
    names -= ordinary | chat | bare | set(CONTRACTIONS) | {"i"}
    alphabet = re.compile(r"[a-z]+")
    vocabulary = sorted(({w for w in ordinary | chat | names if alphabet.fullmatch(w)} | bare | set(CONTRACTIONS)) - slurs)
    vocabulary = [w for w in vocabulary if len(w) > 1 or w in ("a", "i")]
    ids = {w: i + 1 for i, w in enumerate(vocabulary)}
    text = [START, *vocabulary]
    n = len(ids) + 1
    (k1, c1), (k2, c2), (k3, c3), (k4, c4) = count(ids, options.weights)

    # The list.
    spoken = np.zeros(n)
    spoken[k1] = c1 / c1.sum()
    named = np.zeros(n)
    named[k4] = c4 / c1.sum()
    # "Mark" is mostly somebody, "will" mostly is not. The first word of a
    # sentence does not say which, so the others decide.
    inside = np.bincount(k2 % n, weights=c2 * (k2 // n > 0), minlength=n) / c1.sum()
    ordinary_use = np.where(named > 0, inside / np.maximum(inside + named, 1e-12), 1)
    share = options.conversation
    total = {w: share * (spoken[ids[w]] + named[ids[w]]) + (1 - share) * word_frequency(w, "en", "best")
             for w in vocabulary if w not in bare}
    kept = sorted(total, key=lambda w: (-total[w], w))[:options.size]
    # Names and abbreviations go last: listed so that a name is not corrected,
    # and after every word so that "mar" offers "market" before somebody.
    is_name = {w for w in vocabulary if w not in OFFERED_NAMES
               and (w in names or w in chat and ordinary_use[ids[w]] < 0.5)}
    kept.sort(key=lambda w: (w in is_name, -total[w] * (1 if w in is_name else ordinary_use[ids[w]]), w))
    listed = kept + [w for w in typed_on_purpose() if w not in set(kept)]
    listed_set = set(listed)
    mostly_names = {w for w in vocabulary if ordinary_use[ids[w]] < 0.5 and w not in OFFERED_NAMES}

    unoffered = slurs | swears | NOT_VOLUNTEERED | is_name | mostly_names
    offered = np.zeros(n, dtype=bool)
    for w in listed:
        if w in ids and w not in unoffered:
            offered[ids[w]] = True
    shown = I_FORMS | OFFERED_NAMES

    # Android looks a word up without its apostrophe, iOS as it was typed: a
    # contraction has a line as written, and counts towards the bare spelling's.
    flat = np.arange(n)
    for w in CONTRACTIONS:
        flat[ids[w]] = ids[w.replace("'", "")]

    # What follows a word.
    p2, w2 = k2, c2
    written = flat[k2 // n] != k2 // n
    k2, c2 = merge([(flat[k2 // n] * n + k2 % n, c2), (k2[written], c2[written])])
    firsts = k2 // n
    seconds = k2 % n
    total2 = np.bincount(firsts, weights=c2, minlength=n)
    keep = offered[seconds]
    firsts, seconds, weight2 = firsts[keep], seconds[keep], c2[keep]
    best = np.lexsort((seconds, -weight2, firsts))
    firsts, seconds, weight2 = firsts[best], seconds[best], weight2[best]
    follow: dict[int, list[tuple[int, float]]] = {}
    for a, b, c in zip(firsts.tolist(), seconds.tolist(), weight2.tolist()):
        row = follow.setdefault(a, [])
        p = c / total2[a]
        if len(row) < options.next and (len(row) < 3 or p >= MIN_SHARE):
            if f"{text[a]} {text[b]}" not in slurs | swears | SPEAKER_PAIRS:
                row.append((b, p))
    contexts = sorted((a for a in follow if a == 0 or text[a] in listed_set | bare and text[a] not in is_name | slurs | swears),
                      key=lambda a: (-total2[a], text[a]))
    contexts = [a for a in contexts if total2[a] >= options.min_context][:options.contexts]

    def line(key: str, row) -> str:
        return key + "\t" + ",".join(shown.get(text[b], text[b]) for b, _ in row)

    rows = {text[a]: line(text[a], follow[a]) for a in contexts}
    # What follows the words that got no line.
    rest = ~np.isin(firsts, contexts)
    general = np.argsort(-np.bincount(seconds[rest], weights=weight2[rest], minlength=n), kind="stable")
    rows[ANY] = line(ANY, [(b, 0) for b in general[:options.next].tolist()])
    head = [
        "# Next-word table. Generated by tools/suggestions/build.py; edit that, not this.",
        "# word<TAB>what follows it, likeliest first, as it should be shown (I, I'll, Monday). See en-words.LICENSE.",
        f"# {START} is the start of a sentence, {ANY} any word without a line of its own.",
    ]
    bigrams = "\n".join(head + [rows[k] for k in sorted(rows)]) + "\n"

    # What follows two words, where knowing the first changes the first three chips for the better.
    # Keys are without apostrophes here, for both keyboards.
    pair, thirds = k3 // n, k3 % n
    k3, c3 = merge([((flat[pair // n] * n + flat[pair % n]) * n + thirds, c3)])
    pair, thirds = k3 // n, k3 % n
    flat2, flat_total = merge([(flat[p2 // n] * n + flat[p2 % n], w2)])
    pairs, inverse = np.unique(pair, return_inverse=True)
    total3 = flat_total[np.searchsorted(flat2, pairs)]
    keep = offered[thirds]
    inverse, thirds, weight3 = inverse[keep], thirds[keep], c3[keep]
    best = np.lexsort((thirds, -weight3, inverse))
    inverse, thirds, weight3 = inverse[best], thirds[best], weight3[best]
    edges = np.concatenate([[0], np.flatnonzero(np.diff(inverse)) + 1, [len(inverse)]])
    top = {a: {b for b, _ in row[:3]} for a, row in follow.items()}
    if not len(inverse) or not options.contexts3:
        edges = edges[:1]
    # Commonest pairs first; done once a pair is rarer than the smallest gain kept.
    gains = []
    for g in np.argsort(-total3[inverse[edges[:-1]]], kind="stable").tolist():
        start, stop = int(edges[g]), int(edges[g + 1])
        whole = float(total3[inverse[start]])
        if len(gains) >= options.contexts3:
            gains = sorted(gains)[:options.contexts3] if len(gains) >= 2 * options.contexts3 else gains
            if len(gains) == options.contexts3 and whole < -gains[-1][0]:
                break
        first, second = divmod(int(pairs[inverse[start]]), n)
        if {text[first], text[second]} & (is_name | slurs | swears):
            continue
        t, c = thirds[start:stop].tolist(), weight3[start:stop].tolist()
        gain = sum(c[:3]) - sum(x for w, x in zip(t, c) if w in top.get(second, ()))
        if gain > 0:
            row = [(w, x / whole) for w, x in zip(t, c)
                   if f"{text[second]} {text[w]}" not in slurs | swears | SPEAKER_PAIRS][:options.next3]
            gains.append((-gain, f"{text[first]} {text[second]}", row))
    gains.sort()
    chosen = {key: line(key, row) for _, key, row in gains[:options.contexts3]}
    if options.contexts3:
        chosen.update({key: f"{key}\t{','.join(row.split())}" for key, row in CHAT_ROWS.items()})
    head = [
        "# Two-word contexts. Generated by tools/suggestions/build.py; edit that, not this.",
        "# word word<TAB>what follows them, likeliest first. Only pairs whose answer differs from the second",
        f"# word's line in en-bigrams.txt; fall back to that. Keys have no apostrophes\n# (dont, im). {START} is the start of a sentence. See en-words.LICENSE.",
    ]
    trigrams = "\n".join(head + [chosen[k] for k in sorted(chosen)]) + "\n"
    return {WORDS: "\n".join(listed) + "\n", BIGRAMS: bigrams, TRIGRAMS: trigrams}


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--check", action="store_true", help="rebuild and compare")
    ap.add_argument("--lint", action="store_true", help="check the shipped files offline")
    ap.add_argument("--out", type=Path, help="write a candidate here instead of assets/keyboard")
    ap.add_argument("--size", type=int, default=LIST_SIZE)
    ap.add_argument("--conversation", type=float, default=CONVERSATION_SHARE)
    ap.add_argument("--contexts", type=int, default=BIGRAM_CONTEXTS)
    ap.add_argument("--next", type=int, default=BIGRAM_NEXT)
    ap.add_argument("--contexts3", type=int, default=TRIGRAM_CONTEXTS)
    ap.add_argument("--next3", type=int, default=TRIGRAM_NEXT)
    ap.add_argument("--min-context", type=float, default=0.0)
    ap.add_argument("--weights", type=lambda s: dict(zip(WEIGHTS, map(float, s.split(",")))), default=WEIGHTS,
                    help="tatoeba,soda,taskmaster")
    args = ap.parse_args()
    if args.lint:
        errors = lint()
        sys.exit("\n".join(errors[:40]) if errors else print("word list and next-word tables are well formed"))
    files = build(args)
    if args.check:
        stale = [p.name for p, t in files.items() if not p.exists() or p.read_text(encoding="utf-8") != t]
        sys.exit(f"stale: {', '.join(stale)}; run tools/suggestions/build.py" if stale else None)
    for path, content in files.items():
        if args.out:
            args.out.mkdir(parents=True, exist_ok=True)
            path = args.out / path.name
        path.write_text(content, encoding="utf-8")
        print(f"{path.name}: {content.count(chr(10))} lines, {len(content.encode()) / 1000:.0f} KB")


if __name__ == "__main__":
    main()
