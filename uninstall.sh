#!/usr/bin/env bash

# Reverse install.sh (and git-setup.sh): remove the symlinks they created and
# restore whatever was moved aside, so the machine returns to its pre-install
# dotfiles state.
#
# What it does, in order:
#   1. For each symlink install.sh / git-setup.sh creates (~/.zshrc, ~/.zshenv,
#      ~/.tmux.conf, ~/.config/karabiner/karabiner.json, ~/.config/yabai/yabairc,
#      ~/.gitignore_global, the ~/.claude/settings.json link, and the per-item
#      links under ~/.claude/skills, ~/.cursor/skills, ~/.agents/skills, ~/.claude/output-styles
#      and ~/.claude/rules created by agent/sync-agent-links.sh - from the base
#      repo and every overlay listed in zsh-config),
#      remove it ONLY
#      if it is a symlink resolving into $DOTFILES_DIR — i.e. one we know we own.
#      Real files, directories, and symlinks pointing elsewhere are left alone.
#   2. Restore the most recent <file>.backup_dqna64.<timestamp> for that path that
#      holds your own content (not a link to dotfiles or to a missing file), if
#      one exists and the path is now free. Other backups are left in place.
#   3. Report (but do NOT remove) the out-of-tree dependencies install.sh
#      fetched — oh-my-zsh (+ its custom themes/plugins) and TPM —
#      with by-hand removal instructions.
#   4. Print the manual follow-ups it can't safely do for you: the [include] /
#      Include lines git-setup.sh told you to add to ~/.gitconfig / ~/.ssh/config,
#      reverting your login shell, and powerlevel10k leftovers (~/.p10k.zsh +
#      the ~/.cache/p10k-instant-prompt-* cache).
#   5. Optionally (only via --remove-repo, or an interactive yes) remove the
#      cloned $DOTFILES_DIR itself.
#
# Safe to re-run. Nothing user-owned is deleted without an explicit symlink
# check or a confirmation prompt. Use --dry-run to preview.

set -euo pipefail
shopt -s nullglob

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

# Shared safety helpers (do_cmd, canonicalize_path, path_inside,
# restore_latest_backup, remove_dir_if_empty). uninstall.sh always runs from a
# clone on disk, so the lib is guaranteed present next to it.
COMMON_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/utils/common.sh"
if [ ! -r "$COMMON_LIB" ]; then
	echo_error "Error: required helper library not found at $COMMON_LIB"
	exit 1
fi
# shellcheck source=utils/common.sh
. "$COMMON_LIB"

# === Options

DRY_RUN=false
ASSUME_YES=false
ASSUME_NO=false
REMOVE_REPO=""   # "" = ask, "true"/"false" = decided by flag

usage() {
	cat <<EOF
Usage: $0 [options]

Reverses install.sh: removes the dotfiles symlinks it created and restores the
most recent backup_dqna64 snapshot for each path.

Options:
  -n, --dry-run        Show what would happen without changing anything.
  -y, --yes            Assume "yes" to the core dotfiles prompt only (removing
                       the symlinks + restoring backups). Does NOT remove the
                       dotfiles repo.
      --no             Assume "no" to every prompt (default for non-interactive
                       runs).
      --remove-repo    Remove the cloned dotfiles repo (\$DOTFILES_DIR). This is
                       the only way to remove the repo; -y never does.
      --keep-repo      Keep the cloned dotfiles repo.
  -h, --help           Show this help.

Prompt model:
  - Core dotfiles removal (symlinks + backup restore): prompted interactively;
    --yes auto-confirms it.
  - Out-of-tree dependencies (oh-my-zsh, TPM, vim-plug) are NOT removed — they're shared
    tools you may use outside these dotfiles, so the script only reports what's
    present and prints by-hand removal instructions.
  - Dotfiles repo: only ever removed via --remove-repo (or an interactive yes).
All prompts default to "no" when run non-interactively; --no forces "no".
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		-n|--dry-run) DRY_RUN=true ;;
		-y|--yes) ASSUME_YES=true ;;
		--no) ASSUME_NO=true ;;
		--remove-repo) REMOVE_REPO=true ;;
		--keep-repo) REMOVE_REPO=false ;;
		-h|--help) usage; exit 0 ;;
		*) echo_error "Unknown option: $1"; echo ""; usage; exit 1 ;;
	esac
	shift
