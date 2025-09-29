#!/usr/bin/env bash
set -euo pipefail

# yt-transcribe-channel-noapi.sh
# No tokens, no gcloud. Uses yt-dlp via uv if available.
#
# Usage:
#   ./yt-transcribe-channel-noapi.sh UCxxxxxxxxxxxxxxxxxxxxxx [OUT_DIR]

YTDLP_IMPERSONATE="${YTDLP_IMPERSONATE:-chrome}"

CHANNEL_ID="${1:-}"
if [[ -z "$CHANNEL_ID" ]]; then
  echo "Usage: $0 UC_CHANNEL_ID [OUT_DIR]" >&2
  exit 1
fi

# Resolve yt-dlp runner: prefer uvx yt-dlp with impersonation, else system yt-dlp
if command -v uvx >/dev/null 2>&1; then
  YT_DLP=(uvx --with 'yt-dlp[default,curl-cffi]' yt-dlp)
elif command -v yt-dlp >/dev/null 2>&1; then
  YT_DLP=(yt-dlp)
else
  echo "yt-dlp not found. Install via uv: 
    curl -LsSf https://astral.sh/uv/install.sh | sh
    uvx yt-dlp --version" >&2
  exit 1
fi

# Accept UC… or UU… (uploads playlist) id
if [[ "$CHANNEL_ID" =~ ^UC[0-9A-Za-z_-]{22}$ ]]; then
  UPLOADS_PL="UU${CHANNEL_ID:2}"
elif [[ "$CHANNEL_ID" =~ ^UU[0-9A-Za-z_-]{22}$ ]]; then
  UPLOADS_PL="$CHANNEL_ID"
else
  echo "Error: first arg must be a UC… channel id (or UU… uploads playlist id)." >&2
  exit 1
fi

OUT_DIR="${2:-"./captions-${CHANNEL_ID}"}"
mkdir -p "$OUT_DIR"

PLAYLIST_URL="https://www.youtube.com/playlist?list=${UPLOADS_PL}"

echo ">>> Listing/downloading EN captions for uploads playlist: ${UPLOADS_PL}"
echo ">>> Output dir: ${OUT_DIR}"

# Prefer human EN, fall back to auto EN; convert to VTT; skip media
# Also emit a clean title line for the outer spinner to read.
"${YT_DLP[@]}" \
  --impersonate "$YTDLP_IMPERSONATE" \
  --print before_dl:"TITLE:%(title)s" \
  --yes-playlist \
  --skip-download \
  --write-sub --write-auto-sub \
  --sub-langs "en" \
  --convert-subs vtt \
  -o "${OUT_DIR}/%(id)s__%(title).200B.%(ext)s" \
  "$PLAYLIST_URL"

# --- Post-process: VTT → TXT (plain text) ---
# Set KEEP_VTT=1 to keep the .vtt files; otherwise they’re removed after .txt is created.
shopt -s nullglob
vtt_to_txt() {
  # Strip WEBVTT headers, timing lines, cue IDs, tags; collapse extra blanks
  # Also decode basic HTML entities that often appear in captions.
  awk '
    BEGIN { IGNORECASE=1 }
    /^WEBVTT/ { next }
    /^NOTE($| )/ { in_note=1; next }
    in_note && NF==0 { in_note=0; next }
    in_note { next }
    /-->/ { next }                 # timing lines
    /^[[:space:]]*$/ { blank++ ; next }   # collapse blanks later
    { 
      line=$0
      gsub(/<[^>]+>/,"",line)      # drop tags
      gsub(/&nbsp;/," ",line)
      gsub(/&amp;/,"\\&",line)
      gsub(/&lt;/,"<",line)
      gsub(/&gt;/,">",line)
      gsub(/&quot;/,"\"",line)
      gsub(/&#39;/,"'\''",line)
      if (length(line)>0) {
        if (printed && blank>0) print ""   # single blank between blocks
        print line
        printed=1; blank=0
      }
    }
  '
}

for vtt in "${OUT_DIR}"/*.vtt; do
  txt="${vtt%.vtt}.txt"
  vtt_to_txt < "$vtt" > "$txt"
  if [[ -s "$txt" && -z "${KEEP_VTT:-}" ]]; then rm -f "$vtt"; fi
done


echo ">>> Done. Captions saved under: ${OUT_DIR}"

# Optional manifest (requires jq)
if command -v jq >/dev/null 2>&1; then
  echo ">>> Writing manifest (captions-manifest.json)..."
  $YT_DLP -J --flat-playlist "$PLAYLIST_URL" \
    | jq '{channel_uploads_playlist: .id, entries: [.entries[] | {id, title}]}' \
    > "${OUT_DIR}/captions-manifest.json" || true
fi
