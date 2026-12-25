#!/usr/bin/env bash

set -e

if [ -t 1 ]; then
	RED='\033[31m'
	GREEN='\033[32m'
	YELLOW='\033[33m'
	CYAN='\033[36m'
	BOLD='\033[1m'
	RESET='\033[0m'
else
	RED=''
	GREEN=''
	YELLOW=''
	CYAN=''
	BOLD=''
	RESET=''
fi

echo_info() {
	echo -e "${GREEN}$*${RESET}"
}

echo_success() {
	echo -e "${GREEN}${BOLD}$*${RESET}"
}

echo_warn() {
	echo -e "${YELLOW}$*${RESET}" >&2
}

echo_error() {
	echo -e "${RED}${BOLD}$*${RESET}" >&2
}

echo_note() {
	echo -e "${CYAN}$*${RESET}"
}

# === Helpers

# symlink_dotfile <src> <dst>
#
# Idempotently symlink a tracked file from this dotfiles repo into its
# expected location.
#
# Behaviour:
#   - Errors out (exits) if <src> does not exist as a regular file.
#   - Creates the parent directory of <dst> with `mkdir -p` if missing.
#   - If <dst> is already a symlink pointing at <src>, prints a message and
#     does nothing (safe to re-run).
#   - If <dst> exists as a regular file, directory, or symlink pointing
#     elsewhere, it is moved aside to "<dst>.backup_dqna64.<YYYYMMDDHHMMSS>"
#     before the new symlink is created. Existing files are never overwritten
#     or deleted. The marker keeps these backups distinct from any other
#     `.backup` files you might have and lets `.gitignore` match them precisely.
#   - Creates an absolute symlink: <dst> -> <src>.
#
# Args:
#   $1  src  Absolute path to the source file inside the dotfiles repo.
#   $2  dst  Absolute path where the symlink should be created.
symlink_dotfile() {
	local src="$1"
	local dst="$2"

	if [ ! -f "$src" ]; then
		echo_error "Error: expected $src to exist."
		exit 1
	fi

	mkdir -p "$(dirname "$dst")"

	if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
		echo "Already symlinked, skipping: $dst -> $src"
		return 0
	fi

	if [ -e "$dst" ] || [ -L "$dst" ]; then
		local backup
		# Same format as dotfiles_backup_path in utils/common.sh; install.sh keeps
		# its own copy because a `curl | bash` bootstrap runs before the clone.
		backup="$dst.backup_dqna64.$(date +%Y%m%d%H%M%S)"
		echo_warn "Backing up existing $dst to $backup..."
		mv "$dst" "$backup"
	fi

	echo_info "Symlinking $src -> $dst..."
	ln -s "$src" "$dst"
}

# zsh_config_value <name>
#
# Print the value assigned to <name> in $ZSH_CONFIG_FILE (zsh/zsh-config), or
# nothing if the file or the variable is absent. Reads the file rather than
# sourcing it: zsh-config exports a lot we don't want leaking into this script.
#
# Takes the LAST assignment, drops a trailing comment, trims whitespace and one
# layer of surrounding quotes. A leading ~ or $HOME is expanded (paths are the
# common case); nothing else is, since we deliberately don't eval user config.
zsh_config_value() {
	local name="$1" raw
	[ -f "${ZSH_CONFIG_FILE:-}" ] || return 0

	raw="$(sed -n "s/^[[:space:]]*\\(export[[:space:]][[:space:]]*\\)\\{0,1\\}$name=//p" "$ZSH_CONFIG_FILE" \
		| tail -n 1 \
		| sed -e 's/[[:space:]]*#.*$//' \
		      -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
		      -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/")"

	raw="${raw/#\~/$HOME}"
	raw="${raw/#\$HOME/$HOME}"
	printf '%s' "$raw"
}

is_macos() {
	[ "$(uname -s)" = "Darwin" ]
}

