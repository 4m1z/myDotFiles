#!/usr/bin/env bash
#
# CachyOS workstation bootstrap for myDotFiles.
#
# Fresh Framework Laptop 13 Pro procedure:
#   1. Install official CachyOS with the Hyprland + Noctalia desktop profile.
#   2. git clone git@github.com:4m1z/myDotFiles.git ~/myDotFiles
#   3. cd ~/myDotFiles && ./cachyos/install.sh
#
# Idempotent and safe to rerun. Conflicting files are moved to
# timestamped .bak files, never deleted. System (pacman) changes run
# ONLY on CachyOS; on other distros the installer performs the portable
# user-level setup and skips the rest with a clear message.
#
# Flags:
#   --no-packages   skip pacman installs (user + desktop config only)
#   --no-desktop    skip Hyprland/Noctalia desktop overrides
#   --allow-groups  allow supplementary group membership changes
#                   (docker, input). Both grant real privilege escalation
#                   (docker ~= root; input == raw keystroke access), so
#                   they are opt-in and the exact commands are printed
#                   when they are skipped.
#   -h, --help      usage
#
set -euo pipefail

REPO_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
export REPO_DIR
# shellcheck disable=SC1091
source "$REPO_DIR/cachyos/lib/common.sh"
# shellcheck disable=SC1091
source "$REPO_DIR/cachyos/packages.sh"

DO_PACKAGES=true
DO_DESKTOP=true
ALLOW_GROUPS=false
for arg in "$@"; do
  case "$arg" in
    --no-packages) DO_PACKAGES=false ;;
    --no-desktop) DO_DESKTOP=false ;;
    --allow-groups) ALLOW_GROUPS=true ;;
    -h | --help)
      sed -n '2,24p' "$0"
      exit 0
      ;;
    *)
      printf 'Unknown flag: %s\n' "$arg" >&2
      exit 1
      ;;
  esac
done

CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
export PATH="$HOME/.opencode/bin:$HOME/.local/bin:$HOME/.cargo/bin:$PATH"

# Cursor theme and size. The theme ships with the CachyOS profile skel; these
# keep the compositor, XWayland apps and GTK apps on the same one.
CURSOR_THEME="Bibata-Modern-Ice"
CURSOR_SIZE=18

IS_CACHYOS=false
if is_cachyos; then
  IS_CACHYOS=true
fi
log "Repository: $REPO_DIR"
log "CachyOS detected: $IS_CACHYOS"

# ---------------------------------------------------------------- packages
phase_packages() {
  $DO_PACKAGES || { log "Skipping packages (--no-packages)."; return 0; }
  if ! $IS_CACHYOS; then
    warn "Not CachyOS: skipping pacman system changes (nothing installed)."
    return 0
  fi
  log "Installing pacman packages..."
  # A missing package must not abort the whole bootstrap half-way through
  # (packages installed, user config never linked). The explicit tool
  # checks in install_dev_runtimes still fail loudly if something the
  # workflow depends on is genuinely absent.
  pkg_install "${PACKAGES[@]}" \
    || warn "some packages could not be installed; continuing with the rest."

  # Framework Laptop 13 Pro is sold with either Intel Core Ultra Series 3
  # or AMD Ryzen AI 300 integrated graphics. Install only the matching
  # firmware/media/Vulkan stack; never mix vendor drivers.
  if grep -q 'GenuineIntel' /proc/cpuinfo 2>/dev/null; then
    pkg_install linux-firmware-intel intel-media-driver vulkan-intel libvpl vpl-gpu-rt intel-gpu-tools \
      || warn "some Intel graphics/firmware packages could not be installed."
  elif grep -q 'AuthenticAMD' /proc/cpuinfo 2>/dev/null; then
    pkg_install linux-firmware-amdgpu vulkan-radeon \
      || warn "some AMD graphics/firmware packages could not be installed."
  fi

  # mise: Arch package when available, upstream installer otherwise.
  if ! command -v mise >/dev/null 2>&1; then
    if ! pkg_install mise; then
      warn "pacman mise unavailable, using upstream installer."
      curl -fsSL https://mise.run | sh
    fi
  fi

  # Docker services (systemd only; containers have none). Group membership
  # is handled by ensure_group after this phase: the `docker` group only
  # exists once the package above is installed.
  if has_systemd; then
    as_root systemctl enable --now docker.socket >/dev/null 2>&1 \
      || warn "could not enable docker.socket."
    as_root systemctl enable --now power-profiles-daemon.service >/dev/null 2>&1 \
      || warn "could not enable power-profiles-daemon."
    as_root systemctl enable --now bluetooth.service >/dev/null 2>&1 \
      || warn "could not enable bluetooth.service."
    # thermald helps Intel fan behavior; on AMD, power-profiles-daemon
    # owns power management, so thermald stays installed but off.
    if grep -qi 'vendor_id.*GenuineIntel' /proc/cpuinfo 2>/dev/null; then
      as_root systemctl enable --now thermald.service >/dev/null 2>&1 \
        || warn "could not enable thermald."
    fi
  else
    log "No systemd running: skipping service enablement."
  fi
}

