#!/usr/bin/env bash

# Sync the per-user agent config tracked in this repo AND in every extension repo
# (overlay) listed in zsh-config into the dirs each coding agent reads from, one
# item at a time. Provider-neutral items are authored once, under agent/:
#
#   agent/skills/<name>/   Agent Skills (directories), linked into every provider
#                          that reads them (SKILL_TARGETS below)
#   agent/rules/<topic>.md rules (files), linked into every provider that reads a
#                          directory of rule files (RULE_TARGETS below)
#
# Claude-only items stay under claude/ and are linked into ~/.claude:
#
#   claude/output-styles/<file>   ->  ~/.claude/output-styles/<file>
#   claude/settings[.<machine>].json -> ~/.claude/settings.json (one winner across
#                                       repos; utils/common.sh resolve_single)
#
# Best effort per provider: a provider is supported for an item kind only if it
# has a directory to link into. To add one, append its directory to the matching
# array below. Known state:
#   skills: Claude ~/.claude/skills; Cursor ~/.cursor/skills; Codex and Gemini CLI
#           ~/.agents/skills (Gemini also reads ~/.gemini/skills).
#   rules:  Claude ~/.claude/rules is the only provider with a rules directory.
#           Codex (~/.codex/AGENTS.md) and Gemini (~/.gemini/GEMINI.md) read one
#           file, and Cursor's global rules are a Settings text box, so none is
#           linked; agent/render-rules.sh prints the rules for those.
#
# Run this AFTER install.sh (these aren't installed at install time - you opt in
# by running this), and re-run it any time you add/remove an item in a repo or
# pull changes on a machine. It's the one command that keeps every provider in
# sync across the machines these dotfiles live on.
#
# Why per-item symlinks (not symlinking the whole directory):
#   the target dirs may already hold items you installed by hand or that other
#   tools dropped there (e.g. foreign ~/.agents/skills/ast-grep, or an output
#   style you authored locally). Linking each item individually lets ours live
#   alongside those without clobbering the directory.
#
# Why symlinks (not copies): editing an item in the repo, or `git pull`ing an
# update, is instantly reflected on the machine, with nothing to re-copy.
#
# Safety model:
#   - Idempotent: re-running converges; links already correct are left alone.
#   - Non-destructive: a real file/dir or a foreign symlink sitting where a
#     link should go is skipped with a warning and left intact.
#   - Prune is conservative: only symlinks that resolve back into the matching
#     repo source dir AND no longer have a tracked item are removed (i.e. items
#     you renamed or deleted in the repo). Foreign items are never touched.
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
# dotfiles_backup_path). This script lives in agent/, so the lib is one dir up.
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

From the base repo and every extension repo listed in zsh-config
(DOTFILES_OVERLAYS), symlinks each item of these collections, then prunes our own
now-stale links:
  agent/skills/<name>        -> ~/.claude/skills, ~/.cursor/skills, ~/.agents/skills
  agent/rules/*.md           -> ~/.claude/rules
  claude/output-styles/*.md  -> ~/.claude/output-styles
and links ~/.claude/settings.json to the winning claude/settings[.<machine>].json
(a real file there is left alone). The same item name in two repos is an error;
nothing is linked until it is resolved. Safe to re-run; non-destructive to
anything not tracked by these dotfiles.

Exit status: 0 when every item is linked; 2 when some were skipped because an
item already existed (see the warnings); 1 on error.

Options:
  -n, --dry-run          Show what would happen without changing anything.
  -h, --help             Show this help.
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
# symlink_item and prune_stale_links come from utils/common.sh and bump the
# LINKED_*/RELINKED/CONFLICTS/PRUNED counters reported below. sync_collection
# owns the globbing and presentation, mirroring unsync_collection.

