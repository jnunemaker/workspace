# workspace

A small CLI for running multiple isolated checkouts of the same app side-by-side — different branches, different databases, different ports — without them stepping on each other.

Inspired by git worktrees: one "root" checkout holds the shared config (`.env`, `.bundle`, `config/master.key`, `storage/`, etc.), and additional workspaces symlink to it and get their own suffixed databases.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/jnunemaker/workspace/main/install.sh | bash
```

Installs to `~/.workspace` and adds `~/.workspace/bin` to your `PATH`.

## Quick start

Initialize each application from its root checkout:

```sh
cd ~/projects/myapp
workspace init
git status --short
git diff
# Repeat for every generated path marked ?? above, for example:
git diff --no-index /dev/null bin/workspace
```

Review the generated shim, minimum-version contract, provider configuration,
and `config/database.yml` changes. `git diff` omits untracked files, so inspect
every `??` path separately with `git diff --no-index /dev/null path/from/status`
(the command exits nonzero when it displays a difference). Add any
project-specific lifecycle hooks the application needs, then stage and commit
only the files you reviewed.

If the application uses a custom hostname, see [Project application URL](#project-application-url)
so `info` and `run` can display the same address.

From a sibling checkout created by a supported manager or `git worktree add`,
use the committed project entrypoint for the normal lifecycle:

```sh
bin/workspace bootstrap
bin/workspace info
bin/workspace run