done

if [ "$ASSUME_YES" = "true" ] && [ "$ASSUME_NO" = "true" ]; then
	echo_error "Error: --yes and --no are mutually exclusive."
	exit 1
fi

# === Helpers
#
# do_cmd, canonicalize_path, path_inside, restore_latest_backup, and
# remove_dir_if_empty come from utils/common.sh (sourced above). The prompt
# helpers below are uninstall-specific.

# confirm <prompt> [honor_assume_yes]
# Ask a yes/no question. Honours --yes / --no; defaults to "no" both when
# explicitly requested and when there's no terminal to prompt at.
# honor_assume_yes defaults to "true"; pass "false" for high-blast-radius
# prompts (repo removal) that a blanket --yes must NOT auto-confirm.
confirm() {
	local prompt="$1"
	local honor_assume_yes="${2:-true}"
	if [ "$honor_assume_yes" = "true" ] && [ "$ASSUME_YES" = "true" ]; then return 0; fi
	if [ "$ASSUME_NO" = "true" ]; then return 1; fi
	if [ ! -t 0 ]; then return 1; fi
	local reply
	read -r -p "$(echo -e "${CYAN}${prompt} [y/N] ${RESET}")" reply
	case "$reply" in
		[Yy]|[Yy][Ee][Ss]) return 0 ;;
		*) return 1 ;;
	esac
}

# decide <flag-value> <prompt> [honor_assume_yes]
# If the flag pre-decided the answer (true/false), use it; otherwise prompt.
decide() {
	local preset="$1"
	local prompt="$2"
	local honor_assume_yes="${3:-true}"
	case "$preset" in
		true) return 0 ;;
		false) return 1 ;;
		*) confirm "$prompt" "$honor_assume_yes" ;;
	esac
}

# remove_dotfile_symlink <dst>
# Remove <dst> only if it's a symlink resolving into one of the dotfiles repos
# (the base, or an overlay listed in zsh-config), then try to restore the most
# recent backup. Anything else is reported and left untouched.
remove_dotfile_symlink() {
	local dst="$1" root

	if [ -L "$dst" ]; then
		# Fully resolve the link (following any chain and canonicalising
		# symlinked path components, e.g. macOS /tmp -> /private/tmp) so the
		# inside-repo check below compares like-for-like with $DOTFILES_DIR
		# and can't be dodged by a link whose target is itself a symlink.
		local target
		target="$(canonicalize_path "$dst")"

		local ours=false
		for root in "${ROOTS[@]}"; do
			if path_inside "$root" "$target"; then ours=true; break; fi
		done
		if [ "$ours" = true ]; then
			echo_info "Removing symlink $dst -> $target"
			do_cmd rm "$dst"
			restore_latest_backup "$dst" true
		else
			echo_warn "Skipping $dst: symlink points outside the dotfiles repos ($target). Not ours to remove."
		fi
		return 0
	fi

	if [ -e "$dst" ]; then
		echo_note "Skipping $dst: not a symlink (left as-is)."
		# A real file here means the user replaced our symlink; don't clobber
		# it by restoring a backup over the top.
		return 0
	fi

	# Nothing at $dst (already removed / never installed). A leftover backup can
	# still be restored to bring the path back to its pre-install state.
	restore_latest_backup "$dst"
}

