#!/bin/sh
# Integration tests for dotenv precedence and displayed application URLs.

cd "$(dirname "$0")"
. ./test_helper.sh

fake_bin="$TEST_TMP/run-bin"
mkdir -p "$fake_bin"
cat > "$fake_bin/lsof" <<'SCRIPT'
#!/bin/sh
exit 1
SCRIPT
chmod +x "$fake_bin/lsof"

# Help must stay available without evaluating project state or a failing .env.
help_app=$(create_fake_app "run-help")
cd "$help_app"
cat > .env <<'ENV'
false
ENV
help_output="$TEST_TMP/run-help.out"
for help_arg in --help -h help; do
  assert_true "run $help_arg succeeds without sourcing a failing dotenv" sh "$WORKSPACE_HOME/lib/run.sh" "$help_arg" >"$help_output" 2>&1
  assert_true "run $help_arg prints usage" grep -q '^Usage: workspace run$' "$help_output"
done

make_run_app() {
  app_dir=$(create_fake_app "$1")
  root_dir=$(create_fake_root "$1")
  mkdir -p "$app_dir/bin"
  cat > "$app_dir/bin/foreman" <<'SCRIPT'
#!/bin/sh
{
  printf 'DOTENV_ONLY=%s\n' "$DOTENV_ONLY"
  printf 'EXPORTED_VALUE=%s\n' "$EXPORTED_VALUE"
  printf 'HOOK_VALUE=%s\n' "$HOOK_VALUE"
  printf 'PORT=%s\n' "$PORT"
  printf 'WORKSPACE_DB_SUFFIX=%s\n' "$WORKSPACE_DB_SUFFIX"
  env | grep '^_dotenv_' || true
  printf 'ARGS=%s\n' "$*"
} > "$WORKSPACE_TEST_RUN_LOG"
SCRIPT
  chmod +x "$app_dir/bin/foreman"
  touch "$app_dir/Procfile.dev"
  printf '%s\n' "$app_dir|$root_dir"
}

