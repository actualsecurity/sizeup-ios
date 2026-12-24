#!/bin/sh
# SizeUpKit's tests, with or without Xcode. Without it, the command line tools have Swift Testing but don't look for it.
cd "$(dirname "$0")/../SizeUpKit" || exit 1
dev=$(xcode-select -p)
case $dev in
*CommandLineTools)
    f=$dev/Library/Developer/Frameworks
    exec swift test -Xswiftc -F -Xswiftc "$f" -Xlinker -F -Xlinker "$f" -Xlinker -rpath -Xlinker "$f" \
        -Xlinker -rpath -Xlinker "$dev/Library/Developer/usr/lib" "$@" ;;
*) exec swift test "$@" ;;
esac