# brew_executable returns the first usable Homebrew binary.
# Preconditions: a Homebrew installation may already exist in PATH or at a
# standard Apple Silicon / Intel install path.
brew_executable() {
	if command -v brew >/dev/null 2>&1; then
		command -v brew
		return 0
	fi

	local candidate
	for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
		if [ -x "$candidate" ]; then
			echo "$candidate"
			return 0
		fi
	done

	return 1
}

# install_homebrew_if_needed installs Homebrew on macOS when it is not
# already available. Preconditions: the machine is macOS and the installer can
# be downloaded from GitHub using curl.
install_homebrew_if_needed() {
	if ! is_macos; then
		echo_info "Not macOS; skipping Homebrew installation."
		return 0
	fi

	if brew_executable >/dev/null 2>&1; then
		echo_info "Homebrew already installed, skipping."
		return 0
	fi

	if command -v xcode-select >/dev/null 2>&1 && ! xcode-select -p >/dev/null 2>&1; then
		echo_warn "Warning: Xcode command line tools are not installed. Homebrew may still install, but some formulae may fail later."
		echo_warn "Run 'xcode-select --install' if you want to install the developer toolchain now."
	fi

	echo_info "macOS detected — installing Homebrew..."
	if ! /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"; then
		echo_error "Homebrew installation failed. Check network connectivity and permissions, then retry."
		return 1
	fi

	local brew_exec
	if ! brew_exec=$(brew_executable 2>/dev/null); then
		echo_error "Homebrew installation completed, but brew is not on PATH."
		echo_info "Try adding Homebrew to your PATH and re-run the script."
		echo_info "  Apple Silicon: eval \"\$(/opt/homebrew/bin/brew shellenv)\""
		echo_info "  Intel Mac:    eval \"\$(/usr/local/bin/brew shellenv)\""
		return 1
	fi

	eval "$("$brew_exec" shellenv)" >/dev/null 2>&1 || true
	echo_success "Homebrew installation finished."
}

# normalize_github_remote <url>
#
# Reduce a GitHub remote URL to the canonical "owner/repo" form so we can
# compare URLs that differ only in transport / auth. Accepts:
#   - https://github.com/owner/repo(.git)?
#   - git@github.com:owner/repo(.git)?
#   - git@github.com-<alias>:owner/repo(.git)?    (SSH host-alias form from
#                                                  this repo's ssh/config.template)
#   - ssh://git@github.com/owner/repo(.git)?
# Strips the protocol+host prefix, any `.git` (with optional trailing `/`),
# and any leftover trailing `/`. Returns the raw input unchanged if no
# pattern matches.
normalize_github_remote() {
	# Use `#` as the sed delimiter so the `|` alternation inside the regex
	# isn't interpreted as the delimiter itself. `#` doesn't appear in
	# normal git remote URLs.
	echo "$1" | sed -E 's#^(https://|git@|ssh://git@)[^:/]*[:/]##;s#\.git/?$##;s#/$##'
}

# Optionally install Homebrew on macOS.
# Failure to install Homebrew here won't abort the rest of the install.
install_homebrew_if_needed || echo_warn "Continuing without Homebrew; install it later if you need it."

# === Pre-clone checks

if ! command -v git >/dev/null 2>&1; then
	echo_error "Error: git is required but not installed."
	exit 1
fi

# zsh is required for:
# - oh-my-zsh installer
# - it is the preferred shell of this dotfiles
if ! command -v zsh >/dev/null 2>&1; then
	echo_error "Error: zsh is required but not installed."
	echo_info "Install zsh and re-run, e.g.:"
	echo_info "  macOS:         brew install zsh"
	echo_info "  Debian/Ubuntu: sudo apt-get install zsh"
	exit 1
fi

# === Clone this dotfiles repo if it does not already exist

# Canonical repo URL. Only used as a last-resort fallback when we can't learn
# the URL from a local checkout — i.e. a piped `curl | bash` bootstrap, where
# the script arrives on stdin and has no way to know which URL it came from.
# Override with DOTFILES_REPO=... in the environment (e.g. to bootstrap a fork).
DOTFILES_REPO_FALLBACK="https://github.com/dqna64/dotfiles2.git"

