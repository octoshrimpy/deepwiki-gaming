#!/usr/bin/env bash
set -euo pipefail

# batch-transcribe.sh
# Runs ./yt-transcribe-channel-noapi.sh for a list of channels (handles or URLs),
# with a nice CLI progress bar + spinner.
#
# Usage:
#   ./batch-transcribe.sh channels.txt [OUT_DIR_BASE]
#
# channels.txt format (tab-separated or double-space-separated is fine):
#   Name<TAB>https://www.youtube.com/@Handle
#
# Deps: bash, jq, tput (optional), and either `yt-dlp` or `uvx yt-dlp`.
# The per-channel script must be present and executable:
#   ./yt-transcribe-channel-noapi.sh
#
# Tips:
# - The previous script takes UC… or UU…; we resolve @handles -> UC… using yt-dlp (no API keys).
# - Progress bar shows channel-level progress; inside each channel, the called script logs details.

### Config / Args
GRAB_FAILED=0
if [[ "${1-}" == "--grab-failed" ]]; then
	GRAB_FAILED=1
	shift
fi

CHANNELS_FILE="${1:-channels.txt}" # ignored when --grab-failed
OUT_BASE="${2:-./captions-batch}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUB_SCRIPT="${SCRIPT_DIR}/yoink.sh"
LOG_DIR="${OUT_BASE}/_logs"
mkdir -p "$LOG_DIR"
RUN_LOG="${LOG_DIR}/batch-$(date +%Y%m%d-%H%M%S).log"

### Check deps
if [[ ! -x "$SUB_SCRIPT" ]]; then
	echo "Error: required script not found or not executable: $SUB_SCRIPT" >&2
	exit 1
fi

if command -v uvx >/dev/null 2>&1; then
  YT=(uvx --with 'yt-dlp[default,curl-cffi]' yt-dlp)
elif command -v yt-dlp >/dev/null 2>&1; then
  YT=(yt-dlp)
else
	echo "Error: neither yt-dlp nor uvx found. Install uv and try again:
  curl -LsSf https://astral.sh/uv/install.sh | sh
  uvx yt-dlp --version" >&2
	exit 1
fi

command -v jq >/dev/null 2>&1 || {
	echo "Error: jq is required."
	exit 1
}

### Colors (optional)
if command -v tput >/dev/null 2>&1 && [[ -t 1 ]]; then
	BOLD="$(tput bold)"
	DIM="$(tput dim)"
	RESET="$(tput sgr0)"
	RED="$(tput setaf 1)"
	GRN="$(tput setaf 2)"
	YEL="$(tput setaf 3)"
	BLU="$(tput setaf 4)"
else
	BOLD=""
	DIM=""
	RESET=""
	RED=""
	GRN=""
	YEL=""
	BLU=""
fi

### Helpers
sanitize() { # filename-safe
	tr -cd '[:alnum:]._ -' | sed -E 's/[[:space:]]+/_/g; s/_+/_/g; s/^_+|_+$//g'
}

