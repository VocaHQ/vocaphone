#!/usr/bin/env python3
"""Scores a word list and next-word table: how good can a keyboard's suggestions be with them?

    python3 tools/suggestions/benchmark.py                          # the shipped files
    python3 tools/suggestions/benchmark.py --words W --bigrams B    # a candidate
    python3 tools/suggestions/benchmark.py --set dev --misses       # what the strip never showed
    python3 tools/suggestions/benchmark.py --gate                   # CI: fail below the floors

Offline, standard library only. The data is measured with a deliberately simple
reference ranking, not with either keyboard's own code, so a number moves only
when the data does:

* **Next word**: the previous word's line in the table, in file order. None
  after a comma or at the start of a sentence, where neither keyboard has one.
  A key is looked up without its apostrophe ("dont"), as Android does. With
  two-word contexts (`--trigrams`, on for the shipped files if there is such a
  file) the "+ two-word" rows put the line for the last two words first, and
  use the `<s>` (sentence start) and `<*>` (any other word) lines.
* **Completion**, "list": the words that start with the letters typed, in list
  order. "context": the previous word's followers that start that way first,
  then the list.
* **Keystrokes saved**: every word is typed letter by letter with three chips
  on screen ("context" ranking); the word is tapped as soon as it is offered.
  A tap is one keystroke and brings its own space.
* **Typos**: listed words within two edits, cheapest first, by the cost
  Android's `Autocorrect.cost` uses (edit cost plus 0.2 log10 of the rank).
  "Fixed on space" also applies its default limits. "Taken for a word" counts
  typos the list contains, which no keyboard corrects.

Words on the never-suggest list are never offered. A hit has to be the word
exactly, apostrophe included; capitals are not compared.
"""

from __future__ import annotations

import argparse
import math
import re
import sys
from collections import defaultdict
from pathlib import Path

HERE = Path(__file__).resolve().parent
KEYBOARD = HERE.parents[1] / "assets" / "keyboard"
CHIPS = 3
START, ANY = "<s>", "<*>"
WORD = re.compile(r"[a-z]+(?:'[a-z]+)*")
# Set a little under what the shipped files score, on the held-out sentences.
# Raise them when the data improves; never lower them to make a change pass.
FLOORS = {"next3": 0.30, "list1": 0.41, "list2": 0.62, "context2": 0.66, "saved": 0.48, "fullnext3": 0.42,
          "coverage": 0.99, "typo1": 0.97}


def words_of(path: Path) -> list[str]:
    return [w for w in (line.strip() for line in path.read_text(encoding="utf-8").splitlines()) if w]


def table_of(path: Path) -> dict[str, list[str]]:
    table = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or "\t" not in line:
            continue
        key, values = line.split("\t", 1)
        table[key] = [v.strip().lower() for v in values.split(",") if v.strip()]
    return table


def held_back() -> set[str]:
    out = set()
    for line in (KEYBOARD / "never-suggest.tsv").read_text(encoding="utf-8").splitlines():
        parts = line.split("\t")
        if not line.startswith("#") and len(parts) == 3 and parts[0] in ("*", "en"):
            out.add(parts[2])
    return out


def contexts(sentence: str):
    """(word before the last, last word, word) for every word.

    The last word is START at the start of a sentence and None after other
    punctuation; the one before it is None where there is none.
    """
    before, last, end = None, START, 0
    text = sentence.lower().replace("’", "'")
    for match in WORD.finditer(text):
        gap = text[end:match.start()].strip()
        if gap:
            before, last = None, START if set(gap) & set(".!?") else None
        yield before, last, match.group()
        before, last, end = last, match.group(), match.end()