# The linked .env supplies defaults. Existing exported values, manager ports,
# and run-hook exports win when names overlap.
paths=$(make_run_app "dotenv")
app_dir=${paths%%|*}
root_dir=${paths#*|}
log="$TEST_TMP/dotenv.log"
output="$TEST_TMP/dotenv.out"
cat > "$root_dir/.env" <<'ENV'
DOTENV_ONLY=from-dotenv
EXPORTED_VALUE=from-dotenv
HOOK_VALUE=from-dotenv
PORT=9999
ENV
ln -s "$root_dir/.env" "$app_dir/.env"
cat > "$app_dir/bin/workspace-run-hook" <<'SCRIPT'
#!/bin/sh
export HOOK_VALUE=from-hook
WORKSPACE_APP_URL=https://app.example.test/workspace
SCRIPT
chmod +x "$app_dir/bin/workspace-run-hook"

cd "$app_dir"
PATH="$fake_bin:$PATH" EXPORTED_VALUE=from-manager CONDUCTOR_ROOT_PATH="$root_dir" \
  CONDUCTOR_WORKSPACE_NAME="dotenv-workspace" CONDUCTOR_PORT=51230 \
  WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >"$output" 2>&1

assert_true "linked dotenv value reaches dev processes" grep -q '^DOTENV_ONLY=from-dotenv$' "$log"
assert_true "exported value takes precedence over dotenv" grep -q '^EXPORTED_VALUE=from-manager$' "$log"
assert_true "run-hook export takes precedence over dotenv" grep -q '^HOOK_VALUE=from-hook$' "$log"
assert_true "manager port takes precedence over dotenv" grep -q '^PORT=51230$' "$log"
assert_true "workspace suffix reaches dev processes" grep -q '^WORKSPACE_DB_SUFFIX=_dotenv-workspace$' "$log"
assert_false "dotenv helper variables do not reach dev processes" grep -q '^_dotenv_' "$log"
assert_true "foreman dotenv reloading remains disabled after shell import" grep -q 'ARGS=start -f Procfile.dev --env /dev/null' "$log"
assert_true "run hook overrides displayed application URL" grep -q 'https://app.example.test/workspace' "$output"

# A dotenv Workspace override participates in the same resolution used by
# info, before run registers or exports its port block.
paths=$(make_run_app "dotenv-workspace-port")
app_dir=${paths%%|*}
root_dir=${paths#*|}
log="$TEST_TMP/dotenv-workspace-port.log"
cat > "$app_dir/.env" <<'ENV'
WORKSPACE_PORT=51500
WORKSPACE_NAME=wrong-dotenv-identity
WORKSPACE_PROVIDER=wrong-dotenv-provider
WORKSPACE_ROOT_PATH=/wrong/dotenv/root
ENV
printf '%s' "stable-dotenv-identity" > "$app_dir/.conductor-workspace"
cd "$app_dir"
info_output=$(CONDUCTOR_ROOT_PATH="$root_dir" \
  CONDUCTOR_WORKSPACE_NAME="renamed-dotenv-workspace" \
  sh "$WORKSPACE_HOME/lib/info.sh")
PATH="$fake_bin:$PATH" CONDUCTOR_ROOT_PATH="$root_dir" \
  CONDUCTOR_WORKSPACE_NAME="renamed-dotenv-workspace" \
  WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >/dev/null 2>&1
assert_true "info resolves dotenv workspace port" sh -c 'printf "%s\n" "$1" | grep -q "^Ports: 51500-51509$"' sh "$info_output"
assert_true "run uses the same dotenv workspace port" grep -q '^PORT=51500$' "$log"
assert_true "info preserves marker identity across dotenv loading" sh -c 'printf "%s\n" "$1" | grep -q "^Workspace: stable-dotenv-identity$"' sh "$info_output"
assert_true "info preserves provider across dotenv loading" sh -c 'printf "%s\n" "$1" | grep -q "^Provider: conductor$"' sh "$info_output"
assert_true "info preserves root across dotenv loading" sh -c 'printf "%s\n" "$1" | grep -q "^Root: $2$"' sh "$info_output" "$root_dir"
assert_true "run preserves marker identity across dotenv loading" grep -q '^WORKSPACE_DB_SUFFIX=_stable-dotenv-identity$' "$log"

archive_bin="$TEST_TMP/archive-bin"
archive_lsof_log="$TEST_TMP/archive-lsof.log"
archive_rails_log="$TEST_TMP/archive-rails.log"
archive_hook_log="$TEST_TMP/archive-hook.log"
archive_identity_log="$TEST_TMP/archive-identity.log"
mkdir -p "$archive_bin"
cat > "$archive_bin/lsof" <<'SCRIPT'
#!/bin/sh
printf '%s\n' "$*" >> "$WORKSPACE_TEST_LSOF_LOG"
exit 1
SCRIPT
cat > bin/rails <<'SCRIPT'
#!/bin/sh
[ "$1" = runner ] && { echo workspace-suffix-checked; exit 0; }
printf '%s:%s:%s\n' "$RAILS_ENV" "$WORKSPACE_DB_SUFFIX" "$*" >> "$WORKSPACE_TEST_ARCHIVE_LOG"
SCRIPT
cat > bin/workspace-archive-hook <<'SCRIPT'
#!/bin/sh
printf 'archive-hook\n' >> "$WORKSPACE_TEST_ARCHIVE_HOOK_LOG"
SCRIPT
cat > bin/workspace-identity-hook <<'SCRIPT'
#!/bin/sh
printf 'identity-hook\n' >> "$WORKSPACE_TEST_ARCHIVE_IDENTITY_LOG"
printf 'stable-help-identity\n'
SCRIPT
chmod +x "$archive_bin/lsof" bin/rails bin/workspace-archive-hook bin/workspace-identity-hook
rm -f .conductor-workspace .workspace

archive_help_expected="$TEST_TMP/archive-help.expected"
cat > "$archive_help_expected" <<'EOF'
Usage: workspace archive

Stops processes using this workspace's reserved ports and drops its development
and test databases. Runs bin/workspace-archive-hook first when present.
The original checkout is left alone.
EOF

archive_help_first_output=""
for help_case in long short; do
  case "$help_case" in
    long) help_flag="--help" ;;
    short) help_flag="-h" ;;
  esac
  : > "$archive_identity_log"
  : > "$archive_hook_log"
  : > "$archive_lsof_log"
  : > "$archive_rails_log"
  help_output="$TEST_TMP/archive-help-$help_case.out"
  help_error="$TEST_TMP/archive-help-$help_case.err"

  PATH="$archive_bin:$PATH" CONDUCTOR_ROOT_PATH="$root_dir" \
    CONDUCTOR_WORKSPACE_NAME="help-provider-workspace" CONDUCTOR_PORT=51500 \
    WORKSPACE_TEST_LSOF_LOG="$archive_lsof_log" \
    WORKSPACE_TEST_ARCHIVE_LOG="$archive_rails_log" \
    WORKSPACE_TEST_ARCHIVE_HOOK_LOG="$archive_hook_log" \
    WORKSPACE_TEST_ARCHIVE_IDENTITY_LOG="$archive_identity_log" \
    "$WORKSPACE_HOME/bin/workspace" archive "$help_flag" >"$help_output" 2>"$help_error"
  help_status=$?

  assert_equal "archive $help_flag exits successfully" "0" "$help_status"
  assert_true "archive $help_flag prints exact help" cmp -s "$archive_help_expected" "$help_output"
  assert_true "archive $help_flag writes nothing to stderr" [ ! -s "$help_error" ]
  assert_false "archive $help_flag has no ANSI styling" grep -q "$(printf '\033')" "$help_output"
  assert_equal "archive $help_flag skips identity resolution" "" "$(cat "$archive_identity_log")"
  assert_equal "archive $help_flag skips archive hook" "" "$(cat "$archive_hook_log")"
  assert_equal "archive $help_flag skips port inspection" "" "$(cat "$archive_lsof_log")"
  assert_equal "archive $help_flag skips database cleanup" "" "$(cat "$archive_rails_log")"
  assert_false "archive $help_flag creates no Conductor marker" [ -e .conductor-workspace ]
  assert_false "archive $help_flag creates no workspace marker" [ -e .workspace ]

  if [ -z "$archive_help_first_output" ]; then
    archive_help_first_output="$help_output"
  else
    assert_true "archive help flags print identical output" cmp -s "$archive_help_first_output" "$help_output"
  fi
