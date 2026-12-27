#!/usr/bin/env bash

# Shared, safety-critical shell helpers for the dotfiles scripts that run from a
# cloned checkout on disk (install.sh once it has cloned, uninstall.sh, git/git-setup.sh,
# agent/sync-agent-links.sh, agent/unsync-agent-links.sh). Source it via a
# BASH_SOURCE-relative path, e.g.:
#
#   . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/utils/common.sh"        # repo root
#   . "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/utils/common.sh"     # claude/, git/, ...
#
# Deliberately NOT here (kept per-script): the color vars + echo_* helpers and
# anything install.sh needs before it clones: in a `curl | bash` bootstrap that
# part runs BEFORE the repo (and hence this file) exists on disk.
#
# Caller contract:
#   - Define the echo_* helpers (echo_info/echo_warn/echo_note/...) before
#     calling any function here that narrates (do_cmd, symlink_dotfile, restore_latest_backup,
#     remove_dir_if_empty, symlink_item, prune_stale_links, unlink_dir_from).
#     They're resolved at call time, so define order relative to this `source`
#     doesn't matter.
#   - `shopt -s nullglob` must be set so the backup glob in restore_latest_backup
#     and the directory globs in prune_stale_links / unlink_dir_from yield an
#     empty list (not a literal '*') when nothing matches.
#   - DRY_RUN gates do_cmd; it defaults to false below if the caller hasn't set
#     it, so a script with no --dry-run still works.

: "${DRY_RUN:=false}"

# dotfiles_backup_path <file>
# The single source of truth for the backup naming scheme. The backup_dqna64
# marker is load-bearing: it's matched by .gitignore and by uninstall.sh's
# restore logic, so every script that moves a user file aside MUST use this
# exact shape. Prints a path that is free: a second backup within the same
# second gets a ".01", ".02", ... suffix, which still sorts after the first.
# Does not touch the filesystem.
dotfiles_backup_path() {
	local stem path n=0
	stem="$1.backup_dqna64.$(date +%Y%m%d%H%M%S)"
	path="$stem"
	while [ -e "$path" ] || [ -L "$path" ]; do
		n=$((n + 1))
		path="$stem.$(printf '%02d' "$n")"
	done
	printf '%s\n' "$path"
}

# do_cmd <command...>
# Run a command, or just print it under --dry-run. Routes all real filesystem
# mutations so dry-run is honored for free.
do_cmd() {
	if [ "$DRY_RUN" = "true" ]; then
		echo_note "  [dry-run] $*"
	else
		"$@"
	fi
}