class Data:
    def __init__(self, words: list[str], table: dict[str, list[str]], pairs: dict[str, list[str]]):
        blocked = held_back()
        self.rank = {}
        for i, w in enumerate(words):
            self.rank.setdefault(w, i)
        self.offered = [w for w in self.rank if w not in blocked]
        self.table = {k: [v for v in vs if v not in blocked] for k, vs in table.items()}
        self.pairs = {k: [v for v in vs if v not in blocked] for k, vs in pairs.items()}
        self.prefix = defaultdict(list)
        self.by_length = defaultdict(list)
        for w in self.offered:
            self.by_length[len(w)].append(w)
            for n in range(1, len(w)):
                self.prefix[w[:n]].append(w)

    def next(self, before: str | None, last: str | None, full: bool = False) -> list[str]:
        if last is None or (last == START and not full):
            return []
        before, last = (before or "").replace("'", ""), last.replace("'", "")
        out = self.table.get(last, [])
        if full:
            out = self.pairs.get(f"{before} {last}", []) + (out or self.table.get(ANY, []))
        return list(dict.fromkeys(out))

    def complete(self, typed: str, following: list[str] = ()) -> list[str]:
        out = [w for w in following if w.startswith(typed) and w != typed][:CHIPS]
        for w in self.prefix.get(typed, []):
            if len(out) == CHIPS:
                break
            if w not in out:
                out.append(w)
        return out

    def corrections(self, typed: str) -> list[tuple[float, str]]:
        found = []
        letters = set(typed)
        for n in range(max(1, len(typed) - 2), len(typed) + 3):
            for w in self.by_length[n]:
                if len(letters ^ set(w)) > 4 or w == typed or distance(typed, w) > 2:
                    continue
                found.append((edit_cost(typed, w) + 0.2 * math.log10(self.rank[w] + 10), w))
        return sorted(found)

    def autocorrect(self, typed: str) -> str | None:
        """What space would make of an unlisted word, with Android's default limits."""
        if typed in self.rank or len(typed) < 3 or "'" in typed:
            return None
        found = self.corrections(typed)
        if not found or distance(typed, found[0][1]) > (2 if len(typed) >= 5 else 1):
            return None
        if found[0][0] > 1.5 + 0.06 * max(0, len(typed) - 5):
            return None
        swap = is_swap(typed, found[0][1]) and not (len(found) > 1 and is_swap(typed, found[1][1]))
        if len(found) > 1 and not swap and found[1][0] - found[0][0] < 0.25:
            return None
        return found[0][1]


ROWS = [("qwertyuiop", 0.0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)]
KEYS = {c: (x0 + x, y) for y, (row, x0) in enumerate(ROWS) for x, c in enumerate(row)}
NEAR = {a: {b for b in KEYS if b != a and math.dist(KEYS[a], KEYS[b]) < 1.55} for a in KEYS}


def is_swap(a: str, b: str) -> bool:
    if len(a) != len(b):
        return False
    d = [i for i in range(len(a)) if a[i] != b[i]]
    return len(d) == 2 and d[1] == d[0] + 1 and a[d[0]] == b[d[1]] and a[d[1]] == b[d[0]]


def _edits(a, b, insertion, deletion, substitution, swap):
    rows = [[0.0] * (len(b) + 1) for _ in range(len(a) + 1)]
    for j in range(1, len(b) + 1):
        rows[0][j] = rows[0][j - 1] + deletion(j - 1)
    for i in range(1, len(a) + 1):
        rows[i][0] = rows[i - 1][0] + insertion(i - 1, 0)
        for j in range(1, len(b) + 1):
            value = min(rows[i - 1][j] + insertion(i - 1, j), rows[i][j - 1] + deletion(j - 1),
                        rows[i - 1][j - 1] + (0 if a[i - 1] == b[j - 1] else substitution(i - 1, j - 1)))
            if i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1] and a[i - 1] != a[i - 2]:
                value = min(value, rows[i - 2][j - 2] + swap)
            rows[i][j] = value
    return rows[-1][-1]


def distance(a: str, b: str) -> int:
    """Edits between them, a swap counting as one, or 3 for more than two."""
    older, old = [], list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        row = [i]
        for j, y in enumerate(b, 1):
            value = min(old[j] + 1, row[j - 1] + 1, old[j - 1] + (x != y))
            if i > 1 and j > 1 and x == b[j - 2] and a[i - 2] == y:
                value = min(value, older[j - 2] + 1)
            row.append(value)
        if min(row) > 2:
            return 3
        older, old = old, row
    return old[-1]


def edit_cost(a: str, b: str) -> float:
    """`Autocorrect.editCost`: a slip of the finger is cheaper than a wrong letter."""
    def insertion(i, j):
        near = NEAR.get(a[i], ())
        doubled = i > 0 and a[i - 1] == a[i]
        return 0.5 if doubled or (j > 0 and b[j - 1] in near) or (j < len(b) and b[j] in near) else 1

    return _edits(a, b, insertion, lambda j: 0.35 if j > 0 and b[j - 1] == b[j] else 0.75,
                  lambda i, j: 0.5 if b[j] in NEAR.get(a[i], ()) else 1, 0.4)