done

: > "$archive_hook_log"
: > "$archive_lsof_log"
: > "$archive_rails_log"
printf '%s' "stable-archive-name" > .conductor-workspace
printf '%s' "stale-workspace-name" > .workspace
PATH="$archive_bin:$PATH" CONDUCTOR_ROOT_PATH="$root_dir" \
  CONDUCTOR_WORKSPACE_NAME="renamed-provider-workspace" \
  WORKSPACE_TEST_LSOF_LOG="$archive_lsof_log" \
  WORKSPACE_TEST_ARCHIVE_LOG="$archive_rails_log" \
  WORKSPACE_TEST_ARCHIVE_HOOK_LOG="$archive_hook_log" \
  sh "$WORKSPACE_HOME/lib/archive.sh" >/dev/null 2>&1
assert_equal "archive honors dotenv workspace port block" "10" "$(wc -l < "$archive_lsof_log" | tr -d ' ')"
assert_true "archive starts dotenv port sweep at the explicit base" grep -q -- '-ti :51500' "$archive_lsof_log"
assert_true "archive ends dotenv port sweep at the block boundary" grep -q -- '-ti :51509' "$archive_lsof_log"
assert_true "archive database cleanup uses authoritative Conductor identity" grep -q '^development:_stable-archive-name:db:drop$' "$archive_rails_log"

