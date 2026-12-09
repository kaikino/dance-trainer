# Preset format

`presets/<name>.json`. One file per choreography. The app loads it to draw the
step chart and to build the per-node schedule (see `docs/ble-protocol.md`).

```json
{
  "id": 3,
  "name": "Forward and Back",
  "order": 3,
  "bpm": 96,
  "count_in_beats": 4,
  "loop": true,
  "repeats": 8,
  "length_beats": 8,
  "steps": [
    {"beat": 1.0, "foot": "L", "class": "forward"},
    {"beat": 2.0, "foot": "R", "class": "in_place"}
  ]
}
```

| field | meaning |
| --- | --- |
| `id` | u16, unique across presets; goes on the wire and into every recording (`session.json`). When a routine's steps change, give it a new id and move the old file to `presets/retired/` (the app does not bundle that folder; `ml/label.py` still reads it), so recordings of the old steps are labelled against the old steps. The Electric Slide is id 11 (16-count walls); in `retired/` are id 7 (18-count walls, a scuff after each turn) and id 10 (17-count walls, a left and a right tap before the turn) |
| `description` | optional: a sentence or two on what the routine is, shown under its name when choosing a routine (up to three lines on the card) |
| `order` | optional: place in the routine picker, lowest first; routines without one come last, by file name |
| `bpm` | default tempo; the app may scale it (Practice mode) |
| `beats_per_bar` | optional time signature: 3 for 3/4 (a waltz box step), default 4; sets bar lines, the music's bars (a waltz in 3/4), bar numbers and practice rewinds |
| `count_in_beats` | beats of click before beat 1 |
| `loop` + `repeats` | the step list repeats this many times; beat numbers continue |
| `length_beats` | optional: beats in one loop, so a pattern can end on a rest; default: the last step's beat |
| `steps[].beat` | 1-based, fractional allowed (1.5 = the "and") |
| `steps[].foot` | `L` or `R` |
| `steps[].class` | one of the step classes below |
| `steps[].weight` | optional, default true: `false` for a touch, where the foot lands but the weight stays on the other foot (the close on 4 in a grapevine). A touch barely registers as a landing, so the node scores it if it feels it but never counts it as missed |
| `steps[].turn` | optional, degrees the dancer turns during this step, negative = left (the Electric Slide's `-90`, a quarter turn left, and later `90` back to the front, so the dancer never faces away from the tablet). Step classes are relative to the feet (the node removes the heading on every sample), so they mean the same after a turn. On the turn itself they do not: the foot's frame turns with it mid-swing (a forward step turning left reads as `side_in`). So the node judges a step on which a foot turns to a new heading as a turn instead, `turn_out` (away from the other foot: left with the left foot) or `turn_in`, from how far the foot rotates in the swing (over 53°; straight steps stay under 45°). That is the step with `turn` and the other foot's next step, which turns to catch up (the Electric Slide's 16 and 17: the left foot steps forward into the turn, and the right foot comes round on the next grapevine's first side step, so each wall is 16 counts and the loop 32). The chart still shows the class written here. A routine with turns may travel each loop (both feet the same way); its turns over all repeats must add up to whole circles |
| `music` | optional: file name under `app/assets/music/`; without it the app makes a backing track at the routine's tempo (`app/lib/audio/song_synth.dart`: sticks for the count-in, then a groove with a sharp hit on every beat; its style follows the id, a waltz in 3/4). The song select previews the same music |

## Step classes

Each class is how the foot travels before it lands, relative to where it was.
Inward and outward are relative to the dancer's midline, so `side_out` is to
the left for the left foot and to the right for the right foot.

| class | the foot |
| --- | --- |
| `forward`, `back` | steps toward the toe / heel |
| `side_out` | steps outward, away from the other foot |
| `side_in` | steps inward to close up beside the other foot, without crossing |
| `cross` | steps inward past the other foot, in front of it |
| `cross_behind` | steps inward past the other foot, behind it |
| `forward_out`, `forward_in` | steps diagonally forward and out / in: `forward_out` is forward-left for the left foot and forward-right for the right; `forward_in` the opposite |
| `back_out`, `back_in` | the same, diagonally backward: `back_out` is back-left for the left foot, back-right for the right |
| `in_place` | lifts and lands on the same spot, with or without weight (a tap) |
| `kick` | kicks forward without traveling |
| `turn_out`, `turn_in` | not written in presets: the app schedules them (see `steps[].turn`) |

In dance mode each node is told which classes its part of the routine uses. A
travelling step that lands between two direction sectors (they are 45° wide, so
a sloppy diagonal is easily half forward) is then called as the routine's step
when that step is in the neighbouring sector; such a call is never "sure", so at the default threshold it
can't be scored as a wrong step. A step that clearly went another way is still
called what it was. One classifier serves every dance this way, instead of a
model per dance.

## Routines must be danceable

`app/test/preset_test.dart` checks every preset: a foot may only travel while
the other foot can hold the weight (a traveling step puts the weight on the
stepping foot; `in_place` may or may not), and over one loop each foot's
forward travel adds up to zero (a diagonal counts one unit forward or back), and
a foot that moves sideways one way also moves the other way, so the loop can
repeat. Sideways only the direction is checked, because step sizes differ: in a
grapevine a cross plus a close undoes two side steps. A routine that turns (`steps[].turn`)
may travel each loop instead, as long as both feet travel the same way (they
do not drift apart) and the turns over all repeats add up to whole circles.
When the turns cancel within a loop (the Electric Slide: left, then back to the
front), travel is added up along the floor instead of along the feet: one
wall's sideways is the other wall's forward. The floor map
(`app/lib/chart/floor_plan.dart`) draws a foot that comes round after a turn as
squaring up beside the foot that turned, then stepping from there.

Beat `b` happens at `t0 + (b − 1) × 60000 / bpm` ms.
