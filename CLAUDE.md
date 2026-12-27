# CLAUDE.md

Guidance for AI agents working on this repo. Read this before changing
`install.sh`, `uninstall.sh`, `git/git-setup.sh`, or anything that touches the
user's home directory.

## What this repo is

Gordon's cross-machine dotfiles. The model is: tracked config lives in this
repo, and `install.sh` creates **symlinks** from the expected locations
(`~/.zshrc`, `~/.gitignore_global`, `~/.tmux.conf`, …) back into the repo, so
edits to the repo take effect without re-running the installer. `~/.zshrc`
sources lots of other files directly out of the repo (`zsh/zshrc.d`,
`omz-setup.zsh`, yabai). This repo is also the **base** for optional extension
repos ("overlays") with the same layout; see "Extension repos" below and
`README.md` for the full layout and user-facing setup steps.

## Target machines (must work on all of them)

These dotfiles must work across **every** machine Gordon uses. Any change to
`install.sh`, `uninstall.sh`, `git/git-setup.sh`, or the shell config must keep
working everywhere — not just on the machine you happen to be testing on:

- **macOS laptops** — a work MacBook and a personal MacBook (M1, Apple
  Silicon). Both Apple Silicon and Intel brew paths should be handled.
- **Work devboxes (Linux)** — `DVBX1` .. `DVBX9`, and potentially more
  (Linux).
- **Linux VPS** — DigitalOcean, OVH, and similar.

Design implications to uphold:

- **Cross-platform.** Don't assume macOS. Guard macOS-only steps (Homebrew,
  yabai, karabiner) behind an OS check (`is_macos`) or a config flag, and make
  them no-ops/skips elsewhere. Prefer POSIX-portable shell; don't rely on
  GNU-only or BSD-only flags without a fallback (see `canonicalize_path` in
  `utils/common.sh` for the kind of portability care expected).
- **Sensible defaults, zero-fuss to run.** The common path on a fresh machine
  should "just work" with defaults — no required edits before the first run.
  Anything machine-specific should have a reasonable default and only need
  tweaking when the machine genuinely differs.
- **Tailored per environment via config vars, not forks.** When a decision is
  device-specific, drive it from a **config variable / flag** (e.g.
  `DQNA64_MACHINE`, `ENABLE_YABAI_DQNA64`, `ZSH_THEME_MY`, the per-machine
  `zsh/zshrc.d.<machine>/` dirs and `<stem>.<machine><ext>` single files) rather
  than hardcoding or branching on hostname. Add a new machine by setting vars /
  dropping files (see "Adding machines" below), not by editing script
  internals. Keep the `*.example` files in sync when you introduce a new knob.
- **One script, every machine.** There should be a single `install.sh` /
  `uninstall.sh` / `git-setup.sh` that adapts to its environment — avoid
  per-machine script variants.

## Golden rules (most important)

The whole repo is built around being **safe to run on a machine that already
has config**. Preserve these invariants in any change:

1. **Idempotent.** Every script must be safe to run repeatedly. Re-running
   produces the same end state and never re-does work that's already done
   (check before acting; print "already …, skipping" and move on).
2. **Non-destructive by default.** Never overwrite or delete a user's existing
   file. When something is in the way, move it aside to
   `<file>.backup_dqna64.<YYYYMMDDHHMMSS>` rather than clobbering it. The
   `backup_dqna64` marker is load-bearing: it's matched by `.gitignore` and by
   `uninstall.sh`'s restore logic. Don't invent a different backup naming
   scheme — use `dotfiles_backup_path` in `utils/common.sh` (the single source
   of truth). Link core dotfiles with `symlink_dotfile` from the same file. A
   backup holds user content only: a symlink into this repo, an overlay or
   another clone (`is_dotfiles_link`) is replaced without a backup, and never
   restored. A failed swap must leave
   the original in place.
   **Exception - agent links** (`agent/sync-agent-links.sh`: skills, output
   styles, anything an agent registers from a directory): an item already at
   a target name is *skipped with a warning* - never replaced, and never
   backed up. Those dirs are shared with hand-written items, and a same-named
   skill may have different content, so swapping it would change agent
   behaviour; and agents scan the whole dir, so a `*.backup_dqna64.*` sibling
   gets loaded as a duplicate skill. Core dotfiles keep move-aside because
   running `install.sh` is itself the decision to hand those paths to the repo.
