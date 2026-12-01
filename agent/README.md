# Agent config (Claude Code, Cursor, Codex, Gemini)

Provider-neutral items are authored once under `agent/` and linked into every
provider that can read them, by one re-runnable command, from this repo and from
every extension repo (overlay) listed in `zsh/zsh-config`:

```bash
"$DOTFILES_DIR/agent/sync-agent-links.sh"          # -n / --dry-run to preview
```

| In each repo | Linked to | Kind |
|---|---|---|
| `agent/skills/<name>/` | `~/.claude/skills`, `~/.cursor/skills`, `~/.agents/skills` (Codex, Gemini) | collection |
| `agent/rules/*.md` | `~/.claude/rules/` | collection |
| `claude/output-styles/*.md` | `~/.claude/output-styles/` | collection (Claude only) |
| `claude/settings.json`, `claude/settings.<machine>.json` | `~/.claude/settings.json` | single file (Claude only) |

To add a skill, create `agent/skills/<name>/SKILL.md`; to add a rule, drop a topic
file in `agent/rules/`; then run the sync. Anything specific to one provider
stays under that provider's directory (`claude/`).

**Best effort per provider.** A provider gets an item kind only if it has a
directory to link into: `SKILL_TARGETS` and `RULE_TARGETS` at the top of
`sync-agent-links.sh` list them, so supporting another provider is one line.
Today only Claude has a rules directory. Codex (`~/.codex/AGENTS.md`) and Gemini
(`~/.gemini/GEMINI.md`) read a single file, so no rules are linked for them.

**Collections** are additive: every repo's items are linked. The same item name
in two repos is an error and nothing is linked until it is renamed.

**Rules replace a global `CLAUDE.md`.** Claude Code loads every
`~/.claude/rules/*.md` in every session, before project rules, with no approval
prompt. Each file covers one topic (`response-style.md`, `code-and-git.md`,
`skills.md`); an overlay adds files for its own domain and never restates a
base topic, because rule files concatenate and cannot override each other.
`~/.claude/CLAUDE.md` is not used; if one exists (your own file, or an old link
to the deleted `CLAUDE.*.md` files) `sync-agent-links.sh` only says so and
leaves it alone. `unsync-agent-links.sh` removes it on uninstall if it points
into a dotfiles repo.

**Settings** is one file, so one repo wins: `claude/settings.<machine>.json` in
any repo (`<machine>` = `DQNA64_MACHINE` lowercased), else `claude/settings.json`
in an overlay, else `claude/settings.json` here. The base `claude/settings.json`
holds the generic permissions and the agent-log hooks, so a machine with no
`settings.<machine>.json` anywhere works with zero configuration.

**Rules for single-file providers.** Codex reads `~/.codex/AGENTS.md`, Gemini CLI
reads `~/.gemini/GEMINI.md`, and Cursor's global rules are a text box in
Cursor > Settings > Rules. None has a rules directory, so nothing is linked for
them. `render-rules.sh` prints every repo's `agent/rules/*.md` as one document to
stdout, and you choose the destination:

```bash
"$DOTFILES_DIR/agent/render-rules.sh" | pbcopy                 # Cursor: paste into Settings > Rules
"$DOTFILES_DIR/agent/render-rules.sh" > ~/.codex/AGENTS.md     # Codex
"$DOTFILES_DIR/agent/render-rules.sh" > ~/.gemini/GEMINI.md    # Gemini CLI
```

The output is a snapshot, so re-run it after rules change. Nothing detects a stale
copy.

The sync is idempotent, per-item (foreign items in those directories are left
alone), non-destructive (an existing item with the same name is skipped with a
warning, never replaced or backed up: delete or move it out, then re-run), and
prunes links whose repo item was removed or whose repo is no longer listed. Edits and `git pull` need no re-run: the links
point at the repos. To remove the links: `agent/unsync-agent-links.sh`
(also run by `uninstall.sh`).

To add an output style, drop a markdown file in `claude/output-styles/` with
frontmatter (`name`, `description`, `keep-coding-instructions`) and re-run the sync.
A repo that still has `claude/skills` or `claude/rules` gets a warning from the
sync: `git mv` the items to `agent/`; stale links to the old paths are pruned.
Machine-independent, work-specific or private items belong in an overlay repo,
not here (see the root README, "Extension repos").
