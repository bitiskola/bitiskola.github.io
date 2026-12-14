#!/usr/bin/env bash
set -uo pipefail

OTA_URL="https://bitiskola.github.io/ota/prism/browser.json"
PRISM_DIR="$HOME/prism"
APPIMAGE_PATH="$PRISM_DIR/browser.AppImage"
EXTRACT_DIR="$PRISM_DIR/squashfs-root"
DATA_DIR="$PRISM_DIR/data"
LOG_FILE="$PRISM_DIR/browser.log"

# Resolve absolute path of this script before any directory changes
resolve_script_path() {
  local src="${BASH_SOURCE[0]}"
  if command -v readlink >/dev/null 2>&1; then
    local resolved
    resolved="$(readlink -f -- "$src" 2>/dev/null || true)"
    if [[ -n "$resolved" ]]; then
      printf '%s\n' "$resolved"
      return 0
    fi
  fi
  printf '%s/%s\n' "$(cd -- "$(dirname -- "$src")" && pwd)" "$(basename -- "$src")"
}

SCRIPT_PATH="$(resolve_script_path)"

# Terminal state helpers
cleanup_terminal() {
  printf '\e[0m\e[?25h'
  stty echo 2>/dev/null || true
}

trap cleanup_terminal EXIT INT TERM

hide_cursor() {
  printf '\e[?25l'
}

clear_screen() {
  printf '\e[2J\e[H'
}

read_key() {
  local timeout="${1:-}"
  local key="" rest=""

  if [[ -n "$timeout" ]]; then
    if ! IFS= read -rsn1 -t "$timeout" key; then
      printf 'TIMEOUT\n'
      return 0
    fi
  else
    if ! IFS= read -rsn1 key; then
      printf 'EOF\n'
      return 1
    fi
  fi

  if [[ "$key" == $'\e' ]]; then
    if IFS= read -rsn1 -t 0.05 rest; then
      key+="$rest"
      if [[ "$rest" == "[" || "$rest" == "O" ]]; then
        if IFS= read -rsn1 -t 0.05 rest; then
          key+="$rest"
        fi
      fi
    fi
  fi

  case "$key" in
    $'\e[A'|$'\eOA') printf 'UP\n' ;;
    $'\e[B'|$'\eOB') printf 'DOWN\n' ;;
    "") printf 'ENTER\n' ;;
    *) printf 'OTHER\n' ;;
  esac
}

pause_for_key() {
  printf '\nPress any key to continue...'
  IFS= read -rsn1 _ || true
}

draw_menu() {
  local title="$1"
  local subtitle="$2"
  local selected="$3"
  shift 3
  local options=("$@")

  printf '\e[H'
  printf '\e[1;36m%s\e[0m\e[K\n' "$title"
  if [[ -n "$subtitle" ]]; then
    printf '\e[2m%s\e[0m\e[K\n' "$subtitle"
  fi
  printf '\e[K\n'

  local i
  for i in "${!options[@]}"; do
    if (( i == selected )); then
      printf '  \e[1;30;46m > %s \e[0m\e[K\n' "${options[$i]}"
    else
      printf '    %s\e[K\n' "${options[$i]}"
    fi
  done

  printf '\e[K\n'
  printf '\e[2mUse Up/Down arrows to navigate, Enter to select.\e[0m\e[K\n'
  printf '\e[J'
}

fetch_ota_json() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$OTA_URL"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO- "$OTA_URL"
  else
    printf 'Error: Neither curl nor wget is installed.\n' >&2
    return 1
  fi
}

extract_json_value() {
  local json="$1"
  local key="$2"

  if command -v jq >/dev/null 2>&1; then
    if [[ "$key" == "appimage_x86_64" ]]; then
      printf '%s\n' "$json" | jq -r '.stable.appimage_x86_64 // empty'
    else
      printf '%s\n' "$json" | jq -r --arg k "$key" '.[$k] // empty'
    fi
    return 0
  fi

  if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
data = json.load(sys.stdin)
key = sys.argv[1]
if key == "appimage_x86_64":
    print(data.get("stable", {}).get("appimage_x86_64", ""))
else:
    print(data.get(key, ""))
' "$key" <<< "$json"
    return 0
  fi

  printf '%s\n' "$json" | tr '\r\n' ' ' | sed -n "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p"
}

download_file() {
  local url="$1"
  local dest="$2"

  if command -v curl >/dev/null 2>&1; then
    curl -fL --progress-bar -o "$dest" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -q --show-progress -O "$dest" "$url"
  else
    printf 'Error: Neither curl nor wget is installed.\n' >&2
    return 1
  fi
}