# ---------------------------------------------------------------- user env
install_oh_my_zsh() {
  # Derive paths from HOME, never from a possibly stale $ZSH in the env.
  local omz_dir="$HOME/.oh-my-zsh"
  if [[ -d "$omz_dir" ]]; then
    log "Oh My Zsh already installed."
  else
    log "Installing Oh My Zsh..."
    ZSH="$omz_dir" RUNZSH=no CHSH=no KEEP_ZSHRC=yes \
      sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
  fi
  local custom="$omz_dir/custom/plugins"
  for plugin in zsh-autosuggestions zsh-syntax-highlighting; do
    if [[ -d "$custom/$plugin" ]]; then
      log "OMZ plugin already present: $plugin"
    else
      log "Installing OMZ plugin: $plugin"
      git clone --depth=1 "https://github.com/zsh-users/$plugin.git" "$custom/$plugin"
    fi
  done
}

set_default_shell() {
  $DO_PACKAGES || { log "Skipping login-shell change (--no-packages)."; return 0; }
  $IS_CACHYOS || { log "Not CachyOS: skipping login-shell change."; return 0; }
  local account zsh_bin current_shell
  account=$(id -un)
  zsh_bin=$(command -v zsh)
  current_shell=$(getent passwd "$account" | cut -d: -f7)
  if [[ "$current_shell" == "$zsh_bin" ]] \
    || [[ $(readlink -f -- "$current_shell") == "$(readlink -f -- "$zsh_bin")" ]]; then
    log "Zsh is already the login shell for $account."
    return 0
  fi
  log "Setting the login shell for $account to $zsh_bin..."
  # Not fatal: the shell can still be changed by hand afterwards.
  as_root usermod --shell "$zsh_bin" "$account" \
    || warn "could not set the login shell; run: sudo usermod --shell $zsh_bin $account"
  log "Zsh will be the default shell after logging out and back in."
}

install_openclaw() {
  local prefix="${XDG_DATA_HOME:-$HOME/.local/share}/openclaw"
  if [[ ! -x "$prefix/bin/openclaw" ]]; then
    log "Installing OpenClaw CLI with its supported private Node runtime..."
    curl --retry 5 --retry-all-errors --retry-delay 2 -fsSL \
      https://openclaw.ai/install-cli.sh \
      | bash -s -- --prefix "$prefix" --runtime-only
  else
    log "OpenClaw already installed."
  fi
  "$prefix/bin/openclaw" --version
  link_config "$prefix/bin/openclaw" "$HOME/.local/bin/openclaw"
  log "OpenClaw CLI ready. Complete account/channel setup with: openclaw onboard --install-daemon"
}

