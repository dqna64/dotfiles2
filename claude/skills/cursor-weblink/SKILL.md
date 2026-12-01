---
name: cursor-weblink
description: Generate a cursor:// weblink and `cursor --remote` CLI command that open a repo on this machine remotely in Cursor (via Remote-SSH), for pasting into Slack/etc or running from a laptop. Use when the user asks for a "cursor link", "cursor weblink", or to "open this repo in Cursor from my laptop/elsewhere". Also covers the case where the editor is on this same machine (then it just runs `cursor <path>`).
---

# Cursor Remote-SSH Weblink

Build a `cursor://vscode-remote/ssh-remote+<host>/<path>` link and the matching
`cursor --remote ssh-remote+<host> <path>` command. Running either on another
machine launches Cursor there, connects over Remote-SSH to this machine, and
opens the given folder.

## Steps

0. **Is the editor on this machine?** Then no link or SSH alias is needed: run
   `cursor <absolute-path>` and stop (skip the steps below).
   - Local if the user says so ("I'm on this laptop"), or on macOS with
     `cursor` on `PATH` and `$SSH_CONNECTION` unset (laptops are not normally
     SSH'd into).
   - Remote if the user wants a link to paste or open elsewhere, or
     `$SSH_CONNECTION` is set (a strong hint of a devbox/VPS session).
   - If it is not clear which, ask: "Is Cursor on this machine, or another one?"

1. **Get the repo.** If the user named one, use it; otherwise ask which repo.
   Resolve it to an absolute path:
   - If they gave a path, `realpath` it and confirm the directory exists.
   - If they gave just a name, check `$HOME/<name>` first, then search
     (`find "$HOME" -maxdepth 3 -iname "<name>" -type d`) if that doesn't
     exist. Ask them to disambiguate if more than one match turns up.

2. **Get the SSH host alias.** This is the `Host` alias the *other* machine
   (e.g. the user's laptop) uses in its own `~/.ssh/config` to reach this one
   - not anything this repo's `ssh/dqna64-dotfiles.conf` manages (that file is
   GitHub account aliases only, per the golden rule that `~/.ssh/config` is
   hand-curated and never templated by these dotfiles).

   Read it from `$CURSOR_SSH_HOST_ALIAS` (sourced from `zsh/zsh-config`). If
   it's unset, ask the user for the alias they use to `ssh` into this machine
   from the other end, and suggest they save it for next time:

   ```sh
   export CURSOR_SSH_HOST_ALIAS="coder.dvbx6"   # example
   ```

   in `zsh/zsh-config` (add the same var, left blank, to
   `zsh/zsh-config.example` if it isn't already there - see
   `utils/shell-var-names.sh` drift checks, which key off variable names).

3. **Build and print both the weblink and the CLI command:**

   - **Weblink** (for clicking in a browser, Slack, or notes - the path already
     starts with `/`, so no separator between `<alias>` and `<absolute-path>`):

     ```
     cursor://vscode-remote/ssh-remote+<alias><absolute-path>
     ```

     Example: `cursor://vscode-remote/ssh-remote+dvbx6/home/coder/dotfiles_dqna64`

   - **CLI command** (for running at a terminal on the other machine - the path
     is a separate, space-delimited argument):

     ```sh
     cursor --remote ssh-remote+<alias> <absolute-path>
     ```

     Example: `cursor --remote ssh-remote+dvbx6 /home/coder/dotfiles_dqna64`

4. Remind the user that both require `ssh <alias>` to succeed from the other
   machine, with Cursor + its Remote-SSH support installed there (and `cursor`
   on `PATH` for the CLI command).
