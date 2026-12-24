#!/usr/bin/env bash
# Integration tests for the pass pane.agent_status_changed may skip: herdr sends
# that event at every start and stop of every agent, and one that finds the
# inputs of the last pass unchanged ends there (see ar_pass_key).
#
# The tell is tab t1, whose program is swapped from zsh to nvim behind the
# snapshot's back. A pass samples it and renames the tab; a skipped one cannot
# know. So "$RAN" in the log means a pass ran, and an empty log means none did.

set -o pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib.sh
. "$here/lib.sh"

ENGINE="$here/../automatic-rename.sh"
MOCK="$here/mocks/herdr"
chmod +x "$MOCK" 2>/dev/null || true

SEP=$(printf ' \342\200\272 ')      # the CONTEXT_SEP default, U+203A
SPINNER=$(printf '\342\234\263 ')   # U+2733, claude's working glyph
RAN="tab rename w1:t1 nvim"

fixture() { cat >"$HERDR_MOCK_DIR/$1"; }
runs() {                            # runs <pane> <program>
  printf '{"result":{"process_info":{"foreground_process_group_id":9,"foreground_processes":[{"pid":9,"argv0":"%s"}]}}}' \
    "$2" | fixture "procinfo_$1.json"
}
status_event() { /usr/bin/env bash "$ENGINE" pane.agent_status_changed; }
log() { cat "$HERDR_MOCK_LOG"; }
edit() {                            # edit <jq filter>: change the snapshot
  jq ".result.snapshot |= ($1)" "$HERDR_MOCK_DIR/snapshot.json" >"$SB/edited" \
    && mv "$SB/edited" "$HERDR_MOCK_DIR/snapshot.json"
}

# Three tabs that already carry the right names, and one pass to say so:
#   t1 a shell, t2 an agent with a title in a repository,
#   t3 a split of a focused shell and an idle agent, named after the shell
setup() {
  SB=$(mktemp -d "${TMPDIR:-/tmp}/hal-settled.XXXXXX")
  export HERDR_MOCK_DIR="$SB/fixtures"; mkdir -p "$HERDR_MOCK_DIR"
  export HERDR_MOCK_LOG="$SB/renames.log"
  export HERDR_BIN_PATH="$MOCK"
  export XDG_STATE_HOME="$SB/state"
  export HERDR_AUTOMATIC_RENAME_CONFIG="$SB/config.sh"
  export HERDR_CONFIG_FILE="$SB/herdr.toml"
  export HERDR_SOCKET_PATH="$SB/herdr.sock"
  export CLAUDE_CONFIG_DIR="$SB/claude"
  export SHELL_NAME=zsh NAME_TABS=1 AUTO_INDEX=0 NAME_PANES=0 PANE_TOPICS=0
  unset HERDR_MOCK_VERSION HERDR_MOCK_NO_VERSION HERDR_MOCK_FAIL_RENAME HERDR_MOCK_FAIL_VERB
  unset AUTO_INDEX_WORKSPACES AUTO_INDEX_TABS AUTO_INDEX_AGENTS HIDE_SHELL HOST_PREFIX
  unset AGENT_TITLES AGENT_TRANSCRIPT TITLE_CONDENSE TAB_CONTEXT SHOW_BRANCH
  unset HERDR_TAB_ID HERDR_PANE_ID HERDR_PLUGIN_CONTEXT_JSON
  STORE="$SB/state/herdr-automatic-rename"; mkdir -p "$STORE"
  printf '{"w1:t1":{"auto":"zsh","enabled":true,"ws":"api"},"w1:t2":{"auto":"Fix login","enabled":true,"ws":"api"},"w1:t3":{"auto":"htop","enabled":true,"ws":"api"}}' \
    >"$STORE/state.json"
  mkdir -p "$SB/api/.git" "$SB/web"
  printf 'ref: refs/heads/main\n' >"$SB/api/.git/HEAD"
  mkdir -p "$SB/api/.git/refs/remotes/origin"
  printf 'ref: refs/remotes/origin/main\n' >"$SB/api/.git/refs/remotes/origin/HEAD"
  runs p1 zsh; runs p3 htop
  fixture snapshot.json <<JSON
{"result":{"snapshot":{
  "workspaces":[{"workspace_id":"w1","label":"api","agent_status":"idle"}],
  "tabs":[
    {"tab_id":"w1:t1","label":"zsh","pane_count":1,"workspace_id":"w1"},
    {"tab_id":"w1:t2","label":"Fix login","pane_count":1,"workspace_id":"w1","agent_status":"idle"},
    {"tab_id":"w1:t3","label":"htop","pane_count":2,"workspace_id":"w1","agent_status":"idle"}],
  "panes":[
    {"pane_id":"p1","tab_id":"w1:t1","cwd":"$SB/api"},
    {"pane_id":"p2","tab_id":"w1:t2","cwd":"$SB/api","agent":"claude","agent_status":"idle",
     "revision":1,"terminal_title":"Fix login"},
    {"pane_id":"p3","tab_id":"w1:t3","cwd":"$SB/api"},
    {"pane_id":"p4","tab_id":"w1:t3","cwd":"$SB/api","agent":"claude","agent_status":"idle",
     "terminal_title":"Write docs"}],
  "agents":[{"pane_id":"p2","agent":"claude","agent_status":"idle","state_change_seq":1}],
  "layouts":[
    {"tab_id":"w1:t1","focused_pane_id":"p1"},
    {"tab_id":"w1:t2","focused_pane_id":"p2"},
    {"tab_id":"w1:t3","focused_pane_id":"p3"}]}}}
JSON
  : >"$HERDR_MOCK_LOG"
  /usr/bin/env bash "$ENGINE" tab.focused
  check "the starting names are right" "" "$(log)"
}
teardown() { rm -rf "$SB" 2>/dev/null || true; }