3. **Respect what's already there.** Detect existing files/configs/clones and
   adapt. Distinguish "our symlink", "a real file the user owns", and "a symlink
   pointing elsewhere" — and only ever touch the first.
4. **Never edit user-owned files in place.** `~/.gitconfig` and `~/.ssh/config`
   are NEVER modified by scripts. Instead, render standalone snippets the user
   `[include]`s / `Include`s, and **print** the exact lines for them to add.
   Same spirit for the login shell: prompt / print, don't silently force.
5. **Tell the user everything, concisely.** Scripts should narrate what they do,
   why, and what (if anything) the user must do next — comprehensive but
   scannable. Use the colored `echo_*` helpers (`echo_info`, `echo_warn`,
   `echo_error`, `echo_note`, `echo_success`) rather than bare `echo` for
   anything the user should notice. Prefer actionable messages ("run X to fix")
   over bare errors.
6. **Reversible.** Every action `install.sh` takes must be undoable by
   `uninstall.sh` (or, for out-of-tree deps it deliberately won't remove,
   documented with the exact by-hand removal steps). When you add a new install
   step, add the matching teardown — never leave the machine in a state the
   uninstaller can't return to its pre-install shape.

### `install.sh` specifically

- Must be **idempotent**, **non-destructive**, and respect pre-existing files
  and configs.
- Back up (never overwrite) anything in the way, via `symlink_dotfile`'s
  `backup_dqna64` mechanism.
- Give the user full, useful information about everything it does, while staying
  concise and easy to follow.
- It can install **out-of-tree** dependencies (Homebrew, oh-my-zsh + plugins,
  TPM) — but always guarded by an "already installed?" check first, and failures
  to install optional pieces (e.g. Homebrew) should warn and continue, not abort.

### `uninstall.sh` specifically

- Must be **idempotent**.
- Must **not be destructive** to anything outside this repo. Concretely: it only
  removes symlinks that **resolve back into `$DOTFILES_DIR`** (see
  `path_inside` + `canonicalize_path` in `utils/common.sh`); real files, foreign
  symlinks, and directories are reported and left alone.
- **Bias hard toward asking** before any destructive or surprising action.
  - Core symlink removal + backup restore is prompted (and is what `--yes`
    auto-confirms).
  - Out-of-tree deps (oh-my-zsh, TPM) are shared tools — **never removed**, only
    reported with by-hand removal commands.
  - Removing the cloned `$DOTFILES_DIR` requires an explicit `--remove-repo`;
    `--yes` must never trigger it.
  - All prompts default to **"no"** when non-interactive.
- Always support `--dry-run` (`-n`) for previewing without changes; route real
  filesystem mutations through `do_cmd` so dry-run is honored automatically.
- Agent links — Agent Skills and Claude output styles (opted into via
  `agent/sync-agent-links.sh`) — are torn down by delegating to
  `agent/unsync-agent-links.sh`, where the per-item link-removal logic lives in
  one place, and `uninstall.sh` forwards `--dry-run`. Keep that delegation
  rather than duplicating the link-removal loop.

## Machine logs

A log of software installed or configured outside this repo. Maintaining it is
global agent behaviour, driven by `agent/rules/skills.md` (linked into
`~/.claude/rules/`) and `agent/skills/machine-logs/SKILL.md`, so it applies
in every repo, not just this one.

How it works: `docs/machine-logs.md`. What this repo owns is small:

- `$MACHINE_LOG_FILE` is the log's path, set by hand in `zsh/zsh-config`. Never
  derive or guess it, and don't assume where the log lives - that's the user's
  choice, and nothing here constrains it. Keeping the path valid is the user's
  business too.
- `install.sh` reports that path. It creates nothing, clones nothing, and links
  nothing into `$HOME`.
