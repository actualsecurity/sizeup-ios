# The map's look

1. `SizeUpKit/Sources/SizeUpKit/Resources/map-look.json` holds the colors (day, night), line widths, text sizes and zooms; icons are with the icon set.
2. Quiet streets far out, a stronger pre-plan look close in: every value changes smoothly between `change.from` and `change.to`, never in a jump.
3. Road widths are given at zooms 13, 16 and 18; close in they are `nearFactor` times wider.
4. One set of marks at every zoom. Nothing but the call, a rig, water and a closure may use a strong color. Rigs are roughly to scale with each other (`vehicles`): an engine is `engineLength` long at every zoom and on both maps, from zoom `fullFromZoom` inward, until the map's own scale makes it bigger; then all grow together to their real size. Farther out they keep the size they have against the map there, so they shrink with the streets, down to `leastEngine` and `leastCar` points: the same picture, only smaller (a responding one's edge heavier), the tap area still 44 points, the age beside an old one still readable (11 points in a thin box farther out than `fullFromZoom`, 14 closer in). One drawing per kind at every zoom, its code on the roof; a label beside it only where the code doesn't fit there. An estimated rig away from quarters has a dotted edge, no words; rigs that stand still at one spot (on scene, or estimated) are one rig, the most urgent, with their codes beside it ("E98 · L98", from three "E98 +2"), and a tap lists them; a moving rig never joins. The map turns the pictures, which come in engine lengths of 50, 62, 78 and 105 points, scaled in between. A rig with no heading stands along the street it is drawn on, else upright.
5. Drawn from the top: the call's pin (over every mark and label), rigs (responding, then on scene, then idle, then old or estimated), nearest hydrant and its hose line, closed streets, site points, other hydrants, layer marks. The call, rigs, points, hydrants and firehouses are never left out to make room: those lying on each other are one sign with a count, and a tap lists them; on a call's map a tap on a row opens it. Hydrants never join a hazard or another point: theirs stands beside the hydrant. A stack of hydrants shows the usable one with the least hose (a restricted one is usable, its warning on it), and the call's least-hose hydrant is never under another's sign. Hydrants out of service never join usable ones: they stand beside them, and stack only with each other. A call's own points (shutoffs, connections, key boxes, hazards, photos) show from `zooms.callPoints`, with the hose line. A hazard's, shutoff's, connection's or key box's sign is the one shown; a photo's only when it is alone.
6. Hydrants are one plain light blue until `zooms.hydrantClass`, then the color and the letter of their class; from `zooms.hose` every hydrant a call lists says its hose length, the nearest in larger type, and its hose line comes. A restricted one has its warning at every zoom. The line ends at the building's wall. Color never says anything alone.
7. A street is drawn closed (the no-entry sign) only when it is closed fully; partly closed has a yellow warning triangle and a thin gapped line (by day with a grey edge).
8. The call's building is lit only when the hub names its outline (`outline_ids`), never by nearness. Without that: the pin alone, no sides, the hose line to its own end. Sides A to D only when the street of the address is known (A faces it, then clockwise).
9. No shops or other points of interest, nothing in three dimensions.
10. The credit stays visible on the map: OpenMapTiles and OpenStreetMap, and the county's when its outlines are drawn.
11. Nothing is ever moved off its place to make room. A rig's middle is its live place (the hub's spot on the street where it gives one, else its position) or, with no live data, the hub's estimate, drawn as estimated. Things that are at one place lie over each other: no stepping aside, no line or dot back. A tap on rigs lying together lists them all.
12. The call's pin stands with its tip on the building. Its head is above it, or, where that would cover a rig, a hydrant or a hazard, to the left, the right or below; with no side free, to the side that covers the least. Zoomed out it is smaller (`widths.pinScale`, between `zooms.pinGrows` and `zooms.pinGrown`).
13. Only a label chooses a side (a rig's code close in, the hose's length, a side's letter), never what it names.
14. A mark glides to its next place, but never into an estimate, after more than a minute unheard or over more than 500 m: then it just appears there.
15. "Map not available" whenever the view has no streets (looked at only while the map is on screen and the app active), also after panning or a new call. A kept base file that draws nothing where it says it has streets is dropped for the internet's tiles.

`colors` are the day's; `nightColors` holds only those that differ by night.

## The same as on the website

16. What both maps show looks the same; a change to either is made in both. The website's values are in `sizeup/web/static`, and these here are theirs (left: here; right: the website's name):

| map-look.json | website |
| --- | --- |
| `night` `ground`, `casing`, `halo` | `PALETTE.bg`, `PALETTE.halo` (map-style.js) |
| `night` `road`, `service`, `tertiary`, `mainRoad`, `motorway` | `PALETTE.minor`, `service`, `tertiary`, `major`, `motorway` |
| `night` `water`, `waterLine`, `green` (`greenOpacity`, `parkOpacity`), `wood` | `PALETTE.water`, `waterLine`, `grass`, `wood` |
| `night` `building`, `buildingEdge` | `PALETTE.building`, `buildingEdge` |
| `night` `words`, `mainWords`, `townWords`, `waterWords`, `houseNumber` | `PALETTE.roadLabel`, `majorLabel`, `placeLabel`, `waterLabel`, `houseNumber` |
| `night` `rail`, `widths.rail`, `widths.railDash` | `PALETTE.rail`, the `rail` layer |
| a firehouse's sign, its size, name and chip (MapIcons, MapCanvas, MarkLook) | `firehouseIcon`, the `firehouse` layer, `.cm-badge` |
| `zooms.detail` (a firehouse's rigs from here, its count farther out) | `ZOOMS.detail_zoom` (cadmap.js) |
| `colors.warn`, `poleTag`, `poleInk` | `--warn`, `POLE_TAG`, `POLE_INK` (trains.js) |
| `zooms.mileposts`, `tenths`, `poles`, `exits` | `tr-mp` (12, tenths 15), `POLE_ZOOM`, the `exits` layer |

Day is the app's own: the website has no day map.

17. A firehouse is its icon, name and count at every zoom: the rigs in quarters that can be sent, not those out of service; from one, none with none; VoiceOver says both counts. Tapping it opens the card with its list, marks it, and from `zooms.detail` in draws its rigs in one row side by side as in their bays (farther out the card alone; the map doesn't zoom by itself). Closing the card, tapping elsewhere or moving the firehouse off the screen takes the row away: one firehouse's row at a time. `rigsInQuarters` is the switch (`onTap`, or `always` for every row, without counts close in). The row stands just in front of the sign and never over it, noses out the way the firehouse's `out` says (degrees true; north, the row east-west, where it doesn't), in the order of the list of units, never by status or name, and the same on the card (`Bays`, the only place that sets them out; no rig is ever set around a call), the name on the side away from the noses; out of service drawn through and pale, its number struck through. A rig sent but not yet gone from its firehouse isn't in quarters: at every zoom it is written, with the others, beside the sign. A rig that gets back to quarters leaves the map, and its card closes. Nothing says "estimated" about a rig in quarters; those words are for a rig away from one. A card closes once what it is about has been moved off the screen.
18. A map's Layers menu lists every layer, whether it can show or not: one that can't is off and says why, and a ticked one the zoom hides says "Zoom in to see".