action_download() {
  clear_screen
  printf '\e[?25h'
  printf '\e[1;36mDownload Prism Browser\e[0m\n\n'
  printf 'Fetching OTA manifest from:\n  %s\n\n' "$OTA_URL"

  local ota_json
  if ! ota_json="$(fetch_ota_json)"; then
    printf '\e[31mFailed to fetch OTA manifest.\e[0m\n'
    hide_cursor
    pause_for_key
    return 1
  fi

  local download_url version
  download_url="$(extract_json_value "$ota_json" "appimage_x86_64")"
  version="$(extract_json_value "$ota_json" "version")"

  if [[ -z "$download_url" || ! "$download_url" =~ ^https?:// ]]; then
    printf '\e[31mFailed to parse AppImage download URL from OTA manifest.\e[0m\n'
    hide_cursor
    pause_for_key
    return 1
  fi

  mkdir -p -- "$PRISM_DIR"
  local tmp_file="$APPIMAGE_PATH.tmp"
  rm -f -- "$tmp_file"

  printf 'Version: %s\n' "${version:-unknown}"
  printf 'Source:  %s\n' "$download_url"
  printf 'Target:  %s\n\n' "$APPIMAGE_PATH"

  if ! download_file "$download_url" "$tmp_file"; then
    rm -f -- "$tmp_file"
    printf '\n\e[31mDownload failed.\e[0m\n'
    hide_cursor
    pause_for_key
    return 1
  fi

  mv -f -- "$tmp_file" "$APPIMAGE_PATH"
  chmod +x -- "$APPIMAGE_PATH"

  # Remove old extracted directory so next run extracts the new version cleanly
  rm -rf -- "$EXTRACT_DIR"

  printf '\n\e[32mDownloaded Prism Browser successfully to %s\e[0m\n' "$APPIMAGE_PATH"
  hide_cursor
  pause_for_key
}

is_browser_running() {
  local pid="$1"
  local pgid="${2:-}"

  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    return 0
  fi
  if [[ -n "$pgid" ]] && pgrep -g "$pgid" >/dev/null 2>&1; then
    return 0
  fi
  if pgrep -f -- "$EXTRACT_DIR" >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

kill_browser() {
  local pid="$1"
  local pgid="${2:-}"

  if [[ -n "$pgid" ]]; then
    kill -TERM -- "-$pgid" 2>/dev/null || true
  fi
  if [[ -n "$pid" ]]; then
    kill -TERM -- "$pid" 2>/dev/null || true
  fi
  pkill -TERM -f -- "$EXTRACT_DIR" 2>/dev/null || true

  local attempt=0
  while (( attempt < 20 )); do
    if ! is_browser_running "$pid" "$pgid"; then
      return 0
    fi
    sleep 0.1
    ((attempt++))
  done

  if [[ -n "$pgid" ]]; then
    kill -KILL -- "-$pgid" 2>/dev/null || true
  fi
  if [[ -n "$pid" ]]; then
    kill -KILL -- "$pid" 2>/dev/null || true
  fi
  pkill -KILL -f -- "$EXTRACT_DIR" 2>/dev/null || true
}

running_menu() {
  local pid="$1"
  local pgid="$2"
  local options=("Kill prism browser")
  local selected=0

  clear_screen
  while is_browser_running "$pid" "$pgid"; do
    draw_menu "Prism Browser is Running" "Workdir: $DATA_DIR" "$selected" "${options[@]}"
    local key
    key="$(read_key 0.5)"
    case "$key" in
      UP|DOWN)
        selected=0
        ;;
      ENTER)
        clear_screen
        printf 'Stopping Prism Browser...\n'
        kill_browser "$pid" "$pgid"
        printf '\e[32mPrism Browser stopped.\e[0m\n'
        sleep 0.6
        return 0
        ;;
      EOF)
        return 0
        ;;
    esac
  done
}

