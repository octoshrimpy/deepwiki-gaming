#!/usr/bin/env bash
set -euo pipefail

# run.sh — run the whole pipeline for all channels in channels.txt
# Usage: ./run.sh

if [[ ! -f channels.txt ]]; then
  echo "channels.txt not found" >&2
  exit 1
fi

# catch errors and ctrl-c
trap 'echo "Error or interrupted. Exiting." >&2; exit 1' ERR

./batch-grab.sh ./channels.txt ./captions
./vtt2txt.sh ./captions ./cleaned

echo "All done. Captions in ./captions/, cleaned text in ./cleaned/"
