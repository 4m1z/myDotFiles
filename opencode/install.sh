#!/usr/bin/env bash

set -euo pipefail

dotfiles_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
backup_stamp=$(date +%Y%m%d%H%M%S)
opencode_bin="$HOME/.opencode/bin/opencode"

link_config() {
  local source=$1 target=$2
  mkdir -p -- "$(dirname -- "$target")"
  if [[ -L $target ]] && [[ $(readlink -f -- "$target") == $(readlink -f -- "$source") ]]; then
    return
  fi
  if [[ -e $target || -L $target ]]; then
    mv -- "$target" "$target.bak.$backup_stamp"
    printf 'Backed up: %s\n' "$target"
  fi
  ln -s -- "$source" "$target"
  printf 'Linked: %s -> %s\n' "$target" "$source"
}

if [[ ! -x $opencode_bin ]] || [[ $($opencode_bin --version) != 'opencode v2.'* ]]; then
  # --no-modify-path: our shell rc already exports ~/.opencode/bin, and on
  # this repo ~/.zshrc is a symlink into the checkout (must not be edited).
  curl --retry 5 --retry-all-errors --retry-delay 2 -fsSL \
    https://opencode.ai/v2/install | bash -s -- --no-modify-path
fi

if [[ ! -x $opencode_bin ]] || [[ $($opencode_bin --version) != 'opencode v2.'* ]]; then
  printf 'OpenCode V2 was not installed at %s\n' "$opencode_bin" >&2
  exit 1
fi

link_config "$dotfiles_dir/opencode.json" "$config_dir/opencode.json"
link_config "$dotfiles_dir/opencode.jsonc" "$config_dir/opencode.jsonc"
link_config "$dotfiles_dir/cli.json" "$config_dir/cli.json"
# Global instructions for the agent (skill map + engineering rules).
link_config "$dotfiles_dir/AGENTS.md" "$config_dir/AGENTS.md"
diagram_kit_dir="${DIAGRAM_KIT_DIR:-$HOME/Personal/diagram-kit}"
if [[ -d $diagram_kit_dir/plugins/diagram-kit/skills/create-diagram &&
      -f $diagram_kit_dir/.opencode/commands/create-diagram.md ]]; then
  link_config "$diagram_kit_dir/plugins/diagram-kit/skills/create-diagram" \
    "$config_dir/skills/create-diagram"
  link_config "$diagram_kit_dir/.opencode/commands/create-diagram.md" \
    "$config_dir/commands/create-diagram.md"
else
  printf 'Skipping diagram-kit links; set DIAGRAM_KIT_DIR to its checkout.\n'
fi
for plugin in "$dotfiles_dir"/plugins/*.ts; do
  link_config "$plugin" "$config_dir/plugins/${plugin##*/}"
done

# Install skills and their browser tool, then require a usable installation.
bash "$dotfiles_dir/skills.sh"
bash "$dotfiles_dir/skills.sh" --verify

# The running service caches the config it started with, so a newly declared
# plugin stays invisible to the plugin manager until it restarts.
# OPENCODE_SKIP_SERVICE_RESTART=1 skips this: use it when the bootstrap runs
# inside a session that this very service backs, because restarting it drops
# that session. The declared plugins register on the next service start.
if [[ "${OPENCODE_SKIP_SERVICE_RESTART:-0}" == "1" ]]; then
  printf 'Skipping the opencode service restart (OPENCODE_SKIP_SERVICE_RESTART=1).\n'
  printf 'Newly declared plugins register on the next service start:\n'
  printf '  %s service restart\n' "$opencode_bin"
  exit 0
fi
"$opencode_bin" service restart >/dev/null 2>&1 || true

# Require the package plugins (graph-live, tmux-status, ponytail and superpowers),
# waiting for asynchronous package installation.
bash "$dotfiles_dir/verify-plugins.sh" "$opencode_bin"
