# The map's look

1. `SizeUpKit/Sources/SizeUpKit/Resources/map-look.json` holds the colors (day, night), line widths, text sizes and zooms; icons are with the icon set.
2. Quiet streets far out, a stronger pre-plan look close in: every value changes smoothly between `change.from` and `change.to`, never in a jump.
3. Road widths are given at zooms 13, 16 and 18; close in they are `nearFactor` times wider.
4. One set of marks at every zoom. Nothing but the call, a rig, water and a closure may use a strong color. Rigs are roughly to scale with each other (`vehicles`): an engine is `engineLength` long at every zoom and on both maps, from zoom `fullFromZoom` inward, until the map's own scale makes it bigger; then all grow together to their real size. Farther out they keep the size they have against the map there, so they shrink with the streets, down to `leastEngine` and `leastCar` points: the same picture, only smaller (a responding one's edge heavier), the tap area still 44 points, the age beside an old one still readable. One drawing per kind at every zoom, its code on the roof; a label beside it only where the code doesn't fit there. An estimated rig has a dotted edge, no words.
5. Drawn from the top: the call's pin, rigs (responding, then on scene, then idle, then old or estimated), nearest hydrant and its hose line, closed streets, site points, other hydrants, layer marks. Call, rigs and nearest hydrant are never left out to make room.
6. Hydrants are one plain light blue until `zooms.hydrantClass`, then the color and the letter of their class; the nearest until `zooms.hose`, when its hose line, class and length come together. The line ends at the building's wall. Color never says anything alone.
7. A street is drawn closed (the no-entry sign) only when it is closed fully; partly closed has a yellow warning triangle and a thin gapped line.
8. The call's building is outlined only when it is known; sides A to D only when the street of the address is (A faces it, then clockwise).
9. No shops or other points of interest, nothing in three dimensions.
10. The credit stays visible on the map: OpenMapTiles and OpenStreetMap, and the county's when its outlines are drawn.
11. Nothing is ever moved off its place to make room. A rig's middle is its live place (the hub's spot on the street where it gives one, else its position) or, with no live data, the hub's estimate, drawn as estimated. Things that are at one place lie over each other: no stepping aside, no line or dot back. A tap on rigs lying together lists them all.
12. The call's pin stands with its tip on the building and its head above it, so that the spot stays free; zoomed out it is smaller (`widths.pinScale`, between `zooms.pinGrows` and `zooms.pinGrown`).
13. Only a label chooses a side (a rig's code close in, the hose's length, a side's letter), never what it names.

`colors` are the day's; `nightColors` holds only those that differ by night.
