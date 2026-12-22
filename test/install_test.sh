#!/bin/sh
# Tests for install.sh, the curl | bash installer.

cd "$(dirname "$0")"
. ./test_helper.sh

installer="$WORKSPACE_HOME/install.sh"
fake_bin="$TEST_TMP/bin"
git_log="$TEST_TMP/git-calls"
mkdir -p "$fake_bin"

# Fake git: record every call, and make `clone` lay down just enough of a
# checkout for the rest of the installer to run.
cat > "$fake_bin/git" <<'SCRIPT'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_GIT_LOG"
while [ "$1" = "-c" ]; do shift 2; done
if [ "$1" = "clone" ]; then
  for dest; do :; done
  mkdir -p "$dest/bin" "$dest/lib"
  printf '#!/bin/sh\n' > "$dest/bin/workspace"
  printf 'printf "skill\\n" >> "$FAKE_GIT_LOG"\n' > "$dest/lib/install_skill.sh"
fi
SCRIPT
chmod +x "$fake_bin/git"

# Run installer text from stdin the way the README does.
run_installer() {
  local shell="$1" home="$2"
  env -i PATH="$fake_bin:/usr/bin:/bin" HOME="$home" SHELL=/bin/zsh \
    WORKSPACE_HOME="$home/.workspace" FAKE_GIT_LOG="$git_log" \
    "$shell" >/dev/null 2>&1
}

# The same, in a fresh fake HOME.
run_piped() {
  local shell="$1" home="$2"
  rm -rf "$home" "$git_log"
  mkdir -p "$home"
  : > "$home/.zshrc"
  run_installer "$shell" "$home"
}

# A full download installs: clones, updates the profile, links the skill.
home="$TEST_TMP/home-full"
run_piped bash "$home" < "$installer"
assert_true "full install clones the repo with a stall limit" grep -q -- '^-c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 clone --quiet https://github.com/jnunemaker/workspace.git ' "$git_log"
assert_true "full install runs the skill installer" grep -qx 'skill' "$git_log"
assert_true "full install adds bin to PATH in .zshrc" grep -qF "$home/.workspace/bin" "$home/.zshrc"

# A download cut off at any line boundary runs nothing at all.
total=$(wc -l < "$installer" | tr -d ' ')
for shell in bash sh; do
  partial_ran=""
  n=1
  while [ "$n" -lt "$total" ]; do
    home="$TEST_TMP/home-$shell-$n"
    head -n "$n" "$installer" | run_piped "$shell" "$home"
    if [ -s "$git_log" ] || [ -e "$home/.workspace" ] || [ -s "$home/.zshrc" ]; then
      partial_ran="$partial_ran $n"
    fi
    n=$((n + 1))
  done
  assert_equal "truncated install via $shell runs nothing (lines that acted:$partial_ran)" "" "$partial_ran"
done

# An install that is a linked Git worktree (.git is a file) is updated with git,
# never removed and cloned again.
home="$TEST_TMP/home-worktree"
rm -f "$git_log"
mkdir -p "$home/.workspace/bin" "$home/.workspace/lib"
: > "$home/.zshrc"
printf 'gitdir: /somewhere/.git/worktrees/dev\n' > "$home/.workspace/.git"
printf '#!/bin/sh\n' > "$home/.workspace/bin/workspace"
: > "$home/.workspace/lib/install_skill.sh"
printf 'uncommitted\n' > "$home/.workspace/notes.txt"
run_installer bash "$home" < "$installer"
assert_true "worktree install pulls with git with a stall limit" grep -q -- ' -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 pull origin main' "$git_log"
assert_false "worktree install does not clone" grep -q 'clone ' "$git_log"
assert_true "worktree install keeps the checkout's files" [ -f "$home/.workspace/notes.txt" ]

# A zsh user without a .zshrc gets one, and nothing in profiles zsh never reads.
home="$TEST_TMP/home-no-zshrc"
rm -rf "$home" "$git_log"
mkdir -p "$home"
: > "$home/.bashrc"
: > "$home/.profile"
output=$(env -i PATH="$fake_bin:/usr/bin:/bin" HOME="$home" SHELL=/bin/zsh \
  WORKSPACE_HOME="$home/.workspace" FAKE_GIT_LOG="$git_log" bash < "$installer" 2>&1)
assert_true "zsh install creates .zshrc with bin on PATH" grep -qF "$home/.workspace/bin" "$home/.zshrc"
assert_false "zsh install leaves .bashrc alone" grep -qF "$home/.workspace/bin" "$home/.bashrc"
assert_false "zsh install leaves .profile alone" grep -qF "$home/.workspace/bin" "$home/.profile"
assert_false "zsh install does not ask to add PATH by hand" grep -q 'Could not find' <<EOF
$output
EOF

# A profile found by the fallback is not followed by the add-it-yourself line.
home="$TEST_TMP/home-fallback"
rm -rf "$home" "$git_log"
mkdir -p "$home"
: > "$home/.profile"
output=$(env -i PATH="$fake_bin:/usr/bin:/bin" HOME="$home" SHELL=/bin/sh \
  WORKSPACE_HOME="$home/.workspace" FAKE_GIT_LOG="$git_log" bash < "$installer" 2>&1)
assert_true "fallback install adds bin to PATH in .profile" grep -qF "$home/.workspace/bin" "$home/.profile"
assert_false "fallback install prints no manual PATH line after adding it" grep -q '^    export PATH=' <<EOF
$output
EOF

# With no profile at all, the installer says what to add.
home="$TEST_TMP/home-no-profile"
rm -rf "$home" "$git_log"
mkdir -p "$home"
output=$(env -i PATH="$fake_bin:/usr/bin:/bin" HOME="$home" SHELL=/bin/sh \
  WORKSPACE_HOME="$home/.workspace" FAKE_GIT_LOG="$git_log" bash < "$installer" 2>&1)
assert_true "profile-less install asks to add PATH by hand" grep -q 'Could not find a shell profile' <<EOF
$output
EOF
assert_true "profile-less install prints the PATH line to add" grep -qF "    export PATH=\"$home/.workspace/bin:" <<EOF
$output
EOF

report "install.sh"