# Prefer learning where to install from — and which repo URL to use — from the
# checkout this script is actually running out of. The common case is "clone
# somewhere, then run ./install.sh": in that case we install from that clone
# (no surprise second copy in $HOME) and treat its origin as the repo URL (so
# forks/renames work without editing this script). A piped `curl | bash` run
# has no script file on disk, so both fall back to the defaults below.
default_dotfiles_dir="$HOME/dotfiles_dqna64"
detected_repo=""
if [ -n "${BASH_SOURCE[0]:-}" ]; then
	script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)"
	script_repo_root="$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null || echo "")"
	# Require install.sh to live at the repo root, so a copy of this script
	# vendored deep inside some unrelated monorepo can't hijack the install.
	if [ -n "$script_repo_root" ] && [ -f "$script_repo_root/install.sh" ]; then
		detected_remote="$(git -C "$script_repo_root" remote get-url origin 2>/dev/null || echo "")"
		if [ -n "$detected_remote" ]; then
			default_dotfiles_dir="$script_repo_root"
			detected_repo="$detected_remote"
		fi
	fi
fi

# Resolution order (most specific wins): explicit env var > the local checkout
# we're running from > hardcoded canonical fallback.
DOTFILES_REPO="${DOTFILES_REPO:-${detected_repo:-$DOTFILES_REPO_FALLBACK}}"
DOTFILES_DIR="${DOTFILES_DIR:-$default_dotfiles_dir}"

# How to tell the user to re-invoke this installer in the messages below.
# When we're running from a real script file on disk we can point back at it
# ($0 is its path). A piped `curl | bash` bootstrap has no script on disk and
# leaves $0 as "bash", which would print a useless command — so fall back to
# the canonical curl one-liner instead.
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]:-}" ]; then
	reinstall_elsewhere="DOTFILES_DIR=<other-path> $0"
else
	reinstall_elsewhere="curl -fsSL https://raw.githubusercontent.com/dqna64/dotfiles2/main/install.sh | DOTFILES_DIR=<other-path> bash"
fi

echo ""
if [ -d "$DOTFILES_DIR/.git" ]; then
	# A git repo already exists at $DOTFILES_DIR. We don't want to silently
	# symlink files out of it unless it's actually the dqna64-dotfiles
	# repo — otherwise a leftover test clone or unrelated repo at this
	# path would get installed into $HOME. Compare normalized origin URLs
	# so HTTPS / plain SSH / host-alias SSH all pass.
	existing_remote=$(git -C "$DOTFILES_DIR" remote get-url origin 2>/dev/null || echo "")
	if [ "$(normalize_github_remote "$existing_remote")" != "$(normalize_github_remote "$DOTFILES_REPO")" ]; then
		echo_error "Error: another git repo already occupies $DOTFILES_DIR; its origin is not the dqna64-dotfiles repo."
		echo "  found:    ${existing_remote:-<no origin remote>}" >&2
		echo "  expected: $DOTFILES_REPO (or any URL pointing at the same owner/repo)" >&2
		echo "" >&2
		echo_warn "Pick the option that matches what's there and re-run:"
		echo_warn "  - it IS your dotfiles clone with a stale origin -> re-point it: git -C \"$DOTFILES_DIR\" remote set-url origin \"$DOTFILES_REPO\""
		echo_warn "  - it's an unrelated repo you want to keep        -> install elsewhere: $reinstall_elsewhere"
		echo_warn "  - it's disposable                               -> remove it and let install.sh re-clone."
		exit 1
	fi
	echo_info "Dotfiles repo already exists at $DOTFILES_DIR, skipping clone."
	echo_note "  To force a fresh clone, remove or move it aside first, e.g.:"
	echo_note "    mv \"$DOTFILES_DIR\" \"$DOTFILES_DIR.backup_dqna64.\$(date +%Y%m%d%H%M%S)\""
	echo_note "  Or install into a different path:"
	echo_note "    $reinstall_elsewhere"
	echo_note "  To just pull the latest changes into the existing clone:"
	echo_note "    git -C \"$DOTFILES_DIR\" pull --ff-only"
