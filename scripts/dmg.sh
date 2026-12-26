#!/bin/sh
# Packs dist/Peekalong.app into dist/Peekalong.dmg with a shortcut to Applications.
set -eu
cd "$(dirname "$0")/.."
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R dist/Peekalong.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f dist/Peekalong.dmg
hdiutil create -quiet -volname Peekalong -srcfolder "$STAGE" -fs HFS+ -format UDZO dist/Peekalong.dmg
echo "Built dist/Peekalong.dmg"
