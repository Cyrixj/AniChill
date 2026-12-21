#!/bin/sh
# Packs Modules/<name> into App/Resources with fixed timestamps, so the same
# source always gives the same file.
set -e
cd "$(dirname "$0")/.."
name="$1"
out="$PWD/App/Resources/$name.zip"
work="$(mktemp -d)"
cp "Modules/$name/module.json" "Modules/$name/index.js" "$work/"
touch -t 202601010000 "$work"/*
rm -f "$out"
(cd "$work" && zip -qX "$out" module.json index.js)
rm -r "$work"
