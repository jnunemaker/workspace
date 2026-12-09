#!/bin/sh
# Tests for lib/init.sh — workspace init command.

cd "$(dirname "$0")"
. ./test_helper.sh

run_init() {
  sh "$WORKSPACE_HOME/lib/init.sh" >/dev/null 2>&1
}

codex_cleanup_command() {
  ruby -rjson -e '
    text = File.read(ARGV.fetch(0))
    cleanup = text.split(/^\[cleanup\][ \t]*$/, 2).fetch(1)
    cleanup = cleanup.split(/^\[/, 2).first
    literal = cleanup[/^[ \t]*script[ \t]*=[ \t]*("(?:\\.|[^"])*")[ \t]*$/, 1]
    abort "missing Codex cleanup script" unless literal
    puts JSON.parse(literal)
  ' "$1"
}

# Help must return before init inspects or changes project files.
init_help_expected="$TEST_TMP/init-help.expected"
cat > "$init_help_expected" <<'EOF'
Usage: workspace init

Adds Workspace support to the current project.
Run this from the original checkout. It may update config/database.yml,
bin/workspace, .workspace-version, provider configuration, and .gitignore.
Review and commit the generated changes.
EOF

init_help_first_output=""
for help_case in long short; do
  case "$help_case" in
    long) help_flag="--help" ;;
    short) help_flag="-h" ;;
  esac

  app_dir=$(create_fake_app "init-help-$help_case")
  cd "$app_dir"
  cat > config/database.yml <<'YAML'
development:
  database: help_development
YAML
  printf 'tmp/\n' > .gitignore
  cp config/database.yml "$TEST_TMP/init-help-$help_case.database.yml"
  cp .gitignore "$TEST_TMP/init-help-$help_case.gitignore"

  help_output="$TEST_TMP/init-help-$help_case.out"
  help_error="$TEST_TMP/init-help-$help_case.err"
  "$WORKSPACE_HOME/bin/workspace" init "$help_flag" >"$help_output" 2>"$help_error"
  help_status=$?

  assert_equal "init $help_flag exits successfully" "0" "$help_status"
  assert_true "init $help_flag prints exact help" cmp -s "$init_help_expected" "$help_output"
  assert_true "init $help_flag writes nothing to stderr" [ ! -s "$help_error" ]
  assert_false "init $help_flag has no ANSI styling" grep -q "$(printf '\033')" "$help_output"
  assert_false "init $help_flag prints no initialization output" grep -Eq 'Initializing workspace support|Project is now workspace-ready' "$help_output"
  assert_false "init $help_flag creates no project entrypoint" [ -e bin/workspace ]
  assert_false "init $help_flag creates no version contract" [ -e .workspace-version ]
  assert_false "init $help_flag creates no Conductor config" [ -e .conductor ]
  assert_false "init $help_flag creates no Superconductor config" [ -e .superconductor ]
  assert_false "init $help_flag creates no Superset config" [ -e .superset ]
  assert_false "init $help_flag creates no Codex config" [ -e .codex ]
  assert_false "init $help_flag creates no Paseo config" [ -e paseo.json ]
  assert_false "init $help_flag creates no workspace marker" [ -e .workspace ]
  assert_true "init $help_flag preserves database.yml" cmp -s "$TEST_TMP/init-help-$help_case.database.yml" config/database.yml
  assert_true "init $help_flag preserves .gitignore" cmp -s "$TEST_TMP/init-help-$help_case.gitignore" .gitignore
  assert_false "init $help_flag adds no workspace ignore entry" grep -qxF '.workspace' .gitignore

  if [ -z "$init_help_first_output" ]; then
    init_help_first_output="$help_output"
  else
    assert_true "init help flags print identical output" cmp -s "$init_help_first_output" "$help_output"
  fi
done

# ── init: creates .conductor/settings.toml ──────────────────────

app_dir=$(create_fake_app "init-conductor")
cd "$app_dir"
run_init

assert_true ".conductor/settings.toml created" [ -f .conductor/settings.toml ]
assert_true "settings.toml has schema" grep -q 'settings.repo.schema.json' .conductor/settings.toml
assert_true "settings.toml has scripts table" grep -q '\[scripts\]' .conductor/settings.toml
assert_true "settings.toml has shim setup script" grep -q 'setup = "bin/workspace bootstrap"' .conductor/settings.toml
assert_true "settings.toml has shim run script" grep -q 'run = "bin/workspace run"' .conductor/settings.toml
assert_true "settings.toml has shim archive script" grep -q 'archive = "bin/workspace archive"' .conductor/settings.toml

app_dir=$(create_fake_app "init-rubyopt-output")
cd "$app_dir"
printf '%s\n' '{"scripts":{"setup":"echo ready"}}' > conductor.json
assert_true "init works with the Ruby verbose version flag" env RUBYOPT=-v "$WORKSPACE_HOME/bin/workspace" init >/dev/null 2>&1
assert_true "migrated Conductor config starts with TOML" grep -q '^"\$schema" = ' .conductor/settings.toml
assert_false "Ruby version output stays out of migrated Conductor config" grep -q '^ruby ' .conductor/settings.toml
assert_true "Claude config remains parseable with RUBYOPT" ruby -rjson -e 'JSON.parse(File.read(".claude/settings.json"))' 2>/dev/null
assert_true "T3 config remains parseable with RUBYOPT" ruby -rjson -e 'JSON.parse(File.read("t3.json"))' 2>/dev/null
assert_true "Paseo config remains parseable with RUBYOPT" ruby -rjson -e 'JSON.parse(File.read("paseo.json"))' 2>/dev/null

cd "$TEST_TMP/init-conductor"

# ── init: creates .superconductor/config.json ───────────────────

assert_true ".superconductor/config.json created" [ -f .superconductor/config.json ]
assert_true "superconductor config has shim setup script" grep -q 'bin/workspace bootstrap' .superconductor/config.json
assert_true "superconductor config has shim run script" grep -q 'bin/workspace run' .superconductor/config.json

# ── init: creates .superset/config.json ─────────────────────────

assert_true ".superset/config.json created" [ -f .superset/config.json ]
assert_true "superset config has shim setup script" grep -q 'bin/workspace bootstrap' .superset/config.json
assert_true "superset config has shim teardown script" grep -q 'bin/workspace archive' .superset/config.json

# ── Codex local environment and lifecycle hook ────────────────────────

assert_true "codex environment created" [ -f .codex/environments/environment.toml ]
assert_true "codex environment runs shim bootstrap" grep -q 'script = "bin/workspace bootstrap"' .codex/environments/environment.toml
assert_true "codex environment has native cleanup" grep -q '^\[cleanup\]$' .codex/environments/environment.toml
assert_true "codex environment has shim run action" grep -q 'command = "bin/workspace run"' .codex/environments/environment.toml
assert_true "codex environment has shim info action" grep -q 'command = "bin/workspace info"' .codex/environments/environment.toml
assert_true "codex environment has shim archive action" grep -q 'command = "bin/workspace archive"' .codex/environments/environment.toml
assert_true "codex hooks created" [ -f .codex/hooks.json ]
assert_true "codex recovery hook schedules shim prune" grep -q 'bin/workspace prune --deferred' .codex/hooks.json
assert_true "codex hooks contain valid JSON" ruby -rjson -e 'JSON.parse(File.read(".codex/hooks.json"))'
assert_true "codex recovery hook respects SessionEnd timeout limit" ruby -rjson -e 'hooks = JSON.parse(File.read(".codex/hooks.json")).fetch("hooks").fetch("SessionEnd"); exit(hooks.flat_map { |group| group.fetch("hooks") }.all? { |hook| hook.fetch("timeout") == 3 })'

# ── Claude Code session hooks ─────────────────────────────────────

