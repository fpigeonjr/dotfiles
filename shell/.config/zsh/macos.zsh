# macOS-specific Zsh additions.

# Homebrew — prepend both Intel and Apple Silicon locations
if [[ -x /opt/homebrew/bin/brew ]]; then
  eval "$(/opt/homebrew/bin/brew shellenv)"
elif [[ -x /usr/local/bin/brew ]]; then
  eval "$(/usr/local/bin/brew shellenv)"
fi

# cmux CLI — add to PATH when installed
if [[ -d /Applications/cmux.app/Contents/Resources/bin ]]; then
  export PATH="/Applications/cmux.app/Contents/Resources/bin:$PATH"
fi

# Prefer BSD (macOS) open for URLs — already the default, but explicit here
# so open_url() in common.zsh doesn't need OS branching.

# Persistent ssh-agent via LaunchAgent (scripts/com.fpigeonjr.ssh-agent.plist).
# launchd keeps a long-lived agent on a fixed socket so git SSH commit signing
# (gpg.format=ssh) and SSH auth work across shells without re-entering passphrases.
# Install the agent with: ~/dotfiles/scripts/install-launchagents.sh
if [[ -S "$HOME/.ssh/ssh-agent.sock" ]]; then
  export SSH_AUTH_SOCK="$HOME/.ssh/ssh-agent.sock"
  # Load the default key lazily in interactive shells only. Non-interactive
  # shells (scripts, agents) skip this so they don't block on a passphrase prompt.
  if [[ -o interactive ]] && ! ssh-add -l >/dev/null 2>&1; then
    ssh-add "$HOME/.ssh/id_ed25519" 2>/dev/null || true
  fi
fi

# Stop/unload any detached local Hermes Desktop gateway launchd job or leftover
# local process (never touches ssh sessions or Hermes Agent.app itself).
hermes-stop-local() {
  if ! command -v launchctl >/dev/null 2>&1 || ! command -v id >/dev/null 2>&1 || ! command -v awk >/dev/null 2>&1; then
    echo "hermes-stop-local: requires launchctl, id, and awk (macOS only)." >&2
    return 1
  fi

  local uid label pid
  local failed=0
  local -a stopped=()
  local -a leftover_pids=()
  uid="$(id -u)"

  while IFS= read -r label; do
    [[ -n "$label" ]] || continue
    if launchctl bootout "gui/${uid}/${label}" 2>/dev/null; then
      stopped+=("launchd:${label}")
    else
      echo "hermes-stop-local: failed to bootout gui/${uid}/${label}" >&2
      failed=1
    fi
  done < <(
    launchctl list 2>/dev/null |
      awk '$3 ~ /^com\.nousresearch\.hermes\.runtime\./ { print $3 }'
  )

  if command -v ps >/dev/null 2>&1; then
    while IFS= read -r pid; do
      [[ -n "$pid" ]] || continue
      leftover_pids+=("$pid")
    done < <(
      ps -axo pid=,args= 2>/dev/null |
        awk -v self="$$" '
          {
            pid = $1
            sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
            cmd = $0
            if (pid == self) next
            if (cmd ~ /Hermes Agent\.app\/Contents\/MacOS\//) next
            if (cmd ~ /(^|\/)ssh([[:space:]]|$)/) next
            if (cmd ~ /(^|\/)osascript([[:space:]]|$)/ && cmd ~ /[[:space:]"\047]ssh[[:space:]]/) next
            if (cmd ~ /[h]ermes_cli\.main.*gateway[[:space:]]+run/) print pid
          }
        '
    )

    for pid in "${leftover_pids[@]}"; do
      if kill -TERM "$pid" 2>/dev/null; then
        stopped+=("pid:${pid}")
      fi
    done
  fi

  if (( ${#stopped[@]} == 0 )); then
    if (( failed == 0 )); then
      echo "No local Hermes gateway was running."
    fi
  else
    echo "Stopped local Hermes gateway: ${(j:, :)stopped}"
  fi

  return "$failed"
}
