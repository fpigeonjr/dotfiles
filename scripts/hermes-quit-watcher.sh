#!/usr/bin/env bash
# hermes-quit-watcher.sh — install, uninstall, or inspect the Hermes Desktop quit watcher LaunchAgent.
#
# Compiles scripts/hermes-quit-watcher.swift into ~/.local/bin/hermes-quit-watcher
# and manages ~/Library/LaunchAgents/com.fpigeon.hermes-quit-watcher.plist.
#
# Usage:
#   ./scripts/hermes-quit-watcher.sh [install|uninstall|status]

set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
label="com.fpigeon.hermes-quit-watcher"
swift_source="${script_dir}/hermes-quit-watcher.swift"
bin_dir="${HOME}/.local/bin"
bin_path="${bin_dir}/hermes-quit-watcher"
launch_agents_dir="${HOME}/Library/LaunchAgents"
plist_path="${launch_agents_dir}/${label}.plist"
log_dir="${HOME}/Library/Logs"
log_path="${log_dir}/hermes-quit-watcher.log"
tmp_bin=""

cleanup_tmp() {
  if [[ -n "$tmp_bin" ]]; then
    rm -f "$tmp_bin"
  fi
}

usage() {
  cat <<EOF
Usage: ${0##*/} [install|uninstall|status]

Subcommands:
  install    Compile watcher binary, write LaunchAgent plist, and load it (default)
  uninstall  Unload LaunchAgent and remove plist and compiled binary
  status     Show LaunchAgent status and recent log output
EOF
}

require_macos() {
  if ! command -v uname >/dev/null 2>&1 || [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: hermes-quit-watcher is supported on macOS (Darwin) only." >&2
    exit 1
  fi
}

require_cmd() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required command not found: ${cmd}" >&2
    exit 1
  fi
}

remove_path() {
  local target="$1"
  if [[ ! -e "$target" && ! -L "$target" ]]; then
    return 0
  fi

  if command -v trash >/dev/null 2>&1; then
    trash "$target"
  else
    rm -f "$target"
  fi
}

cmd_install() {
  require_cmd swiftc
  require_cmd launchctl
  require_cmd id

  if [[ ! -f "$swift_source" ]]; then
    echo "Error: Swift source not found: ${swift_source}" >&2
    exit 1
  fi

  local uid
  uid="$(id -u)"
  mkdir -p "$bin_dir" "$launch_agents_dir" "$log_dir"

  tmp_bin="${bin_path}.tmp.$$"
  trap cleanup_tmp EXIT

  echo "Compiling ${swift_source} -> ${bin_path}"
  swiftc -O "$swift_source" -o "$tmp_bin"
  chmod +x "$tmp_bin"
  mv -f "$tmp_bin" "$bin_path"
  tmp_bin=""
  trap - EXIT

  cat > "$plist_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${label}</string>

  <key>ProgramArguments</key>
  <array>
    <string>${bin_path}</string>
  </array>

  <key>RunAtLoad</key>
  <true/>

  <key>KeepAlive</key>
  <true/>

  <key>ProcessType</key>
  <string>Background</string>

  <key>StandardOutPath</key>
  <string>${log_path}</string>

  <key>StandardErrorPath</key>
  <string>${log_path}</string>
</dict>
</plist>
EOF

  if command -v plutil >/dev/null 2>&1; then
    plutil -lint "$plist_path" >/dev/null
  fi

  launchctl bootout "gui/${uid}/${label}" 2>/dev/null || true
  launchctl bootstrap "gui/${uid}" "$plist_path"
  launchctl enable "gui/${uid}/${label}" 2>/dev/null || true

  echo "Installed and loaded ${label}"
  echo "  Binary: ${bin_path}"
  echo "  Plist:  ${plist_path}"
  echo "  Log:    ${log_path}"
}

cmd_uninstall() {
  require_cmd launchctl
  require_cmd id

  local uid
  uid="$(id -u)"

  launchctl bootout "gui/${uid}/${label}" 2>/dev/null || true
  remove_path "$plist_path"
  remove_path "$bin_path"

  echo "Uninstalled ${label}"
}

cmd_status() {
  require_cmd launchctl
  require_cmd id

  local uid domain_target info state pid
  uid="$(id -u)"
  domain_target="gui/${uid}/${label}"

  if info="$(launchctl print "$domain_target" 2>/dev/null)"; then
    state=""
    pid=""
    if command -v awk >/dev/null 2>&1; then
      state="$(printf '%s\n' "$info" | awk -F'= ' '/^[[:space:]]*state = / { print $2; exit }')"
      pid="$(printf '%s\n' "$info" | awk -F'= ' '/^[[:space:]]*pid = / { print $2; exit }')"
    fi
    echo "LaunchAgent: loaded (${domain_target})"
    if [[ -n "$state" ]]; then
      echo "  State:  ${state}"
    fi
    if [[ -n "$pid" ]]; then
      echo "  PID:    ${pid}"
    fi
  else
    echo "LaunchAgent: not loaded (${domain_target})"
  fi

  if [[ -x "$bin_path" ]]; then
    echo "  Binary: ${bin_path} (present)"
  else
    echo "  Binary: ${bin_path} (missing)"
  fi

  if [[ -f "$plist_path" ]]; then
    echo "  Plist:  ${plist_path} (present)"
  else
    echo "  Plist:  ${plist_path} (missing)"
  fi

  if [[ -f "$log_path" ]]; then
    echo ""
    echo "Recent log (${log_path}):"
    if command -v tail >/dev/null 2>&1; then
      tail -n 20 "$log_path"
    else
      cat "$log_path"
    fi
  else
    echo "  Log:    ${log_path} (not created yet)"
  fi
}

main() {
  local action="${1:-install}"

  case "$action" in
    -h|--help|help)
      usage
      exit 0
      ;;
    install)
      require_macos
      cmd_install
      ;;
    uninstall)
      require_macos
      cmd_uninstall
      ;;
    status)
      require_macos
      cmd_status
      ;;
    *)
      echo "Error: unknown subcommand '${action}'" >&2
      usage >&2
      exit 1
      ;;
  esac
}

main "$@"