# When the sibling is no longer needed:
bin/workspace archive
```

Claude Code, Codex, T3 Code, Paseo, Conductor, Superset, and Superconductor use the same
`bin/workspace` entrypoint from their generated project configuration. The root checkout keeps
using the application's ordinary `bin/setup`, `bin/update`, and `bin/dev`
commands.

`bootstrap`, `run`, `archive`, and `info` work from any subdirectory of a project
with `bin/workspace`: they move to that project's root first.

A separate plain `git clone` is another root/default checkout. Sibling
isolation requires an identity supplied by a supported manager or a linked Git
worktree created with `git worktree add`.

## Commands

| Command     | What it does                                                    |
| ----------- | --------------------------------------------------------------- |
| `init`      | Set up a project for workspace support (database.yml and lifecycle configs) |
| `bootstrap` | Set up a workspace — symlink shared files, run app setup, create isolated DBs |
| `run`       | Start the dev server for this workspace                         |
| `archive`   | Tear down a workspace — kill processes, drop DBs                |
| `info`      | Show provider, identity, URL, suffix, and allocated ports       |
| `prune`     | Clean resources for Git worktrees removed by an external tool    |
| `update`    | Pull the latest shared CLI and refresh the installed agent skill |
| `version`   | Print the current version                                       |

## How it works

Run `bin/workspace bootstrap` inside a sibling checkout (e.g. `myapp-feature-x` next to `myapp`) and it will:

1. Resolve one stable database identity from existing markers, a project hook, provider variables, or Git worktree metadata.
2. Link untracked shared files and directories from the root checkout. Tracked files such as `.tool-versions`, and shared directories containing tracked descendants, remain owned by the sibling branch and are never replaced with root symlinks.
3. Load the shared environment and export `WORKSPACE_DB_SUFFIX`.
4. Reserve the Git cleanup port when applicable, then source `bin/workspace-environment-hook` so project-selected PATH and toolchain state apply to every later project command.
5. Run the optional `bin/workspace-database-hook` with the path to the original checkout when Workspace has one, then patch an existing `config/database.yml` for isolation.
6. Run `bin/workspace-setup-hook` when present. If it is absent, fall back to `bin/setup`, `script/setup`, or `script/bootstrap` for compatibility, then patch again in case that fallback generated `database.yml`.
7. Prepare the workspace-specific databases with Rails `db:prepare`. On older Rails applications that do not define that task, safely fall back to `db:create` followed by `db:migrate`.
8. Run the optional seed hook, atomically write `.workspace`, then run the optional bootstrap hook.

The root/default checkout keeps the normal application-development contract:
`bin/setup` for first setup, `bin/update` after pulls, and `bin/dev` to run.
`workspace bootstrap` there sources the environment hook before ordinary setup;
it does not run managed-only hooks, link files, suffix databases, or call
`bin/update`.
Workspace lifecycle commands never invoke `bin/update`.

`workspace init` creates a committed project entrypoint at `bin/workspace` and a
minimum revision contract at `.workspace-version`. Generated Claude Code, Codex,
T3 Code, Paseo, Conductor, Superset, and Superconductor commands use this entrypoint. It first tries
`workspace` on `PATH`, then `${WORKSPACE_HOME:-$HOME/.workspace}/bin/workspace`,
so provider shells do not need to load user dotfiles. A missing install prints
the one-time install command; an older install prints the exact update command.
It never installs or updates Workspace automatically.

Use `bin/workspace info` to see the provider, workspace name, root path,
database suffix, application URL, and reserved 10-port block.

## Updating Workspace

From any initialized application, update the shared Workspace installation
with:

```sh
bin/workspace update
```

This pulls the latest CLI and refreshes the installed Claude Code/Codex skill.
It does not rewrite files in the application repository.

When the application should adopt newer generated integration files, return to
its root checkout and run:

```sh
workspace init
git status --short
git diff
# Repeat for every generated path marked ?? above, for example:
git diff --no-index /dev/null bin/workspace
```

`workspace init` refreshes Workspace-owned project files such as
`bin/workspace`, `.workspace-version`, and recognized provider configuration;
it may also update the database isolation patch. Review the complete diff and
every untracked generated file, then commit only the intended changes. This
refresh is explicit: updating your personal CLI does not require every
application repository to change.

## Stable database identity

Every lifecycle command resolves the workspace name in the same order:

1. A non-empty `.conductor-workspace`, for existing Conductor-family projects.
2. `.workspace`, written by a successful Workspace bootstrap.
3. Executable `bin/workspace-identity-hook`, for a project with another established identity scheme.
4. The name supplied by Superconductor, Superset, or Conductor.
5. The stable Git worktree ID for any linked Git worktree.

The main Git checkout has no worktree ID and remains unsuffixed. Provider names
are sanitized when needed before they become defaults. Superset retains its
historical 45-character identity limit; Superconductor and generic Git
worktrees use 40 characters. Existing identity files and hook output are
validated but never silently rewritten or truncated. This keeps `bootstrap`,
`run`, `info`, `archive`, and ad-hoc Rails commands on the same database after
a provider display-name, directory, or branch rename.

An identity hook prints the established workspace name without the leading
underscore or surrounding spaces. It may print nothing to defer to provider/Git
detection. Workspace
exports `WORKSPACE_PROVIDER`, `WORKSPACE_ROOT_PATH`, and the detected
`WORKSPACE_NAME` while invoking it. Once either marker exists, the hook is not
called. A non-empty `.conductor-workspace` remains authoritative for the
worktree until the project removes it.

## Claude Code worktrees

Claude Code, including worktree sessions in the Claude desktop app, has no
native setup or cleanup script setting, so `workspace init` merges two hooks
into `.claude/settings.json`. Both call the original checkout's shim as
`"$CLAUDE_PROJECT_DIR"/bin/workspace claude-hook <event>`, because Claude Code
runs hooks from the original checkout and passes the session's worktree only
as `cwd` in the hook JSON. `claude-hook` moves into that worktree and acts only
on linked Git worktrees.

- **SessionStart** (`startup|resume|fork`) runs `workspace bootstrap --once`, which
  sets up a new worktree a single time and exits quietly in the original
  checkout, in already-bootstrapped worktrees, and under Conductor-family
  managers. It also remembers the branch the session started on. Bootstrap
  output goes to stderr so it does not enter Claude's context.
- **SessionEnd** (`other`) archives the worktree in the background when a
  session that started on its branch ends detached. The desktop app archives
  a session by detaching the worktree's HEAD, and it never deletes the
  worktree directory, so a released branch is what separates archive from
  quitting the app or a stopped session. If session start is still setting
  up, the archive waits for it to finish. Worktrees mid-rebase or mid-bisect
  and Conductor-family workspaces are left alone. Archive output is logged to
  `workspace-claude.log` in the worktree's Git directory; a failed archive is
  attempted again the next time the session is archived.
- **Unarchive** reattaches the branch and resumes the session. The
  SessionStart hook waits for any archive still running, then runs a full
  bootstrap again to recreate the databases.

A session that starts or resumes detached — in a Codex worktree, or after an
unarchive that could not reattach its branch — is never archived
automatically, because quitting and archiving look identical for it.
Leaving its databases behind is safer than dropping them; run
`bin/workspace archive` in that worktree when you are done with it. Archive
unregisters the worktree, so if you resume it later the SessionStart hook sets
it up again.

In T3 Code, once the project's **Bootstrap workspace** script is imported,
T3 sets up new worktrees before the agent starts, so the SessionStart hook
finds them set up and returns at once. Until then the hook bootstraps under T3
too, but because T3 fails an agent that takes too long to start, it waits only
30 seconds: a longer bootstrap keeps running in the background, logged to
`workspace-claude-bootstrap.log.<pid>` in the worktree's Git directory, and Claude
is told how to wait for it. That wait command fails if setup failed, so Claude
reports it instead of working in a half-set-up worktree. See [T3 Code worktrees](#t3-code-worktrees).

Both hooks resolve the worktree root from the session's directory, so they
work when the session has moved into a subdirectory. Merging the hooks needs
Ruby; without it `workspace init` skips `.claude/settings.json` with a warning.

If you deliberately detach HEAD during a Claude session that started on its
branch and the session then ends, it is treated as archived; resuming the
session bootstraps it again with empty databases.

Existing `.claude/settings.json` files are merged: other settings and hooks are
kept, and each Workspace hook is added only when no hook already runs that
command. An unparseable or linked settings file is left unchanged. Commit the
generated file so new worktrees include it.

## T3 Code worktrees

T3 Code reads `t3.json` from the repository root. `workspace init` creates it,
or merges into an existing one, with:

- A **Bootstrap workspace** script that runs `bin/workspace bootstrap` when T3
  creates a worktree (`runOnWorktreeCreate`). It sets `async: false`, so T3
  holds the agent until bootstrap finishes.
- **Run**, **Workspace info**, and **Archive workspace** scripts that use
  `bin/workspace`.

Existing keys and scripts are kept, exact legacy `workspace <command>` script
commands move to the shim, and each Workspace script is added only when no
script already runs that command. T3 runs only the first
`runOnWorktreeCreate` script, so when the project already runs a different
one, init adds bootstrap as a plain script and warns instead of displacing it;
have that script run `bin/workspace bootstrap`. An unparseable or linked
`t3.json`, or one that would exceed T3's 50-script limit, is left unchanged.
Merging needs Ruby; without it `workspace init` skips `t3.json` with a
warning. Commit the file.

T3 does not run `t3.json` scripts on its own: it offers them for import into
the project's T3 settings. Once per project, open **Actions** in a thread's
toolbar and, under **From t3.json**, import **Bootstrap workspace** (and the
other scripts if you want them as actions).

T3 gives an agent only a short time to start, and a full bootstrap can
outlast it. With bootstrap imported as T3's setup script and `async: false`,
T3 finishes setup before the agent starts, so the Claude hook's
`bootstrap --once` finds the worktree set up and returns at once.
`workspace init` keeps that script at `async: false`: with `async` on, the
agent's hook could start a second bootstrap alongside T3's. Without the
import, the Claude hook still bootstraps but moves a slow bootstrap to the
background so the agent can start.

T3 has no teardown script. Run **Archive workspace** before deleting a thread's
worktree, or let the shared Git registry clean up after T3 removes it: the
next `workspace bootstrap` or `workspace run` reconciles removed worktrees,
and `workspace prune` does it on demand.

## Paseo worktrees

Paseo reads `paseo.json` from the repository root of the base branch a new
worktree is created from, so commit it before creating worktrees. `workspace
init` creates it, or merges into an existing one, with:

- `worktree.setup` running `bin/workspace bootstrap` once Paseo creates a
  worktree.
- `worktree.teardown` running `bin/workspace archive` when the worktree's last
  workspace is archived, before Paseo removes the directory, with
  `teardownTimeoutMs` raised to 15 minutes. Paseo's one-minute default is
  shorter than archive's wait for another lifecycle command to finish. If
  teardown fails or times out, Paseo still archives the workspace but leaves
  the worktree on disk.
- **run** and **workspace-info** scripts that use `bin/workspace`. Run is a
  plain script rather than a Paseo service: Workspace assigns its own block of
  ten ports, which Paseo's single `PASEO_PORT` cannot describe, so Paseo's
  service proxy is not used. `bin/workspace info` shows the app URL.

Paseo worktrees are linked Git worktrees, so they use the [stable Git
identity](#stable-database-identity) and the shared registry. Existing keys
are kept, exact legacy `workspace <command>` commands move to the shim, and
scripts are added only when none already runs that command; a taken name gets
a `workspace-` prefix. A setup or teardown the project already has is kept and
reported instead of replaced: add the Workspace command to it, since both
accept an array of commands that run in order. An unparseable or linked
`paseo.json` is left unchanged. Merging needs Ruby; without it `workspace init`
skips `paseo.json` with a warning.

A Claude Code agent in a Paseo worktree also runs the SessionStart hook. Both
bootstraps take the shared registry lock, so whichever runs second waits, and
the hook's `bootstrap --once` returns at once when the worktree is already set
up.

## Codex worktrees

When those files do not already exist, `workspace init` creates
`.codex/environments/environment.toml` with:

- A setup script that runs `bin/workspace bootstrap` whenever Codex creates a worktree.
- A native cleanup script that runs the disposable worktree's `bin/workspace archive` before Codex removes it. It prefers `CODEX_WORKTREE_PATH` when available; current Codex cleanup runs inside the worktree without exporting that setup-only variable, so Workspace verifies the current checkout is a linked Git worktree before using it.
- **Run** and **Workspace info** actions that use `bin/workspace`.
- An **Archive workspace** action for explicit manual teardown.

Native cleanup is the normal Codex teardown path, so archive failures remain
visible instead of being reported as successful cleanup. In existing Codex
files, recognized Workspace commands are upgraded to use the shim, a missing
native cleanup is added, and a missing **Workspace info** action is added.
Exact older Workspace cleanup defaults are upgraded; custom cleanup commands
and linked configuration files are left unchanged. Checking for existing
native cleanup needs Ruby; without a working Ruby, `workspace init` neither
adds nor upgrades native cleanup, and warns instead.

`workspace init` also keeps a project-local `SessionEnd` hook in
`.codex/hooks.json` as recovery for older Codex versions, interrupted cleanup,
forced worktree deletion, and app shutdown. SessionEnd does not distinguish an
archived chat from an ordinary app close or idle session, so it never archives
the current checkout directly. It schedules `workspace prune --deferred`,
which waits for Git to confirm that Codex removed the worktree before killing
its ports and dropping its databases.

After committing the generated `.codex` files, select the local environment in
Codex when starting a worktree chat. Review and trust the project hook when
Codex prompts; untrusted command hooks are skipped.

`CODEX_SOURCE_TREE_PATH` and `CODEX_WORKTREE_PATH` locate Codex checkouts when
Codex provides them; they never construct `WORKSPACE_NAME` or
`WORKSPACE_DB_SUFFIX`. Cleanup may instead use its verified linked-worktree
working directory. In either case, the same provider-neutral identity resolver used by every other
lifecycle command reads stable markers, hooks, provider variables, and Git
metadata. Superconductor, Superset, and Conductor variables always take
precedence over Git detection.

Cleanup registrations live under the repository's shared Git directory at
`.git/workspace/registry/`, so they survive deletion of the disposable
worktree. The registry, deferred SessionEnd prune, and reconciliation on the
next `workspace bootstrap` or `workspace run` are recovery mechanisms when
native cleanup could not complete.

Worktree names that match in their first 40 characters, or differ only in
non-ASCII characters, sanitize to the same workspace name and would share its
databases and ports. While the first such worktree still exists, `bootstrap`,
`run`, and `archive` in another one refuse and name it; rename the new
worktree or archive the first.

## Project application URL

To give `info` and `run` the same project hostname with the resolved application
port, set this in the project's shell-compatible `.env`:

```sh
WORKSPACE_APP_URL_TEMPLATE='https://app.example.localhost:{port}'
```

Workspace replaces each literal `{port}` with the application port. It does not
execute the pattern; other text is unchanged. A complete `WORKSPACE_APP_URL`
takes precedence. Because `.env` is shared across sibling workspaces, use a complete
URL there only when every sibling should display that same fixed address; do not
put one workspace's allocated port in it.
Existing run-hook overrides remain supported, but affect only `run`. Move URL-only settings
out of that hook when adopting the shared template: `info` never runs startup
hooks. A conflicting hook assignment can make the two commands display different
addresses. Without a template, Caddy projects show the first named HTTPS site host
in the Caddyfile that the `caddy:` Procfile.dev process loads (`--config`, or
`./Caddyfile` by default), falling back to a listed `localhost` or IP address,
then `localhost`; other projects show `http://localhost:{port}`.

