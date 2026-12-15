#!/bin/zsh
# Builds the app and packages it for sharing: dist/MicDrop-<version>.zip
set -euo pipefail
cd "${0:A:h}"
./build.sh --no-install
VERSION=$(cat VERSION)
rm -rf dist && mkdir -p dist
ditto -c -k --norsrc --noextattr --keepParent "build/Mic Drop.app" "dist/MicDrop-$VERSION.zip"
echo "Package: dist/MicDrop-$VERSION.zip ($(du -h "dist/MicDrop-$VERSION.zip" | cut -f1))"