# === Resolve DOTFILES_DIR
#
# Same detection logic as install.sh: prefer the checkout this script runs from
# (uninstall.sh must sit at the repo root), fall back to the default location,
# allow an explicit DOTFILES_DIR override.
default_dotfiles_dir="$HOME/dotfiles_dqna64"
detected_dir=""
if [ -n "${BASH_SOURCE[0]:-}" ]; then
	script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd -P)"
	script_repo_root="$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null || echo "")"
	if [ -n "$script_repo_root" ] && [ -f "$script_repo_root/install.sh" ]; then
		detected_dir="$script_repo_root"
	fi
fi
DOTFILES_DIR="${DOTFILES_DIR:-${detected_dir:-$default_dotfiles_dir}}"

if [ ! -d "$DOTFILES_DIR" ]; then
	echo_error "Error: dotfiles repo not found at $DOTFILES_DIR."
	echo_info "Set DOTFILES_DIR=<path> if your clone lives elsewhere."
	exit 1
fi
# Canonicalise so the inside-repo prefix check is exact.
DOTFILES_DIR="$(cd "$DOTFILES_DIR" >/dev/null 2>&1 && pwd -P)"

echo ""
# shellcheck source=utils/overlays.sh
. "$DOTFILES_DIR/utils/overlays.sh"
ZSH_CONFIG_FILE="$DOTFILES_DIR/zsh/zsh-config"
ROOTS=()
while IFS= read -r r; do ROOTS+=("$r"); done < <(dotfiles_roots 2>/dev/null)

echo_success "Uninstalling dqna64 dotfiles"
echo_info "Repo:     $DOTFILES_DIR"
for r in "${ROOTS[@]}"; do [ "$r" != "$DOTFILES_DIR" ] && echo_info "Overlay:  $r (links removed; the clone itself is left in place)"; done
[ "$DRY_RUN" = "true" ] && echo_warn "DRY RUN: no changes will be made."

# === Remove symlinks + restore backups
#
# This is the core, strictly-dotfiles part of the uninstall: it only ever
# touches symlinks that resolve into $DOTFILES_DIR. --yes auto-confirms it.
echo ""
if decide "" "Remove the dotfiles symlinks (resolving into $DOTFILES_DIR) and restore backups?"; then
	echo_info "Removing symlinks that resolve into the dotfiles repo, restoring backups..."

	# Symlinks created by install.sh.
	remove_dotfile_symlink "$HOME/.zshenv"
	remove_dotfile_symlink "$HOME/.zshrc"
	remove_dotfile_symlink "$HOME/.tmux.conf"
	remove_dotfile_symlink "$HOME/.config/karabiner/karabiner.json"
	remove_dotfile_symlink "$HOME/.config/yabai/yabairc"
	remove_dotfile_symlink "$HOME/.vimrc"
	remove_dotfile_symlink "$HOME/.config/nvim/init.lua"
	remove_dotfile_symlink "$HOME/.config/nvim/lazy-lock.json"

	# Clean up the parent dirs install.sh created with `mkdir -p` for the
	# links above, but only if they're now empty (rmdir is a no-op otherwise,
	# so a kept backup or a restored real config keeps the dir).
	remove_dir_if_empty "$HOME/.config/karabiner"
	remove_dir_if_empty "$HOME/.config/yabai"
	remove_dir_if_empty "$HOME/.config/nvim"

	# Symlink created by git-setup.sh.
	remove_dotfile_symlink "$HOME/.gitignore_global"

	# ~/.claude/settings.json, the legacy ~/.claude/CLAUDE.md and
	# ~/.cursor/rules/claude.mdc links are handled by unsync-agent-links.sh below.

	# Agent skills, output styles and rules the user opted into via
	# agent/sync-agent-links.sh. Delegate to its dedicated reverse script (also
	# runnable standalone) so the link-removal logic lives in one place. It only
	# drops links resolving into the repo and restores backups, leaving the
	# tool-owned target dirs in place. Forward --dry-run.
	unsync_links="$DOTFILES_DIR/agent/unsync-agent-links.sh"
	if [ -x "$unsync_links" ]; then
		unsync_args=()
		[ "$DRY_RUN" = "true" ] && unsync_args+=(--dry-run)
		# Guard the array expansion: under `set -u`, bash 3.2 (macOS default)
		# treats "${arr[@]}" on an empty array as an unbound variable.
		DOTFILES_DIR="$DOTFILES_DIR" "$unsync_links" ${unsync_args[@]+"${unsync_args[@]}"}
	else
		echo_warn "Skipping agent-link removal: $unsync_links not found or not executable."
	fi
