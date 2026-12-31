# The map's look

1. `SizeUpKit/Sources/SizeUpKit/Resources/map-look.json` holds the colors (day, night), line widths, text sizes and zooms; icons are with the icon set.
2. Quiet streets far out, a stronger pre-plan look close in: every value changes smoothly between `change.from` and `change.to`, never in a jump.
3. Road widths are given at zooms 13, 16 and 18; close in they are `nearFactor` times wider.
4. One set of marks at every zoom. Nothing but the call, a rig, water and a closure may use a strong color.
5. Drawn from the top: call, rigs, nearest hydrant and its hose line, closed streets, site points, other hydrants, layer marks. Call, rigs and nearest hydrant are never left out to make room.
6. Hydrants are one plain light blue until `zooms.hydrantClass`, then the color and the letter of their class. Color never says anything alone.
7. A street is drawn closed only when it is closed fully.
8. The call's building is outlined only when it is known; sides A to D only when the street of the address is (A faces it, then clockwise).
9. No shops or other points of interest, nothing in three dimensions.
10. The credit stays visible on the map: OpenMapTiles and OpenStreetMap, and the county's when its outlines are drawn.

`colors` are the day's; `nightColors` holds only those that differ by night.
