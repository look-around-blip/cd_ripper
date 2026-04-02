#!/usr/bin/env bash

set -euo pipefail

DEVICE="${CD_DEVICE:-/dev/cdrom}"
OUTPUT_DIR="${OUTPUT_DIR:-/output}"
MP3_DIR="${MP3_DIR:-/mp3}"
LOG_DIR="${LOG_DIR:-/logs}"
LOG_FILE_NAME="${LOG_FILE_NAME:-ripper.log}"
POLL_INTERVAL="${POLL_INTERVAL:-10}"
EJECT_AFTER_RIP="${EJECT_AFTER_RIP:-true}"
CREATE_MP3="${CREATE_MP3:-true}"
MP3_BITRATE="${MP3_BITRATE:-320k}"
TITLE_REQUEST_DIR="${TITLE_REQUEST_DIR:-${LOG_DIR}/title-requests}"
HOST_TITLE_REQUEST_DIR="${HOST_TITLE_REQUEST_DIR:-./logs/title-requests}"
POST_EJECT_GRACE_PERIOD="${POST_EJECT_GRACE_PERIOD:-30}"

LAST_MEDIA_ID=""
DEVICE_BASENAME=""
MEDIA_CHANGE_COUNTER_FILE=""
REQUESTED_MEDIA_TITLE=""

mkdir -p "$OUTPUT_DIR" "$MP3_DIR" "$LOG_DIR"
mkdir -p "$TITLE_REQUEST_DIR"
LOG_FILE="${LOG_DIR}/${LOG_FILE_NAME}"
touch "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

require_command() {
  local command_name="$1"
  if ! command -v "$command_name" >/dev/null 2>&1; then
    log "Required command '$command_name' is not available in the container."
    exit 1
  fi
}

resolve_device() {
  if [[ -e "$DEVICE" ]]; then
    readlink -f "$DEVICE" 2>/dev/null || printf '%s\n' "$DEVICE"
    return 0
  fi

  return 1
}

set_device_paths() {
  DEVICE_BASENAME="$(basename "$resolved_device")"
  if [[ ! -e "/sys/class/block/${DEVICE_BASENAME}" && -e /sys/class/block/sr0 ]]; then
    DEVICE_BASENAME="sr0"
  fi
  MEDIA_CHANGE_COUNTER_FILE="/sys/class/block/${DEVICE_BASENAME}/device/evt_media_change"
}

get_media_change_counter() {
  if [[ -n "$MEDIA_CHANGE_COUNTER_FILE" && -r "$MEDIA_CHANGE_COUNTER_FILE" ]]; then
    cat "$MEDIA_CHANGE_COUNTER_FILE" 2>/dev/null || true
  fi
}

audio_disc_toc() {
  cd-info --no-device-info --no-disc-mode "$DEVICE" 2>/dev/null
}

audio_disc_id() {
  cd-discid "$DEVICE" 2>/dev/null
}

audio_disc_query() {
  cdparanoia -d "$DEVICE" -Q 2>/dev/null
}

data_disc_probe() {
  blkid -p -o export "$DEVICE" 2>/dev/null
}

dvd_probe() {
  dvdbackup -I -i "$DEVICE" 2>/dev/null
}

disc_is_ready() {
  audio_disc_toc >/dev/null || audio_disc_id >/dev/null || audio_disc_query >/dev/null || data_disc_probe >/dev/null || dvd_probe >/dev/null
}

media_kind() {
  local toc_output probe_output dvd_output

  if toc_output="$(audio_disc_toc)"; then
    if [[ "$toc_output" == *"CD contains"* ]]; then
      printf 'audio'
      return 0
    fi
  fi

  if audio_disc_id | grep -q '[[:alnum:]]'; then
    printf 'audio'
    return 0
  fi

  if audio_disc_query | grep -qi '^ *[0-9][0-9]*\.'; then
    printf 'audio'
    return 0
  fi

  if probe_output="$(data_disc_probe)"; then
    if [[ "$probe_output" == *$'\nTYPE='* ]]; then
      printf 'data'
      return 0
    fi
  fi

  if dvd_output="$(dvd_probe)"; then
    if [[ -n "$dvd_output" ]]; then
      printf 'dvd'
      return 0
    fi
  fi

  return 1
}