else
	echo_note "Skipping symlink removal."
fi

# === Out-of-tree dependencies install.sh fetched (informational only)
#
# install.sh fetches oh-my-zsh, TPM and vim-plug outside the repo. Removing third-party
# tools isn't this uninstaller's job — they're shared tools you may rely on
# outside these dotfiles — so we only report what's present and how to remove
# it by hand. Nothing here is deleted.

echo ""
echo_info "Out-of-tree dependencies which install.sh fetched (NOT removed by this script):"

ZSH_DIR="${ZSH:-$HOME/.oh-my-zsh}"
if [ -d "$ZSH_DIR" ]; then
	echo_note "  - oh-my-zsh at $ZSH_DIR (incl. powerlevel10k + zsh-autosuggestions)."
	echo_note "      Remove by hand if no longer wanted:  rm -rf \"$ZSH_DIR\""
else
	echo_note "  - oh-my-zsh: none found at $ZSH_DIR."
fi

TPM_DIR="$HOME/.tmux/plugins/tpm"
if [ -d "$TPM_DIR" ]; then
	echo_note "  - TPM (tmux plugin manager) at $TPM_DIR, plus any plugins it"
	echo_note "    fetched alongside it under $HOME/.tmux/plugins/."
	echo_note "      Remove by hand if no longer wanted:  rm -rf \"$HOME/.tmux/plugins\""
	echo_note "    Persisted tmux-resurrect state lives in $HOME/.local/share/tmux/resurrect."
	echo_note "    To refresh TPM plugins after changing tmux config (prefix is Ctrl-b by default):"
	echo_note "      tmux source-file ~/.tmux.conf   # reload config first"
	echo_note "      prefix + I        # install plugins newly listed in tmux.conf"
	echo_note "      prefix + U        # update installed plugins"
	echo_note "      prefix + Alt-u    # uninstall plugins no longer listed in tmux.conf"
else
	echo_note "  - TPM: none found at $TPM_DIR."
fi

VIM_PLUG="$HOME/.vim/autoload/plug.vim"
if [ -f "$VIM_PLUG" ]; then
	echo_note "  - vim-plug at $VIM_PLUG, plus any plugins it fetched under $HOME/.vim/plugged/."
	echo_note "      Remove by hand if no longer wanted:  rm -rf \"$VIM_PLUG\" \"$HOME/.vim/plugged\""
else
	echo_note "  - vim-plug: none found at $VIM_PLUG."
fi
NVIM_DATA="$HOME/.local/share/nvim"
if [ -d "$NVIM_DATA" ]; then
	echo_note "  - Neovim plugins and language servers under $NVIM_DATA (fetched by nvim itself)."
	echo_note "      Remove by hand if no longer wanted:  rm -rf \"$NVIM_DATA\""
fi

# Agent activity logs. Unlinking ~/.claude/settings.json above already stops new
# entries, since that's where the hooks live. Resolve the same repo-local, env,
# home hierarchy as the writer and report the selected logs without deleting
# them. The scratch dir is also left because a running session may be using it.
# shellcheck source=utils/agent-log/log-path.sh
. "$DOTFILES_DIR/utils/agent-log/log-path.sh"
AGENT_LOGS_DIR="$(agent_logs_dir "$DOTFILES_DIR")"
AGENT_LOG_SCRATCH="${TMPDIR:-/tmp}/agent-log-dqna64"
if [ -d "$AGENT_LOGS_DIR" ]; then
	echo_note "  - Agent activity logs at $AGENT_LOGS_DIR"
	echo_note "    ($(find "$AGENT_LOGS_DIR" -name '*.jsonl' 2>/dev/null | wc -l | tr -d ' ') session log(s))."
	echo_note "    Unlinking ~/.claude/settings.json stops new entries."
	if path_inside "$DOTFILES_DIR" "$AGENT_LOGS_DIR"; then
		echo_note "    These are left alone unless you remove the repo below."
	else
		echo_note "    These are a record of your own work and are left alone."
	fi
	echo_note "      Remove by hand if no longer wanted:  rm -rf \"$AGENT_LOGS_DIR\""
