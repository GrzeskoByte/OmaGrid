#!/bin/sh
# Sync this repo into the installed plugin folder (replaces the dev symlink,
# which omarchy plugin validate forbids). Run after editing repo files.
set -e
DEST="$HOME/.config/omarchy/plugins/io.github.grzeskobyte.omagrid"
mkdir -p "$DEST"
cp -r "$(dirname "$0")"/manifest.json "$(dirname "$0")"/OmaGrid.qml \
      "$(dirname "$0")"/LabelGenerator.js "$(dirname "$0")"/config.json \
      "$(dirname "$0")"/README.md "$(dirname "$0")"/LICENSE "$(dirname "$0")"/preview.png "$DEST"
echo "synced -> $DEST"