# canonicalize_path <path>
# Fully resolve <path> to an absolute path, following symlink chains by hand
# (not just one hop) and canonicalising symlinked path components. macOS's stock
# readlink has no portable -f/realpath, so we walk the chain ourselves. Works on
# broken links too, as long as the final target's parent dir exists — enough to
# answer "does this link point into the repo?". The max counter guards against
# symlink loops (ELOOP) so we never hang.
canonicalize_path() {
	local path="$1" link max=40
	while [ -L "$path" ] && [ "$max" -gt 0 ]; do
		link="$(readlink "$path")"
		case "$link" in
			/*) path="$link" ;;
			*)  path="$(cd "$(dirname "$path")" >/dev/null 2>&1 && pwd -P)/$link" ;;
		esac
		max=$((max - 1))
	done
	local dir
	if dir="$(cd "$(dirname "$path")" >/dev/null 2>&1 && pwd -P)"; then
		path="$dir/$(basename "$path")"
	fi
	printf '%s\n' "$path"
}

# path_inside <parent> <path>
# True if <path> is <parent> or lives under it. Used so we only ever delete
# symlinks that resolve back into a known-safe directory.
path_inside() {
	local parent="$1" p="$2"
	[ "$p" = "$parent" ] || [ "${p#"$parent"/}" != "$p" ]
}

# is_dotfiles_link <path>
# True if <path> is a symlink these scripts can recreate: it resolves into this
# repo, an overlay in the caller's ROOTS array (if set), or another clone of
# this repo (recognised by its files). Such a link holds no user content.
is_dotfiles_link() {
	[ -L "$1" ] || return 1
	local target root dir
	target="$(canonicalize_path "$1")"
	for root in ${DOTFILES_DIR:+"$DOTFILES_DIR"} ${ROOTS[@]+"${ROOTS[@]}"}; do
		root="$(cd "$root" >/dev/null 2>&1 && pwd -P)" || continue
		if path_inside "$root" "$target"; then return 0; fi
	done
	dir="$(dirname "$target")"
	while [ "$dir" != "/" ] && [ "$dir" != "." ]; do
		if [ -f "$dir/install.sh" ] && [ -f "$dir/utils/common.sh" ] && [ -f "$dir/zsh/.zshenv" ]; then
			return 0
		fi
		dir="$(dirname "$dir")"
	done
	return 1
}

# symlink_dotfile <src> <dst>
# Idempotently make <dst> a symlink to <src>, a tracked file. Both arguments must
# be absolute paths; a relative one is rejected, because a symlink's relative
# target is looked up from the link's own directory, not the current one.
#
# What happens depends on what is at <dst>:
#   - nothing: the link is created.
#   - a symlink to <src>: nothing changes.
#   - a symlink to some other file in this repo, an overlay or another clone of
#     this repo (is_dotfiles_link): it is replaced, with no backup.
#   - anything else (a real file, a directory, a symlink to elsewhere): it is
#     moved to dotfiles_backup_path, then the link is created.
#
# The new link is created under a temporary name first and a failed swap is
# undone, so on failure <dst> is still what it was. Returns 1 on failure.
symlink_dotfile() {
	local src="$1" dst="$2" tmp="$2.tmp_dqna64.$$" backup="" path

	for path in "$src" "$dst"; do
		case "$path" in
			/*) ;;
			*) echo_error "Error: symlink_dotfile needs absolute paths, got: $path"; return 1 ;;
		esac
	done
	if [ ! -f "$src" ]; then
		echo_error "Error: expected $src to exist."
		return 1
	fi
	if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
		echo "Already symlinked, skipping: $dst -> $src"
		return 0
	fi

	if ! mkdir -p "$(dirname "$dst")" || ! ln -s "$src" "$tmp"; then
		echo_error "Error: could not create a symlink next to $dst; $dst is unchanged."
		return 1
	fi

	# Not for a link to a directory: mv would put the new link inside it.
	if is_dotfiles_link "$dst" && [ ! -d "$dst" ]; then
		echo_info "Replacing dotfiles symlink $dst: $(readlink "$dst") -> $src..."
		if ! mv -f "$tmp" "$dst"; then
			rm -f "$tmp"
			echo_error "Error: could not re-point $dst; it is unchanged."
			return 1
		fi
		return 0
	fi

	if [ -e "$dst" ] || [ -L "$dst" ]; then
		backup="$(dotfiles_backup_path "$dst")"
		echo_warn "Backing up existing $dst to $backup..."
		if ! mv "$dst" "$backup"; then
			rm -f "$tmp"
			echo_error "Error: could not move $dst aside; it is unchanged."
			return 1
		fi
	fi

	echo_info "Symlinking $src -> $dst..."
	if ! mv "$tmp" "$dst"; then
		rm -f "$tmp"
		if [ -z "$backup" ]; then
			echo_error "Error: could not create $dst."
		elif mv "$backup" "$dst"; then
			echo_error "Error: could not link $dst; put the original back."
		else
			echo_error "Error: could not link $dst or put the original back. It is at $backup"
		fi
		return 1
	fi
}

# restore_latest_backup <dst> [assume_free]
# Move the newest <dst>.backup_dqna64.<timestamp> that holds user content back
# to <dst>, but only if <dst> is now free. Backups sort chronologically
# (YYYYMMDDHHMMSS), so later glob matches are more recent. Symlinks
# into a dotfiles repo (is_dotfiles_link) and dangling symlinks are passed over:
# they are reported and left in place. Bumps
# RESTORED (if used) so callers can report a count.
#
# assume_free (default false): the caller already removed (or, under --dry-run,
# would remove) whatever was at <dst>, so the path is about to be free. Only
# honoured under --dry-run, where the rm was skipped and the live check below
# would otherwise see the still-present link and wrongly report "not restoring".
# In a real run the rm already happened, so the live filesystem check stays
# authoritative.
restore_latest_backup() {
	local dst="$1"
	local assume_free="${2:-false}"
	local backups=( "$dst".backup_dqna64.* )
	local latest="" i others=0

	for (( i = ${#backups[@]} - 1; i >= 0; i-- )); do
		if [ -n "$latest" ]; then
			others=$((others + 1))
		elif is_dotfiles_link "${backups[$i]}" || { [ -L "${backups[$i]}" ] && [ ! -e "${backups[$i]}" ]; }; then
			echo_note "  Passing over ${backups[$i]}: a link to dotfiles or to a missing file, not your content."
		else
			latest="${backups[$i]}"
		fi
	done
	[ -n "$latest" ] || return 0

	if ! { [ "$DRY_RUN" = "true" ] && [ "$assume_free" = "true" ]; } \
		&& { [ -e "$dst" ] || [ -L "$dst" ]; }; then
		echo_warn "  Not restoring: $dst still exists. Newest backup left at $latest"
		return 0
	fi

	echo_info "  Restoring $latest -> $dst"
	do_cmd mv "$latest" "$dst"
	RESTORED=$(( ${RESTORED:-0} + 1 ))

	if [ "$others" -gt 0 ]; then
		echo_note "  ($others older backup(s) for this path left in place.)"
	fi
}

# remove_dir_if_empty <dir>
# rmdir a directory once its expected contents are gone, but only if it's now
# empty. `rmdir` only succeeds on an empty dir, so a dir still holding a leftover
# backup, a foreign file, or a restored real config is left untouched. Symlinked
# dirs are skipped (we don't follow them).
remove_dir_if_empty() {
	local dir="$1"

	[ -d "$dir" ] && [ ! -L "$dir" ] || return 0

	if [ "$DRY_RUN" = "true" ]; then
		# Under --dry-run the contents weren't actually removed, so the dir
		# won't be empty yet; just announce the intent without touching it.
		echo_note "[dry-run] rmdir $dir (only if empty once its contents are gone)"
		return 0
	fi

	if rmdir "$dir" 2>/dev/null; then
		echo_info "Removed now-empty directory $dir"
	fi
}

# === Per-item symlink sync/teardown ===========================================
#
# Building blocks for "mirror a tracked source dir into one or more locations on
# the machine as per-item symlinks, non-destructively, idempotently, and
# reversibly". Used by agent/sync-agent-links.sh + agent/unsync-agent-links.sh.
#
# Scope: these are single-item / single-target-dir primitives, kept free of
# collection framing. The loop over a source dir's contents and the
# per-collection headers/spacing live in the callers (their `*_collection`
# helpers), so presentation stays out of this safety-critical lib. Forward, a
# caller pairs symlink_item (per item) with prune_stale_links (per target dir);
# reverse, it uses unlink_dir_from (per target dir).
#
# Why per-item (not symlinking the whole dir): the targets may already hold
# items installed by hand or by other tools; linking each item lets ours live
# alongside those without clobbering the directory.
#
# "Ours" vs foreign: a link is ours iff it resolves back into <src_root> (the
# tracked dir a collection lives under). Only our links are ever removed or
# re-pointed; real files, dirs, and foreign symlinks are left be.
#
# Counters (optional): these bump plain globals so callers can print a summary —
# LINKED_NEW / LINKED_OK / RELINKED / CONFLICTS / PRUNED (forward) and REMOVED /
# SKIPPED / RESTORED (reverse). They default to 0 when unset (${VAR:-0}), so a
# caller that doesn't care can ignore them; init them to 0 for a clean summary.
# Requires `shopt -s nullglob` (see contract above) for the directory globs.

# symlink_item <src_root> <src> <dst>
# Idempotently point <dst> at <src> (both absolute). <src_root> is the tracked
# dir the collection lives under, used to recognise links we own. A real file/dir
# or foreign symlink at <dst> is skipped with a warning and never touched. A
# stale link we own is re-pointed.
symlink_item() {
	local src_root="$1" src="$2" dst="$3"

	# Compare fully-resolved paths on both sides so an already-correct link is
	# recognised even when <src> itself is a symlink or has symlinked path
	# components. The link we create still points at the raw <src> (below).
	local src_canon
	src_canon="$(canonicalize_path "$src")"

	do_cmd mkdir -p "$(dirname "$dst")"

	if { [ -L "$dst" ] || [ -e "$dst" ]; } && [ "$(canonicalize_path "$dst")" = "$src_canon" ]; then
		echo "  already linked: $dst"
		LINKED_OK=$(( ${LINKED_OK:-0} + 1 ))
		return 0
	fi

	if [ -L "$dst" ] && path_inside "$src_root" "$(canonicalize_path "$dst")"; then
		# Our own link, pointing at a different tracked item: re-point it.
		echo_info "  re-pointing our stale link: $dst"
		do_cmd rm "$dst"
		do_cmd ln -s "$src" "$dst"
		RELINKED=$(( ${RELINKED:-0} + 1 ))
		return 0
	fi

	if [ -e "$dst" ] || [ -L "$dst" ]; then
		# A real file/dir, or a foreign symlink: the user's (or another tool's)
		# item, and a matching name doesn't mean matching content. Leave it.
		echo_warn "  skipping $dst: already exists and isn't linked to the repo; left untouched."
		echo_note "    to use the repo's version: delete it (or move it outside $(dirname "$dst")), then re-run."
		CONFLICTS=$(( ${CONFLICTS:-0} + 1 ))
		return 0
	fi

	echo_info "  linking $dst -> $src"
	do_cmd ln -s "$src" "$dst"
	LINKED_NEW=$(( ${LINKED_NEW:-0} + 1 ))
}

# prune_stale_links <src_root> <target_dir> [<ours_pattern>]
# Remove symlinks in <target_dir> that resolve into <src_root> but whose target
# no longer exists (renamed/deleted at the source). With <ours_pattern> (e.g.
# "/agent/skills/"), a dangling link whose raw target contains it is pruned
# too: that is a leftover from a dotfiles repo that was deleted or unlisted.
# Foreign links and real files are left alone. `-e` covers dirs and files.
prune_stale_links() {
	local src_root="$1" target_dir="$2" ours="${3:-}" entry resolved
	[ -d "$target_dir" ] || return 0
	for entry in "$target_dir"/*; do
		[ -L "$entry" ] || continue
		resolved="$(canonicalize_path "$entry")"
		if ! path_inside "$src_root" "$resolved"; then
			[ -n "$ours" ] && [ ! -e "$entry" ] && case "$(readlink "$entry")" in *"$ours"*) ;; *) continue ;; esac || continue
		fi
		if [ ! -e "$resolved" ]; then
			echo_warn "  pruning stale link: $entry -> $resolved (no longer tracked)"
			do_cmd rm "$entry"
			PRUNED=$(( ${PRUNED:-0} + 1 ))
		fi
	done
}

# unlink_dir_from <src_root> <target_dir>
# Reverse of symlink_item across a target dir (the counterpart to
# prune_stale_links): in <target_dir>, drop ONLY the symlinks resolving into
# <src_root> (links we own) and restore the newest backup_dqna64 copy, if any.
# Foreign links and real files are reported and left in place. <target_dir> is
# left even if empty (usually tool-owned); call remove_dir_if_empty to reap it.
unlink_dir_from() {
	local src_root="$1" target_dir="$2" entry resolved
	[ -d "$target_dir" ] || return 0
	for entry in "$target_dir"/*; do
		[ -L "$entry" ] || continue
		resolved="$(canonicalize_path "$entry")"
		if path_inside "$src_root" "$resolved"; then
			echo_info "  removing $entry -> $resolved"
			do_cmd rm "$entry"
			# assume_free: we just removed the link above (skipped under
			# --dry-run), so the path is free for the restore that follows.
			restore_latest_backup "$entry" true
			REMOVED=$(( ${REMOVED:-0} + 1 ))
		else
			echo_note "  skipping $entry: points outside $src_root ($resolved); not ours."
			SKIPPED=$(( ${SKIPPED:-0} + 1 ))
		fi
	done
}

# === Single-file resolution across dotfiles repos
#
# resolve_single <relative path> <machine id (may be empty)> <root>...
# Which repo provides a single-target file (~/.tmux.conf, ~/.claude/settings.json,
# ...). Candidates, most specific first:
#   1. the machine variant in ANY root: the machine id (lowercased) inserted
#      before the last extension, or appended when there is none:
#      settings.dvbx5.json, .tmux.dvbx5.conf, yabairc.dvbx5
#   2. <relative path> in an OVERLAY root (any root but the first)
#   3. <relative path> in the BASE root (the first root given)
# The first level with a match wins and its path is printed. Two matches at the
# same level are a collision: both paths go to stderr and the return code is 2.
# No match at all returns 1. Callers pass roots base-first (see dotfiles_roots).
resolve_single() {
	local rel="$1" machine="$2"; shift 2
	local -a roots=("$@")
	local base="${roots[0]}"
	local dir="${rel%/*}" file="${rel##*/}" stem ext mrel
	[ "$dir" = "$rel" ] && dir=""
	if [ "${file##*.}" != "$file" ]; then
		stem="${file%.*}"; ext=".${file##*.}"
	else
		stem="$file"; ext=""
	fi
	local -a level1=() level2=() level3=()
	local r
	if [ -n "$machine" ]; then
		local m; m="$(printf '%s' "$machine" | tr '[:upper:]' '[:lower:]')"
		mrel="${dir:+$dir/}$stem.$m$ext"
		for r in "${roots[@]}"; do
			[ -f "$r/$mrel" ] && level1+=("$r/$mrel")
		done
	fi
	for r in "${roots[@]}"; do
		[ -f "$r/$rel" ] || continue
		if [ "$r" = "$base" ]; then level3+=("$r/$rel"); else level2+=("$r/$rel"); fi
	done
	local -a hits=()
	if [ ${#level1[@]} -gt 0 ]; then hits=("${level1[@]}")
	elif [ ${#level2[@]} -gt 0 ]; then hits=("${level2[@]}")
	elif [ ${#level3[@]} -gt 0 ]; then hits=("${level3[@]}")
	else return 1; fi
	if [ ${#hits[@]} -gt 1 ]; then
		printf 'collision for %s - more than one repo provides it at the same level:\n' "$rel" >&2
		printf '  %s\n' "${hits[@]}" >&2
		return 2
	fi
	printf '%s\n' "${hits[0]}"
}

# collect_collisions <subdir> <glob> <root>...
# For a collection (agent/skills "*/", agent/rules "*.md", ...), print any
# item name that more than one root provides, as "name: path path" lines.
# Returns 1 when there is at least one collision, 0 otherwise. Portable to
# bash 3.2 (macOS): no associative arrays.
collect_collisions() {
	local sub="$1" glob="$2"; shift 2
	local r entry name pairs="" dups found=0
	local nullglob_was; nullglob_was="$(shopt -p nullglob || true)"; shopt -s nullglob
	for r in "$@"; do
		[ -d "$r/$sub" ] || continue
		for entry in "$r/$sub"/$glob; do
			entry="${entry%/}"; name="$(basename "$entry")"
			pairs="$pairs$name $entry"$'\n'
		done
	done
	eval "$nullglob_was"
	dups="$(printf '%s' "$pairs" | awk '{print $1}' | sort | uniq -d)"
	[ -n "$dups" ] || return 0
	while IFS= read -r name; do
		[ -n "$name" ] || continue
		printf '%s:' "$name"
		printf '%s' "$pairs" | awk -v n="$name" '$1==n {printf " %s", $2}'
		printf '\n'
		found=1
	done <<< "$dups"
	[ "$found" -eq 0 ]
}