else
	if [ -e "$DOTFILES_DIR" ]; then
		echo_error "Error: $DOTFILES_DIR exists but is not a git repo."
		exit 1
	fi
	echo_info "Cloning dotfiles repo into $DOTFILES_DIR..."
	git clone "$DOTFILES_REPO" "$DOTFILES_DIR"
fi


# === Install oh-my-zsh

# https://ohmyz.sh/

echo ""
ZSH="${ZSH:-$HOME/.oh-my-zsh}"
if [ -d "$ZSH" ]; then
	echo "oh-my-zsh already installed at $ZSH, skipping."
else
	echo_info "Installing oh-my-zsh..."
	# Prevent ohmyzsh installation running zsh at the end, prevent it from
	# replacing .zshrc, preventing changing default shell
	RUNZSH=no KEEP_ZSHRC=yes CHSH=no sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
fi

echo_info "Downloading oh-my-zsh themes/plugins..."
ZSH_CUSTOM="${ZSH_CUSTOM:-$ZSH/custom}"

if [ -d "${ZSH_CUSTOM}/themes/powerlevel10k" ]; then
	echo "powerlevel10k already installed, skipping."
else
	echo_info "powerlevel10k..."
	git clone --depth=1 https://github.com/romkatv/powerlevel10k.git "${ZSH_CUSTOM}/themes/powerlevel10k"
fi
echo_note "Using the powerlevel10k theme? Run 'p10k configure' in zsh to customise your prompt."

if [ -d "${ZSH_CUSTOM}/plugins/zsh-autosuggestions" ]; then
	echo "zsh-autosuggestions already installed, skipping."
else
	echo_info "zsh-autosuggestions..."
	git clone https://github.com/zsh-users/zsh-autosuggestions "${ZSH_CUSTOM}/plugins/zsh-autosuggestions"
fi

# === zsh

echo ""
symlink_dotfile "$DOTFILES_DIR/zsh/.zshenv" "$HOME/.zshenv"
symlink_dotfile "$DOTFILES_DIR/zsh/.zshrc" "$HOME/.zshrc"

# Bootstrap per-machine zsh config from the example, if missing. Sourced by
# ~/.zshenv to pick up DQNA64_MACHINE and friends. zsh-config itself is
# gitignored so each machine can edit it independently.
ZSH_CONFIG_FILE="$DOTFILES_DIR/zsh/zsh-config"
if [ ! -f "$ZSH_CONFIG_FILE" ]; then
	echo_info "No zsh-config found at $ZSH_CONFIG_FILE."
	echo_info "Creating one from ${ZSH_CONFIG_FILE}.example..."
	cp -v "${ZSH_CONFIG_FILE}.example" "$ZSH_CONFIG_FILE"
	echo_note "Edit $ZSH_CONFIG_FILE to customise per-machine values (DQNA64_MACHINE, theme, etc.)."
	echo_note "It's sourced by ~/.zshenv at shell startup, so restart zsh (or run 'exec zsh') after editing for changes to take effect."
else
	echo_info "Existing zsh-config found at $ZSH_CONFIG_FILE, leaving it untouched."
	echo_note "Edit it to update per-machine values (DQNA64_MACHINE, theme, etc.); see ${ZSH_CONFIG_FILE}.example for any new options."
	echo_note "After updating, restart zsh (or run 'exec zsh') as it's sourced by ~/.zshenv at shell startup."
fi

# === Extension dotfiles repos (overlays)
#
# Extra repos with the same layout as this one, listed per machine in
# zsh/zsh-config (DOTFILES_OVERLAYS). Everything below
# that links a collection or a single file walks the base repo first, then each
# overlay, via utils/overlays.sh. The repo is on disk from here on, so the
# shared helper libraries can be sourced.

echo ""
# shellcheck source=utils/common.sh
. "$DOTFILES_DIR/utils/common.sh"
# shellcheck source=utils/overlays.sh
. "$DOTFILES_DIR/utils/overlays.sh"
export DOTFILES_DIR

