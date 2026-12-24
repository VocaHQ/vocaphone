# How close the Android keyboard is to Gboard

People say the vocaphone keyboard does not feel like the phone's own: it sits
too high and touches feel different. This note records what was measured
against Gboard, what was changed to match it, and what is still different and
why.

Measured on an API 36 emulator (1080 x 2400, 420 dpi, so 411 dp wide), both
keyboards in the same search field. Nothing here has been checked on a
physical phone yet.

## Touch

This is where the keyboard was furthest from Gboard.

**Touches between keys typed nothing.** Each key took touches only where it
was drawn. The 5 dp between rows, the space beside `a` and `l`, the 4 dp under
the bar and the 6 dp under the bottom row were dead: a finger that came down
there did nothing at all. On Gboard every one of those types the nearest key.
Tapping eight such places on the emulator typed one character before and all
eight now.

Keys are now laid out as cells that tile the key area (`KeyCell` in
`KeyboardTouch.kt`). A cell takes the touch; the key is drawn inside it, where
it was. The first and last key of a row own the space beside them, and the
first and last row own the strip above and below the key area.

**A tap on the edge of a key could turn into a swipe.** A swipe began the
moment the finger crossed into the next letter, even after a few pixels. The
letter just typed was taken back and a swiped word put in its place: on the
emulator, a tap that rolled 24 px off the edge of `g` typed "gmbh". A swipe now
needs 0.35 of a key width of travel first, the floor AOSP's keyboard uses, and
the same tap types `g`. A swipe that matches no word used to leave nothing; it
now puts its first letter back.

**A pressed key got paler.** The pressed colour was the key at 72% alpha, which
on the light keyboard is lighter than a key at rest. It now steps toward the
label's colour: darker in the light theme, lighter in the dark one.

**Typing with two thumbs could swap a space and a letter.** Letters go out when
the finger lands and a space when it lifts, so a `w` that landed before the
space bar was let go came out first: "hellow orld". A new touch now settles the
one before it (`KeyRollover`): a waiting space goes out first, unless it has
become a cursor drag, and a letter waiting to open its accents stops waiting.

**A swipe lost everything after its first 300 ms.** The check that tells a swipe
from a held key was made again at every letter, and the path was cut at 96
points. The check now applies only until the swipe has begun, and a long path
is thinned evenly to fit its buffer (`SwipeTrace`), as is the trail.

**A drag on the space bar could leave the field.** It sent arrow keys, and an
arrow at the end of the text moves focus to the next view. It still sends arrow
keys, which editors handle correctly for emoji, selections and mixed
directions, but holds back those that would leave the field (`CursorGuard`).
The text is read once per drag to find where it ends. An up or down key waits
for the editor to report the one before, since wrapped lines cannot be seen.

Not guarded, and sent arrow keys as before: passwords, terminals and fields
with suggestions off (never read for this), selections, text with any
right-to-left letters, editors that report no position, and the arrows of the
text-editing panel. The end is not known either if it was over 1,000
characters away when the drag began.

**Shift and `?123`.** Letters typed while a finger holds Shift are all
capitals. After a symbol, space goes back to letters; not in a field that
opened on a number pad.

## In the editor

| Field | Now |
| --- | --- |
| No input type (Termux) | Letters go out one by one; they stayed invisible until the word ended |
| "No suggestions" flag | No composing word, no strip |
| Password, or "ASCII only" | Opens on Latin letters whatever layout is in use; the saved layout does not change |
| Incognito ("no personalized learning") | Emoji typed there are not added to recents. Clipboard history is unchanged |

The text around the cursor is one blocking read where it was two or three, a
field opens from what the app sent with the connection instead of about five
reads (the editor is asked about capitals when it sent nothing to tell by, or
only spaces), and a letter inside a word reads nothing back unless Writing check or
correction learning is following the text.

## Layout

Cells also put every letter on one column grid. Before, a row's keys were sized
from what was left after that row's gaps, so `z` to `m` were wider than `q` to
`p` and sat off the columns above. Shift and delete are now a key and a half
wide, which puts `z` under `s`, as Gboard has it.

## Height and spacing

| | Gboard | vocaphone before | vocaphone now |
| --- | --- | --- | --- |
| Whole keyboard, default settings, fresh install | 339 dp | 375 dp | 331 dp |
| Number row | off | on | off (new installs) |
| Bar above the keys | 44 dp | 52 dp | 44 dp |
| Key height, row pitch | 47 dp, 59 dp | 48 dp, 53 dp | 47 dp, 59 dp |
| Gap between keys in a row | 5.3 dp | 4 dp | 5 dp |
| Letter size | 27 sp | 22 sp | 27 sp |

- The number row was on by default and made the keyboard a row taller than
  Gboard and the iPhone, which have none. It is now off for new installs. An
  install from before keeps it: the first time 0.2.11 opens its settings, an
  install that already had settings and never chose gets the row written down
  as on (`NumberRowDefault`, runs once).
- Rows are 12 dp apart, as on Gboard. The gap still types the nearest key
  (cells), so it costs no touch area.
- The bar's controls are 40 dp discs in a 44 dp bar (they were 48 in 52).

In a window under 480 dp tall (a phone on its side) the whole keyboard takes at
most 55% of it, and 65% in taller ones: keys and gaps shrink together, down to
24 dp keys (`KeyboardFit`). The share is a target: keys never go under 24 dp,
so with the number row, or in emoji search, a very short window goes over it
(five rows in a 320 dp window need 194 dp, 61%). A keyboard cannot see how big the app's half of a
split screen is, only its own window, so portrait split screen is not covered.

## Colours

The light keyboard was grey keys on a white panel, the reverse of Gboard and
the iPhone. It is now white keys on a tinted panel, with shift, delete, `?123`
and the punctuation beside the space bar tinted, as Gboard draws them
(`withKeyboardSurfaces` in `Theme.kt`; works the same on a wallpaper scheme).
Tiles, the emoji panel and the Writing check card are raised off the panel the
same way. Shift that is on is the lightest key, as on the iPhone; a tinted fill
was too close to the keys around it. The dark keyboard already had light keys
on a dark panel; only its function keys took the tint.

The key balloon now stays about 70 ms after the finger lifts, as Gboard's does,
and has a hairline edge so a white balloon over white keys keeps its shape.

## Left as it is

| | Why |
| --- | --- |
| Haptic and click are posted to the next frame | Deliberate: they stay off the frame that sends the letter (see `android/AGENTS.md`) |
| Sliding from `?123` to a symbol | The key under the finger is replaced when the page changes; following it needs a second pointer stream over the keys |
| Gboard's toolbar row (stickers, GIF, settings) | Our bar holds the strip, the menu and Dictate; the menu carries the rest |

## Checking it again

`KeyboardTouchTest` pins the cells: a row's cells leave no gap, letters share
one grid, the rows are as tall together as they were. `SwipeLayoutTest` pins
the travel a swipe needs, `SwipeTraceTest` a long one's shape, `CursorGuardTest`
the space-bar drag, `EditorReadsTest` when the field is read, `NumberRowDefaultTest` the upgrade rule and
`ThemePaletteTest` the keyboard's surfaces.

On an emulator or phone, tap between two rows, beside `a`, and under the space
bar: each should type. Tap the right edge of `g` and let the finger roll onto
`h`: it should type `g`.

A physical phone is still needed to judge the feel at typing speed, and that
frame timing on a 120 Hz panel is unchanged (`just keyboard-benchmark`).