# A malformed or failing dotenv must stop archive before partial environment
# values can reach hooks, port sweeps, or database cleanup. A Git registry entry
# remains available for a later safe recovery attempt.
failing_archive_output="$TEST_TMP/failing-archive.out"
: > "$archive_rails_log"
: > "$archive_lsof_log"
cat > .env <<'ENV'
WORKSPACE_NAME=wrong-partial-identity
WORKSPACE_PROVIDER=wrong-partial-provider
WORKSPACE_ROOT_PATH=/wrong/partial/root
WORKSPACE_PORT=65535
DATABASE_URL=postgres://wrong-partial.example.test/wrong
false
ENV
assert_false "archive fails when dotenv loading fails" env PATH="$archive_bin:$PATH" CONDUCTOR_ROOT_PATH="$root_dir" CONDUCTOR_WORKSPACE_NAME="renamed-provider-workspace" CONDUCTOR_PORT=51600 WORKSPACE_TEST_LSOF_LOG="$archive_lsof_log" WORKSPACE_TEST_ARCHIVE_LOG="$archive_rails_log" sh "$WORKSPACE_HOME/lib/archive.sh" >"$failing_archive_output" 2>&1
assert_true "archive explains dotenv failure" grep -q 'Could not load .env.*archive stopped before cleanup' "$failing_archive_output"
assert_equal "failed dotenv reaches no database command" "" "$(cat "$archive_rails_log")"
assert_equal "failed dotenv reaches no port sweep" "" "$(cat "$archive_lsof_log")"

# One source-only environment hook activates the same project toolchain for
# Foreman startup, the run hook, archive cleanup, and Rails database drops.
toolchain_app=$(create_fake_app "environment-toolchain")
toolchain_root=$(create_fake_root "environment-toolchain")
toolchain_bin="$TEST_TMP/lifecycle-toolchain-bin"
toolchain_log="$TEST_TMP/lifecycle-toolchain.log"
mkdir -p "$toolchain_bin" "$toolchain_app/config"
cd "$toolchain_app"
touch Procfile.dev
cat > config/database.yml <<'YAML'
development:
  database: toolchain_development
test:
  database: toolchain_test
YAML
cat > bin/workspace-environment-hook <<'SCRIPT'
PATH="$WORKSPACE_TEST_TOOLCHAIN_BIN:$PATH"
export PATH
printf 'environment:%s:%s:%s\n' "$WORKSPACE_PROVIDER" "$WORKSPACE_ROOT_PATH" "$WORKSPACE_NAME" >> "$WORKSPACE_TEST_TOOLCHAIN_LOG"
SCRIPT
cat > "$toolchain_bin/workspace-test-runtime" <<'SCRIPT'
#!/bin/sh
script="$1"
shift
exec /bin/sh "$script" "$@"
SCRIPT
cat > "$toolchain_bin/lsof" <<'SCRIPT'
#!/bin/sh
exit 1
SCRIPT
cat > "$toolchain_bin/foreman" <<'SCRIPT'
#!/bin/sh
printf 'foreman:%s:%s:%s:%s\n' "$WORKSPACE_PROVIDER" "$WORKSPACE_ROOT_PATH" "$WORKSPACE_NAME" "$WORKSPACE_DB_SUFFIX" >> "$WORKSPACE_TEST_TOOLCHAIN_LOG"
SCRIPT
cat > bin/workspace-run-hook <<'SCRIPT'
#!/bin/sh
workspace-test-runtime bin/workspace-toolchain-check run-hook
SCRIPT
cat > bin/workspace-toolchain-check <<'SCRIPT'
#!/bin/sh
printf '%s:%s\n' "$1" "$WORKSPACE_DB_SUFFIX" >> "$WORKSPACE_TEST_TOOLCHAIN_LOG"
SCRIPT
cat > bin/workspace-archive-hook <<'SCRIPT'
#!/usr/bin/env workspace-test-runtime
printf 'archive-hook:%s\n' "$WORKSPACE_DB_SUFFIX" >> "$WORKSPACE_TEST_TOOLCHAIN_LOG"
SCRIPT
cat > bin/rails <<'SCRIPT'
#!/usr/bin/env workspace-test-runtime
[ "$1" = runner ] && { echo workspace-suffix-checked; exit 0; }
printf 'rails:%s:%s:%s\n' "$RAILS_ENV" "$WORKSPACE_DB_SUFFIX" "$*" >> "$WORKSPACE_TEST_TOOLCHAIN_LOG"
SCRIPT
chmod +x "$toolchain_bin/workspace-test-runtime" "$toolchain_bin/lsof" \
  "$toolchain_bin/foreman" bin/workspace-run-hook bin/workspace-toolchain-check \
  bin/workspace-archive-hook bin/rails