link_portable_configs() {
  log "Linking portable configs..."
  # shell (tracked files live at repo/zsh/)
  link_config "$REPO_DIR/zsh/.zshrc" "$HOME/.zshrc"
  link_config "$REPO_DIR/zsh/.zsh_profile" "$HOME/.zsh_profile"
  # neovim
  link_config "$REPO_DIR/nvim" "$CONFIG_HOME/nvim"
  # tmux (XDG layout; .tmux.conf references ~/.config/tmux/* paths)
  link_config "$REPO_DIR/tmux/.tmux.conf" "$CONFIG_HOME/tmux/tmux.conf"
  link_config "$REPO_DIR/tmux/tmux-sessionizer" "$CONFIG_HOME/tmux/tmux-sessionizer"
  link_config "$REPO_DIR/tmux/tmux-todo.sh" "$CONFIG_HOME/tmux/tmux-todo.sh"
  # tmux-openclaw.sh is bound by prefix+b in .tmux.conf; without this link
  # the popup runs a missing file and closes instantly.
  link_config "$REPO_DIR/tmux/tmux-openclaw.sh" "$CONFIG_HOME/tmux/tmux-openclaw.sh"
  if $IS_CACHYOS && [[ ${MYDOTFILES_TEST_MODE:-0} != 1 ]]; then
    # System-wide convenience link; skipped in test mode so the test never
    # touches root-owned paths outside its fake HOME. Not fatal: a missing
    # convenience symlink must not abort the whole bootstrap.
    as_root ln -sfn -- "$REPO_DIR/tmux/tmux-sessionizer" /usr/local/bin/tmux-sessionizer \
      || warn "could not create /usr/local/bin/tmux-sessionizer (not fatal)."
  fi
  link_config "$REPO_DIR/tmux/plugins/tmux-opencode-session-manager" \
    "$CONFIG_HOME/tmux/plugins/tmux-opencode-session-manager"
  # mise base config: only when the user has none (never clobber).
  if [[ -e "$CONFIG_HOME/mise/config.toml" ]]; then
    log "mise config already present, leaving untouched."
  else
    link_config "$REPO_DIR/mise/config.toml" "$CONFIG_HOME/mise/config.toml"
  fi
  # helper scripts
  mkdir -p -- "$HOME/.local/bin"
  for helper in mydotfiles-speedy mydotfiles-notes mydotfiles-popup mydotfiles-theme-toggle mydotfiles-sync-theme-mode; do
    link_config "$REPO_DIR/cachyos/bin/$helper" "$HOME/.local/bin/$helper"
  done
  # Desktop launchers do not necessarily inherit the interactive shell PATH.
  # Use an absolute Exec path so Noctalia can launch Notes immediately.
  local applications="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
  mkdir -p -- "$applications"
  python3 - "$applications/mydotfiles-notes.desktop" "$HOME/.local/bin/mydotfiles-notes" <<'PY'
import pathlib
import sys

target, helper = sys.argv[1:]
# Desktop Entry double-quoted argument escaping, followed by string escaping.
argument = helper.replace('%', '%%')
for char in ('\\', '"', '`', '$'):
    argument = argument.replace(char, '\\' + char)
argument = argument.replace('\\', '\\\\')
pathlib.Path(target).write_text(
    '[Desktop Entry]\n'
    'Type=Application\n'
    'Name=Notes\n'
    'Comment=Personal notes at amirahmadzadeh.com/p/notes\n'
    f'Exec="{argument}"\n'
    'Icon=accessories-text-editor\n'
    'Terminal=false\n'
    'Categories=Office;Utility;\n'
    'Keywords=notes;note;amir;\n'
    'StartupWMClass=NotesApp\n'
)
PY
  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$applications"
  fi
  # secrets template pointer (real secrets stay in ~/.config/opencode/secrets.zsh)
  if [[ ! -e "$CONFIG_HOME/opencode/secrets.zsh" ]]; then
    log "No opencode secrets file; see opencode/secrets.zsh.example (optional)."
  fi
}

install_nvim_plugins() {
  command -v nvim >/dev/null 2>&1 || {
    warn "Neovim unavailable; skipping Packer setup."
    return 0
  }
  command -v git >/dev/null 2>&1 || {
    warn "git unavailable; cannot install Neovim plugins."
    return 0
  }
  local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"
  local packer_dir="$data_home/nvim/site/pack/packer/start/packer.nvim"
  local sync_marker="$STATE_HOME/mydotfiles/nvim-packer-synced"
  if [[ ! -d "$packer_dir" ]]; then
    log "Installing Neovim Packer plugin manager..."
    mkdir -p -- "$(dirname -- "$packer_dir")"
    git clone --depth 1 https://github.com/wbthomason/packer.nvim "$packer_dir"
  fi
  if [[ -f "$sync_marker" ]]; then
    log "Neovim plugin sync already completed; leaving installed plugins untouched."
    return 0
  fi
  log "Installing tracked Neovim plugins (PackerSync; one-time on a fresh account)..."
  mkdir -p -- "$(dirname -- "$sync_marker")"
  if nvim --headless \
    -c 'autocmd User PackerComplete quitall' \
    -c 'PackerSync'; then
    date -u +%Y-%m-%dT%H:%M:%SZ >"$sync_marker"
    log "Neovim PackerSync completed."
  else
    warn "Neovim PackerSync failed; plugins can be retried with :PackerSync."
    return 1
  fi
}