assert_true "claude settings created" [ -f .claude/settings.json ]
assert_true "claude settings contain valid JSON" ruby -rjson -e 'JSON.parse(File.read(".claude/settings.json"))'
assert_true "claude SessionStart runs project shim hook" ruby -rjson -e 'groups = JSON.parse(File.read(".claude/settings.json")).fetch("hooks").fetch("SessionStart"); exit(groups.any? { |group| group["matcher"] == "startup|resume|fork" && group.fetch("hooks").any? { |hook| hook["command"] == %q{"$CLAUDE_PROJECT_DIR"/bin/workspace claude-hook session-start} } })'
assert_true "claude SessionEnd runs project shim hook within budget" ruby -rjson -e 'groups = JSON.parse(File.read(".claude/settings.json")).fetch("hooks").fetch("SessionEnd"); exit(groups.any? { |group| group["matcher"] == "other" && group.fetch("hooks").any? { |hook| hook["command"] == %q{"$CLAUDE_PROJECT_DIR"/bin/workspace claude-hook session-end} && hook["timeout"] <= 60 } })'
claude_settings_before=$(cat .claude/settings.json)
run_init
assert_equal "claude settings unchanged on re-init" "$claude_settings_before" "$(cat .claude/settings.json)"

# ── T3 Code project scripts ───────────────────────────────────────

assert_true "t3.json created" [ -f t3.json ]
assert_true "t3.json declares its schema" ruby -rjson -e 'exit(JSON.parse(File.read("t3.json"))["$schema"] == "https://t3.codes/schema/t3.json")'
assert_true "t3.json bootstraps new worktrees before the agent starts" ruby -rjson -e 'exit(JSON.parse(File.read("t3.json")).fetch("scripts").any? { |script| script["command"] == "bin/workspace bootstrap" && script["runOnWorktreeCreate"] == true && script["async"] == false })'
assert_true "t3.json has shim run, info, and archive scripts" ruby -rjson -e 'commands = JSON.parse(File.read("t3.json")).fetch("scripts").map { |script| script["command"] }; exit(["bin/workspace run", "bin/workspace info", "bin/workspace archive"].all? { |command| commands.include?(command) })'
t3_project_before=$(cat t3.json)
run_init
assert_equal "t3.json unchanged on re-init" "$t3_project_before" "$(cat t3.json)"

# ── Paseo project config ──────────────────────────────────────────

assert_true "paseo.json created" [ -f paseo.json ]
assert_true "paseo.json bootstraps new worktrees" ruby -rjson -e 'exit(JSON.parse(File.read("paseo.json")).dig("worktree", "setup") == "bin/workspace bootstrap")'
assert_true "paseo.json archives on teardown" ruby -rjson -e 'exit(JSON.parse(File.read("paseo.json")).dig("worktree", "teardown") == "bin/workspace archive")'
assert_true "paseo.json teardown outlasts the registry lock wait" ruby -rjson -e 'exit(JSON.parse(File.read("paseo.json")).dig("worktree", "teardownTimeoutMs") == 900_000)'
assert_true "paseo.json has plain run and info scripts" ruby -rjson -e 'scripts = JSON.parse(File.read("paseo.json")).fetch("scripts"); exit(scripts == { "run" => { "command" => "bin/workspace run" }, "workspace-info" => { "command" => "bin/workspace info" } })'
paseo_project_before=$(cat paseo.json)
run_init
assert_equal "paseo.json unchanged on re-init" "$paseo_project_before" "$(cat paseo.json)"

cleanup_command=$(codex_cleanup_command .codex/environments/environment.toml)
assert_true "native cleanup quotes the resolved worktree path" sh -c 'case "$1" in *"cd \"\$workspace_cleanup_path\""*) exit 0;; *) exit 1;; esac' sh "$cleanup_command"
assert_false "native cleanup does not derive identity from the worktree path" sh -c 'case "$1" in *WORKSPACE_NAME*|*WORKSPACE_DB_SUFFIX*) exit 0;; *) exit 1;; esac' sh "$cleanup_command"
assert_false "native cleanup does not use the source tree path" sh -c 'case "$1" in *CODEX_SOURCE_TREE_PATH*) exit 0;; *) exit 1;; esac' sh "$cleanup_command"

cleanup_worktree="$TEST_TMP/codex cleanup worktree"
mkdir -p "$cleanup_worktree/bin"
cat > "$cleanup_worktree/bin/workspace" <<'EOF'
#!/bin/sh
printf '%s\n' "$(pwd -P)" > "$WORKSPACE_TEST_CLEANUP_CWD"
printf '%s\n' "$*" > "$WORKSPACE_TEST_CLEANUP_ARGS"
exit "${WORKSPACE_TEST_CLEANUP_STATUS:-0}"
EOF
chmod +x "$cleanup_worktree/bin/workspace"
cleanup_cwd_log="$TEST_TMP/codex-cleanup-cwd.log"
cleanup_args_log="$TEST_TMP/codex-cleanup-args.log"
CODEX_WORKTREE_PATH="$cleanup_worktree" \
  WORKSPACE_TEST_CLEANUP_CWD="$cleanup_cwd_log" \
  WORKSPACE_TEST_CLEANUP_ARGS="$cleanup_args_log" \
  sh -c "$cleanup_command"
assert_equal "native cleanup runs inside the quoted Codex worktree" "$(cd "$cleanup_worktree" && pwd -P)" "$(cat "$cleanup_cwd_log")"
assert_equal "native cleanup invokes archive through the worktree shim" "archive" "$(cat "$cleanup_args_log")"

cleanup_output="$TEST_TMP/codex-cleanup-missing.out"
assert_false "native cleanup rejects a missing path outside a Git worktree" env -u CODEX_WORKTREE_PATH sh -c "$cleanup_command" >"$cleanup_output" 2>&1
assert_true "missing path error explains the required cleanup context" grep -q 'CODEX_WORKTREE_PATH is not set.*not a Git worktree' "$cleanup_output"
cleanup_output="$TEST_TMP/codex-cleanup-invalid.out"
assert_false "native cleanup rejects an invalid worktree path" env CODEX_WORKTREE_PATH="$TEST_TMP/not-a-worktree" sh -c "$cleanup_command" >"$cleanup_output" 2>&1
assert_true "invalid worktree path error includes the path" grep -q 'worktree path is not a directory' "$cleanup_output"
invalid_cleanup_worktree="$TEST_TMP/codex-worktree-without-shim"
mkdir -p "$invalid_cleanup_worktree"
cleanup_output="$TEST_TMP/codex-cleanup-missing-shim.out"
assert_false "native cleanup rejects a checkout without its Workspace shim" env CODEX_WORKTREE_PATH="$invalid_cleanup_worktree" sh -c "$cleanup_command" >"$cleanup_output" 2>&1
assert_true "missing Workspace shim error is actionable" grep -q 'bin/workspace is missing or not executable' "$cleanup_output"

CODEX_WORKTREE_PATH="$cleanup_worktree" \
  WORKSPACE_TEST_CLEANUP_CWD="$cleanup_cwd_log" \
  WORKSPACE_TEST_CLEANUP_ARGS="$cleanup_args_log" \
  WORKSPACE_TEST_CLEANUP_STATUS=23 \
  sh -c "$cleanup_command" >/dev/null 2>&1
cleanup_status=$?
assert_equal "native cleanup propagates archive failure" "23" "$cleanup_status"

# Exercise the generated cleanup command through the real archive resolver in
# a linked Git worktree. Codex's directory name locates the checkout; stable
# markers continue to define the database suffix.
identity_root=$(create_fake_app "native-cleanup-identity-root")
cd "$identity_root"
cat > config/database.yml <<'YAML'
development:
  database: native_cleanup_development
test:
  database: native_cleanup_test
YAML
git init -q
git config user.email workspace@example.com
git config user.name Workspace
git add .
git commit -qm "initial fixture"
run_init
git add .
git commit -qm "workspace fixture"
cleanup_command=$(codex_cleanup_command .codex/environments/environment.toml)