# Clone any listed overlay that is not on disk yet.
while IFS= read -r entry; do
	[ -n "$entry" ] || continue
	overlay_path="$(dotfiles_overlay_path "$entry")"
	overlay_url="$(dotfiles_overlay_url "$entry")"
	if [ -d "$overlay_path" ]; then
		echo_info "Overlay present: $(dotfiles_overlay_name "$entry") at $overlay_path"
	elif [ -n "$overlay_url" ]; then
		echo_info "Cloning overlay $(dotfiles_overlay_name "$entry") into $overlay_path..."
		git clone "$overlay_url" "$overlay_path"
	else
		echo_warn "Overlay path $overlay_path does not exist and has no clone URL; skipping it."
	fi
	for reserved in $(dotfiles_reserved_paths_in "$overlay_path" 2>/dev/null); do
		echo_warn "Reserved path in overlay, ignored: $reserved (use zsh/zshrc.d/ or install.d/ instead)"
	done
done < <(dotfiles_overlay_entries)

ROOTS=()
while IFS= read -r r; do ROOTS+=("$r"); done < <(dotfiles_roots)
MACHINE_ID="$(dotfiles_machine_id)"
echo_info "Machine: ${MACHINE_ID:-<unset - set DQNA64_MACHINE in $ZSH_CONFIG_FILE>}"
for r in "${ROOTS[@]}"; do
	if [ "$r" = "$DOTFILES_DIR" ]; then echo_info "Root (base):    $r"; else echo_info "Root (overlay): $r"; fi
done

# link_single <relative path> <destination>
# Symlink a single-target file from whichever repo wins it (utils/common.sh
# resolve_single: the machine variant anywhere, else an overlay's <file>, else the
# base's). A tie is an error; a file no repo provides is skipped.
link_single() {
	local rel="$1" dst="$2" winner rc
	set +e
	winner="$(resolve_single "$rel" "$MACHINE_ID" "${ROOTS[@]}")"
	rc=$?
	set -e
	case "$rc" in
		0) symlink_dotfile "$winner" "$dst" ;;
		2) echo_error "Error: two repos provide $rel at the same level (see above). Remove one and re-run."; exit 1 ;;
		*) echo_note "No repo provides $rel; leaving $dst alone." ;;
	esac
}

# === machine-logs
#
# Optional log of software installed outside this repo (brew formulae, manual
# installs, toolchains, OS permissions). $MACHINE_LOG_FILE is its path; agents
# read the same var. Creating the file, and keeping the path valid, is the
# user's business - this just reports what's configured.

echo ""
machine_log_file="${MACHINE_LOG_FILE:-$(zsh_config_value MACHINE_LOG_FILE)}"

if [ -n "$machine_log_file" ]; then
	echo_info "Machine log: $machine_log_file"
	echo_note "Agents with the 'machine-logs' skill read and append to it."
else
	echo_note "MACHINE_LOG_FILE is not set; no machine log configured (optional)."
	echo_note "To use one, set its path in $ZSH_CONFIG_FILE:"
	echo_note "      export MACHINE_LOG_FILE=\"/path/to/log.md\""
fi
unset machine_log_file

# === agent-logs
#
# Per-project record of what agent sessions changed, enabled by the agent-log
# hooks in ~/.claude/settings.json. Reports the logs dir and whether the hooks
# are present.

echo ""
# Same resolver the writer and reader use, so the reported path is the real one.
# shellcheck source=utils/agent-log/log-path.sh
. "$DOTFILES_DIR/utils/agent-log/log-path.sh"
AGENT_LOGS="${AGENT_LOGS:-$(zsh_config_value AGENT_LOGS)}"
agent_logs_dir="$(agent_logs_dir "$DOTFILES_DIR")"
echo_info "Agent activity logs for this repo: $agent_logs_dir"
echo_note "Directory: .agent_dqna64/logs in the nearest folder from the session's folder up to the git root, if you created it (private repos only, committed like plans),"
echo_note "else \$AGENT_LOGS/<project slug>, else ~/.agent_dqna64/logs/<project slug>. One file per agent session."
echo_note "Claude sessions append one entry per turn that changed something;"
echo_note "turns that only read are not logged. Created on first write."
echo_note "Read them with:  agentlog     (-n 20 for recent, -a for all projects)"
if grep -qs 'agent-log/agent-log.sh' "$HOME/.claude/settings.json"; then
	echo_info "Agent logging: enabled (hooks found in ~/.claude/settings.json)."