install_dev_runtimes() {
  $DO_PACKAGES || { log "Skipping runtime downloads (--no-packages)."; return 0; }
  $IS_CACHYOS || { log "Not CachyOS: skipping runtime installation."; return 0; }
  log "Installing configured mise tools (Node.js, TypeScript, Bun, Go, and other configured tools)..."
  (
    # Avoid picking up project-specific runtime versions from the repo/cwd.
    cd "$HOME"
    mise trust "$CONFIG_HOME/mise/config.toml"
    mise install --yes
    # Fail immediately if an existing personal config omits a required tool.
    # Keep its versions intact rather than replacing the user's config.
    mise exec -- node --version
    mise exec -- tsc --version
    mise exec -- bun --version
    mise exec -- go version
  )
  rustc --version
  cargo --version
  docker --version
  docker compose version
  kubectl version --client
}

install_speedy() {
  local tmp_dir=""
  local bin=""
  if command -v speedy >/dev/null 2>&1; then
    bin=$(command -v speedy)
  elif [[ -x "$HOME/.local/bin/speedy" ]]; then
    bin="$HOME/.local/bin/speedy"
  elif [[ -x "$HOME/.cargo/bin/speedy" ]]; then
    bin="$HOME/.cargo/bin/speedy"
  fi
  if [[ -n "$bin" ]]; then
    log "Speedy already installed: $bin"
  else
    log "Installing Speedy (https://github.com/4m1z/speedy.git)..."
    tmp_dir=$(mktemp -d)
    local archive="speedy-x86_64-unknown-linux-gnu.tar.gz"
    local release_url="https://github.com/4m1z/speedy/releases/latest/download"
    if [[ "$(uname -m)" == "x86_64" ]] \
      && curl -fsSL "$release_url/$archive" -o "$tmp_dir/$archive" \
      && curl -fsSL "$release_url/$archive.sha256" -o "$tmp_dir/$archive.sha256" \
      && (cd "$tmp_dir" && sha256sum --check "$archive.sha256") \
      && tar -xzf "$tmp_dir/$archive" -C "$tmp_dir"; then
      mkdir -p -- "$HOME/.local/bin"
      install -Dm755 "$tmp_dir/speedy" "$HOME/.local/bin/speedy"
      log "Installed Speedy release binary."
    else
      warn "No Speedy release binary; building from source (needs cargo)."
      if ! command -v cargo >/dev/null 2>&1; then
        warn "cargo missing and packages were skipped; cannot build Speedy."
        rm -rf -- "$tmp_dir"
        return 0
      fi
      mkdir -p -- "$HOME/.local/bin"
      CARGO_NET_RETRY=3 cargo install --locked --git https://github.com/4m1z/speedy.git \
        --root "$HOME/.local" || {
        warn "Speedy source build failed; rerun the installer later."
        rm -rf -- "$tmp_dir"
        return 0
      }
      log "Built Speedy from source."
    fi
    bin="$HOME/.local/bin/speedy"
    rm -rf -- "$tmp_dir"
  fi
  # Start the background recorder. Best effort: headless containers have
  # no input devices, so a failure here must not fail the bootstrap.
  if "$bin" --start >/dev/null 2>&1; then
    log "Speedy recorder running."
  else
    warn "Speedy recorder did not start (expected in containers); run 'speedy --start' on the laptop."
  fi
}

phase_user() {
  install_oh_my_zsh
  link_portable_configs
  set_default_shell
  install_dev_runtimes
  install_nvim_plugins
  log "Setting up OpenCode..."
  "$REPO_DIR/opencode/install.sh"
  install_openclaw
  install_speedy
}