identity_worktree="$TEST_TMP/codex-directory-basename"
git worktree add -q -b native-cleanup-identity "$identity_worktree"
cat > "$identity_worktree/bin/workspace" <<'EOF'
#!/bin/sh
[ "${1:-}" = "archive" ] || exit 64
exec sh "$WORKSPACE_HOME/lib/archive.sh"
EOF
cat > "$identity_worktree/bin/rails" <<'EOF'
#!/bin/sh
[ "$1" = runner ] && { echo workspace-suffix-checked; exit 0; }
printf '%s:%s:%s\n' "$RAILS_ENV" "$WORKSPACE_DB_SUFFIX" "$*" >> "$WORKSPACE_TEST_NATIVE_CLEANUP_LOG"
EOF
chmod +x "$identity_worktree/bin/workspace" "$identity_worktree/bin/rails"
identity_fake_bin="$TEST_TMP/native-cleanup-bin"
mkdir -p "$identity_fake_bin"
cat > "$identity_fake_bin/lsof" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$identity_fake_bin/lsof"
identity_cleanup_log="$TEST_TMP/native-cleanup-identity.log"

printf '%s' "stable-conductor-identity" > "$identity_worktree/.conductor-workspace"
PATH="$identity_fake_bin:$PATH" \
  WORKSPACE_HOME="$WORKSPACE_HOME" \
  WORKSPACE_TEST_NATIVE_CLEANUP_LOG="$identity_cleanup_log" \
  env -u CODEX_WORKTREE_PATH sh -c "cd \"\$1\" && $cleanup_command" sh "$identity_worktree" >/dev/null 2>&1
assert_true "native cleanup uses the stable Conductor database identity" grep -q '^development:_stable-conductor-identity:db:drop$' "$identity_cleanup_log"
assert_false "native cleanup does not use the Codex directory basename" grep -q '_codex-directory-basename' "$identity_cleanup_log"
assert_true "native cleanup without CODEX_WORKTREE_PATH ran from the linked worktree" grep -q '^test:_stable-conductor-identity:db:drop$' "$identity_cleanup_log"

rm "$identity_worktree/.conductor-workspace"
printf '%s' "stable-workspace-identity" > "$identity_worktree/.workspace"
: > "$identity_cleanup_log"
PATH="$identity_fake_bin:$PATH" \
  WORKSPACE_HOME="$WORKSPACE_HOME" \
  WORKSPACE_TEST_NATIVE_CLEANUP_LOG="$identity_cleanup_log" \
  CODEX_WORKTREE_PATH="$identity_worktree" \
  sh -c "$cleanup_command" >/dev/null 2>&1
assert_true "native cleanup uses the stable Workspace database identity" grep -q '^development:_stable-workspace-identity:db:drop$' "$identity_cleanup_log"

# ── init: creates the entrypoint and no optional hook scaffolds ──

assert_true "bin/workspace created" [ -f bin/workspace ]
assert_true "bin/workspace is executable" [ -x bin/workspace ]
assert_true "minimum version contract created" [ -s .workspace-version ]
assert_false "optional seed hook is not scaffolded" [ -e bin/workspace-seed ]
assert_false "optional setup hook is not scaffolded" [ -e bin/workspace-setup-hook ]
assert_false "optional environment hook is not scaffolded" [ -e bin/workspace-environment-hook ]

future_revision=ffffffffffffffffffffffffffffffffffffffff
printf '%s\n' "$future_revision" > .workspace-version
version_output="$TEST_TMP/init-version-downgrade.out"
assert_true "global init preserves an unrecognized newer version contract" sh "$WORKSPACE_HOME/lib/init.sh" >"$version_output" 2>&1
assert_equal "newer minimum revision is not downgraded" "$future_revision" "$(cat .workspace-version)"
assert_true "preserved newer revision is explained" grep -q 'newer than this install.*leaving it unchanged' "$version_output"

# ── init: doesn't overwrite existing bin/workspace-seed ─────────

app_dir=$(create_fake_app "init-seed-exists")
cd "$app_dir"
cat > bin/workspace-seed <<'EOF'
#!/bin/sh
bin/rails db:fixtures:load
EOF
chmod +x bin/workspace-seed

run_init
assert_true "bin/workspace-seed not overwritten" grep -q 'db:fixtures:load' bin/workspace-seed
assert_false "no scaffold comments added" grep -q 'plan:seed' bin/workspace-seed

# ── init: migrates a legacy conductor.json ──────────────────────

app_dir=$(create_fake_app "init-migrate-conductor")
cd "$app_dir"
cat > conductor.json <<'EOF'
{
  "scripts": {
    "setup": "bin/legacy-setup",
    "run": "bin/legacy-run",
    "archive": "bin/legacy-archive"
  }
}
EOF

run_init

assert_false "legacy conductor.json removed" [ -f conductor.json ]
assert_true "settings.toml created from migration" [ -f .conductor/settings.toml ]
assert_true "migration keeps schema" grep -q 'settings.repo.schema.json' .conductor/settings.toml
assert_true "migration has scripts table" grep -q '\[scripts\]' .conductor/settings.toml
assert_true "migrated setup script" grep -q 'setup = "bin/legacy-setup"' .conductor/settings.toml
assert_true "migrated run script" grep -q 'run = "bin/legacy-run"' .conductor/settings.toml
assert_true "migrated archive script" grep -q 'archive = "bin/legacy-archive"' .conductor/settings.toml

# Legacy Conductor defaults should follow the same project-local entrypoint
# migration as existing provider configs, while custom values remain untouched.
app_dir=$(create_fake_app "init-migrate-conductor-workspace-defaults")
cd "$app_dir"
cat > conductor.json <<'EOF'
{
  "scripts": {
    "setup": "workspace bootstrap",
    "run": "bin/custom-run",
    "archive": "workspace archive"
  }
}
EOF

run_init

assert_true "legacy Conductor setup default uses shim" grep -q 'setup = "bin/workspace bootstrap"' .conductor/settings.toml
assert_true "legacy Conductor custom run remains unchanged" grep -q 'run = "bin/custom-run"' .conductor/settings.toml
assert_true "legacy Conductor archive default uses shim" grep -q 'archive = "bin/workspace archive"' .conductor/settings.toml

# ── init: migrating a scriptless conductor.json falls back to defaults ──

app_dir=$(create_fake_app "init-migrate-empty")
cd "$app_dir"
cat > conductor.json <<'EOF'
{}
EOF

run_init

assert_false "scriptless conductor.json removed" [ -f conductor.json ]
assert_true "fallback settings.toml created" [ -f .conductor/settings.toml ]
assert_true "fallback uses shim setup script" grep -q 'setup = "bin/workspace bootstrap"' .conductor/settings.toml
assert_true "fallback uses shim run script" grep -q 'run = "bin/workspace run"' .conductor/settings.toml
assert_true "fallback uses shim archive script" grep -q 'archive = "bin/workspace archive"' .conductor/settings.toml

# ── init: maps legacy settings to their new schema names ────────
# The repo schema is additionalProperties:false, so legacy field names must be
# translated (not passed through verbatim) or Conductor rejects them.

app_dir=$(create_fake_app "init-migrate-settings")
cd "$app_dir"
cat > conductor.json <<'EOF'
{
  "runScriptMode": "nonconcurrent",
  "enterpriseDataPrivacy": true,
  "scripts": {
    "setup": "bin/legacy-setup"
  }
}
EOF

run_init

assert_false "conductor.json removed after settings migration" [ -f conductor.json ]
assert_true "runScriptMode mapped to scripts.run_mode" grep -q 'run_mode = "nonconcurrent"' .conductor/settings.toml
assert_true "enterpriseDataPrivacy mapped to enterprise_data_privacy" grep -q 'enterprise_data_privacy = true' .conductor/settings.toml
assert_true "scripts still migrated alongside settings" grep -q 'setup = "bin/legacy-setup"' .conductor/settings.toml
assert_false "legacy camelCase key not written verbatim" grep -q 'runScriptMode' .conductor/settings.toml
assert_false "legacy privacy key not written verbatim" grep -q 'enterpriseDataPrivacy' .conductor/settings.toml
assert_true "top-level scalar precedes the [scripts] table (valid TOML)" awk '/^\[/ && !t { t = NR } /^enterprise_data_privacy/ { s = NR } END { exit !(s && t && s < t) }' .conductor/settings.toml