progress_bar() { # progress_bar CURRENT TOTAL [WIDTH]
	local cur=$1 total=$2 width=${3:-40}
	((total <= 0)) && total=1

	local percent=$((100 * cur / total))
	local filled=$((width * cur / total))
	local empty=$((width - filled))

	# Build the bar without subshells
	local left right
	printf -v left '%*s' "$filled" ''
	printf -v right '%*s' "$empty" ''
	left=${left// /${GRN}▰${RESET}}
	right=${right// /${DIM}▱${RESET}}

	printf "\r[%s%s] %3d%% (%d/%d)" "$left" "$right" "$percent" "$cur" "$total"
}

# Enhanced spinner: [cur / total_in_channel / TOTAL_CHANNELS]  Channel: Title
spinner() { # spinner CHILD_PID CH_LOG CH_TOTAL_VIDS CHAN_IDX TOTAL_CHANS "Channel Name"
	# shellcheck disable=SC2034
	# unused chan_idx, total_chans if want later
	local child="$1" ch_log="$2" ch_total="$3" chan_idx="$4" total_chans="$5"
	shift 5
	local name="$*"

	local cur=0 title="" last_draw="" cols
	#   local spin='-\|/'
	local -a frames
	frames=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
	local i=0

	while kill -0 "$child" 2>/dev/null; do
		# Read the last ~400 lines to find newest signals (title/progress)
		local block
		block="$(tail -n 400 "$ch_log" 2>/dev/null || true)"

		# Prefer our structured TITLE lines (fast + reliable)
		local tline
		tline="$(printf '%s\n' "$block" | grep -E '^TITLE:' | tail -n1 || true)"
		if [[ -n "$tline" ]]; then
			title="${tline#TITLE:}"
		fi

		# Progress: "Downloading video X of Y" if present
		local pline
		pline="$(printf '%s\n' "$block" | grep -E '^Downloading[[:space:]]+video[[:space:]]+[0-9]+[[:space:]]+of[[:space:]]+[0-9]+' | tail -n1 || true)"
		if [[ -n "$pline" && "$pline" =~ ^Downloading[[:space:]]video[[:space:]]([0-9]+)[[:space:]]of[[:space:]]([0-9]+) ]]; then
			cur="${BASH_REMATCH[1]}"
			ch_total="${BASH_REMATCH[2]}"
		fi

		# Fallback progress: count how many TITLE lines we’ve seen (1-based)
		# Ensures cur increases even when yt-dlp omits the "Downloading video X of Y" line.
		local seen
		seen="$(printf '%s\n' "$block" | grep -cE '^TITLE:' || true)"
		if [[ "$seen" =~ ^[0-9]+$ ]] && ((seen > cur)); then
			cur="$seen"
		fi

		# Destination fallback (non-subtitle runs)
		if [[ -z "$title" ]]; then
			local dline
			dline="$(printf '%s\n' "$block" | grep -E '^\[download\][[:space:]]+Destination:' | tail -n1 || true)"
			if [[ -n "$dline" ]]; then
				title="${dline#*[[:space:]]Destination: }"
			fi
		fi

		# Subtitle-only fallback: ID → title lookup once
		if [[ -z "$title" ]]; then
			local iline vid t
			iline="$(printf '%s\n' "$block" | grep -E '^[A-Za-z0-9_-]{11}:[[:space:]]+Downloading[[:space:]]+subtitles' | tail -n1 || true)"
			if [[ -n "$iline" ]]; then
				vid="${iline%%:*}"
				t="$("${YT[@]}" --no-warnings -J "https://www.youtube.com/watch?v=${vid}" 2>/dev/null | jq -r '.title // empty')"
				if [[ -n "$t" ]]; then title="$t"; fi
			fi
		fi

		cols="$(term_cols)"
		i=$(((i + 1) % ${#frames[@]}))

		local glyph="${frames[i]}"
		# Head shows per-video and per-channel position
		# Format: "⟲ [ cur / ch_total / total_chans ] [ ch_idx / total_chans ]  "
		local head="     ${BLU}${BOLD}${glyph}${RESET} ${DIM} ${cur:-0}/${ch_total:-?}${RESET}"
		local tail=": ${title}"

		# Truncate tail to fit
		local max_tail=$((cols - ${#head}))
		((max_tail < 8)) && max_tail=8
		((${#tail} > max_tail)) && tail="${tail:0:$((max_tail - 1))}…"

		local line="${DIM}${head}${RESET}${tail}"
		if [[ "$line" != "$last_draw" ]]; then
			# Clear line before printing (carriage return + clear to EOL)
			printf "\r\033[K%s" "$line"
			last_draw="$line"
		fi
		sleep 0.1
	done
	cols="$(term_cols)"
	printf "\r\033[K%*s\r" "$cols" ""
}

resolve_channel_id() { # URL_or_Handle  ->  UCxxxxxxxxxxxxxxxxxxxxxx
	local in="$1"
	# Normalize to a channel/handle URL
	local url
	case $in in
	https://www.youtube.com/*) url="$in" ;;
	@*) url="https://www.youtube.com/${in#@}" ;;
	*) url="https://www.youtube.com/${in}" ;;
	esac

	# Try yt-dlp first (works for many channel/handle pages)
	# --no-warnings to avoid noise; --flat-playlist 1 entry is fast
	local uc=""
	if uc="$("${YT[@]}" --no-warnings -J --flat-playlist --playlist-end 1 "${url%/}/videos" 2>/dev/null |
		jq -r '.channel_id // .entries[0].channel_id // empty')" && [[ "$uc" =~ ^UC[0-9A-Za-z_-]{22}$ ]]; then
		printf "%s" "$uc"
		return 0
	fi
	# Try root without /videos
	if uc="$("${YT[@]}" --no-warnings -J --flat-playlist --playlist-end 1 "$url" 2>/dev/null |
		jq -r '.channel_id // .entries[0].channel_id // empty')" && [[ "$uc" =~ ^UC[0-9A-Za-z_-]{22}$ ]]; then
		printf "%s" "$uc"
		return 0
	fi

	# Fallback: scrape HTML for channelExternalId / channelId
	# Some regions require a UA; also follow redirects.
	if command -v curl >/dev/null 2>&1; then
		local html
		html="$(curl -sL -A 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120 Safari/537.36' "$url")" || true
		uc="$(printf '%s' "$html" |
			grep -oE 'channelExternalId":"UC[0-9A-Za-z_-]{22}' |
			head -n1 | sed -E 's/.*"UC/UC/')" || true
		if [[ -z "$uc" ]]; then
			uc="$(printf '%s' "$html" |
				grep -oE '("channelId"|"externalId)":"UC[0-9A-Za-z_-]{22}' |
				head -n1 | sed -E 's/.*"UC/UC/')" || true
		fi
		if [[ "$uc" =~ ^UC[0-9A-Za-z_-]{22}$ ]]; then
			printf "%s" "$uc"
			return 0
		fi
	fi

	return 1
}

erase_last_lines() {  # usage: erase_last_lines N
  local n=${1:-1}
  for ((i=0; i<n; i++)); do
    printf '\r'; tput el; tput cuu1
  done
  tput cud1
}

read_channels() { # parse lines "Name<sep>URL"
	# Accept TAB or two+ spaces as separator; skip empty and comment lines
	awk '
    /^[[:space:]]*$/ { next }
    /^[[:space:]]*#/ { next }
    {
      line=$0
      # Replace multiple tabs/spaces with a single tab, then split on tab.
      gsub(/[[:space:]][[:space:]]+/, "\t", line)
      n=split(line, a, /\t/)
      if (n>=2) {
        name=a[1]; url=a[2]
        print name "\t" url
      }
    }
  ' "$CHANNELS_FILE"
}

term_cols() {
	local cols
	if [[ -n "${COLUMNS-}" && "$COLUMNS" =~ ^[0-9]+$ ]]; then
		cols="$COLUMNS"
	elif command -v tput >/dev/null 2>&1 && [[ -t 1 ]]; then
		cols="$(tput cols 2>/dev/null || echo 80)"
	else
		cols=80
	fi
	printf '%s' "$cols"
}

channel_video_count_from_uc() { # UC… -> int (size of uploads playlist)
	local uc="$1"
	local uu="UU${uc:2}"
	# --flat-playlist avoids fetching media; -J gives JSON with full entries
	# jq length is the count; yt-dlp will paginate the playlist.
	"${YT[@]}" --no-warnings --flat-playlist -J "https://www.youtube.com/playlist?list=${uu}" 2>/dev/null |
		jq -r '.entries | length' 2>/dev/null
}

# Compose LINES from *_channel_.failed markers in LOG_DIR
# Each failed channel has a .meta file with "NAME<TAB>URL<TAB>UC_ID"
failed_lines_from_logs() {
	shopt -s nullglob
	for f in "${LOG_DIR}"/*.failed; do
		base="${f%.failed}"
		meta="${base}.meta"
		if [[ -s "$meta" ]]; then
			# emit "NAME<TAB>URL"
			awk -F'\t' 'NR==1 { if (NF>=2) print $1 "\t" $2 }' "$meta"
		fi
	done
}

# Record meta so we can reconstruct failures later
write_channel_meta() { # SAFE_NAME NAME URL UC_ID
	local safe="$1" name="$2" url="$3" uc="$4"
	printf '%s\t%s\t%s\n' "$name" "$url" "$uc" >"${LOG_DIR}/${safe}.meta"
}

### Main
mkdir -p "$OUT_BASE"

if ((GRAB_FAILED)); then
	mapfile -t LINES < <(failed_lines_from_logs | awk 'NF')
else
	mapfile -t LINES < <(read_channels)
fi

TOTAL="${#LINES[@]}"
if ((TOTAL == 0)); then
	if ((GRAB_FAILED)); then
		echo "No failed channels found in: $LOG_DIR (no *.failed markers present)" >&2
	else
		echo "No channel entries found in $CHANNELS_FILE" >&2
	fi
	exit 1
fi

echo -e "${BOLD}Found ${TOTAL} channel(s) to yoink${RESET}"
echo "Log: $RUN_LOG"
echo

DONE=0
FAILED=0

for idx in "${!LINES[@]}"; do
	IFS=$'\t' read -r NAME URL <<<"${LINES[$idx]}"
	SAFE_NAME="$(printf '%s' "$NAME" | sanitize)"

	printf "%s %s\n" "${DIM}$((DONE + 1))/${TOTAL}${RESET} ${BLU}→${RESET}" "${BOLD}${NAME}${RESET}  ${DIM}(${URL})${RESET}"

	UC_ID=""
	if ! UC_ID="$(resolve_channel_id "$URL")"; then
		echo -e "  ${RED}Failed to resolve UC channel ID${RESET}" | tee -a "$RUN_LOG"
		FAILED=$((FAILED + 1))
		DONE=$((DONE + 1))
		progress_bar "$DONE" "$TOTAL"
		echo
		continue
	fi

	# Choose output dir per channel (human-readable)
	OUT_DIR="${OUT_BASE}/${SAFE_NAME}"
	mkdir -p "$OUT_DIR"

	# Determine total videos in this channel once (UC → UU playlist)
	CH_TOTAL="$(channel_video_count_from_uc "$UC_ID" || echo "?")"

	# Persist meta and clear old failure marker if present
	write_channel_meta "$SAFE_NAME" "$NAME" "$URL" "$UC_ID"
	rm -f "${LOG_DIR}/${SAFE_NAME}.failed" 2>/dev/null || true

	# Run sub-script; capture to per-channel log
	CH_LOG="${LOG_DIR}/${SAFE_NAME}.log"
	(
		set -x
		"$SUB_SCRIPT" "$UC_ID" "$OUT_DIR"
	) &>"$CH_LOG" &
	child=$!

	# Live status line
	spinner "$child" "$CH_LOG" "$CH_TOTAL" "$((idx + 1))" "$TOTAL" "$NAME"

	if wait "$child"; then
		echo -e "  ${GRN}Done${RESET} → ${DIM}${OUT_DIR}${RESET}"
		rm -f "${LOG_DIR}/${SAFE_NAME}.failed" 2>/dev/null || true
	else
		erase_last_lines 2
		echo -e "  ${RED}${BOLD}⚠️ ${RESET}${RED}${NAME}${RESET}  ${DIM}${CH_LOG}${RESET}"
		: >"${LOG_DIR}/${SAFE_NAME}.failed"
		FAILED=$((FAILED + 1))
	fi

	DONE=$((DONE + 1))
	progress_bar "$DONE" "$TOTAL"
	echo
	echo

done

echo
if ((FAILED == 0)); then
	echo -e "${GRN}All ${TOTAL} channel(s) completed successfully.${RESET}"
else
	echo -e "${YEL}${TOTAL} total, $((TOTAL - FAILED)) ok, ${FAILED} failed.${RESET}"
	echo "Inspect logs in: $LOG_DIR"
fi
