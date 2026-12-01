#!/usr/bin/env bash
#
# Print every dotfiles repo's agent/rules/*.md as one document, for providers that
# read a single rules file or a settings text box instead of a rules directory.
# Output goes to stdout only, so you choose the destination and nothing is
# overwritten. The result is a snapshot: re-run it after rules change.
#
# Usage: render-rules.sh | pbcopy                 # Cursor: paste into Settings > Rules
#        render-rules.sh > ~/.codex/AGENTS.md     # Codex
#        render-rules.sh > ~/.gemini/GEMINI.md    # Gemini CLI

set -euo pipefail
DOTFILES_DIR="${DOTFILES_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)}"
. "$DOTFILES_DIR/utils/overlays.sh"

shopt -s nullglob
while IFS= read -r root; do
	for f in "$root"/agent/rules/*.md; do
		printf '<!-- %s -->\n' "${f#"$HOME/"}"
		cat "$f"
		printf '\n'
	done
done < <(dotfiles_roots 2>/dev/null)