action_run() {
  clear_screen
  if [[ ! -f "$APPIMAGE_PATH" ]]; then
    printf '\e[31mPrism Browser is not downloaded yet.\e[0m\n'
    printf 'Expected file: %s\n' "$APPIMAGE_PATH"
    printf 'Please select "Download Prism Browser" first.\n'
    pause_for_key
    return 1
  fi

  mkdir -p -- "$PRISM_DIR" "$DATA_DIR"
  chmod +x -- "$APPIMAGE_PATH"

  if [[ ! -x "$EXTRACT_DIR/AppRun" || "$APPIMAGE_PATH" -nt "$EXTRACT_DIR" ]]; then
    printf 'Extracting Prism Browser to %s (no libfuse2 required)...\n' "$PRISM_DIR"
    rm -rf -- "$EXTRACT_DIR"
    local extract_err
    if ! extract_err="$(cd -- "$PRISM_DIR" && "$APPIMAGE_PATH" --appimage-extract 2>&1 >/dev/null)"; then
      printf '\e[31mFailed to extract AppImage:\e[0m\n%s\n' "$extract_err"
      pause_for_key
      return 1
    fi
  fi

  if [[ ! -x "$EXTRACT_DIR/AppRun" ]]; then
    printf '\e[31mExtraction succeeded, but AppRun was not found at %s\e[0m\n' "$EXTRACT_DIR/AppRun"
    pause_for_key
    return 1
  fi

  printf 'Launching Prism Browser...\n'
  local browser_pid="" browser_pgid=""
  if command -v setsid >/dev/null 2>&1; then
    (
      cd -- "$PRISM_DIR" && exec setsid "$EXTRACT_DIR/AppRun" --workdir="$DATA_DIR" </dev/null >"$LOG_FILE" 2>&1
    ) &
    browser_pid=$!
  else
    (
      cd -- "$PRISM_DIR" && exec "$EXTRACT_DIR/AppRun" --workdir="$DATA_DIR" </dev/null >"$LOG_FILE" 2>&1
    ) &
    browser_pid=$!
  fi

  # Brief pause to let child initialize and verify it started cleanly
  sleep 0.3
  browser_pgid="$(ps -o pgid= -p "$browser_pid" 2>/dev/null | tr -d ' ' || true)"

  if ! is_browser_running "$browser_pid" "$browser_pgid"; then
    printf '\e[31mPrism Browser exited unexpectedly. Check log: %s\e[0m\n' "$LOG_FILE"
    if [[ -f "$LOG_FILE" ]]; then
      printf '\nLast log lines:\n'
      tail -n 10 -- "$LOG_FILE"
    fi
    pause_for_key
    return 1
  fi

  running_menu "$browser_pid" "$browser_pgid"
}

clear_prism_dir() {
  if [[ -z "${HOME:-}" || "$PRISM_DIR" == "/" || "$PRISM_DIR" != "$HOME/prism" ]]; then
    printf '\e[31mRefusing to delete unexpected directory: %s\e[0m\n' "$PRISM_DIR" >&2
    return 1
  fi
  rm -rf -- "$PRISM_DIR"
}

action_clear_userdata() {
  clear_screen
  if [[ -e "$PRISM_DIR" ]]; then
    clear_prism_dir
    printf '\e[32mDeleted %s and all userdata.\e[0m\n' "$PRISM_DIR"
  else
    printf '\e[33mNothing to delete (%s does not exist).\e[0m\n' "$PRISM_DIR"
  fi
  pause_for_key
}

action_only_exit() {
  clear_screen
  cleanup_terminal
  rm -f -- "$SCRIPT_PATH"
  exit 0
}

action_exit_and_clear() {
  clear_screen
  clear_prism_dir || true
  cleanup_terminal
  rm -f -- "$SCRIPT_PATH"
  exit 0
}

main() {
  local options=(
    "Download Prism Browser"
    "Run Prism Browser"
    "Clear Userdata"
    "Only Exit"
    "Exit and clear userdata"
  )
  local selected=0
  local count=${#options[@]}

  hide_cursor
  clear_screen

  while true; do
    local status_line="Folder: $PRISM_DIR"
    if [[ -f "$APPIMAGE_PATH" ]]; then
      status_line+=" | AppImage: Downloaded"
    else
      status_line+=" | AppImage: Not downloaded"
    fi

    draw_menu "Prism Browser Manager" "$status_line" "$selected" "${options[@]}"

    local key
    if ! key="$(read_key)"; then
      break
    fi

    case "$key" in
      UP)
        ((selected = (selected - 1 + count) % count))
        ;;
      DOWN)
        ((selected = (selected + 1) % count))
        ;;
      ENTER)
        case "$selected" in
          0) action_download; clear_screen ;;
          1) action_run; clear_screen ;;
          2) action_clear_userdata; clear_screen ;;
          3) action_only_exit ;;
          4) action_exit_and_clear ;;
        esac
        ;;
    esac
  done
}

main