# ------------------------------------------------------- desktop overrides
patch_hypr_binds() {
  # Move the official wallpaper menu off SUPER+SHIFT+W (Notes takes it) to
  # SUPER+SHIFT+B (free in official binds.lua), idempotently.
  local binds="$CONFIG_HOME/hypr/config/binds.lua"
  [[ -f $binds ]] || { warn "No $binds; skipping binds patch (is the CachyOS profile installed?)."; return 0; }
  if grep -q 'SHIFT + G.*mydotfiles-popup github' "$binds"; then
    log "binds.lua already patched (GitHub-on-G)."
    return 0
  fi
  if grep -q 'SHIFT + G.*xdg-open https://github.com/' "$binds"; then
    python3 - "$binds" <<'PY'
import sys
path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    text = f.read()
old = 'hl.bind(mainMod .. " + SHIFT + G", hl.dsp.exec_cmd("xdg-open https://github.com/"))'
new = 'hl.bind(mainMod .. " + SHIFT + G", hl.dsp.exec_cmd((os.getenv("HOME") or "") .. "/.local/bin/mydotfiles-popup github"))'
assert old in text, "GitHub binding line changed; patch aborted"
text = text.replace(old, new)
with open(path, "w", encoding="utf-8") as f:
    f.write(text)
print("Updated binds.lua: SUPER+SHIFT+G -> GitHub popup")
PY
    return
  fi
  if grep -q "myDotFiles: notes-on-W" "$binds"; then
    python3 - "$binds" <<'PY'
import sys
path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    text = f.read()
notes = 'hl.bind(mainMod .. " + SHIFT + W", hl.dsp.exec_cmd((os.getenv("HOME") or "") .. "/.local/bin/mydotfiles-notes"))'
assert notes in text, "Notes binding line changed; patch aborted"
text = text.replace(notes, notes + '\n' +
                    'hl.bind(mainMod .. " + SHIFT + G", hl.dsp.exec_cmd((os.getenv("HOME") or "") .. "/.local/bin/mydotfiles-popup github"))')
with open(path, "w", encoding="utf-8") as f:
    f.write(text)
print("Patched binds.lua: SUPER+SHIFT+G -> GitHub")
PY
    return
  fi
  if ! grep -q 'SHIFT + W.*panel-toggle wallpaper' "$binds"; then
    warn "Official wallpaper binding not found in binds.lua; leaving binds untouched."
    return 0
  fi
  local backup="$binds.bak.$BACKUP_STAMP"
  cp -- "$binds" "$backup"
  log "Backed up binds.lua -> $backup"
  python3 - "$binds" <<'PY'
import sys
path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    text = f.read()
old = 'hl.bind(mainMod .. " + SHIFT + W", hl.dsp.exec_cmd(noctCall .. "panel-toggle wallpaper"))'
assert old in text, "wallpaper binding line changed upstream; patch aborted"
new = ('-- myDotFiles: notes-on-W (installer patch): Notes owns SUPER+SHIFT+W;\n'
       '-- wallpaper menu moved to SUPER+SHIFT+B (was free in official binds).\n'
       'hl.bind(mainMod .. " + SHIFT + W", hl.dsp.exec_cmd((os.getenv("HOME") or "") .. "/.local/bin/mydotfiles-notes"))\n'
       'hl.bind(mainMod .. " + SHIFT + G", hl.dsp.exec_cmd((os.getenv("HOME") or "") .. "/.local/bin/mydotfiles-popup github"))\n'
       'hl.bind(mainMod .. " + SHIFT + B", hl.dsp.exec_cmd(noctCall .. "panel-toggle wallpaper"))')
text = text.replace(old, new)
with open(path, "w", encoding="utf-8") as f:
    f.write(text)
print("Patched binds.lua: SUPER+SHIFT+W -> Notes, SUPER+SHIFT+G -> GitHub, wallpaper -> SUPER+SHIFT+B")
PY
}

ensure_hypr_personal() {
  local hypr_main="$CONFIG_HOME/hypr/hyprland.lua"
  [[ -f $hypr_main ]] || { warn "No $hypr_main; skipping hypr personal.lua (is the CachyOS profile installed?)."; return 0; }
  link_config "$REPO_DIR/hypr/config/personal.lua" "$CONFIG_HOME/hypr/config/personal.lua"
  local module
  for module in input animations workspaces bindings; do
    link_config "$REPO_DIR/hypr/config/personal-$module.lua" "$CONFIG_HOME/hypr/config/personal-$module.lua"
  done
  local marker='require("config.personal") -- myDotFiles'
  if grep -Fq 'config.personal' "$hypr_main"; then
    log "hyprland.lua already requires config.personal."
    return 0
  fi
  local backup="$hypr_main.bak.$BACKUP_STAMP"
  cp -- "$hypr_main" "$backup"
  log "Backed up hyprland.lua -> $backup"
  printf '%s\n' "$marker" >>"$hypr_main"
  log "hyprland.lua now requires config.personal."
}

