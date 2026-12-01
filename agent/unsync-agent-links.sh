#!/usr/bin/env bash

# Reverse agent/sync-agent-links.sh: remove the per-item symlinks it created
# under ~/.claude/skills, ~/.cursor/skills, ~/.agents/skills, ~/.claude/output-styles and
# ~/.claude/rules (from the base repo and every overlay), the
# ~/.claude/settings.json link. The target dirs are tool-owned (Claude / Cursor),
# so they stay even if empty.
#
# Run it standalone to opt out of the dotfiles skills / output styles on a
# machine, or let uninstall.sh call it as part of a full uninstall.
#
# Safety model:
#   - Only removes symlinks that resolve back into a dotfiles repo's source dir
#     (agent/skills, agent/rules, claude/output-styles). Foreign items and
#     real files/dirs are reported and left untouched.
#   - After removing a link, restores the newest <dst>.backup_dqna64.<timestamp>
#     if one exists and the path is free.
#   - --dry-run previews everything without changing the filesystem.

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
# restore_latest_backup). This script lives in agent/, so the lib is one dir
# up.
COMMON_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/utils/common.sh"
if [ ! -r "$COMMON_LIB" ]; then
	echo_error "Error: required helper library not found at $COMMON_LIB"
	exit 1
fi
# shellcheck source=../utils/common.sh
. "$COMMON_LIB"

# === Options

DRY_RUN=false

usage() {
	cat <<EOF
Usage: $0 [options]

Removes the per-item symlinks agent/sync-agent-links.sh created under
~/.claude/skills, ~/.cursor/skills, ~/.agents/skills, ~/.claude/rules and ~/.claude/output-styles (only those
resolving back into this repo) and restores any backups it moved aside. Leaves
the (tool-owned) target dirs in place. Safe to re-run; never touches foreign
items or real files.

Options:
  -n, --dry-run   Show what would happen without changing anything.
  -h, --help      Show this help.
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		-n|--dry-run) DRY_RUN=true ;;
		-h|--help) usage; exit 0 ;;
		*) echo_error "Unknown option: $1"; echo ""; usage; exit 1 ;;
	esac
	shift
done

# === Helpers
#
# unlink_dir_from comes from utils/common.sh and bumps the REMOVED/SKIPPED/
# RESTORED counters reported below. unsync_collection owns the presentation,
# mirroring sync_collection.

# unsync_collection <label> <src_dir> <target_dir>
# Drop our links (those resolving into <src_dir>) from <target_dir> and restore
# backups, via unlink_dir_from. One target dir per call — invoke once per target
# rather than passing a list.
unsync_collection() {
	local label="$1" src_dir="$2" target_dir="$3"

	echo ""
	echo_success "$label -> $target_dir"
	unlink_dir_from "$src_dir" "$target_dir"
}

# === Resolve DOTFILES_DIR
#
# Same detection logic as install.sh / uninstall.sh / sync-agent-links.sh:
# prefer the checkout this script runs from (it lives at agent/ under the repo
# root), fall back to the default location, allow an explicit DOTFILES_DIR
# override.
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
DOTFILES_DIR="$(cd "$DOTFILES_DIR" >/dev/null 2>&1 && pwd -P)"

# === Roots: the base repo plus every overlay on disk (utils/overlays.sh)
# shellcheck source=../utils/overlays.sh
. "$DOTFILES_DIR/utils/overlays.sh"
ZSH_CONFIG_FILE="$DOTFILES_DIR/zsh/zsh-config"
ROOTS=()
while IFS= read -r r; do ROOTS+=("$r"); done < <(dotfiles_roots 2>/dev/null)

echo ""
echo_success "Removing dqna64 dotfiles agent links"
for r in "${ROOTS[@]}"; do echo_info "Root: $r"; done
[ "$DRY_RUN" = "true" ] && echo_warn "DRY RUN: no changes will be made."

REMOVED=0
RESTORED=0
SKIPPED=0

for r in "${ROOTS[@]}"; do
	label="$(basename "$r")"
	for t in "$HOME/.claude/skills" "$HOME/.cursor/skills" "$HOME/.agents/skills"; do
		unsync_collection "Agent Skills [$label]" "$r/agent/skills" "$t"
		unsync_collection "Agent Skills (old layout) [$label]" "$r/claude/skills" "$t"
	done
	unsync_collection "Output styles [$label]" "$r/claude/output-styles" "$HOME/.claude/output-styles"
	unsync_collection "Rules [$label]" "$r/agent/rules" "$HOME/.claude/rules"
	unsync_collection "Rules (old layout) [$label]" "$r/claude/rules" "$HOME/.claude/rules"
done

# Single-file links created by sync-agent-links.sh (or by hand per agent/README.md).
echo ""
echo_success "Single files"
for f in "$HOME/.claude/settings.json" "$HOME/.claude/CLAUDE.md" "$HOME/.cursor/rules/claude.mdc"; do
	[ -L "$f" ] || continue
	raw="$(readlink "$f")"
	if dotfiles_root_of "$raw" "${ROOTS[@]}" >/dev/null; then
		echo_info "  removing $f -> $raw"
		do_cmd rm "$f"
		restore_latest_backup "$f" true
		REMOVED=$((REMOVED + 1))
	else
		echo_note "  skipping $f: points outside the dotfiles repos ($raw); not ours."
		SKIPPED=$((SKIPPED + 1))
	fi
done

echo ""
echo_success "Done."
echo_note "  removed:  $REMOVED link(s)"
if [ "$RESTORED" -gt 0 ]; then
	echo_note "  restored: $RESTORED backup(s) moved aside by sync-agent-links.sh"
fi
if [ "$SKIPPED" -gt 0 ]; then
	echo_note "  skipped:  $SKIPPED foreign link(s) left in place"
fi
