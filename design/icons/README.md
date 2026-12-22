# Icons

Interface icons are custom images (SVG/PNG) supplied in a folder (to be provided). They are compiled into the app bundle asset catalog (`assets/Assets.car`) and loaded by name via `NSImage(named:)`.

## Storage

- Icon files live in the icon folder (e.g. `design/icons/`).
- Names of assets are arbitrary; logical names are fixed by the dictionary.

## Dictionary

Mapping from logical name to asset name(s) (a list, so an icon can have several layers for animation). Example:

```json
{
  "tray": ["tray.svg"],
  "checkmark": ["checkmark.svg"]
}
```

Geometry comes from the Sketch text frames, e.g. the column icons are 15 pt in a
16 × 16 slot, and the checkbox checkmark is 12 pt in a 14 × 14 box at (1, 1).

`handle.svg` is the only true standalone vector asset: six 2 pt circles at
(6,4), (10,4), (6,8), (10,8), (6,12), (10,12), fill `#4D4D4D`.

The nesting connector and checkbox rectangles are simple shapes drawn from the
geometry in `../tokens.md`, not imported assets.

## Icon names

archivebox
arrow.down.right.and.arrow.up.left
arrow.up.left.and.arrow.down.right
bolt
bolt.fill
book.fill
checkmark
checkmark.circle
checkmark.square
chevron.backward.2
chevron.down
chevron.forward.2
chevron.left
chevron.right
circle.dashed
circle.fill
clock
cpu
crash.pill
doc.on.doc
ellipsis
eyes
flag
flag.fill
forward.end.fill
gamecontroller.fill
hammer
hammer.fill
hand.raised
heart.fill
house.fill
interface.window.on.rectangle.dashed
ladybug
leaf.fill
lightbulb
link
list.bullet
list.number
lock.fill
magnifyingglass
minus
paintbrush.fill
paperplane
pause.fill
pencil
play.fill
plus
plus.circle
questionmark
sidebar.left
sidebar.right
speaker.slash.fill
speaker.wave.2.fill
square.split.2x1
square.stack.fill
star
star.fill
stop.fill
sum
tablecells
textformat
textformat.size
tomato
trash
tray
xmark
