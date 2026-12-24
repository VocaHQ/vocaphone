# Keyboard word data

What both keyboards know about English before the user types a letter, how it
is made, and how good it is.

| File | What it is |
| --- | --- |
| `build.py` | Writes `en.txt`, `en-bigrams.txt` and `en-trigrams.txt` in `assets/keyboard/`. Never edit those by hand |
| `benchmark.py` | Scores a word list and its tables, offline, with a simple reference ranking |
| `sentences_dev.tsv` | 162 everyday sentences to look at while changing the data |
| `sentences_heldout.tsv` | 162 more, never tuned on: the numbers to report, and CI's gate |
| `typos.tsv` | 255 common typos and the word that was meant |
| `test_suggestions.py` | Checks the benchmark's arithmetic and the shipped files |

The sentences were written for this benchmark. They are nobody's messages, no
corpus contains them, and `build.py` does not read them.

```bash
python3 tools/suggestions/benchmark.py                # score the shipped files
python3 tools/suggestions/benchmark.py --set dev --misses
python3 tools/suggestions/build.py --lint             # what CI checks, offline
# Rebuild: about 1 GB of downloads the first time, then a minute or two.
uv run --with-requirements tools/suggestions/requirements.txt python tools/suggestions/build.py
```

## File formats

**`en.txt`**: a word per line, lower case, most common first, no comments. A
word in it is a known word: neither keyboard corrects it, so a misspelling here
switches its own correction off. Contractions are listed with their apostrophe
(`don't`, `i'm`); the bare spellings are not. Names and abbreviations come after
every ordinary word, so they are known without pushing words off the strip.

**`en-bigrams.txt`**: `word<TAB>next,next,...`, likeliest first, up to 10.
`#` starts a comment.

- What follows is written as it should be shown: `I`, `I'm`, `Monday`. Lower-case
  it before comparing it with a word of `en.txt`.
- A contraction has two lines, `don't` and `dont`, so it is found with or without
  its apostrophe. Where the bare spelling is a word too (`its`, `were`, `well`),
  its line counts both.
- `<s>` is the start of a sentence. `<*>` is any word without a line of its own.

**`en-trigrams.txt`** (optional): `word word<TAB>next,next,next`, the same
otherwise. Keys have no apostrophes (`i dont`), and `<s> i` is a sentence
starting with "I". It holds only the pairs whose answer differs from the second
word's line in `en-bigrams.txt`: offer its words first, then the bigram line's.
Four chat pairs (`see you`, `how are`, `on my`, `be there`) are ordered by hand in
`CHAT_ROWS` in `build.py`.

## Sources

Word, pair and triple counts from wordfreq (CC BY-SA 4.0), Tatoeba (CC BY 2.0
FR), SODA (CC BY 4.0) and Taskmaster 1 and 2 (CC BY 4.0); details and credits in
`assets/keyboard/en-words.LICENSE`, URLs and SHA-256 pins in `build.py`. No
user data, and nothing is downloaded by the apps.

## What is left out

- Any spelling that is not in `en-spelling.txt` (SCOWL), so no misspellings.
- Slurs (`never-suggest.tsv`), everywhere. Swear words are listed, because the
  user can switch them on, but never predicted.
- From the predictions: people's names, and a short list of subjects a keyboard
  should not bring up by itself (`NOT_VOLUNTEERED`). They complete like any word.