The URL is display configuration, not a server or certificate setting. Nothing
is saved or checked for reachability. Before a Git worktree reserves its ports,
`info` can show a proposed port that `run` later changes to avoid a conflict.
A run hook that changes the application port can also change the address shown by
`run`; `info` cannot see that hook override.

## Hooks

Place any of these in your project's `bin/` directory to customize the workspace lifecycle. All hooks except `bin/workspace-environment-hook` must be executable (`chmod +x`). The environment hook is sourced whenever it is a regular file and only needs to be readable.

| Hook | When it runs | How |
| ---- | ------------ | --- |
| `bin/workspace-identity-hook` | Before lifecycle work when neither identity marker exists; print an established workspace name without the `_` prefix | Executed; empty output defers to provider/Git defaults |
| `bin/workspace-environment-hook` | After identity, dotenv, and suffix resolution but before project-owned or runtime-dependent bootstrap, run, and archive work; also before ordinary setup in the root checkout | Sourced into the lifecycle shell; exported PATH and variables persist |
| `bin/workspace-database-hook` | When present, before project setup, with `WORKSPACE_DB_SUFFIX` and a resolved `WORKSPACE_ROOT_PATH` when available; use the root path to copy database configuration when needed | Executed from the workspace checkout, not the original checkout |
| `bin/workspace-setup-hook` | After shared files and `WORKSPACE_DB_SUFFIX` are available, before Workspace prepares development/test databases; replaces ordinary setup fallback for managed siblings | Executed |
| `bin/workspace-seed` | After workspace databases are prepared (during bootstrap) | Executed |
| `bin/workspace-bootstrap-hook` | After DB preparation, seeding, and `.workspace` file written | Executed |
| `bin/workspace-run-hook` | Before foreman starts, after dotenv, ports, and `WORKSPACE_DB_SUFFIX` are exported | Sourced when executable (can set server environment variables; legacy URL overrides affect only `run`) |
| `bin/workspace-archive-hook` | Before ports are swept and DBs dropped | Executed with `WORKSPACE_DB_SUFFIX` set |