def score(data: Data, sentences: list[str], typos: list[tuple[str, str]]):
    hits, seen = defaultdict(int), defaultdict(int)
    misses = {"next word not offered": [], "word not listed": [], "right word changed on space": []}

    def count(key, hit):
        seen[key] += 1
        hits[key] += bool(hit)

    keys, plain = {False: 0, True: 0}, 0
    for sentence in sentences:
        for before, last, word in contexts(sentence):
            count("coverage", word in data.rank)
            if word not in data.rank:
                misses["word not listed"].append(word)
            if (fix := data.autocorrect(word)) is not None:
                misses["right word changed on space"].append(f"{word} -> {fix}")
            count("rightchanged", fix is not None)
            for n in (1, 2, 3):
                if len(word) > n:
                    count(f"list{n}", word in data.complete(word[:n]))
            for full in (False, True):
                tag = "full" if full else ""
                offered = data.next(before, last, full)
                if last == START:
                    count(tag + "first3", word in offered[:CHIPS])
                elif last is not None:
                    count(tag + "next1", word in offered[:1])
                    count(tag + "next3", word in offered[:CHIPS])
                    if word not in offered[:CHIPS] and full == bool(data.pairs):
                        misses["next word not offered"].append(f"{last} {word}")
                for n in (1, 2, 3):
                    if len(word) > n:
                        count(f"{tag}context{n}", word in data.complete(word[:n], offered))
                typed = 0
                while typed < len(word):
                    chips = data.complete(word[:typed], offered) if typed else offered[:CHIPS]
                    if word in chips:
                        break
                    typed += 1
                keys[full] += typed + 1
            plain += len(word) + 1
    for typo, meant in typos:
        found = [w for _, w in data.corrections(typo)[:CHIPS]] if typo not in data.rank else []
        fix = data.autocorrect(typo)
        count("typo1", meant in found[:1])
        count("typo3", meant in found)
        count("typospace", fix == meant)
        count("typowrong", fix not in (None, meant))
        count("typolisted", typo in data.rank)
    result = {k: hits[k] / seen[k] for k in seen}
    result["saved"], result["fullsaved"] = 1 - keys[False] / plain, 1 - keys[True] / plain
    return result, misses


REPORT = [
    ("next1", "Next word is the first chip"), ("next3", "Next word in the top 3"),
    ("list1", "Completion after 1 letter, list"), ("list2", "Completion after 2 letters, list"),
    ("list3", "Completion after 3 letters, list"),
    ("context1", "Completion after 1 letter, context"), ("context2", "Completion after 2 letters, context"),
    ("context3", "Completion after 3 letters, context"),
    ("saved", "Keystrokes saved"),
    ("fullfirst3", "+ two-word: sentence start in top 3"),
    ("fullnext1", "+ two-word: next word is the first chip"), ("fullnext3", "+ two-word: next word in the top 3"),
    ("fullcontext1", "+ two-word: completion after 1 letter"),
    ("fullcontext2", "+ two-word: completion after 2 letters"), ("fullsaved", "+ two-word: keystrokes saved"),
    ("coverage", "Words typed that are listed"), ("rightchanged", "Right words changed on space"),
    ("typo1", "Typo: meant word first"), ("typo3", "Typo: meant word in the top 3"),
    ("typospace", "Typo: fixed on space"), ("typowrong", "Typo: wrong fix on space"),
    ("typolisted", "Typo taken for a word"),
]


def sentences_of(name: str) -> list[str]:
    lines = (HERE / f"sentences_{name}.tsv").read_text(encoding="utf-8").splitlines()
    return [line.split("\t", 1)[1] for line in lines if "\t" in line and not line.startswith("#")]


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--words", type=Path, default=KEYBOARD / "en.txt")
    ap.add_argument("--bigrams", type=Path, default=KEYBOARD / "en-bigrams.txt")
    ap.add_argument("--trigrams", type=Path)
    ap.add_argument("--set", choices=["dev", "heldout", "both"], default="both")
    ap.add_argument("--misses", action="store_true")
    ap.add_argument("--gate", action="store_true")
    args = ap.parse_args()
    typos = [tuple(line.split("\t")) for line in (HERE / "typos.tsv").read_text(encoding="utf-8").splitlines()
             if not line.startswith("#")]
    # Beside the bigrams; none there means none, but a file named must exist.
    trigrams = args.trigrams or args.bigrams.with_name("en-trigrams.txt")
    pairs = table_of(trigrams) if args.trigrams or trigrams.exists() else {}
    print(f"two-word contexts: {trigrams if pairs else 'none'}")
    data = Data(words_of(args.words), table_of(args.bigrams), pairs)
    names = ["heldout"] if args.gate else ["dev", "heldout"] if args.set == "both" else [args.set]
    results = {}
    print(f"{len(data.rank)} words, {len(data.table)} contexts, {len(data.pairs)} two-word contexts")
    for name in names:
        results[name], misses = score(data, sentences_of(name), typos)
        if args.misses:
            for title, items in misses.items():
                print(f"\n{name}, {title} ({len(items)}): " + ", ".join(sorted(set(items))))
    print("\n" + f"{'':42}" + "".join(f"{n:>10}" for n in names))
    for key, title in REPORT:
        if key.startswith("full") and not data.pairs:
            continue
        print(f"{title:42}" + "".join(f"{results[n][key] * 100:9.1f}%" for n in names))
    if args.gate:
        low = [f"{k}: {results['heldout'][k]:.3f} is under {v}" for k, v in FLOORS.items() if results["heldout"][k] < v]
        if low:
            sys.exit("\n".join(low))


if __name__ == "__main__":
    main()
