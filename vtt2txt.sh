#!/usr/bin/env bash
set -euo pipefail

# vtt2txt.sh — bulk-clean .vtt into .txt (recursive, preserves folders)
# Usage: ./vtt2txt.sh SOURCE_DIR OUTPUT_DIR
# Example: ./vtt2txt.sh ./captions/ ./cleaned/

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 SOURCE_DIR OUTPUT_DIR" >&2
  exit 1
fi

SRC="${1%/}"
DST="${2%/}"

[[ -d "$SRC" ]] || { echo "Source dir not found: $SRC" >&2; exit 1; }
mkdir -p -- "$DST"

# Resolve absolute paths without realpath
pushd "$SRC" >/dev/null;  SRC_ABS="$(pwd)";  popd >/dev/null
pushd "$DST"  >/dev/null;  DST_ABS="$(pwd)";  popd >/dev/null

# Walk .vtt (any case), safely handle spaces/newlines
while IFS= read -r -d '' f; do
  # Make absolute & relative paths
  case "$f" in /*) FABS="$f" ;; *) FABS="$SRC_ABS/$f" ;; esac
  REL="${FABS#$SRC_ABS/}"
  fname="$(basename -- "$REL")"
  dname="$(dirname -- "$REL")"
  stem="${fname%.*}"
  out_dir="$DST_ABS/$dname"
  out="$out_dir/$stem.txt"
  mkdir -p -- "$out_dir"

  # IMPORTANT: no literal `--` before "$FABS" (caused your error)
  awk '
    BEGIN { in_note = 0 }

    function ltrim(s){ sub(/^[ \t\r\n]+/, "", s); return s }
    function rtrim(s){ sub(/[ \t\r\n]+$/, "", s); return s }
    function trim(s){ return rtrim(ltrim(s)) }

    {
      line = $0
    }

    # Strip UTF-8 BOM on first line
    NR==1 { sub(/^\xef\xbb\xbf/,"", line) }

    # Drop common headers
    NR==1 && line ~ /^WEBVTT(\b|$)/ { next }
    line ~ /^(Kind:|Language:|Style:|Region:)/ { next }

    # NOTE blocks (until blank line)
    in_note {
      if (line ~ /^[[:space:]]*$/) in_note=0
      next
    }
    line ~ /^NOTE(\b|$)/ { in_note=1; next }

    # Timestamp cue lines
    line ~ /-->/ { next }

    # Pure numeric cue IDs
    line ~ /^[[:space:]]*[0-9]+[[:space:]]*$/ { next }

    # Remove all simple HTML-ish tags, including <c> and <00:12.000>
    { gsub(/<[^>]+>/, "", line) }

    # Music-note padding
    {
      gsub(/^[[:space:]]*[♪♫]+[[:space:]]*/, "", line)
      gsub(/[[:space:]]*[♪♫]+[[:space:]]*$/, "", line)
    }

    # Whole-line SFX like [Music], (Laughter), {Applause}
    {
      tmp = trim(line)
      if (tmp ~ /^\[[^][]+\]$/ || tmp ~ /^\([^()]+\)$/ || tmp ~ /^\{[^{}]+\}$/) next
    }

    # Normalize whitespace, drop empties
    { gsub(/[ \t\r]+/, " ", line); line = trim(line) }
    line == "" { next }

    # Dedup: collapse ONLY consecutive duplicates
    {
      if (line != prev) print line
      prev = line
    }
  ' "$FABS" > "$out"

  printf "✓ %s -> %s\n" "$REL" "${out#$DST_ABS/}"
done < <(cd "$SRC_ABS" && find . -type f \( -iname "*.vtt" \) -print0)

echo "Done. Output in: $DST_ABS"