get_media_id() {
  local kind="$1"
  local disc_id probe_output fs_type label uuid fallback

  case "$kind" in
    audio)
      disc_id="$(audio_disc_id | awk '{print $1}')"
      [[ -n "$disc_id" ]] || return 1
      printf 'audio:%s' "$disc_id"
      ;;
    data)
      probe_output="$(data_disc_probe)"
      fs_type="$(printf '%s\n' "$probe_output" | awk -F= '/^TYPE=/{print $2; exit}')"
      label="$(printf '%s\n' "$probe_output" | awk -F= '/^LABEL=/{print $2; exit}')"
      uuid="$(printf '%s\n' "$probe_output" | awk -F= '/^UUID=/{print $2; exit}')"
      fallback="$(blockdev --getsize64 "$DEVICE" 2>/dev/null || true)"
      printf 'data:%s:%s:%s:%s' "${fs_type:-unknown}" "${label:-nolabel}" "${uuid:-nouuid}" "${fallback:-nosize}"
      ;;
    dvd)
      fallback="$(blockdev --getsize64 "$DEVICE" 2>/dev/null || true)"
      printf 'dvd:%s' "${fallback:-nosize}"
      ;;
    *)
      return 1
      ;;
  esac
}

sanitize_id() {
  printf '%s' "$1" | tr ':/ ' '---'
}

sanitize_title() {
  local title="$1"
  title="$(printf '%s' "$title" | tr '/' '-')"
  title="$(printf '%s' "$title" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  title="$(printf '%s' "$title" | tr -s ' ')"
  printf '%s' "$title"
}

title_to_dirname() {
  local title="$1"
  title="$(sanitize_title "$title")"
  title="$(printf '%s' "$title" | tr ' ' '_')"
  title="$(printf '%s' "$title" | tr -cd '[:alnum:]_.-')"
  [[ -n "$title" ]] || title="untitled_media"
  printf '%s' "$title"
}

request_media_title() {
  local kind="$1"
  local media_id="$2"
  local safe_id request_file response_file host_response_file media_title example_title write_command

  safe_id="$(sanitize_id "$media_id")"
  request_file="${TITLE_REQUEST_DIR}/${safe_id}.request.txt"
  response_file="${TITLE_REQUEST_DIR}/${safe_id}.title.txt"
  host_response_file="${HOST_TITLE_REQUEST_DIR}/${safe_id}.title.txt"
  example_title="My Media Title"
  write_command="printf '%s\\n' '${example_title}' | sudo tee ${host_response_file} >/dev/null"

  cat >"$request_file" <<EOF
Media detected:
  kind: ${kind}
  id: ${media_id}

Provide the title for this disc by writing a single line to:
  ${response_file}

Host command:
  ${write_command}

Example:
  ${write_command}
EOF

  rm -f "$response_file"
  log "Detected ${kind} media ${media_id}. Set the title with: ${write_command}" >&2

  while true; do
    if [[ -s "$response_file" ]]; then
      media_title="$(head -n 1 "$response_file" | tr -d '\r')"
      media_title="$(sanitize_title "$media_title")"
      if [[ -n "$media_title" ]]; then
        rm -f "$request_file" "$response_file"
        REQUESTED_MEDIA_TITLE="$media_title"
        return 0
      fi
      log "Title file ${response_file} is empty after sanitizing; waiting for a non-empty title." >&2
    fi
    sleep "$POLL_INTERVAL"
  done
}

wait_for_disc_to_clear() {
  while disc_is_ready; do
    sleep "$POLL_INTERVAL"
  done
  LAST_MEDIA_ID=""
  log "Drive is empty again; watching for the next disc."
}