else
	echo_note "  - Agent activity logs: none found at $AGENT_LOGS_DIR."
fi
if [ -d "$AGENT_LOG_SCRATCH" ]; then
	echo_note "    Scratch state at $AGENT_LOG_SCRATCH (safe to delete when no agent is running)."
fi

# === Manual follow-ups we won't do automatically

# TODO: automate removal of the gitconfig and ssh config blocks
# using the markers

printf '%b' "$CYAN"
cat <<EOF

Manual follow-ups (uninstall.sh won't touch user-owned files):

  - ~/.gitconfig: remove the DQNA64 DOTFILES block git-setup.sh told you to
    add:
        # --- START DQNA64 DOTFILES ... --- #
        [include]
            path = $DOTFILES_DIR/git/dqna64-dotfiles.gitconfig
        # --- END DQNA64 DOTFILES --- #
  - ~/.ssh/config: remove the DQNA64 DOTFILES block for the rendered SSH
    snippet:
        # --- START DQNA64 DOTFILES ... --- #
        Include $DOTFILES_DIR/ssh/dqna64-dotfiles.conf
        # --- END DQNA64 DOTFILES --- #
  - Login shell: install.sh may have run 'chsh -s \$(command -v zsh)'. If you
    want a different default shell back, run e.g.:  chsh -s /bin/bash
  - powerlevel10k leftovers (only if you used the p10k theme):
        ~/.p10k.zsh                              your generated prompt config
        ~/.cache/p10k-instant-prompt-*.zsh(.zwc) regenerable instant-prompt cache
    The cache is safe to delete (it regenerates); ~/.p10k.zsh is your own
    config, so it's left for you to remove if you no longer want it.

EOF
printf '%b' "$RESET"

# === Optional: remove the cloned repo (done last; we're running from inside it)

echo ""
if [ ! -f "$DOTFILES_DIR/install.sh" ] || [ ! -f "$DOTFILES_DIR/uninstall.sh" ]; then
	# Refuse to rm -rf a $DOTFILES_DIR that doesn't look like this repo (e.g.
	# a hand-set env var pointing somewhere unexpected).
	echo_warn "Not offering to remove $DOTFILES_DIR: it doesn't look like the dotfiles repo (missing install.sh/uninstall.sh)."
elif decide "$REMOVE_REPO" "Remove the cloned dotfiles repo at $DOTFILES_DIR? This deletes the repo (incl. uninstall.sh and any gitignored per-machine files: zsh-config, git-identity, rendered git/ssh snippets, and repo-local .agent_dqna64/logs)." false; then
	echo_warn "Removing $DOTFILES_DIR..."
	# cd out first so we're not deleting the directory we're sitting in, and do
	# it as the very last action since the script file lives inside it. Route
	# the cd through do_cmd too, so a dry-run neither moves nor deletes anything.
	do_cmd cd "$HOME"
	do_cmd rm -rf "$DOTFILES_DIR"
	[ "$DRY_RUN" = "true" ] || echo_success "Done. Removed the dotfiles repo. Open a new terminal to start a clean shell."
else
	echo_note "Keeping the dotfiles repo at $DOTFILES_DIR."
	echo_success "Done. Open a new terminal (or run 'exec \$SHELL') to pick up the reverted config."
fi