- `docs/machine-logs.md` maps the moving parts; `README.md` -> "Machine logs"
  says how to set one up. Keep both in step with any change here.

## Agent activity logs

A per-project record of what agent sessions changed, appended by hooks into the
first existing logs directory resolved by `utils/agent-log/log-path.sh`. See
`docs/agent-logs.md` for the hierarchy and moving parts.

Principles - the feature's contract; the invariants below exist to serve them:

- **Works for any new agent session.** Once a machine's settings carry the
  hooks, every session is logged - no per-session or per-project setup.
- **No required directory structure.** Any working directory, in a git repo or
  not, resolves to a logs dir via the fallback hierarchy, created on first write.
- **Fully automatic, in the background.** Runs off hooks during ordinary
  sessions; nothing to invoke, and it never slows or breaks the session.

Invariants to preserve if you touch it:

- **`agent-log.sh` is on the hot path.** Its `tool` event runs on every tool
  call of every turn and blocks the agent. Keep it to one `jq` and one append -
  no git, no model calls, no extra process spawns. Everything expensive belongs
  in `summarise.sh`, which is detached.
- **The hooks are only declared in `claude/settings*.json` (base and overlays), but they fire in
  Cursor too**: Cursor reads `~/.claude/settings.json` as a third-party config
  source and maps the PascalCase event names onto its own. So the agent is
  detected from the payload (`cursor_version`), never assumed from the argument
  the hook command passes. Don't "fix" that by hardcoding the label, and don't
  add a duplicate set of hooks to `~/.cursor/hooks.json` — it would double every
  entry.
- **It must never break a session.** It always exits 0 and always prints `{}`;
  Cursor parses stdout as JSON and a crashed hook is fail-open. Don't add a
  failure path that propagates.
- **Entries are one line, written in one `write()`, under 4 KB.** That's the
  whole concurrency story: many sessions append to one file with no lock,
  because `O_APPEND` makes a single small write atomic and macOS has no
  `flock(1)`. Never introduce a multi-line entry or a read-modify-write.
- **Never widen what's captured.** Only the shape of a tool call is recorded -
  tool name, file path, command truncated to 400 chars - and `summarise.sh`
  redacts credential patterns on top. The file is durable; file contents and
  full arguments must not reach it.
- **The gate is deliberate.** Turns that only read are not logged, at all. If
  you change `mutation-gate.sh`, keep an unrecognised tool counting as
  mutating: a missing entry makes the log untrustworthy, a spurious one is
  merely noise. The same reasoning is why `task` is *not* on the read-only list
  — a subagent's tool calls never reach the parent's hooks, so treating
  delegation as read-only would silently drop the turn entirely.
- **Brevity is the feature.** The value is being skimmable; an entry that
  restates the diff is worse than no entry. Keep the prompt in `summarise.sh`
  demanding one line, keep the `NOTHING` escape hatch, and don't add fields to
  the rendered view that repeat on every line (see the machine-name test in
  `render.sh`).
- **In-repo logs are opt-in, per project**: `<project dir>/.agent_dqna64/logs/`
  (the nearest directory from the session's directory up to the git root that
  holds one) only if the user already created it (a private repo), else
  `$AGENT_LOGS/<slug>`, else `~/.agent_dqna64/logs/<slug>`, slug = git-root
  path with `/` -> `-`. The writer must never create the in-repo directory,
  and `.agent_dqna64/` alone (plans) must not opt a repo in: entries carry the
  hostname, absolute paths and unreviewed model summaries, which must never
  reach a public repo. One file per agent session, named by the agent's own
  session id (resumable), so no two writers share a file. Keep it that way.

## Documentation placement

- `README.md` - how to **use** things: setup, commands, flags, what to do next.
- `docs/<feature>.md` - how a feature **works**: design, moving parts, data
  layout. The base reference for both humans and agents.
- `CLAUDE.md` - **rules and guidelines** for developing the repo. Build on
  `docs/` (link to it) rather than restating how things work.

When you add or change a feature, put each kind of content in its place.

## Extension repos (overlays)