# sync_collection <label> <src_dir> <glob> <target_dir>
# Link every item matching <src_dir>/<glob> into <target_dir> (via symlink_item),
# then prune our own now-stale links there. <glob> is expanded UNQUOTED (nullglob
# set), so "*/" yields directories and "*.md" yields files. One target dir per
# call — invoke once per target rather than passing a list.
sync_collection() {
	local label="$1" src_dir="$2" glob="$3" target_dir="$4"

	echo ""
	echo_success "$label -> $target_dir"
	if [ ! -d "$src_dir" ]; then
		echo_warn "  no source dir at $src_dir; skipping."
		return 0
	fi

	local entries=("$src_dir"/$glob)
	if [ ${#entries[@]} -eq 0 ]; then
		echo_warn "  none found in $src_dir; nothing to link."
	else
		local entry name
		for entry in "${entries[@]}"; do
			entry="${entry%/}"
			name="$(basename "$entry")"
			symlink_item "$src_dir" "$entry" "$target_dir/$name"
		done
	fi

	echo_info "  Pruning stale links that resolve into $src_dir..."
	prune_stale_links "$src_dir" "$target_dir" "/$(basename "$(dirname "$src_dir")")/$(basename "$src_dir")/"
}

# === Provider targets (see the header). One directory per provider that reads
# that kind of item; add a line to support another provider.
SKILL_TARGETS=("$HOME/.claude/skills" "$HOME/.cursor/skills" "$HOME/.agents/skills")
RULE_TARGETS=("$HOME/.claude/rules")

# === Resolve DOTFILES_DIR
#
# Same detection logic as install.sh / uninstall.sh: prefer the checkout this
# script runs from (it lives at agent/ under the repo root), fall back to the
# default location, allow an explicit DOTFILES_DIR override.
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
export DOTFILES_DIR

# === Roots: the base repo plus every overlay on disk (utils/overlays.sh)
# shellcheck source=../utils/overlays.sh
. "$DOTFILES_DIR/utils/overlays.sh"
ZSH_CONFIG_FILE="$DOTFILES_DIR/zsh/zsh-config"
ROOTS=()
while IFS= read -r r; do ROOTS+=("$r"); done < <(dotfiles_roots)
MACHINE="$(dotfiles_machine_id)"

echo ""
echo_success "Syncing dqna64 dotfiles agent links"
echo_info "Machine: ${MACHINE:-<unset>}"
for r in "${ROOTS[@]}"; do
	if [ "$r" = "$DOTFILES_DIR" ]; then echo_info "Root (base):    $r"; else echo_info "Root (overlay): $r"; fi
done
[ "$DRY_RUN" = "true" ] && echo_warn "DRY RUN: no changes will be made."

# === Collision check: the same item name in two repos is an error, not a
# silent last-wins. Nothing is linked until it is resolved.
collisions=""
for spec in "agent/skills:*/" "agent/rules:*.md" "claude/output-styles:*.md"; do
	out="$(collect_collisions "${spec%%:*}" "${spec#*:}" "${ROOTS[@]}" || true)"
	[ -n "$out" ] && collisions="$collisions${spec%%:*}: $out"$'\n'
done
if [ -n "$collisions" ]; then
	echo_error "Refusing to sync: the same item is provided by more than one repo."
	printf '%s' "$collisions" | sed 's/^/  /' >&2
	echo_note "Rename or remove one copy (an overlay adds items; it never overrides the base)."
	exit 1
fi

LINKED_NEW=0
LINKED_OK=0
RELINKED=0
CONFLICTS=0
PRUNED=0

# === Legacy single-file links from before rules became a directory
# ~/.claude/CLAUDE.md and ~/.cursor/rules/claude.mdc used to point at
# claude/CLAUDE.*.md in this repo. Those files are gone (rules replace them).
# Nothing here is removed, even a dangling link: the user decides (Gordon,
# 2026-10-10). unsync-agent-links.sh removes links into the repos on uninstall.
for legacy in "$HOME/.claude/CLAUDE.md" "$HOME/.cursor/rules/claude.mdc"; do
	[ -e "$legacy" ] || [ -L "$legacy" ] || continue
	if [ -L "$legacy" ] && [ ! -e "$legacy" ]; then
		echo_warn "  $legacy is a dangling link -> $(readlink "$legacy"); agent/rules/ replaced it. Remove it by hand if unwanted."
	elif [ -L "$legacy" ]; then
		echo_note "  $legacy -> $(readlink "$legacy") exists; the dotfiles use ~/.claude/rules/ instead and leave it alone."
	else
		echo_note "  $legacy exists (your own file); the dotfiles use ~/.claude/rules/ and leave it alone."
	fi
done

# === Links from before skills and rules moved from claude/ to agent/
# A link into <root>/claude/skills or <root>/claude/rules is stale once that repo
# has moved the item (its target is gone). Prune those first so the new link can
# take the name; links that still resolve are left alone, and a repo that still
# has the old layout is reported so it gets migrated.
for r in "${ROOTS[@]}"; do
	for kind in skills rules; do
		if [ -d "$r/claude/$kind" ]; then
			echo_warn "  $r/claude/$kind still exists: move its items to $r/agent/$kind (git mv), they are no longer synced from there."
		fi
		targets=("${SKILL_TARGETS[@]}")
		[ "$kind" = "rules" ] && targets=("${RULE_TARGETS[@]}")
		for t in "${targets[@]}"; do
			prune_stale_links "$r/claude/$kind" "$t" "/claude/$kind/"
		done
	done
done

# === Sync each collection from every root
#
# One call per (root, target dir). Skills and rules fan out to every provider in
# the tables above; output styles are Claude-only.
for r in "${ROOTS[@]}"; do
	label="$(basename "$r")"
	for t in "${SKILL_TARGETS[@]}"; do
		sync_collection "Agent Skills [$label]" "$r/agent/skills" "*/" "$t"
	done
	for t in "${RULE_TARGETS[@]}"; do
		sync_collection "Rules [$label]" "$r/agent/rules" "*.md" "$t"
	done
	sync_collection "Output styles [$label]" "$r/claude/output-styles" "*.md" "$HOME/.claude/output-styles"
done

# === ~/.claude/settings.json: one file, one winner
#
# Most specific wins: claude/settings.<machine>.json in any repo, else
# claude/settings.json in an overlay, else claude/settings.json in the base.
# A real (non-link) file is yours and is left alone.
echo ""
echo_success "Claude settings -> $HOME/.claude/settings.json"
settings_dst="$HOME/.claude/settings.json"
set +e
winner="$(resolve_single "claude/settings.json" "$MACHINE" "${ROOTS[@]}")"
rc=$?
set -e
if [ "$rc" -eq 2 ]; then
	echo_error "  collision between repos for claude/settings.json (see above); not touching $settings_dst."
	exit 1
elif [ "$rc" -ne 0 ]; then
	echo_note "  no claude/settings[.<machine>].json in any repo; leaving $settings_dst alone."
else
	winner_root="$(dotfiles_root_of "$winner" "${ROOTS[@]}")"
	if [ -L "$settings_dst" ] && [ "$(canonicalize_path "$settings_dst")" = "$(canonicalize_path "$winner")" ]; then
		echo "  already linked: $settings_dst -> $winner"
		LINKED_OK=$((LINKED_OK + 1))
	elif [ -e "$settings_dst" ] && [ ! -L "$settings_dst" ]; then
		echo_note "  $settings_dst is a real file (yours); not replacing it. Resolver's pick: $winner"
	else
		# A link into any dotfiles repo (possibly dangling, e.g. a settings file
		# that moved to an overlay) is ours: re-point it. symlink_item only
		# recognises links into the winner's own repo.
		if [ -L "$settings_dst" ] && dotfiles_root_of "$(readlink "$settings_dst")" "${ROOTS[@]}" >/dev/null; then
			echo_info "  re-pointing $settings_dst (was -> $(readlink "$settings_dst"))"
			do_cmd rm "$settings_dst"
		fi
		symlink_item "$winner_root" "$winner" "$settings_dst"
	fi
fi

# === Summary

echo ""
echo_success "Done."
echo_note "  linked:        $LINKED_NEW new, $LINKED_OK already correct"
[ "$RELINKED" -gt 0 ] && echo_note "  re-pointed:    $RELINKED"
[ "$CONFLICTS" -gt 0 ] && echo_warn  "  skipped:       $CONFLICTS existing item(s) left in place (see warnings above)"
[ "$PRUNED" -gt 0 ] && echo_note "  pruned:        $PRUNED stale link(s)"
echo_note "  Codex, Gemini and Cursor have no rules dir: agent/render-rules.sh prints the rules for them (see agent/README.md)."
echo_note "  Re-run this after adding items or 'git pull'. Edits/pulls need no re-run (symlinks point at the repos)."

# Distinct from 1 (error) so a caller can tell "partially synced" from "failed".
[ "$CONFLICTS" -eq 0 ] || exit 2