# ── init: refuses to migrate an unknown legacy field ────────────
# A field outside the documented legacy set could map to anything (or nothing);
# leave conductor.json alone rather than guess or drop it.

app_dir=$(create_fake_app "init-migrate-unknown-field")
cd "$app_dir"
cat > conductor.json <<'EOF'
{ "scripts": { "setup": "x" }, "somethingNew": 1 }
EOF

run_init

assert_true "conductor.json with unknown field kept" [ -f conductor.json ]
assert_false "no settings.toml written for unknown field" [ -f .conductor/settings.toml ]

# ── init: migration preserves escaped quotes in script values ────

app_dir=$(create_fake_app "init-migrate-escapes")
cd "$app_dir"
cat > conductor.json <<'EOF'
{
  "scripts": {
    "setup": "bin/rails runner \"puts :ok\""
  }
}
EOF

run_init

assert_false "conductor.json removed after escaped-quote migration" [ -f conductor.json ]
assert_true "escaped quotes preserved verbatim" grep -qF 'setup = "bin/rails runner \"puts :ok\""' .conductor/settings.toml

# ── init: leaves an unconvertible conductor.json in place ────────

app_dir=$(create_fake_app "init-migrate-unsupported")
cd "$app_dir"
cat > conductor.json <<'EOF'
{ "scripts": { "setup": { "too": "deep" } } }
EOF

run_init

assert_true "unconvertible conductor.json kept" [ -f conductor.json ]
assert_false "no settings.toml written on failed migration" [ -f .conductor/settings.toml ]

# ── init: idempotent — doesn't overwrite existing configs ───────

app_dir=$(create_fake_app "init-idempotent")
cd "$app_dir"

mkdir -p .conductor
cat > .conductor/settings.toml <<'EOF'
[scripts]
setup = "bin/custom-setup"
EOF

mkdir -p .superconductor
mkdir -p .codex/environments
cat > .superconductor/config.json <<'EOF'
{
  "setup": ["bin/custom-setup"]
}
EOF
mkdir -p .superset
cat > .superset/config.json <<'EOF'
{
  "setup": ["bin/custom-setup"]
}
EOF
cat > .codex/environments/environment.toml <<'EOF'
version = 1
name = "custom-codex"

[setup]
script = "bin/custom-setup"

[cleanup]
script = "bin/custom-cleanup"
EOF
mkdir -p .codex
cat > .codex/hooks.json <<'EOF'
{"hooks":{"SessionEnd":[]}}
EOF

run_init

assert_true "settings.toml not overwritten" grep -q 'custom-setup' .conductor/settings.toml
assert_true "superconductor config not overwritten" grep -q 'custom-setup' .superconductor/config.json
assert_true "superset config not overwritten" grep -q 'custom-setup' .superset/config.json
assert_true "codex environment not overwritten" grep -q 'custom-codex' .codex/environments/environment.toml
assert_false "codex environment default not appended" grep -q 'workspace bootstrap' .codex/environments/environment.toml
assert_true "custom Codex cleanup is preserved" grep -q 'script = "bin/custom-cleanup"' .codex/environments/environment.toml
assert_false "codex hooks not overwritten" grep -q 'workspace prune' .codex/hooks.json

# Existing Claude settings are merged rather than replaced.
app_dir=$(create_fake_app "init-merge-claude-settings")
cd "$app_dir"
mkdir -p .claude
cat > .claude/settings.json <<'EOF'
{"permissions":{"allow":["Bash(ls)"]},"hooks":{"SessionEnd":[{"hooks":[{"type":"command","command":"echo bye"}]}]}}
EOF
run_init
assert_true "claude settings keep existing keys" ruby -rjson -e 'exit(JSON.parse(File.read(".claude/settings.json")).dig("permissions", "allow") == ["Bash(ls)"])'
assert_true "claude settings keep existing hooks" grep -q 'echo bye' .claude/settings.json
assert_true "claude settings gain session-start hook" grep -q 'claude-hook session-start' .claude/settings.json
assert_true "claude settings gain session-end hook" grep -q 'claude-hook session-end' .claude/settings.json

app_dir=$(create_fake_app "init-invalid-claude-settings")
cd "$app_dir"
mkdir -p .claude
printf '{not json' > .claude/settings.json
assert_true "init tolerates unparseable claude settings" run_init
assert_equal "unparseable claude settings left unchanged" "{not json" "$(cat .claude/settings.json)"

# Existing T3 Code project files are merged rather than replaced.
app_dir=$(create_fake_app "init-merge-t3-project")
cd "$app_dir"
cat > t3.json <<'EOF'
{"defaultThreadEnvMode":"worktree","scripts":[{"name":"Test","command":"bin/rails test","icon":"test"},{"name":"Dev","command":"workspace run"}]}
EOF
run_init
assert_true "t3.json keeps existing keys" ruby -rjson -e 'exit(JSON.parse(File.read("t3.json"))["defaultThreadEnvMode"] == "worktree")'
assert_true "t3.json keeps existing scripts" ruby -rjson -e 'exit(JSON.parse(File.read("t3.json")).fetch("scripts").first == { "name" => "Test", "command" => "bin/rails test", "icon" => "test" })'
assert_true "t3.json upgrades a legacy Workspace command in place" ruby -rjson -e 'scripts = JSON.parse(File.read("t3.json")).fetch("scripts"); exit(scripts.count { |script| script["command"] == "bin/workspace run" } == 1 && scripts.any? { |script| script["name"] == "Dev" && script["command"] == "bin/workspace run" })'
assert_true "t3.json gains the bootstrap script" grep -q '"bin/workspace bootstrap"' t3.json

# An existing bootstrap script gains worktree-creation flags, and only script
# commands are upgraded, never names or other fields.
app_dir=$(create_fake_app "init-upgrade-t3-bootstrap")
cd "$app_dir"
cat > t3.json <<'EOF'
{"scripts":[{"name":"workspace run","command":"workspace bootstrap"},{"name":"Fast","command":"workspace run","previewUrl":"workspace run"}]}
EOF
run_init
assert_true "t3.json existing bootstrap runs on worktree creation before the agent" ruby -rjson -e 'scripts = JSON.parse(File.read("t3.json")).fetch("scripts").select { |script| script["command"] == "bin/workspace bootstrap" }; exit(scripts.size == 1 && scripts.first["runOnWorktreeCreate"] == true && scripts.first["async"] == false)'
assert_true "t3.json upgrades commands but not names or other fields" ruby -rjson -e 'scripts = JSON.parse(File.read("t3.json")).fetch("scripts"); exit(scripts[0]["name"] == "workspace run" && scripts[1]["previewUrl"] == "workspace run")'

app_dir=$(create_fake_app "init-upgrade-t3-async-bootstrap")
cd "$app_dir"
printf '{"scripts":[{"name":"Setup","command":"bin/workspace bootstrap","runOnWorktreeCreate":true,"async":true}]}\n' > t3.json
run_init
assert_true "t3.json makes an asynchronous bootstrap setup hold the agent" ruby -rjson -e 'script = JSON.parse(File.read("t3.json")).fetch("scripts").first; exit(script["runOnWorktreeCreate"] == true && script["async"] == false)'

# T3 runs only the first worktree setup script; init never displaces one the
# project already runs and says so instead.
app_dir=$(create_fake_app "init-t3-other-setup")
cd "$app_dir"
printf '{"scripts":[{"name":"Setup","command":"bin/setup","runOnWorktreeCreate":true}]}\n' > t3.json
t3_other_setup_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_true "t3.json keeps the project's setup script first" ruby -rjson -e 'setup = JSON.parse(File.read("t3.json")).fetch("scripts").find { |script| script["runOnWorktreeCreate"] }; exit(setup["command"] == "bin/setup")'
assert_true "t3.json adds bootstrap as a plain script beside another setup script" ruby -rjson -e 'script = JSON.parse(File.read("t3.json")).fetch("scripts").find { |script| script["command"] == "bin/workspace bootstrap" }; exit(script && !script.key?("runOnWorktreeCreate"))'
assert_true "init warns when another script is T3's setup" sh -c 'case "$1" in *"already runs \"Setup\""*) exit 0;; *) exit 1;; esac' sh "$t3_other_setup_output"
assert_true "init shows the import hint after writing T3 scripts" sh -c 'case "$1" in *"import Bootstrap workspace"*) exit 0;; *) exit 1;; esac' sh "$t3_other_setup_output"