Use `bin/workspace-setup-hook` for dependency installation or other setup that
belongs only to managed sibling workspaces. Keep `bin/setup`, `bin/update`, and
`bin/dev` focused on ordinary root-checkout development. If database
configuration must exist before the setup hook itself runs, materialize it in
`bin/workspace-database-hook`. Existing projects without the dedicated setup
hook retain the legacy setup fallback.

`WORKSPACE_ROOT_PATH` is the path to the original checkout. A database hook can
use it to copy a file such as `config/database.yml`, even though the hook runs
from the workspace checkout. When the resolved path names an existing
directory, Workspace guarantees that the database hook receives it unchanged.

All hooks are optional. `workspace init` deliberately does not scaffold empty
hooks; add and commit only the hooks the project actually needs.

Use `bin/workspace-environment-hook` when the project runtime is not already on
the non-interactive shell's PATH. It is the project-owned integration point for
mise, asdf, rbenv, Nix, direnv, or another toolchain manager; Workspace does not
install, detect, or require any of them. Because the file is sourced by
`/bin/sh`, keep it POSIX-shell compatible and use `export` for values that must
reach setup scripts, Rails, Foreman, or cleanup hooks. A nonzero result stops
the lifecycle before those commands run.

Examples:

```sh
# bin/workspace-environment-hook — activate the project's chosen toolchain
# Use the manager's normal POSIX-shell activation here. For example:
export PATH="$HOME/.local/share/mise/shims:$HOME/.rbenv/shims:$PATH"

# bin/workspace-seed — load fixtures into the workspace database
#!/bin/sh
RAILS_ENV=development bin/rails db:fixtures:load

# bin/workspace-run-hook — set an app-specific env var
#!/bin/sh
export DISABLE_SSL=true

# bin/workspace-archive-hook — clean up external resources
#!/bin/sh
bin/rails runner "Tenant.find_by(suffix: ENV['WORKSPACE_DB_SUFFIX'])&.destroy"
```