assert_true "environment hook supplies run and Foreman toolchain" env \
  PATH="/usr/bin:/bin" CONDUCTOR_ROOT_PATH="$toolchain_root" \
  CONDUCTOR_WORKSPACE_NAME="toolchain-workspace" CONDUCTOR_PORT=51700 \
  WORKSPACE_TEST_TOOLCHAIN_BIN="$toolchain_bin" \
  WORKSPACE_TEST_TOOLCHAIN_LOG="$toolchain_log" \
  /bin/sh "$WORKSPACE_HOME/lib/run.sh" >/dev/null 2>&1
assert_equal "run environment reaches run hook and Foreman with provider state" \
  "environment:conductor:$toolchain_root:toolchain-workspace
run-hook:_toolchain-workspace
foreman:conductor:$toolchain_root:toolchain-workspace:_toolchain-workspace" \
  "$(cat "$toolchain_log")"

: > "$toolchain_log"
printf '%s' "toolchain-workspace" > .workspace
assert_true "environment hook supplies archive cleanup toolchain" env \
  PATH="/usr/bin:/bin" CONDUCTOR_ROOT_PATH="$toolchain_root" \
  CONDUCTOR_WORKSPACE_NAME="toolchain-workspace" CONDUCTOR_PORT=51700 \
  WORKSPACE_TEST_TOOLCHAIN_BIN="$toolchain_bin" \
  WORKSPACE_TEST_TOOLCHAIN_LOG="$toolchain_log" \
  /bin/sh "$WORKSPACE_HOME/lib/archive.sh" >/dev/null 2>&1
assert_equal "archive environment reaches hook and both Rails drops" \
  "environment:conductor:$toolchain_root:toolchain-workspace
archive-hook:_toolchain-workspace
rails:development:_toolchain-workspace:db:drop
rails:test:_toolchain-workspace:db:drop" "$(cat "$toolchain_log")"
assert_false "sourced environment hook remains non-executable" [ -x bin/workspace-environment-hook ]