else
	echo_note "Agent logging: not enabled (no agent-log hooks in ~/.claude/settings.json)."
	echo_note "To enable, see README.md -> \"Agent activity logs\"."
fi
unset agent_logs_dir

# === git
#
# All git-related host setup (gitconfig, gitignore_global symlink, SSH host
# aliases) is handled by git/git-setup.sh, not here, because most of it
# depends on values from git/git-identity.

printf '%b' "$CYAN"
cat <<EOF

Configure git identities + per-account SSH host aliases [optional]

    Run:

      $DOTFILES_DIR/git/git-setup.sh

    Renders:
      - $DOTFILES_DIR/git/dqna64-dotfiles.gitconfig
                                (rendered from gitconfig.template;
                                 gitignored. Consumed via [include]
                                 in ~/.gitconfig.)
      - ~/.gitignore_global     (symlinked to git/.gitignore_global)
      - $DOTFILES_DIR/ssh/dqna64-dotfiles.conf
                                (rendered from ssh/config.template;
                                 gitignored. Consumed via Include in
                                 ~/.ssh/config. Defines github.com-<username>
                                 Host aliases (one per GitHub account) so
                                 multiple GitHub accounts can be used
                                 in parallel — no ssh-add juggling.)
    git-setup.sh does NOT touch ~/.gitconfig OR ~/.ssh/config — both
    are user-owned. If either does not already pull in the rendered
    snippet, the script prints the exact lines to add.
    Skip if you'll manage these files by hand.

EOF
printf '%b' "$RESET"

# === karabiner

echo ""
link_single "karabiner/karabiner.json" "$HOME/.config/karabiner/karabiner.json"

# === tmux

echo ""
link_single "tmux/.tmux.conf" "$HOME/.tmux.conf"

# Install TPM (tmux plugin manager), which manages the plugins declared in
# .tmux.conf (eg tmux-resurrect, etc).
TPM_DIR="$HOME/.tmux/plugins/tpm"
if [ -d "$TPM_DIR" ]; then
	echo "TPM (tmux plugin manager) already installed at $TPM_DIR, skipping."
else
	echo_info "Installing TPM (tmux plugin manager)..."
	git clone https://github.com/tmux-plugins/tpm "$TPM_DIR"
fi

printf '%b' "$CYAN"
cat <<EOF

  Finish tmux plugin setup [optional]

    The plugins are declared in $DOTFILES_DIR/tmux/.tmux.conf but aren't
    installed until you ask TPM to fetch them. Inside a tmux session:

      1. Reload the config (or start a fresh tmux):  tmux source ~/.tmux.conf
      2. Install the declared plugins:               prefix + I   (capital i)

    The default prefix is Ctrl-b, so that's Ctrl-b then Shift-i.

    tmux-resurrect (session persistence) usage, all with the prefix:

      prefix + Ctrl-s   save the current sessions/windows/panes
      prefix + Ctrl-r   restore the last saved environment

    Saved state lives in ~/.local/share/tmux/resurrect, so your layout
    survives a reboot or tmux server restart.

    Forking Claude Code chats (ccb, from bin/ on PATH):

      prefix + F        fork the chat in the current tmux pane into a new window
      ccb               same thing from any shell, for chats outside tmux
      ccb -a            pick from every chat in this directory, live or closed

    Both open a copy of the conversation, so a throwaway follow-up never
    lands in the original chat. Run 'ccb -h' for the rest.

EOF
printf '%b' "$RESET"

# === yabai

echo ""
link_single "yabai/yabairc" "$HOME/.config/yabai/yabairc"

# === Overlay install hooks
#
# Each overlay may carry install.d/*.sh, run here on every install in filename
# order, after the base's own steps. They must be idempotent (check before
# acting); a failing hook is reported and does not stop the install.

