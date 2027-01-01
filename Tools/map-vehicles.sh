#!/bin/sh
# Brings over the website's own drawings of the rigs seen from above, `V` in sizeup/web/static/cadmap.js, into
# SizeUpKit's VehicleShapes.swift and App/Resources/map-icons/map-vehicles.svg. Never edit either by hand.
#     Tools/map-vehicles.sh <sizeup checkout> [commit]
set -e
cd "$(dirname "$0")/.."
js=$(mktemp)
trap 'rm -f "$js"' EXIT
git -C "$1" show "${2:-origin/main}:sizeup/web/static/cadmap.js" \
  | sed -n '/^  const R = (c, x, y/,/^  const vehSvg/p' | sed '$d' | sed '/^  \/\/ its drawing/d' > "$js"
cat >> "$js" <<'JS'
// Every element as one path of M, L, C and Z, absolute: what both the app and an SVG take.
const n = (v) => String(Math.round(v * 1000) / 1000);
const K = 0.5523;
function rect(x, y, w, h, r) {
  if (!r) return `M${n(x)} ${n(y)}L${n(x + w)} ${n(y)}L${n(x + w)} ${n(y + h)}L${n(x)} ${n(y + h)}Z`;
  r = Math.min(r, w / 2, h / 2);
  const c = r * (1 - K), p = (...v) => v.map(n).join(" ");
  return `M${p(x + r, y)}L${p(x + w - r, y)}C${p(x + w - c, y, x + w, y + c, x + w, y + r)}L${p(x + w, y + h - r)}`
    + `C${p(x + w, y + h - c, x + w - c, y + h, x + w - r, y + h)}L${p(x + r, y + h)}`
    + `C${p(x + c, y + h, x, y + h - c, x, y + h - r)}L${p(x, y + r)}C${p(x, y + c, x + c, y, x + r, y)}Z`;
}
function circle(x, y, r) {
  const k = r * K, p = (...v) => v.map(n).join(" ");
  return `M${p(x + r, y)}C${p(x + r, y + k, x + k, y + r, x, y + r)}C${p(x - k, y + r, x - r, y + k, x - r, y)}`
    + `C${p(x - r, y - k, x - k, y - r, x, y - r)}C${p(x + k, y - r, x + r, y - k, x + r, y)}Z`;
}
function path(d) {
  const t = d.match(/[A-Za-z]|-?(\d+\.?\d*|\.\d+)/g);
  let out = "", i = 0, x = 0, y = 0, c = "";
  const num = () => Number(t[i++]);
  while (i < t.length) {
    if (/[A-Za-z]/.test(t[i])) c = t[i++];
    if (c === "M" || c === "L") { x = num(); y = num(); out += `${c}${n(x)} ${n(y)}`; if (c === "M") c = "L"; }
    else if (c === "H") { x = num(); out += `L${n(x)} ${n(y)}`; }
    else if (c === "V") { y = num(); out += `L${n(x)} ${n(y)}`; }
    else if (c === "Q") {
      const qx = num(), qy = num(), ex = num(), ey = num();
      out += `C${[x + 2 / 3 * (qx - x), y + 2 / 3 * (qy - y), ex + 2 / 3 * (qx - ex), ey + 2 / 3 * (qy - ey), ex, ey].map(n).join(" ")}`;
      x = ex; y = ey;
    } else if (c === "C") {
      const v = [num(), num(), num(), num(), num(), num()];
      out += `C${v.map(n).join(" ")}`; x = v[4]; y = v[5];
    } else if (c === "Z") out += "Z";
    else throw new Error("a path command this can't bring over: " + c);
  }
  return out;
}
// (one drawing at every zoom: the detailed one. The website's simplified layers ("lo") are left out.)
const layers = (art) => (art.match(/<[^>]*>/g) || []).filter((e) => !/class="[^"]* lo"/.test(e)).map((e) => {
  const tag = e.match(/^<(\w+)/)[1], a = {};
  for (const m of e.matchAll(/([\w-]+)="([^"]*)"/g)) a[m[1]] = m[2];
  const d = tag === "rect" ? rect(+a.x, +a.y, +a.width, +a.height, +(a.rx || 0))
    : tag === "circle" ? circle(+a.cx, +a.cy, +a.r) : tag === "path" ? path(a.d) : null;
  if (d === null) throw new Error("an element this can't bring over: " + tag);
  return [a.class.replace(/ hi$/, ""), d];
});
let swift = "// Made by Tools/map-vehicles.sh from the website's drawings (cadmap.js `V`). Do not edit.\n\n"
  + "extension VehicleShape {\n    /// In decimetres, the front at the top. Sizes in metres; the least in points.\n"
  + "    public static func of(_ kind: VehicleKind) -> VehicleShape {\n        switch kind {\n";
for (const [kind, v] of Object.entries(V)) {
  swift += `        case .${kind}:\n            VehicleShape(length: ${v.len}, width: ${v.wid}, leastLength: ${v.minl}, leastWidth: ${v.minw}, layers: [\n`
    + layers(v.art).map(([c, d]) => `                Layer("${c}", "${d}"),\n`).join("") + "            ])\n";
}
print(swift + "        }\n    }\n}");
JS
/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc "$js" > SizeUpKit/Sources/SizeUpKit/VehicleShapes.swift
cd SizeUpKit && WRITE_MAP_VEHICLES=1 exec swift test --filter theSvgOfTheVehiclesIsMadeFromWhatTheAppDraws