# Without an override, preserve the historical generic URL.
paths=$(make_run_app "url-fallback")
app_dir=${paths%%|*}
root_dir=${paths#*|}
log="$TEST_TMP/url-fallback.log"
output="$TEST_TMP/url-fallback.out"
cd "$app_dir"
PATH="$fake_bin:$PATH" CONDUCTOR_ROOT_PATH="$root_dir" \
  CONDUCTOR_WORKSPACE_NAME="fallback-workspace" CONDUCTOR_PORT=51300 \
  WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >"$output" 2>&1

assert_true "non-Caddy URL fallback is unchanged" grep -q 'http://localhost:51300' "$output"

# Caddy projects show the host their Caddyfile serves, never one named after
# the checkout directory, which Caddy has no site or certificate for.
paths=$(make_run_app "caddy-fallback")
app_dir=${paths%%|*}
root_dir=${paths#*|}
log="$TEST_TMP/caddy-fallback.log"
output="$TEST_TMP/caddy-fallback.out"
printf 'caddy: caddy run --config config/Caddyfile --adapter caddyfile\n' > "$app_dir/Procfile.dev"
printf 'project.localhost {\n  reverse_proxy localhost:3001\n}\n' > "$app_dir/config/Caddyfile"
cd "$app_dir"
PATH="$fake_bin:$PATH" CONDUCTOR_ROOT_PATH="$root_dir" \
  CONDUCTOR_WORKSPACE_NAME="caddy-workspace" CONDUCTOR_PORT=51400 \
  WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >"$output" 2>&1

assert_true "Caddy URL uses the configured site host" grep -q 'https://project.localhost:51400' "$output"
assert_false "Caddy URL does not use the checkout directory" grep -q 'caddy-fallback.localhost' "$output"

rm "$app_dir/config/Caddyfile"
PATH="$fake_bin:$PATH" CONDUCTOR_ROOT_PATH="$root_dir" \
  CONDUCTOR_WORKSPACE_NAME="caddy-workspace" CONDUCTOR_PORT=51400 \
  WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >"$output" 2>&1

assert_true "Caddy URL without a readable site host uses localhost" grep -q 'https://localhost:51400' "$output"

# A provider identity that sanitizes to empty must stop before Foreman starts.
paths=$(make_run_app "invalid-name")
app_dir=${paths%%|*}
root_dir=${paths#*|}
log="$TEST_TMP/invalid-name.log"
cd "$app_dir"
assert_false "unsafe workspace identity is rejected before run" env PATH="$fake_bin:$PATH" \
  SUPERSET_ROOT_PATH="$root_dir" SUPERSET_WORKSPACE_NAME="///" \
  WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >/dev/null 2>&1
assert_false "unsafe workspace identity does not start Foreman" [ -f "$log" ]

# Root/default runs must not inherit an isolated suffix, including from dotenv.
paths=$(make_run_app "root-suffix-protection")
app_dir=${paths%%|*}
root_dir=${paths#*|}
log="$TEST_TMP/root-suffix-protection.log"
printf 'WORKSPACE_DB_SUFFIX=_unsafe-default\n' > "$app_dir/.env"
cat > "$app_dir/bin/workspace-identity-hook" <<'SCRIPT'
#!/bin/sh
touch .identity-hook-called
printf '%s' "must-not-isolate-root"
SCRIPT
cat > "$app_dir/bin/workspace-archive-hook" <<'SCRIPT'
#!/bin/sh
touch .archive-hook-called
SCRIPT
chmod +x "$app_dir/bin/workspace-identity-hook" "$app_dir/bin/workspace-archive-hook"
cd "$app_dir"
PATH="$fake_bin:$PATH" CONDUCTOR_ROOT_PATH="$root_dir" \
  WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >/dev/null 2>&1
assert_true "root run clears dotenv workspace suffix" grep -q '^WORKSPACE_DB_SUFFIX=$' "$log"
assert_false "root run ignores identity hook" [ -f .identity-hook-called ]
assert_true "root archive exits without isolation" env CONDUCTOR_ROOT_PATH="$root_dir" sh "$WORKSPACE_HOME/lib/archive.sh" >/dev/null 2>&1
assert_false "root archive ignores identity hook" [ -f .identity-hook-called ]
assert_false "root archive does not run isolated archive hook" [ -f .archive-hook-called ]

# The sweep stops what is on the workspace's ports, so run must not reach it
# when foreman cannot start the replacement.
export WORKSPACE_TEST_LSOF_LOG="$TEST_TMP/sweep.log"

paths=$(make_run_app "missing-foreman")
app_dir=${paths%%|*}
root_dir=${paths#*|}
rm "$app_dir/bin/foreman"
cd "$app_dir"
: > "$WORKSPACE_TEST_LSOF_LOG"
output="$TEST_TMP/missing-foreman.out"
assert_false "run fails without foreman" env PATH="$archive_bin:/usr/bin:/bin" CONDUCTOR_WORKSPACE_NAME=missing-foreman \
  CONDUCTOR_ROOT_PATH="$root_dir" sh "$WORKSPACE_HOME/lib/run.sh" >"$output" 2>&1
assert_true "run names the missing foreman" grep -q 'foreman is not installed' "$output"
assert_equal "run without foreman stops nothing" "" "$(cat "$WORKSPACE_TEST_LSOF_LOG")"

paths=$(make_run_app "missing-procfile")
app_dir=${paths%%|*}
root_dir=${paths#*|}
rm "$app_dir/Procfile.dev"
cd "$app_dir"
: > "$WORKSPACE_TEST_LSOF_LOG"
output="$TEST_TMP/missing-procfile.out"
assert_false "run fails without Procfile.dev" env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=missing-procfile \
  CONDUCTOR_ROOT_PATH="$root_dir" sh "$WORKSPACE_HOME/lib/run.sh" >"$output" 2>&1
assert_true "run names the missing Procfile.dev" grep -q 'Procfile.dev not found' "$output"
assert_equal "run without Procfile.dev stops nothing" "" "$(cat "$WORKSPACE_TEST_LSOF_LOG")"

# A process name does not change the Procfile foreman reads.
assert_false "run web fails without Procfile.dev" env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=missing-procfile \
  CONDUCTOR_ROOT_PATH="$root_dir" WORKSPACE_TEST_RUN_LOG="$TEST_TMP/missing-procfile-web.log" sh "$WORKSPACE_HOME/lib/run.sh" web >"$output" 2>&1
assert_true "run web names the missing Procfile.dev" grep -q 'Procfile.dev not found' "$output"
assert_equal "run web without Procfile.dev stops nothing" "" "$(cat "$WORKSPACE_TEST_LSOF_LOG")"
assert_false "run web without Procfile.dev does not start Foreman" [ -f "$TEST_TMP/missing-procfile-web.log" ]

for missing_args in "-f Missing" "--procfile Missing" "-f=Missing" "--procfile=Missing" "-f Procfile.custom --procfile Missing web"; do
  : > "$WORKSPACE_TEST_LSOF_LOG"
  # shellcheck disable=SC2086
  assert_false "run $missing_args fails" env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=missing-procfile \
    CONDUCTOR_ROOT_PATH="$root_dir" WORKSPACE_TEST_RUN_LOG="$TEST_TMP/missing-named-procfile.log" sh "$WORKSPACE_HOME/lib/run.sh" $missing_args >"$output" 2>&1
  assert_true "run $missing_args names the missing Procfile" grep -q 'Missing not found' "$output"
  assert_equal "run $missing_args stops nothing" "" "$(cat "$WORKSPACE_TEST_LSOF_LOG")"
  assert_false "run $missing_args does not start Foreman" [ -f "$TEST_TMP/missing-named-procfile.log" ]
done

touch Procfile.custom
for custom_args in "-f Procfile.custom" "-f Procfile.custom web" "web --procfile=Procfile.custom" "-f Missing -f Procfile.custom"; do
  : > "$WORKSPACE_TEST_LSOF_LOG"
  rm -f "$TEST_TMP/custom-procfile.log"
  # shellcheck disable=SC2086
  assert_true "run $custom_args starts from the other Procfile" env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=missing-procfile \
    CONDUCTOR_ROOT_PATH="$root_dir" WORKSPACE_TEST_RUN_LOG="$TEST_TMP/custom-procfile.log" sh "$WORKSPACE_HOME/lib/run.sh" $custom_args >/dev/null 2>&1
  assert_true "foreman receives run $custom_args" grep -q "^ARGS=start -f Procfile.dev --env /dev/null $custom_args\$" "$TEST_TMP/custom-procfile.log"
  assert_equal "run $custom_args sweeps all ten ports" "10" "$(wc -l < "$WORKSPACE_TEST_LSOF_LOG" | tr -d ' ')"
done

paths=$(make_run_app "present-procfile")
app_dir=${paths%%|*}
root_dir=${paths#*|}
cd "$app_dir"
: > "$WORKSPACE_TEST_LSOF_LOG"
assert_true "run still sweeps before starting" env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=present-procfile \
  CONDUCTOR_ROOT_PATH="$root_dir" WORKSPACE_TEST_RUN_LOG="$TEST_TMP/present-procfile.log" sh "$WORKSPACE_HOME/lib/run.sh" >/dev/null 2>&1
assert_equal "run sweeps all ten ports" "10" "$(wc -l < "$WORKSPACE_TEST_LSOF_LOG" | tr -d ' ')"
: > "$WORKSPACE_TEST_LSOF_LOG"
assert_true "run web still sweeps before starting" env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=present-procfile \
  CONDUCTOR_ROOT_PATH="$root_dir" WORKSPACE_TEST_RUN_LOG="$TEST_TMP/present-procfile-web.log" sh "$WORKSPACE_HOME/lib/run.sh" web >/dev/null 2>&1
assert_equal "run web sweeps all ten ports" "10" "$(wc -l < "$WORKSPACE_TEST_LSOF_LOG" | tr -d ' ')"
assert_true "run web starts the named process" grep -q '^ARGS=start -f Procfile.dev --env /dev/null web$' "$TEST_TMP/present-procfile-web.log"

# A failing project file stops run with a message naming that file.
paths=$(make_run_app "failing-dotenv-run")
app_dir=${paths%%|*}
root_dir=${paths#*|}
log="$TEST_TMP/failing-dotenv-run.log"
output="$TEST_TMP/failing-dotenv-run.out"
printf 'false\n' > "$app_dir/.env"
cd "$app_dir"
: > "$WORKSPACE_TEST_LSOF_LOG"
assert_false "run fails when .env fails" env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=failing-dotenv-run \
  CONDUCTOR_ROOT_PATH="$root_dir" WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >"$output" 2>&1
assert_true "run names the failing .env" grep -q 'Could not load .env.*run stopped' "$output"
assert_equal "failed .env stops nothing" "" "$(cat "$WORKSPACE_TEST_LSOF_LOG")"
assert_false "failed .env does not start Foreman" [ -f "$log" ]

paths=$(make_run_app "failing-environment-hook-run")
app_dir=${paths%%|*}
root_dir=${paths#*|}
log="$TEST_TMP/failing-environment-hook-run.log"
output="$TEST_TMP/failing-environment-hook-run.out"
printf '[ "$#" -eq 0 ] || return 99\n(exit 23)\n' > "$app_dir/bin/workspace-environment-hook"
cd "$app_dir"
: > "$WORKSPACE_TEST_LSOF_LOG"
assert_false "run fails when the environment hook fails" env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=failing-environment-hook-run \
  CONDUCTOR_ROOT_PATH="$root_dir" WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >"$output" 2>&1
assert_true "run names the failing environment hook" grep -q 'bin/workspace-environment-hook failed with status 23' "$output"
assert_equal "failed environment hook stops nothing" "" "$(cat "$WORKSPACE_TEST_LSOF_LOG")"
assert_false "failed environment hook does not start Foreman" [ -f "$log" ]

# The run hook still runs after the sweep, and run exits with its status.
paths=$(make_run_app "failing-run-hook")
app_dir=${paths%%|*}
root_dir=${paths#*|}
log="$TEST_TMP/failing-run-hook.log"
output="$TEST_TMP/failing-run-hook.out"
printf '(exit 23)\n' > "$app_dir/bin/workspace-run-hook"
chmod +x "$app_dir/bin/workspace-run-hook"
cd "$app_dir"
: > "$WORKSPACE_TEST_LSOF_LOG"
env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=failing-run-hook \
  CONDUCTOR_ROOT_PATH="$root_dir" WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >"$output" 2>&1
assert_equal "run exits with the run hook status" "23" "$?"
assert_true "run names the failing run hook" grep -q 'bin/workspace-run-hook failed with status 23' "$output"
assert_equal "run hook still runs after the sweep" "10" "$(wc -l < "$WORKSPACE_TEST_LSOF_LOG" | tr -d ' ')"
assert_false "failed run hook does not start Foreman" [ -f "$log" ]

# A run hook can still change the arguments run passes to Foreman.
printf 'set -- web\n' > "$app_dir/bin/workspace-run-hook"
env PATH="$archive_bin:$PATH" CONDUCTOR_WORKSPACE_NAME=failing-run-hook \
  CONDUCTOR_ROOT_PATH="$root_dir" WORKSPACE_TEST_RUN_LOG="$log" sh "$WORKSPACE_HOME/lib/run.sh" >/dev/null 2>&1
assert_true "run hook can change Foreman arguments" grep -q '^ARGS=start -f Procfile.dev --env /dev/null web$' "$log"

report "run lifecycle"