wait_for_manual_media_change_after_eject() {
  local initial_counter current_counter waited_seconds

  initial_counter="$(get_media_change_counter)"
  if [[ -z "$initial_counter" ]]; then
    log "No media-change counter available; falling back to drive polling after eject grace period."
    sleep "$POST_EJECT_GRACE_PERIOD"
    wait_for_disc_to_clear
    return
  fi

  LAST_MEDIA_ID=""
  log "Tray ejected. Waiting up to ${POST_EJECT_GRACE_PERIOD}s for manual tray close or disc change before probing the drive again."
  waited_seconds=0

  while true; do
    sleep "$POLL_INTERVAL"
    waited_seconds=$((waited_seconds + POLL_INTERVAL))
    current_counter="$(get_media_change_counter)"

    if [[ -z "$current_counter" ]]; then
      log "Media-change counter became unavailable; resuming normal polling."
      return
    fi

    if [[ "$current_counter" != "$initial_counter" ]]; then
      log "Detected manual media-change event; resuming drive detection."
      return
    fi

    if (( waited_seconds >= POST_EJECT_GRACE_PERIOD )); then
      log "No media-change event observed after eject grace period; resuming normal polling."
      return
    fi
  done
}

convert_wavs_to_mp3() {
  local source_dir="$1"
  local target_dir="$2"
  local wav_file base_name target_file

  log "Creating MP3 copies in ${target_dir} at bitrate ${MP3_BITRATE}."

  shopt -s nullglob
  for wav_file in "${source_dir}"/*.wav; do
    base_name="$(basename "${wav_file}" .wav)"
    target_file="${target_dir}/${base_name}.mp3"
    ffmpeg -y -i "$wav_file" -codec:a libmp3lame -b:a "$MP3_BITRATE" "$target_file" </dev/null >/dev/null 2>&1
    log "Created MP3 ${target_file}."
  done
  shopt -u nullglob
}

rip_audio_cd() {
  local media_id="$1"
  local media_title="$2"
  local timestamp title_dir disc_dir mp3_disc_dir track_count
  local started_at rip_completed_at finished_at

  timestamp="$(date '+%Y%m%d-%H%M%S')"
  title_dir="$(title_to_dirname "$media_title")"
  disc_dir="${OUTPUT_DIR}/${title_dir}"
  mp3_disc_dir="${MP3_DIR}/${title_dir}"
  started_at="$(date +%s)"
  mkdir -p "$disc_dir"
  if [[ "${CREATE_MP3}" == "true" ]]; then
    mkdir -p "$mp3_disc_dir"
  fi

  printf '%s\n' "$media_title" > "${disc_dir}/.media-title.txt"
  log "Detected audio CD ${media_id}; starting secure WAV rip to ${disc_dir}"

  if ! track_count="$(audio_disc_toc | awk -F': *' '/^  CD contains/ {print $2}' | awk '{print $1}' | tail -n1)"; then
    track_count=""
  fi

  if [[ -n "$track_count" ]]; then
    log "Disc reports ${track_count} tracks."
  fi

  (
    cd "$disc_dir"
    cdparanoia -d "$DEVICE" -B -w
  )

  rip_completed_at="$(date +%s)"
  log "Audio rip complete for ${media_id} in $((rip_completed_at - started_at)) seconds."

  if [[ "${CREATE_MP3}" == "true" ]]; then
    convert_wavs_to_mp3 "$disc_dir" "$mp3_disc_dir"
  fi

  finished_at="$(date +%s)"
  log "Audio disc ${media_id} fully processed in $((finished_at - started_at)) seconds."
}

rip_data_disc() {
  local media_id="$1"
  local media_title="$2"
  local title_dir disc_dir image_file started_at finished_at

  title_dir="$(title_to_dirname "$media_title")"
  disc_dir="${OUTPUT_DIR}/${title_dir}"
  image_file="${disc_dir}/disc.iso"
  started_at="$(date +%s)"
  mkdir -p "$disc_dir"
  printf '%s\n' "$media_title" > "${disc_dir}/.media-title.txt"

  log "Detected data disc ${media_id}; creating raw image at ${image_file}"
  dd if="$DEVICE" of="$image_file" bs=2048 conv=noerror,sync status=progress

  finished_at="$(date +%s)"
  log "Data disc ${media_id} imaged in $((finished_at - started_at)) seconds."
}

rip_dvd() {
  local media_id="$1"
  local media_title="$2"
  local title_dir disc_dir started_at finished_at

  title_dir="$(title_to_dirname "$media_title")"
  disc_dir="${OUTPUT_DIR}/${title_dir}"
  started_at="$(date +%s)"
  mkdir -p "$disc_dir"
  printf '%s\n' "$media_title" > "${disc_dir}/.media-title.txt"

  log "Detected DVD ${media_id}; backing up contents into ${disc_dir}"
  dvdbackup -i "$DEVICE" -o "$disc_dir" -M || return 1

  finished_at="$(date +%s)"
  log "DVD ${media_id} backed up in $((finished_at - started_at)) seconds."
}

eject_disc_if_configured() {
  if [[ "${EJECT_AFTER_RIP}" == "true" ]]; then
    if eject "$DEVICE" >/dev/null 2>&1; then
      log "Ejected ${DEVICE} after successful rip. Tray should now be open for the next disc."
      wait_for_manual_media_change_after_eject
    else
      log "Rip finished, but eject failed for ${DEVICE}."
      wait_for_disc_to_clear
    fi
  else
    wait_for_disc_to_clear
  fi
}

process_media() {
  local kind="$1"
  local media_id="$2"
  local media_title="$3"

  case "$kind" in
    audio)
      rip_audio_cd "$media_id" "$media_title"
      ;;
    data)
      rip_data_disc "$media_id" "$media_title"
      ;;
    dvd)
      rip_dvd "$media_id" "$media_title"
      ;;
    *)
      log "Unsupported media kind '${kind}'."
      return 1
      ;;
  esac
  eject_disc_if_configured
}

require_command blkid
require_command blockdev
require_command cd-info
require_command cd-discid
require_command cdparanoia
require_command dvdbackup
require_command dd
require_command eject

if ! resolved_device="$(resolve_device)"; then
  log "Configured optical device ${DEVICE} does not exist inside the container."
  exit 1
fi

set_device_paths

log "Resolved optical device ${DEVICE} -> ${resolved_device}"
log "Watching ${DEVICE} for audio CDs, DVDs, and data discs. Output: ${OUTPUT_DIR}. MP3 output: ${MP3_DIR}. Log file: ${LOG_FILE}"

while true; do
  if ! disc_is_ready; then
    if [[ -n "$LAST_MEDIA_ID" ]]; then
      LAST_MEDIA_ID=""
      log "Disc removed."
    fi
    sleep "$POLL_INTERVAL"
    continue
  fi

  if ! kind="$(media_kind)"; then
    log "Disc detected in ${DEVICE}, but its format could not be identified yet; retrying."
    sleep "$POLL_INTERVAL"
    continue
  fi

  if ! media_id="$(get_media_id "$kind")"; then
    log "Detected ${kind} media in ${DEVICE}, but a stable media ID could not be derived yet; retrying."
    sleep "$POLL_INTERVAL"
    continue
  fi

  if [[ "$media_id" == "$LAST_MEDIA_ID" ]]; then
    sleep "$POLL_INTERVAL"
    continue
  fi

  LAST_MEDIA_ID="$media_id"

  request_media_title "$kind" "$media_id"
  media_title="$REQUESTED_MEDIA_TITLE"

  if process_media "$kind" "$media_id" "$media_title"; then
    :
  else
    log "Processing failed for ${media_id}; will retry after the disc is removed and reinserted."
    wait_for_disc_to_clear
  fi
done