app_dir=$(create_fake_app "init-t3-unwritable-other-setup")
cd "$app_dir"
printf '{"scripts":[{"name":"Setup","command":"bin/setup","runOnWorktreeCreate":true}]}\n' > t3.json
t3_failing_mv="$TEST_TMP/t3-failing-mv"
mkdir -p "$t3_failing_mv"
cat > "$t3_failing_mv/mv" <<'SCRIPT'
#!/bin/sh
for argument do :; done
[ "$argument" != t3.json ] || exit 1
exec /bin/mv "$@"
SCRIPT
chmod +x "$t3_failing_mv/mv"
t3_unwritable_output=$(PATH="$t3_failing_mv:$PATH" sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_true "init reports a t3.json it could not write" sh -c 'case "$1" in *"Couldn'"'"'t update t3.json"*) exit 0;; *) exit 1;; esac' sh "$t3_unwritable_output"
assert_false "init gives no setup advice for a t3.json it could not write" sh -c 'case "$1" in *"already runs"*) exit 0;; *) exit 1;; esac' sh "$t3_unwritable_output"
assert_false "init gives no import hint for a t3.json it could not write" sh -c 'case "$1" in *"import Bootstrap workspace"*) exit 0;; *) exit 1;; esac' sh "$t3_unwritable_output"

app_dir=$(create_fake_app "init-t3-unnamed-other-setup")
cd "$app_dir"
printf '{"scripts":[{"command":"bin/setup","runOnWorktreeCreate":true},{"name":"Odd","command":["npm","test"]}]}\n' > t3.json
t3_unnamed_setup_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_true "init names an unnamed setup script by its command" sh -c 'case "$1" in *"already runs \"bin/setup\""*) exit 0;; *) exit 1;; esac' sh "$t3_unnamed_setup_output"
assert_true "t3.json merges past a non-string command" grep -q '"bin/workspace run"' t3.json

app_dir=$(create_fake_app "init-t3-script-limit")
cd "$app_dir"
ruby -rjson -e 'puts JSON.generate("scripts" => (1..48).map { |n| { "name" => "s#{n}", "command" => "echo #{n}" } })' > t3.json
t3_limit_before=$(cat t3.json)
t3_limit_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_true "init explains T3's script limit" sh -c 'case "$1" in *"50-script limit"*) exit 0;; *) exit 1;; esac' sh "$t3_limit_output"
assert_equal "t3.json over T3's script limit is left unchanged" "$t3_limit_before" "$(cat t3.json)"
assert_false "init does not suggest importing a T3 file over the script limit" sh -c 'case "$1" in *"import Bootstrap workspace"*) exit 0;; *) exit 1;; esac' sh "$t3_limit_output"

app_dir=$(create_fake_app "init-invalid-t3-project")
cd "$app_dir"
printf '{not json "workspace run"' > t3.json
invalid_t3_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_equal "init tolerates unparseable t3.json" "0" "$?"
assert_equal "unparseable t3.json left unchanged" '{not json "workspace run"' "$(cat t3.json)"
assert_false "init does not suggest importing malformed JSON" sh -c 'case "$1" in *"import Bootstrap workspace"*) exit 0;; *) exit 1;; esac' sh "$invalid_t3_output"

app_dir=$(create_fake_app "init-linked-t3-project")
cd "$app_dir"
t3_linked_project='{"scripts":[{"name":"Setup","command":"bin/setup","runOnWorktreeCreate":true}]}'
printf '%s\n' "$t3_linked_project" > "$TEST_TMP/linked-t3.json"
ln -s "$TEST_TMP/linked-t3.json" t3.json
t3_linked_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_equal "linked t3.json left unchanged" "$t3_linked_project" "$(cat "$TEST_TMP/linked-t3.json")"
assert_true "init reports the linked t3.json" sh -c 'case "$1" in *"t3.json is linked"*) exit 0;; *) exit 1;; esac' sh "$t3_linked_output"
assert_false "init gives no setup advice for a linked t3.json" sh -c 'case "$1" in *"already runs"*) exit 0;; *) exit 1;; esac' sh "$t3_linked_output"
assert_false "init gives no import hint for a linked t3.json" sh -c 'case "$1" in *"import Bootstrap workspace"*) exit 0;; *) exit 1;; esac' sh "$t3_linked_output"

# Existing Paseo project files are merged rather than replaced.
app_dir=$(create_fake_app "init-merge-paseo-project")
cd "$app_dir"
cat > paseo.json <<'EOF'
{"metadataGeneration":{"title":{"instructions":"Short"}},"worktree":{"setup":["workspace bootstrap","npm run build"],"terminals":[{"name":"Shell"}]},"scripts":{"run":{"command":"npm start","type":"service"},"test":{"command":"bin/rails test"}}}
EOF
paseo_merge_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_true "paseo.json keeps existing keys" ruby -rjson -e 'project = JSON.parse(File.read("paseo.json")); exit(project.dig("metadataGeneration", "title", "instructions") == "Short" && project.dig("worktree", "terminals") == [{ "name" => "Shell" }])'
assert_true "paseo.json upgrades a legacy setup command in place" ruby -rjson -e 'exit(JSON.parse(File.read("paseo.json")).dig("worktree", "setup") == ["bin/workspace bootstrap", "npm run build"])'
assert_true "paseo.json gains teardown" ruby -rjson -e 'exit(JSON.parse(File.read("paseo.json")).dig("worktree", "teardown") == "bin/workspace archive")'
assert_true "paseo.json keeps the project's run script" ruby -rjson -e 'exit(JSON.parse(File.read("paseo.json")).dig("scripts", "run") == { "command" => "npm start", "type" => "service" })'
assert_true "paseo.json adds Workspace run under another name" ruby -rjson -e 'exit(JSON.parse(File.read("paseo.json")).dig("scripts", "workspace-run", "command") == "bin/workspace run")'
assert_false "init gives no advice when Paseo setup already bootstraps" sh -c 'case "$1" in *"own worktree"*) exit 0;; *) exit 1;; esac' sh "$paseo_merge_output"
assert_true "init reminds to commit paseo.json" sh -c 'case "$1" in *"Commit paseo.json"*) exit 0;; *) exit 1;; esac' sh "$paseo_merge_output"

# Paseo's own setup and teardown stay; init says what to add.
app_dir=$(create_fake_app "init-paseo-other-lifecycle")
cd "$app_dir"
printf '%s\n' '{"worktree":{"setup":"npm install\nbin/rails db:prepare","teardown":["bin/cleanup"]}}' > paseo.json
paseo_other_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_true "paseo.json keeps the project's setup" ruby -rjson -e 'exit(JSON.parse(File.read("paseo.json")).dig("worktree", "setup") == "npm install\nbin/rails db:prepare")'
assert_true "paseo.json keeps the project's teardown" ruby -rjson -e 'worktree = JSON.parse(File.read("paseo.json")).fetch("worktree"); exit(worktree["teardown"] == ["bin/cleanup"] && !worktree.key?("teardownTimeoutMs"))'
assert_true "init warns about Paseo's own setup" sh -c 'case "$1" in *"own worktree setup; add bin/workspace bootstrap"*) exit 0;; *) exit 1;; esac' sh "$paseo_other_output"
assert_true "init warns about Paseo's own teardown" sh -c 'case "$1" in *"own worktree teardown; add bin/workspace archive"*) exit 0;; *) exit 1;; esac' sh "$paseo_other_output"

# A setup line that already bootstraps counts, even in a multiline string.
app_dir=$(create_fake_app "init-paseo-multiline-setup")
cd "$app_dir"
printf '%s\n' '{"worktree":{"setup":"npm install\nworkspace bootstrap\n"}}' > paseo.json
paseo_multiline_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_true "paseo.json upgrades a legacy line in a multiline setup" ruby -rjson -e 'exit(JSON.parse(File.read("paseo.json")).dig("worktree", "setup") == "npm install\nbin/workspace bootstrap\n")'
assert_false "init gives no advice for a multiline setup that bootstraps" sh -c 'case "$1" in *"own worktree setup"*) exit 0;; *) exit 1;; esac' sh "$paseo_multiline_output"

app_dir=$(create_fake_app "init-invalid-paseo-project")
cd "$app_dir"
printf '{"scripts":[]}\n' > paseo.json
invalid_paseo_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_equal "init tolerates a paseo.json with array scripts" "0" "$?"
assert_equal "paseo.json with array scripts left unchanged" '{"scripts":[]}' "$(cat paseo.json)"
assert_true "init reports the paseo.json it could not update" sh -c 'case "$1" in *"Couldn'"'"'t update paseo.json"*) exit 0;; *) exit 1;; esac' sh "$invalid_paseo_output"
assert_false "init gives no commit reminder for an unchanged paseo.json" sh -c 'case "$1" in *"Commit paseo.json"*) exit 0;; *) exit 1;; esac' sh "$invalid_paseo_output"

app_dir=$(create_fake_app "init-linked-paseo-project")
cd "$app_dir"
paseo_linked_project='{"worktree":{"setup":"bin/setup"}}'
printf '%s\n' "$paseo_linked_project" > "$TEST_TMP/linked-paseo.json"
ln -s "$TEST_TMP/linked-paseo.json" paseo.json
paseo_linked_output=$(sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_equal "linked paseo.json left unchanged" "$paseo_linked_project" "$(cat "$TEST_TMP/linked-paseo.json")"
assert_true "init reports the linked paseo.json" sh -c 'case "$1" in *"paseo.json is linked"*) exit 0;; *) exit 1;; esac' sh "$paseo_linked_output"
assert_false "init gives no setup advice for a linked paseo.json" sh -c 'case "$1" in *"own worktree setup"*) exit 0;; *) exit 1;; esac' sh "$paseo_linked_output"

# Claude Code hooks need Ruby to merge JSON; without it init still succeeds.
app_dir=$(create_fake_app "init-without-ruby")
cd "$app_dir"
no_ruby_bin="$TEST_TMP/no-ruby-bin"
mkdir -p "$no_ruby_bin"
for tool_dir in /usr/bin /bin; do
  for tool in "$tool_dir"/*; do
    tool_name=$(basename "$tool")
    [ "$tool_name" != "ruby" ] && [ ! -e "$no_ruby_bin/$tool_name" ] || continue
    ln -s "$tool" "$no_ruby_bin/$tool_name"
  done
done
assert_true "init succeeds without ruby" env PATH="$no_ruby_bin" sh "$WORKSPACE_HOME/lib/init.sh" >/dev/null 2>&1
assert_false "init without ruby skips claude settings" [ -e .claude/settings.json ]
assert_false "init without ruby skips t3.json" [ -e t3.json ]
assert_false "init without ruby skips paseo.json" [ -e paseo.json ]
assert_true "init without ruby still creates the shim" [ -x bin/workspace ]
printf '%s\n' '{"scripts":[]}' > t3.json
no_ruby_t3_output=$(env PATH="$no_ruby_bin" sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
assert_equal "init still succeeds without Ruby for an existing t3.json" "0" "$?"
assert_false "init gives no import hint for a T3 file skipped without Ruby" sh -c 'case "$1" in *"import Bootstrap workspace"*) exit 0;; *) exit 1;; esac' sh "$no_ruby_t3_output"

# Without a working Ruby, init cannot tell whether an existing Codex
# environment already has cleanup, so it leaves cleanup alone instead of adding
# a second table. A version-manager shim can be on PATH and still fail, with
# any exit status, so this one exits with an unusual one.
broken_ruby_bin="$TEST_TMP/broken-ruby-bin"
mkdir -p "$broken_ruby_bin"
printf '#!/bin/sh\necho "ruby: version not installed" >&2\nexit 10\n' > "$broken_ruby_bin/ruby"
chmod +x "$broken_ruby_bin/ruby"
for ruby_case in missing broken; do
  case "$ruby_case" in
    missing) ruby_case_path="$no_ruby_bin" ;;
    broken) ruby_case_path="$broken_ruby_bin:$no_ruby_bin" ;;
  esac
  app_dir=$(create_fake_app "init-$ruby_case-ruby-existing-codex-cleanup")
  cd "$app_dir"
  mkdir -p .codex/environments
  cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = "bin/workspace bootstrap"

[cleanup]
script = "bin/custom-cleanup"
EOF
  ruby_case_output=$(env PATH="$ruby_case_path" sh "$WORKSPACE_HOME/lib/init.sh" 2>&1)
  ruby_case_status=$?
  assert_equal "init with $ruby_case ruby succeeds with existing Codex cleanup" "0" "$ruby_case_status"
  assert_equal "init with $ruby_case ruby keeps a single Codex cleanup table" "1" "$(grep -c '^\[cleanup\]$' .codex/environments/environment.toml)"
  assert_true "init with $ruby_case ruby keeps the existing Codex cleanup script" grep -qx 'script = "bin/custom-cleanup"' .codex/environments/environment.toml
  assert_true "init with $ruby_case ruby warns that Codex cleanup was not checked" sh -c 'case "$1" in *"Couldn'"'"'t check Codex cleanup"*) exit 0;; *) exit 1;; esac' sh "$ruby_case_output"
done

# Codex itself writes the autogenerated header. It is not evidence that
# Workspace owns an otherwise custom environment lifecycle.
app_dir=$(create_fake_app "init-preserve-autogenerated-custom-codex")
cd "$app_dir"
mkdir -p .codex/environments
cat > .codex/environments/environment.toml <<'EOF'
# THIS IS AUTOGENERATED. DO NOT EDIT MANUALLY
version = 1
name = "custom-codex"

[setup]
script = "bin/custom-setup"
EOF

run_init

assert_false "generic Codex autogenerated header does not imply Workspace ownership" grep -q '^\[cleanup\]$' .codex/environments/environment.toml

# ── init: upgrades only known Workspace commands in existing configs ──

app_dir=$(create_fake_app "init-upgrade-entrypoints")
cd "$app_dir"
mkdir -p .conductor .superconductor .superset .codex/environments
cat > .conductor/settings.toml <<'EOF'
[scripts]
setup = "workspace bootstrap"
run = "bin/custom-run"
archive = "workspace archive"
# Preserve example: "workspace bootstrap --custom"
EOF
cat > .superconductor/config.json <<'EOF'
{"setup":["workspace bootstrap"],"run":["workspace run"]}
EOF
cat > .superset/config.json <<'EOF'
{"setup":["workspace bootstrap"],"teardown":["workspace archive"]}
EOF
cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = "workspace bootstrap"
EOF
cat > .codex/hooks.json <<'EOF'
{"command":"workspace prune --deferred"}
EOF

run_init
codex_environment_checksum=$(cksum .codex/environments/environment.toml)
run_init

assert_true "existing Conductor setup upgraded once" grep -q 'setup = "bin/workspace bootstrap"' .conductor/settings.toml
assert_true "custom Conductor command preserved" grep -q 'run = "bin/custom-run"' .conductor/settings.toml
assert_true "extended Workspace command is treated as custom" grep -q '"workspace bootstrap --custom"' .conductor/settings.toml
assert_false "entrypoint upgrade is idempotent" grep -q 'bin/bin/workspace' .conductor/settings.toml
assert_true "existing Superconductor config upgraded" grep -q 'bin/workspace run' .superconductor/config.json
assert_true "existing Superset config upgraded" grep -q 'bin/workspace archive' .superset/config.json
assert_true "existing Codex environment upgraded" grep -q 'bin/workspace bootstrap' .codex/environments/environment.toml
assert_true "existing Codex environment gains native cleanup" grep -q '^\[cleanup\]$' .codex/environments/environment.toml
assert_equal "existing Codex environment upgrade is idempotent" "$codex_environment_checksum" "$(cksum .codex/environments/environment.toml)"
assert_true "existing Codex environment gains info action" grep -q 'command = "bin/workspace info"' .codex/environments/environment.toml
assert_true "existing Codex hook upgraded" grep -q 'bin/workspace prune --deferred' .codex/hooks.json

# TOML permits literal strings. Upgrade exact single-quoted Workspace commands
# and recognize an existing single-quoted info action without appending another.
app_dir=$(create_fake_app "init-upgrade-single-quoted-toml")
cd "$app_dir"
mkdir -p .conductor .codex/environments
cat > .conductor/settings.toml <<'EOF'
[scripts]
setup = 'workspace bootstrap'
run = 'workspace run'
archive = 'bin/custom-archive'
EOF
cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = 'workspace bootstrap'

[cleanup]
script = 'workspace archive'

[[actions]]
name = 'Workspace info'
command = 'workspace info'
EOF

run_init

assert_true "single-quoted Conductor setup upgraded" grep -q "setup = 'bin/workspace bootstrap'" .conductor/settings.toml
assert_true "single-quoted Conductor run upgraded" grep -q "run = 'bin/workspace run'" .conductor/settings.toml
assert_true "single-quoted custom command preserved" grep -q "archive = 'bin/custom-archive'" .conductor/settings.toml
assert_true "single-quoted Codex setup upgraded" grep -q "script = 'bin/workspace bootstrap'" .codex/environments/environment.toml
assert_true "single-quoted Codex info upgraded" grep -q "command = 'bin/workspace info'" .codex/environments/environment.toml
cleanup_command=$(codex_cleanup_command .codex/environments/environment.toml)
assert_true "single-quoted Workspace cleanup upgraded" sh -c 'case "$1" in *"cd \"\$workspace_cleanup_path\""*) exit 0;; *) exit 1;; esac' sh "$cleanup_command"
info_count=$(grep -c 'bin/workspace info' .codex/environments/environment.toml)
assert_equal "single-quoted Codex info action is not duplicated" "1" "$info_count"

# A Workspace-managed environment may already have a cleanup entry from an
# earlier integration. Upgrade only the exact Workspace archive default.
app_dir=$(create_fake_app "init-upgrade-codex-cleanup")
cd "$app_dir"
mkdir -p .codex/environments
cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = "bin/workspace bootstrap"

[cleanup]
script = "workspace archive"
EOF

run_init

cleanup_command=$(codex_cleanup_command .codex/environments/environment.toml)
assert_true "legacy Workspace cleanup enters the Codex worktree" sh -c 'case "$1" in *"cd \"\$workspace_cleanup_path\""*) exit 0;; *) exit 1;; esac' sh "$cleanup_command"
CODEX_WORKTREE_PATH="$cleanup_worktree" \
  WORKSPACE_TEST_CLEANUP_CWD="$cleanup_cwd_log" \
  WORKSPACE_TEST_CLEANUP_ARGS="$cleanup_args_log" \
  sh -c "$cleanup_command"
assert_equal "upgraded cleanup runs inside the quoted Codex worktree" "$(cd "$cleanup_worktree" && pwd -P)" "$(cat "$cleanup_cwd_log")"
assert_equal "upgraded cleanup invokes archive through the worktree shim" "archive" "$(cat "$cleanup_args_log")"
cleanup_count=$(grep -c '^\[cleanup\]$' .codex/environments/environment.toml)
assert_equal "legacy Workspace cleanup table is not duplicated" "1" "$cleanup_count"

# Workspace briefly generated a cleanup command that required
# CODEX_WORKTREE_PATH. Current Codex cleanup omits that setup-only variable, so
# the exact generated command must upgrade to the linked-worktree fallback.
app_dir=$(create_fake_app "init-upgrade-path-required-codex-cleanup")
cd "$app_dir"
mkdir -p .codex/environments
cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = "bin/workspace bootstrap"

[cleanup]
script = "if [ -z \"${CODEX_WORKTREE_PATH:-}\" ]; then echo \"Workspace cleanup: CODEX_WORKTREE_PATH is not set\" >&2; exit 1; fi; if [ ! -d \"$CODEX_WORKTREE_PATH\" ]; then echo \"Workspace cleanup: CODEX_WORKTREE_PATH is not a directory: $CODEX_WORKTREE_PATH\" >&2; exit 1; fi; cd \"$CODEX_WORKTREE_PATH\" || exit 1; if [ ! -x bin/workspace ]; then echo \"Workspace cleanup: bin/workspace is missing or not executable in $CODEX_WORKTREE_PATH\" >&2; exit 1; fi; exec bin/workspace archive"
EOF

run_init

cleanup_command=$(codex_cleanup_command .codex/environments/environment.toml)
assert_true "path-required Workspace cleanup is upgraded" sh -c 'case "$1" in *"git rev-parse --show-toplevel"*"cd \"\$workspace_cleanup_path\""*) exit 0;; *) exit 1;; esac' sh "$cleanup_command"
assert_false "upgraded cleanup no longer requires CODEX_WORKTREE_PATH" sh -c 'case "$1" in *"CODEX_WORKTREE_PATH is not set\" >&2; exit 1"*) exit 0;; *) exit 1;; esac' sh "$cleanup_command"

# Inline comments are valid TOML and were emitted by some hand-audited copies
# of the historical Workspace default. They do not make the default custom.
app_dir=$(create_fake_app "init-upgrade-commented-codex-cleanup")
cd "$app_dir"
mkdir -p .codex/environments
cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = "bin/workspace bootstrap"

[cleanup]
script = "bin/workspace archive" # historical Workspace default
EOF

init_stderr="$TEST_TMP/init-commented-cleanup.stderr"
sh "$WORKSPACE_HOME/lib/init.sh" >/dev/null 2>"$init_stderr"
cleanup_command=$(codex_cleanup_command .codex/environments/environment.toml)
assert_true "commented legacy cleanup is upgraded" sh -c 'case "$1" in *"cd \"\$workspace_cleanup_path\""*) exit 0;; *) exit 1;; esac' sh "$cleanup_command"
assert_false "cleanup detection emits no Ruby regex warnings" grep -Eq "character class|warning:.*regexp" "$init_stderr"

# A custom cleanup remains authoritative even when setup uses Workspace.
app_dir=$(create_fake_app "init-preserve-custom-codex-cleanup")
cd "$app_dir"
mkdir -p .codex/environments
cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = "bin/workspace bootstrap"

[cleanup]
script = "bin/custom-cleanup"
EOF

run_init

assert_true "Workspace setup preserves custom Codex cleanup" grep -q 'script = "bin/custom-cleanup"' .codex/environments/environment.toml
cleanup_count=$(grep -c '^\[cleanup\]$' .codex/environments/environment.toml)
assert_equal "custom Codex cleanup table is not duplicated" "1" "$cleanup_count"

# Preserve TOML-valid cleanup tables that use comments or quoted keys.
app_dir=$(create_fake_app "init-preserve-formatted-codex-cleanup")
cd "$app_dir"
mkdir -p .codex/environments
cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = "bin/workspace bootstrap"

[cleanup] # project-owned cleanup
script = "bin/commented-cleanup"
EOF

run_init

assert_true "commented custom cleanup is preserved" grep -q 'script = "bin/commented-cleanup"' .codex/environments/environment.toml
assert_equal "commented cleanup table is not duplicated" "1" "$(grep -Ec '^\[cleanup\]' .codex/environments/environment.toml)"

cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = "bin/workspace bootstrap"

["cleanup"]
script = "bin/quoted-cleanup"
EOF

run_init

assert_true "quoted custom cleanup key is preserved" grep -q 'script = "bin/quoted-cleanup"' .codex/environments/environment.toml
assert_false "quoted custom cleanup does not gain a bare cleanup table" grep -q '^\[cleanup\]$' .codex/environments/environment.toml

cat > .codex/environments/environment.toml <<'EOF'
cleanup.script = "bin/dotted-custom-cleanup"

[setup]
script = "bin/workspace bootstrap"
EOF

run_init

assert_true "dotted custom cleanup key is preserved" grep -q 'cleanup.script = "bin/dotted-custom-cleanup"' .codex/environments/environment.toml
assert_false "dotted custom cleanup does not gain a table" grep -q '^\[cleanup\]$' .codex/environments/environment.toml

cat > .codex/environments/environment.toml <<'EOF'
[setup]
script = "bin/workspace bootstrap"
cleanup.script = "bin/nested-cleanup"
EOF

run_init

assert_true "nested cleanup setting remains unchanged" grep -q 'cleanup.script = "bin/nested-cleanup"' .codex/environments/environment.toml
assert_true "nested cleanup setting does not suppress native cleanup" grep -q '^\[cleanup\]$' .codex/environments/environment.toml

# ── init: rejects an unrelated bin/workspace before migration ───

app_dir=$(create_fake_app "init-entrypoint-collision")
cd "$app_dir"
cat > config/database.yml <<'YAML'
development:
  database: collision_development
YAML
cat > bin/workspace <<'EOF'
#!/bin/sh
echo unrelated
EOF
chmod +x bin/workspace
output="$TEST_TMP/init-entrypoint-collision.out"

assert_false "foreign bin/workspace aborts init" sh "$WORKSPACE_HOME/lib/init.sh" >"$output" 2>&1
assert_true "collision message is actionable" grep -q 'Remove or rename bin/workspace' "$output"
assert_true "foreign bin/workspace is preserved" grep -q '^echo unrelated$' bin/workspace
assert_false "collision aborts before version contract" [ -e .workspace-version ]
assert_false "collision aborts before provider config generation" [ -e .conductor/settings.toml ]
assert_false "collision aborts before database patching" grep -q WORKSPACE_DB_SUFFIX config/database.yml

app_dir=$(create_fake_app "init-linked-entrypoint")
cd "$app_dir"
entrypoint_sentinel="$TEST_TMP/init-entrypoint-sentinel"
printf 'sentinel-entrypoint\n' > "$entrypoint_sentinel"
ln -s "$entrypoint_sentinel" bin/workspace
output="$TEST_TMP/init-linked-entrypoint.out"
assert_false "linked bin/workspace aborts init" sh "$WORKSPACE_HOME/lib/init.sh" >"$output" 2>&1
assert_equal "linked bin/workspace target is untouched" "sentinel-entrypoint" "$(cat "$entrypoint_sentinel")"

# ── init: preserves linked configs and resists temp-file symlinks ─

app_dir=$(create_fake_app "init-linked-config")
cd "$app_dir"
mkdir -p .conductor
linked_target="$TEST_TMP/shared-conductor.toml"
printf '[scripts]\nsetup = "workspace bootstrap"\n' > "$linked_target"
ln -s "$linked_target" .conductor/settings.toml
mkdir -p .codex/environments
linked_codex_target="$TEST_TMP/shared-codex-environment.toml"
printf '[setup]\nscript = "bin/workspace bootstrap"\n' > "$linked_codex_target"
ln -s "$linked_codex_target" .codex/environments/environment.toml
run_init
assert_true "linked provider config remains a symlink" [ -L .conductor/settings.toml ]
assert_true "linked provider target remains unchanged" grep -q 'setup = "workspace bootstrap"' "$linked_target"
assert_true "linked Codex environment remains a symlink" [ -L .codex/environments/environment.toml ]
assert_false "linked Codex environment does not gain cleanup" grep -q '^\[cleanup\]$' "$linked_codex_target"

app_dir=$(create_fake_app "init-temp-symlink")
cd "$app_dir"
mkdir -p .conductor
printf '[scripts]\nsetup = "workspace bootstrap"\n' > .conductor/settings.toml
temp_sentinel="$TEST_TMP/init-temp-sentinel"
printf 'sentinel\n' > "$temp_sentinel"
ln -s "$temp_sentinel" .conductor/settings.toml.tmp
run_init
assert_equal "predictable temp symlink target is untouched" "sentinel" "$(cat "$temp_sentinel")"
assert_true "regular provider config is still upgraded" grep -q 'bin/workspace bootstrap' .conductor/settings.toml

app_dir=$(create_fake_app "init-version-symlink")
cd "$app_dir"
version_sentinel="$TEST_TMP/init-version-sentinel"
printf 'sentinel-version\n' > "$version_sentinel"
ln -s "$version_sentinel" .workspace-version
output="$TEST_TMP/init-version-symlink.out"
assert_false "linked version contract aborts init" sh "$WORKSPACE_HOME/lib/init.sh" >"$output" 2>&1
assert_equal "linked version target is untouched" "sentinel-version" "$(cat "$version_sentinel")"

app_dir=$(create_fake_app "init-gitignore-symlink")
cd "$app_dir"
gitignore_sentinel="$TEST_TMP/init-gitignore-sentinel"
printf 'sentinel-gitignore\n' > "$gitignore_sentinel"
ln -s "$gitignore_sentinel" .gitignore
output="$TEST_TMP/init-gitignore-symlink.out"
assert_false "linked .gitignore aborts init" sh "$WORKSPACE_HOME/lib/init.sh" >"$output" 2>&1
assert_equal "linked .gitignore target is untouched" "sentinel-gitignore" "$(cat "$gitignore_sentinel")"

# ── init: adds .workspace to .gitignore ─────────────────────────

# Creates .gitignore when missing
app_dir=$(create_fake_app "init-gitignore-missing")
cd "$app_dir"
run_init
assert_true ".gitignore created" [ -f .gitignore ]
assert_true ".gitignore contains .workspace" grep -qxF '.workspace' .gitignore

# Appends to existing .gitignore
app_dir=$(create_fake_app "init-gitignore-existing")
cd "$app_dir"
printf 'node_modules\ntmp/\n' > .gitignore
run_init
assert_true "existing entry preserved" grep -qxF 'node_modules' .gitignore
assert_true ".workspace appended" grep -qxF '.workspace' .gitignore

# Idempotent — doesn't duplicate .workspace
app_dir=$(create_fake_app "init-gitignore-idempotent")
cd "$app_dir"
printf '.workspace\n' > .gitignore
run_init
count=$(grep -cxF '.workspace' .gitignore)
assert_equal ".workspace appears once" "1" "$count"

# Handles .gitignore without trailing newline
app_dir=$(create_fake_app "init-gitignore-no-newline")
cd "$app_dir"
printf 'tmp/' > .gitignore
run_init
assert_true "previous entry intact" grep -qxF 'tmp/' .gitignore
assert_true ".workspace on its own line" grep -qxF '.workspace' .gitignore

# ── init: patches database.yml with WORKSPACE_DB_SUFFIX ─────────

if command -v ruby >/dev/null 2>&1; then
  app_dir=$(create_fake_app "init-db-patch")
  cd "$app_dir"
  cat > config/database.yml <<'YAML'
development:
  database: myapp_development

test:
  database: myapp_test
YAML

  run_init

  assert_true "database.yml patched with WORKSPACE_DB_SUFFIX" grep -q 'WORKSPACE_DB_SUFFIX' config/database.yml
  assert_false "database.yml does not use DEV_ENV_NUMBER" grep -q 'DEV_ENV_NUMBER' config/database.yml
  assert_false "database.yml does not use TEST_ENV_NUMBER" grep -q 'TEST_ENV_NUMBER' config/database.yml
fi

# ── init: skips database.yml patch when missing ─────────────────

app_dir=$(create_fake_app "init-no-db")
cd "$app_dir"
rm -f config/database.yml

run_init
assert_equal "no database.yml → no error" "0" "$?"
assert_false "no database.yml created" [ -f config/database.yml ]

report "init.sh"