for r in "${ROOTS[@]}"; do
	[ "$r" != "$DOTFILES_DIR" ] || continue
	[ -d "$r/install.d" ] || continue
	echo ""
	echo_info "Running install hooks from $r/install.d/..."
	for hook in "$r"/install.d/*.sh; do
		[ -f "$hook" ] || continue
		echo_info "  $hook"
		if ! DOTFILES_DIR="$DOTFILES_DIR" DOTFILES_OVERLAY_DIR="$r" DQNA64_MACHINE="$MACHINE_ID" bash "$hook"; then
			echo_warn "  hook failed: $hook (continuing)"
		fi
	done
done

# === claude
#
# Claude config isn't symlinked automatically — the README lists the
# available configs and the matching `ln -sf` commands.

printf '%b' "$CYAN"
cat <<EOF

  Optional: install Claude Code / Cursor agent config.

    One command links everything from the base repo and every overlay
    (re-runnable; --dry-run to preview):

      $DOTFILES_DIR/agent/sync-agent-links.sh

    It links skills (Claude, Cursor, and Codex/Gemini via ~/.agents/skills), output styles and rules
    (agent/rules/*.md -> ~/.claude/rules, which replace a global
    CLAUDE.md), and ~/.claude/settings.json to the winning
    claude/settings[.<machine>].json.
    Providers that read one rules file (Codex, Gemini) or a settings box
    (Cursor) are not linked: print the rules with
    $DOTFILES_DIR/agent/render-rules.sh and redirect or paste the output
    (see agent/README.md). Details: $DOTFILES_DIR/agent/README.md

EOF
printf '%b' "$RESET"

# === DOTFILES_DIR reminder

printf '%b' "$CYAN"
cat <<EOF

  Note: zsh/.zshenv auto-derives \$DOTFILES_DIR from its own location
  (now $DOTFILES_DIR) by resolving the ~/.zshenv symlink created above.
  No per-machine edit needed even if the repo lives outside the default
  \$HOME/dotfiles_dqna64. If you ever replace ~/.zshenv with a regular
  file (not a symlink), .zshenv falls back to \$HOME/dotfiles_dqna64.

EOF
printf '%b' "$RESET"

# === Set zsh as the default login shell
#
# oh-my-zsh was installed with CHSH=no, so the login shell is still unchanged
# at this point. Switch it to zsh here. Skipped if it's already zsh or if we
# can't prompt for a password (non-interactive bootstrap).
echo ""
# zsh's presence was already verified in the pre-clone checks above.
zsh_path="$(command -v zsh)"
if [ "$SHELL" = "$zsh_path" ]; then
	echo_info "Default login shell is already zsh ($zsh_path)."
elif [ ! -t 0 ]; then
	echo_warn "Non-interactive run; leaving your login shell unchanged."
	echo_note "To make zsh your default later, run:  chsh -s \"$zsh_path\""
else
	echo_info "Setting zsh ($zsh_path) as your default login shell..."
	# chsh only accepts shells listed in /etc/shells.
	if ! grep -qxF "$zsh_path" /etc/shells 2>/dev/null; then
		echo_note "Adding $zsh_path to /etc/shells (may prompt for your password)..."
		echo "$zsh_path" | sudo tee -a /etc/shells >/dev/null || true
	fi
	if chsh -s "$zsh_path"; then
		echo_success "Default shell changed to zsh; it takes effect on your next login."
	else
		echo_warn "Could not change the default shell automatically."
		echo_note "Run this yourself:  chsh -s \"$zsh_path\""
	fi
fi
unset zsh_path

# === Start zsh

# Only hand off to an interactive zsh when stdin is a real terminal. Under a
# piped bootstrap (`curl ... | bash`) stdin is the script stream, so `exec zsh`
# would inherit it, hit EOF, and exit immediately without an interactive
# shell — so we just tell the user to open a new terminal instead.
echo ""
if [ -t 0 ]; then
	echo_success "Done. Starting zsh..."
	exec zsh
else
	echo_success "Done. Open a new terminal (or run 'zsh') to start your configured shell."
fi