## Claude Code and Codex skill

If you have [Claude Code](https://claude.com/claude-code) or Codex installed, the installer also symlinks the workspace skill into the existing `~/.claude/skills/workspace/` and `${CODEX_HOME:-~/.codex}/skills/workspace/` directories. The skill teaches both agents when to run `init` vs `bootstrap`, what the lifecycle hooks do, and the common workflows. It updates automatically whenever you run `workspace update`.

To skip either install, set `WORKSPACE_SKIP_CLAUDE_SKILL=1` or `WORKSPACE_SKIP_CODEX_SKILL=1` before running the installer.

## Environment

- `WORKSPACE_HOME` — install location (default `~/.workspace`)
- `WORKSPACE_PORT` — optional provider-neutral base-port override
- `WORKSPACE_DB_SUFFIX` — exported during bootstrap/run as `_<workspace-name>`, used by the database.yml patch
- `WORKSPACE_ROOT_PATH` — resolved path to the original checkout; guaranteed to be available to the database hook when it names an existing directory
- `WORKSPACE_SKIP_CLAUDE_SKILL` — set to `1` to skip the Claude Code skill install
- `WORKSPACE_SKIP_CODEX_SKILL` — set to `1` to skip the Codex skill install
- `WORKSPACE_APP_URL_TEMPLATE` — optional shared display address with a literal `{port}` placeholder; see [Project application URL](#project-application-url)
- `WORKSPACE_APP_URL` — complete display address, overriding the template; a legacy run-hook assignment affects only `run`
- `WORKSPACE_SKIP_PRUNE` — set to `1` to skip the automatic removed-worktree cleanup that `bootstrap`, `run`, and the Codex `SessionEnd` hook start (useful when many worktrees are created and removed at once); read from the environment, not `.env`; an explicit `workspace prune` still runs
- `WORKSPACE_REGISTRY_LOCK_ATTEMPTS` — how many 0.1-second retries `run`, `bootstrap`, and `archive` make for the shared Git worktree lock before failing (default `6000`, about ten minutes; `0` waits forever)

`workspace run` loads the linked `.env` as defaults before sourcing the run hook. Values already exported by the workspace manager, and values exported by the hook, take precedence. Keep `.env` shell-compatible because the CLI sources it with `/bin/sh`.
Workspace honors `SUPERCONDUCTOR_PORT`, `SUPERSET_PORT`, and `CONDUCTOR_PORT`
when supplied; otherwise named worktrees receive a deterministic 10-port block.

## Tests

```sh
sh test/run_tests.sh
```