phase_desktop() {
  $DO_DESKTOP || { log "Skipping desktop overrides (--no-desktop)."; return 0; }
  if ! $IS_CACHYOS; then
    warn "Not CachyOS: skipping Hyprland/Noctalia overrides."
    return 0
  fi
  log "Installing Hyprland/Noctalia overrides..."
  # NOTE: the filename must sort AFTER Noctalia's own config.toml, otherwise
  # Noctalia's merge order lets the shipped file win and this layer is
  # silently ignored. See cachyos/noctalia/zz-mydotfiles.toml.
  link_config "$REPO_DIR/cachyos/noctalia/zz-mydotfiles.toml" \
    "$CONFIG_HOME/noctalia/zz-mydotfiles.toml"
  link_config "$REPO_DIR/cachyos/noctalia/templates/terminal-sequences" \
    "$CONFIG_HOME/noctalia/templates/terminal-sequences"
  # Apply the new layer to the running shell (no logout needed).
  if command -v noctalia >/dev/null 2>&1; then
    if noctalia msg config-reload >/dev/null 2>&1; then
      log "Noctalia reloaded its config (hand layer applied)."
      # The reload makes Noctalia try to spawn its daemon as a transient
      # service; that duplicate fails because the real instance is already
      # running. Clear the failed unit so the user session stays clean.
      systemctl --user reset-failed >/dev/null 2>&1 || true
    else
      warn "noctalia msg config-reload failed; the layer applies at next login."
    fi
  fi
  # Foot reads its colours from the file the Noctalia template writes. The
  # template only creates the ini itself when no system-wide one exists, so
  # create it here and let the template keep it in sync.
  mkdir -p -- "$CONFIG_HOME/foot/themes"
  if [[ ! -f "$CONFIG_HOME/foot/foot.ini" ]]; then
    # alpha+blur: glassy like kitty, but the wallpaper stays a blurred
    # backdrop instead of a sharp image behind the text.
    printf '[main]\ninclude=%s\nfont=Comic Shanns Mono:size=12\n\n[colors-dark]\nalpha=0.9\nblur=yes\n' \
      "$CONFIG_HOME/foot/themes/noctalia" \
      >"$CONFIG_HOME/foot/foot.ini"
    log "Created foot.ini (includes the Noctalia theme)."
  fi
  if command -v noctalia >/dev/null 2>&1; then
    noctalia msg templates-apply >/dev/null 2>&1 \
      || warn "noctalia msg templates-apply failed; templates apply at next login."
  fi
  # Persist dock-hidden state too when the shell is already running. This
  # wins over a stale GUI settings override; config.toml remains authoritative
  # on the next fresh start. IPC unavailable before login is expected.
  if command -v noctalia >/dev/null 2>&1; then
    if noctalia msg dock-hide >/dev/null 2>&1; then
      log "Noctalia dock hidden (persisted via IPC)."
    else
      log "No running Noctalia IPC yet; declarative dock=false applies at login."
    fi
  fi
  patch_hypr_binds
  ensure_hypr_personal
  # Cursor theme: compositor, XWayland apps and GTK apps.
  setup_cursor "$CURSOR_THEME" "$CURSOR_SIZE"
  # Backfill the theme state file Neovim reads (toggle helper refreshes it).
  if command -v noctalia >/dev/null 2>&1; then
    local mode
    mode=$(noctalia msg theme-mode-get 2>/dev/null || true)
    if [[ "$mode" == "dark" || "$mode" == "light" ]]; then
      mkdir -p -- "$STATE_HOME/mydotfiles"
      printf 'mode=%s\n' "$mode" >"$STATE_HOME/mydotfiles/theme"
      log "Recorded Noctalia mode: $mode"
    fi
    if command -v noctalia >/dev/null 2>&1; then
      noctalia config validate >/dev/null 2>&1 \
        && log "Noctalia config validates." \
        || warn "noctalia config validate reported issues; check ~/.config/noctalia/."
    fi
  else
    log "noctalia not running/installed here; theme state backfill skipped."
  fi
  if [[ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] && command -v hyprctl >/dev/null 2>&1; then
    hyprctl reload
    config_errors=$(hyprctl configerrors 2>/dev/null || true)
    if [[ -n "$config_errors" ]]; then
      printf 'Hyprland configuration errors:\n%s\n' "$config_errors" >&2
      return 1
    fi
    log "Hyprland reloaded cleanly."
  else
    log "No live Hyprland session; reload skipped (takes effect at login)."
  fi
}

main() {
  phase_packages
  # Opt-in group memberships (docker ~= root, input == raw keyboard access).
  # Handled here, not inside the phases that need them: the exact usermod
  # command must be printed even when a later phase aborts the run. The
  # `docker` group only exists once the package above is installed.
  ensure_group docker "privilege escalation"
  ensure_group input "raw keyboard access"
  phase_user
  phase_desktop
  log "Done. Rerun any time: ./cachyos/install.sh"
  if [[ " $(id -nG) " != *" input "* ]] || [[ " $(id -nG) " != *" docker "* ]]; then
    log "If group membership changed (input/docker), log out and back in."
  fi
}

main "$@"