The base must stay usable alone and must not need editing when an overlay is
added. Mechanics live in `utils/overlays.sh` (entry parsing, `dotfiles_roots`,
`dotfiles_machine_id`) and `utils/common.sh` (`resolve_single`,
`collect_collisions`); everything that links or sources config walks the roots
list, base first, then overlays in `zsh-config` order. How it works:
`docs/overlays.md`. Moving an existing
machine onto this layout: `docs/overlay-migration.md` (includes retiring the old work
scripts clone at `$HOME/.local/bin/cnv`). Rules to preserve:

- **`bin/` in any repo is prepended to `PATH`** by `.zshenv` (base first; a
  later overlay's same-named script wins, which `dotdoctor` reports). This
  replaced `WORK_BIN_PATH`; work scripts belong in the work overlay's `bin/`.
- **Collections add, never override**: `zsh/zshrc.d*`, `agent/skills`,
  `agent/rules`, `claude/output-styles`. A duplicate item name across repos is
  an error: `sync-agent-links.sh` links nothing until it is resolved
  (all-or-nothing on purpose, so a half-synced machine cannot hide the clash).
- **Provider-neutral items live in `agent/`, provider-specific ones in that
  provider's directory.** Skills and rules are authored once under
  `agent/skills` and `agent/rules`; `agent/sync-agent-links.sh` links them into
  every provider that has a directory for them (`SKILL_TARGETS`, `RULE_TARGETS`),
  best effort. To support a provider, add its directory to the array, don't fork
  the script. Output styles and `settings*.json` are Claude-only and stay in
  `claude/`. How it works: `agent/README.md`.
- **Single files resolve most-specific-first, ties are errors**:
  the machine variant (`settings.<machine>.json`, `.tmux.<machine>.conf`: id
  before the last extension, appended if none) in any repo, then an overlay's
  `<file>`, then the base's.
  Add a new single-target file by calling `link_single` in `install.sh`, not
  `symlink_dotfile` directly.
- **Reserved paths** (`zsh/.zshrc`, `zsh/.zshenv`, `install.sh`,
  `uninstall.sh`, `utils/`) are only read from the base; an overlay copy is
  ignored with a warning. Overlays extend via `zshrc.d/` and `install.d/`.
  Any other overlay path is ignored silently; `dotdoctor` lists such paths
  (`dotfiles_unread_paths_in`) - extend that case list when the base starts
  reading a new path.
- **`~/.claude/rules/` replaced the global CLAUDE.md** so that no repo's rules
  import another's; keep rule files self-contained and per-topic.
- **git/ssh templates in overlays** are rendered by the base `git-setup.sh`
  (same placeholders, from the base's `git-identity`; leftover placeholders
  abort) and included from the base's rendered files: gitconfig at the end,
  ssh at the top. `~/.gitconfig` / `~/.ssh/config` keep one include line. The
  rendered files are ignored by each overlay's own `.gitignore`, not by
  `.gitignore_global`; `git-setup.sh` checks with `git check-ignore` and warns.
- Overlays are private, not secret: `zsh-config` and `git-identity` stay the
  home of keys and identities. Scaffold a new overlay with `new-overlay.sh`;
  `utils/dotfiles-doctor.sh` (`dotdoctor`) shows how a machine resolves.

## Conventions to follow

- **Repo location is dynamic.** Scripts resolve `$DOTFILES_DIR` from their own
  location (the checkout they run from), allow a `DOTFILES_DIR=…` env override,
  and fall back to `$HOME/dotfiles_dqna64`. `zsh/.zshenv` re-derives it from the
  `~/.zshenv` symlink at shell startup (see `docs/repo-location.md`, including
  the `.zshenv` depth it bakes in). Don't hardcode `$HOME/dotfiles_dqna64`.
- **Shared helpers live in `utils/common.sh`.** The safety-critical primitives
  (`dotfiles_backup_path`, `symlink_dotfile`, `is_dotfiles_link`, `do_cmd`,
  `canonicalize_path`, `path_inside`,
  `restore_latest_backup`, `remove_dir_if_empty`) plus the generic per-item
  symlink sync/teardown primitives (`symlink_item`, `prune_stale_links`,
  `unlink_dir_from`; collection-level globbing and presentation stay in the
  callers) — have one implementation there.
  Scripts that always run from a clone on disk — `uninstall.sh`,
  `git/git-setup.sh`, `agent/sync-agent-links.sh`,
  `agent/unsync-agent-links.sh` — source it (via a `BASH_SOURCE`-relative path)
  instead of redefining them. `install.sh`
  sources it too, but only after the clone step: everything before that must be
  self-contained for the `curl | bash` bootstrap. Callers must define the
  `echo_*` helpers and `shopt -s nullglob` before calling into the lib (see the
  contract comment at the top of `common.sh`).
- **`utils/` also holds standalone helpers.** `check-repo-freshness.sh` warns at
  shell startup when a local clone is behind upstream (local-only check on the
  hot path; throttled background `git fetch`), and exits silently for every
  not-applicable case. Generic — point it at any clone. `agent-log/` is the one
  subdirectory: it's a single feature spanning four scripts, kept together
  rather than spread across `utils/` as unrelated-looking files. It does *not*
  source `common.sh` — it runs inside agent hooks, not from the installer, and
  must not depend on the caller contract (`echo_*`, `nullglob`, `DRY_RUN`).
- **Don't commit per-machine / secret files.** These are gitignored and
  bootstrapped from tracked `*.example` files: `zsh/zsh-config`,
  `git/git-identity`, the rendered `git/dqna64-dotfiles.gitconfig` and
  `ssh/dqna64-dotfiles.conf`, and all `*.backup_dqna64.*`. Never write real
  names/emails/keys into tracked files.
- **`*.example` drift.** Configs created once from an example then never
  auto-updated can fall behind when the example gains variables. There are
  startup/preflight checks (`zsh/.zshrc`, `git/git-setup.sh`,
  `utils/shell-var-names.sh`) that compare variable **names** (never values). If
  you add a variable to an `*.example`, keep these checks working.
- **Rendered-template drift.** `git/git-setup.sh` stamps rendered files with the
  template's git object id (`dqna64-template-oid:`), and `zsh/.zshrc` warns when
  a template changes without re-rendering. Preserve this if you touch templating.
- **The machine log's location is `$MACHINE_LOG_FILE`**, set by hand; nothing
  derives it. See "Machine logs" above.
- **Adding machines** is registration-free by design: drop a `.zsh` file in
  `zsh/zshrc.d/` or `zsh/zshrc.d.<machine>/` (in the base or an overlay) and
  it's auto-sourced; single files get a machine variant (`settings.<machine>.json`). See `README.md`
  → "Adding a new machine". Keep this property; never reintroduce a `case` on
  machine ids in `.zshrc` / `.zshenv`.
- **Shell style.** `install.sh` uses `set -e`; `uninstall.sh` / `git-setup.sh`
  use `set -euo pipefail`. Quote variable expansions, prefer the existing helper
  functions, and keep comments explaining *why* (non-obvious intent), short and
  to the point.
- **Comments describe the code as it is, not how it got there.** A newcomer
  takes the final implementation as given, so no history: no bugs hit along
  the way, alternatives tried or rejected ("not X because..."), "used to",
  "previously", or "the old variable was...". Same for dead commented-out code.
  If a design decision needs defending against a well-meant regression, that
  rationale goes in this file (as a rule) or in `docs/`, not inline.

## After changing the install/uninstall scripts

- Re-read the script end to end and confirm the golden rules still hold
  (especially: still idempotent? still backs up instead of clobbering? still
  only removes symlinks that resolve into the repo?).
- There is **no automated test harness yet** (see the `uninstall.sh` review
  TODO in `README.md`) and manual testing has caused real damage before (an
  inherited `ZSH` env var once pointed `rm -rf` at the real `~/.oh-my-zsh`). If
  you test by running the scripts, do it with an **isolated `HOME`**, `env -i`,
  and `ZSH` unset — never against the live home directory.
- Keep `README.md` in sync when you change user-facing behavior or flags.