# ---- an agent starting to work is not worth a pass, any other event is ----
setup
runs p1 nvim
edit "(.workspaces[0], .tabs[1], .panes[1], .agents[0]).agent_status = \"working\"
  | .panes[1].terminal_title = \"${SPINNER}Fix login\" | .panes[1].revision = 2
  | .agents[0].state_change_seq = 2"
status_event
check "a status change alone runs no pass" "" "$(log)"
/usr/bin/env bash "$ENGINE" pane.focused
check "any other event still runs one" "$RAN" "$(log)"
teardown

# ---- the nearest changes that do need one ----
# changed <what> <expected log>: a status event right after the change.
changed() { status_event; check "$1" "$2" "$(log)"; teardown; }

setup; edit '.panes[1].terminal_title = "Fix logout"'
changed "a new agent title renames the tab" "tab rename w1:t2 Fix logout"

setup; printf 'ref: refs/heads/oauth\n' >"$SB/api/.git/HEAD"
changed "a branch switch renames the tabs in that repository" "tab rename w1:t1 oauth${SEP}zsh
tab rename w1:t2 oauth${SEP}Fix login
tab rename w1:t3 oauth${SEP}htop"

setup; edit '.panes[3].agent_status = "working"'
changed "an agent at work in a split takes the tab's name" "tab rename w1:t3 Write docs"

setup; printf 'AUTO_INDEX_TABS=1\n' >"$SB/config.sh"
changed "a config edit applies" "tab rename w1:t1 [1] zsh
tab rename w1:t2 [2] Fix login
tab rename w1:t3 [3] htop"

setup; runs p1 nvim; edit '.panes[1].added_by_a_later_herdr = true'
changed "a field nobody listed counts as a change" "$RAN"

# herdr's own files: the sidebar's directory for a workspace is only in there.
setup; runs p1 nvim; printf '{"workspaces":[{"id":"w1","identity_cwd":"%s/api"}]}' "$SB" >"$SB/session.json"
changed "herdr saving its session counts as a change" "$RAN"

setup; runs p1 nvim; printf 'agent_panel_sort = "priority"\n' >"$HERDR_CONFIG_FILE"
changed "re-sorting the agent panel counts as a change" "$RAN"

# ---- what a pass left undone is the next event's, changed or not ----
setup; runs p1 nvim
HERDR_MOCK_FAIL_RENAME=1 /usr/bin/env bash "$ENGINE" pane.focused
: >"$HERDR_MOCK_LOG"
changed "a failed rename is tried again" "$RAN"

setup; rm "$HERDR_MOCK_DIR/procinfo_p1.json"
/usr/bin/env bash "$ENGINE" pane.focused; runs p1 nvim
changed "a program that could not be read is asked for again" "$RAN"

# The shell hook reads the same program, and gives up on the same answer.
setup; rm "$HERDR_MOCK_DIR/procinfo_p1.json"
HERDR_TAB_ID=w1:t1 HERDR_PANE_ID=p1 /usr/bin/env bash "$ENGINE" preexec l shell; runs p1 nvim
changed "a program the shell hook could not read is asked for again" "$RAN"

# The rename lands and the record of it does not, for want of a temporary file.
setup; edit '.tabs[0].label = ""'
mkdir "$SB/bin"; printf '#!/bin/sh\nexit 1\n' >"$SB/bin/mktemp"; chmod +x "$SB/bin/mktemp"
runs p1 nvim; PATH="$SB/bin:$PATH" status_event
: >"$HERDR_MOCK_LOG"; status_event
check "a failed state write is tried again" "nvim" "$(jq -r '."w1:t1".auto' "$STORE/state.json")"
teardown

setup; runs p1 nvim; : >"$STORE/rerun"
changed "another event's waiting request gets its pass" "$RAN"

# The agent's title says nothing, so its name comes out of its transcript, which
# changes without the snapshot saying so.
setup
ID=647693ed-d633-4871-b7ee-5f5e4b5728ea
mkdir -p "$CLAUDE_CONFIG_DIR/projects/x"
say() { printf '{"type":"ai-title","aiTitle":"%s"}\n' "$1" >>"$CLAUDE_CONFIG_DIR/projects/x/$ID.jsonl"; }
say "Fix login"
edit ".panes[1].terminal_title = \"Claude Code\" | .panes[1].agent_session.value = \"$ID\""
status_event; say "Fix logout"
changed "a name out of a transcript is read again" "tab rename w1:t2 Fix logout"

# Killed while it samples a program, with the lock left to go stale behind it.
setup; runs p1 nvim
cat >"$SB/slow" <<SH
#!/bin/sh
if [ "\$2" = process-info ]; then : >"$SB/sampling"; exec sleep 5; fi
exec "$MOCK" "\$@"
SH
chmod +x "$SB/slow"
HERDR_BIN_PATH="$SB/slow" /usr/bin/env bash "$ENGINE" pane.focused & pid=$!
for _ in $(seq 200); do [ -f "$SB/sampling" ] && break; sleep 0.05; done
{ kill -9 "$pid"; wait "$pid"; } 2>/dev/null
touch -t 202001010000 "$STORE/lock"
changed "a killed pass is run again" "$RAN"

t_summary
