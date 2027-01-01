#!/bin/sh
# Writes App/Resources/map-icons/map-icons.svg from SizeUpKit's MapGlyphs.swift.
set -e
cd "$(dirname "$0")/../SizeUpKit"
WRITE_MAP_ICONS=1 exec swift test --filter theSvgOfTheMapsShapes
