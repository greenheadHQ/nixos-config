# tests/suites/claude-remote-control-maint.sh — Claude Remote Control fixtures
# shellcheck shell=bash
# shellcheck disable=SC1091,SC2016,SC2030,SC2031,SC2034,SC2154,SC2164
# shellcheck source=../lib/claude-remote-control-fixtures.sh
. "$SCRIPT_DIR/lib/claude-remote-control-fixtures.sh"

test_claude_remote_control_recovery_doc_propagates_candidate_failures() {
  local sandbox
  sandbox="$(new_sandbox)"
  # 문서의 실제 블록만 실행하며 RC 호출은 전부 합성 상태를 쓰는 대역으로 제한한다.
  python3 - "$REPO_ROOT" "$sandbox" <<'PY'
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

repo, sandbox = map(Path, sys.argv[1:])
document = (repo / ".claude/skills/managing-claude-rc/references/recovery.md").read_text()
blocks = re.findall(r"```bash\n(.*?)\n```", document, re.S)
candidates = [block for block in blocks if block.startswith('approval="$(')]
assert len(candidates) == 1, "승인 후보 생성 블록은 하나여야 합니다"
snippet = candidates[0] + '''
fixture_rc=$?
printf 'APPROVAL_JSON=%s\\n' "${approval-}"
exit "$fixture_rc"
'''
pending = "deferred-restart-confirmation"
instances = [
    {"action": pending, "path": "/fixture/projects/b", "runningVersion": "old-b", "desiredVersion": "new"},
    {"action": "healthy", "path": "/fixture/projects/healthy", "runningVersion": "new", "desiredVersion": "new"},
    {"action": pending, "path": "/fixture/projects/a", "runningVersion": "old-a", "desiredVersion": "new"},
]
valid = {"action": "completed", "exitCode": 0, "instances": instances}
expected = [{key: item[key] for key in ("path", "runningVersion", "desiredVersion")}
            for item in reversed(instances) if item["action"] == pending]
cases = [
    ("success", valid, 0, 0, True),
    ("empty", {**valid, "instances": []}, 0, 0, False),
    ("snapshot-command-failed", valid, 42, 0, False),
    ("invalid-json", "{invalid", 0, 0, False),
    ("failed-snapshot", {**valid, "action": "failed"}, 0, 0, False),
    ("nonzero-snapshot", {**valid, "exitCode": 1}, 0, 0, False),
    ("candidate-extraction-failed", {**valid, "instances": 7}, 0, 0, False),
    ("missing-snapshot", None, 0, 0, False),
    ("list-command-failed", valid, 0, 43, False),
]
shells = [
    ("zsh", ["-f", "-c"]),
    ("zsh", ["-f", "-i", "-c"]),
    ("bash", ["--noprofile", "--norc", "-c"]),
]
for shell_index, (shell, flags) in enumerate(shells):
    executable = shutil.which(shell)
    assert executable, f"필수 셸이 없습니다: {shell}"
    for name, snapshot, maint_rc, list_rc, succeeds in cases:
        root = sandbox / f"{shell_index}-{name}"
        home = root / "home"
        state = home / ".local/state/claude-rc"
        bin_dir = root / "bin"
        state.mkdir(parents=True)
        bin_dir.mkdir()
        source = root / "snapshot.json"
        if snapshot is not None:
            source.write_text(snapshot if isinstance(snapshot, str) else json.dumps(snapshot))
        # 정상 snapshot이 있어도 이번 생성 명령이 실패하면 사용하지 않아야 한다.
        (state / "status.json").write_text(json.dumps(valid))
        (bin_dir / "claude-rc-maint").write_text('''#!/bin/sh
[ "$CLAUDE_RC_DRIFT_POLICY" = defer ] && [ "$1" = ensure ] || exit 98
printf 'defer ensure\\n' >> "$FIXTURE_CALLS"
if [ -f "$FIXTURE_SNAPSHOT" ]; then
  cp "$FIXTURE_SNAPSHOT" "$HOME/.local/state/claude-rc/status.json" || exit 97
else
  rm -f "$HOME/.local/state/claude-rc/status.json" || exit 97
fi
exit "$FIXTURE_MAINT_RC"
''')
        (bin_dir / "claude-rc").write_text('''#!/bin/sh
[ "$1" = ls ] || exit 98
printf 'ls\\n' >> "$FIXTURE_CALLS"
exit "$FIXTURE_LIST_RC"
''')
        for stub in bin_dir.iterdir():
            stub.chmod(0o700)
        calls = root / "calls"
        # 호출 셸의 초기화 파일·exported function이 대역 명령을 우회하지 않게 한다.
        inherited = {key: value for key, value in os.environ.items()
                     if key not in {"BASH_ENV", "ENV", "ZDOTDIR", "SHELLOPTS", "BASHOPTS"}
                     and not key.startswith("BASH_FUNC_")}
        environment = {**inherited, "HOME": str(home), "ZDOTDIR": str(home),
                       "PATH": f"{bin_dir}:{os.environ['PATH']}",
                       "FIXTURE_SNAPSHOT": str(source), "FIXTURE_CALLS": str(calls),
                       "FIXTURE_MAINT_RC": str(maint_rc), "FIXTURE_LIST_RC": str(list_rc)}
        result = subprocess.run([executable, *flags, snippet], env=environment,
                                capture_output=True, text=True, timeout=20)
        label = f"{shell} {' '.join(flags)} / {name}"
        approval_lines = [line.removeprefix("APPROVAL_JSON=") for line in result.stdout.splitlines()
                          if line.startswith("APPROVAL_JSON=")]
        assert len(approval_lines) == 1, f"{label}: 후보 결과를 확인할 수 없습니다"
        if succeeds:
            assert result.returncode == 0, f"{label}: 정상 후보 생성이 실패했습니다"
            assert json.loads(approval_lines[0]) == expected, f"{label}: 승인 후보가 다릅니다"
        else:
            assert result.returncode != 0, f"{label}: 실패 또는 후보 없음이 성공으로 바뀌었습니다"
            assert approval_lines == [""], f"{label}: 실패한 승인 후보가 남았습니다"
        if name == "empty":
            assert "재시작 후보가 없습니다" in result.stderr, f"{label}: 후보 없음 안내가 없습니다"
        if maint_rc or list_rc:
            assert result.returncode == (maint_rc or list_rc), f"{label}: 원래 종료 코드가 바뀌었습니다"
        expected_calls = ["defer ensure", "ls"] if name in ("success", "list-command-failed") else ["defer ensure"]
        assert calls.read_text().splitlines() == expected_calls, f"{label}: 실패 뒤 다음 단계가 실행됐습니다"
print("복구 문서: 셸 3개 × 상태 9개 통과")
PY
}

test_claude_remote_control_maint_rejects_joined_managed_argv_decoy() {
  local sandbox repo slug lock_path lock_pid status rc lock_remained_held
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  _claude_rc_install_running_server_mocks
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "same-dir" "null" "bypassPermissions" "manual"
  slug="$(_claude_rc_slug "$repo")"
  mkdir -p "$CLAUDE_RC_STATE/$slug"
  lock_path="$CLAUDE_RC_STATE/$slug/lock"

  _claude_rc_acquire_synthetic_lock "$lock_path" "joined-argv"
  lock_pid="$CLAUDE_RC_SYNTHETIC_LOCK_PID"
  _claude_rc_write_pid_argv_fixture 6262 \
    claude 'remote-control --no-create-session-in-dir' \
    --spawn same-dir --permission-mode bypassPermissions
  _claude_rc_write_pid_argv_fixture 6261 \
    flock -n "$lock_path" claude 'remote-control --no-create-session-in-dir' \
    --spawn same-dir --permission-mode bypassPermissions

  rc=0
  FAKE_SERVER_CWD="$repo" \
  FAKE_SERVER_EXE="$CLAUDE_RC_VERSIONS/claude-old" \
  FAKE_SERVER_LOCK_PATH="$lock_path" \
  FAKE_SERVER_FLOCK_EXE="$CLAUDE_RC_REAL_FLOCK" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || rc=$?
  lock_remained_held=false
  if ! "$CLAUDE_RC_FAKE_BIN/flock" -n "$lock_path" true; then
    lock_remained_held=true
  fi
  _claude_rc_release_synthetic_lock "$lock_pid"

  [ "$rc" -ne 0 ] || fail "joined managed tokens in one argv element must be rejected"
  [ "$lock_remained_held" = true ] || fail "joined-argv decoy lock holder must not be disturbed"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .instances[0].action == "no-server-process"
    and .instances[0].processState == "unknown"
    and .instances[0].runningVersion == ""
  ' <<<"$status" >/dev/null || fail "joined-argv decoy status mismatch: $status"
}

test_claude_remote_control_maint_rejects_unmanaged_same_cwd_server() {
  local sandbox repo status rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  _claude_rc_install_unmanaged_process_mocks

  rc=0
  FAKE_UNMANAGED_CWD="$repo"
  FAKE_UNMANAGED_EXE="$CLAUDE_RC_SERVER_EXE"
  _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || rc=$?
  unset FAKE_UNMANAGED_CWD FAKE_UNMANAGED_EXE
  [ "$rc" -ne 0 ] || fail "maint should fail when unmanaged same-cwd server exists"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .exitCode != 0
    and .instances[0].action == "unmanaged-server-present"
  ' <<<"$status" >/dev/null || fail "unmanaged status mismatch: $status"
  [ ! -s "$CLAUDE_RC_LOG" ] || fail "maint unmanaged guard must not start claude: $(cat "$CLAUDE_RC_LOG")"
}

test_claude_remote_control_maint_reports_missing_path_with_live_lock() {
  local sandbox repo slug lock_path lock_pid status rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  slug="$(_claude_rc_slug "$repo")"
  mkdir -p "$CLAUDE_RC_STATE/$slug"
  lock_path="$CLAUDE_RC_STATE/$slug/lock"
  _claude_rc_acquire_synthetic_lock "$lock_path" "missing path with live lock"
  lock_pid="$CLAUDE_RC_SYNTHETIC_LOCK_PID"
  rm -rf "$repo"

  rc=0
  _claude_rc_run_maint "$sandbox" bash "$(_claude_rc_maint_script)" ensure \
    >/dev/null 2>&1 || rc=$?
  _claude_rc_release_synthetic_lock "$lock_pid"

  [ "$rc" -ne 0 ] || fail "missing path with held lock must fail closed"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .exitCode != 0
    and .instances[0].action == "path-missing-lock-held"
    and .instances[0].processState == "unknown"
    and .instances[0].runningVersion == ""
  ' <<<"$status" >/dev/null || fail "missing-path held-lock status mismatch: $status"
}

test_claude_remote_control_maint_propagates_result_write_failure() (
  local sandbox missing maint out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  missing="$sandbox/missing"
  maint="$(_claude_rc_maint_script)"
  _claude_rc_install_results_write_failure_mktemp
  export CLAUDE_RC_DECLARED_INSTANCES
  CLAUDE_RC_DECLARED_INSTANCES="$(
    jq -nc --arg path "$missing" \
      '[{path:$path,spawn:"worktree",capacity:null,permissionMode:"bypassPermissions"}]'
  )"

  rc=0
  out="$(_claude_rc_run_maint "$sandbox" "$maint" ensure 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] \
    || fail "result write failure must make ensure fail: $out"
)

test_claude_remote_control_maint_propagates_status_write_failure() (
  local sandbox repo maint out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  maint="$(_claude_rc_maint_script)"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  _claude_rc_install_status_write_failure_mktemp
  : > "$CLAUDE_RC_HOLD_FILE"

  rc=0
  out="$(_claude_rc_run_maint "$repo" bash "$maint" ensure 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "final status write failure must make ensure fail: $out"
  assert_contains "$out" "failed to write final status"
  [ ! -e "$CLAUDE_RC_STATE/status.json" ] \
    || fail "failed final status write unexpectedly published status.json"

  _claude_rc_release_server "$repo"
)

test_claude_remote_control_start_failure_preserves_unknown_state() {
  local sandbox repo status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  _claude_rc_install_launch_pid_failure_mktemp

  rc=0
  out="$(_claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "launcher setup failure must fail ensure: $out"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .instances[0].action == "start-failed"
    and .instances[0].processState == "unknown"
  ' <<<"$status" >/dev/null \
    || fail "unverified launch failure must preserve unknown state: $status"
}

# 로그인이 풀린 bridge는 재시도로 살아나지 않는다. start-failed로 뭉뚱그리면 30분마다 같은
# "핸드셰이크 확인 실패" 알림만 오고 원인은 server.log를 열어야 보였다 (2026-09 MiniPC).
test_claude_remote_control_maint_start_classifies_login_required() {
  local sandbox repo status out rc lock_path needle
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  _claude_rc_make_alerting "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"

  rc=0
  out="$(_claude_rc_run_maint "$repo" env \
    STARTED_IDENTITY_POLL_ATTEMPTS=2 \
    STARTED_IDENTITY_POLL_INTERVAL_SECONDS=0.01 \
    FAKE_CLAUDE_RC=1 \
    FAKE_CLAUDE_ERR="$(_claude_rc_login_error_text)" \
    CLAUDE_RC_ALERT_HOST=test-host \
    ALERT_LOG="$CLAUDE_RC_ALERT_LOG" \
    SERVICE_LIB="$CLAUDE_RC_SERVICE_LIB" \
    PUSHOVER_CRED_FILE="$CLAUDE_RC_PUSHOVER_CRED" \
    bash "$(_claude_rc_maint_script)" ensure 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "login failure must fail ensure: $out"
  assert_contains "$out" "start failed; Claude login required: $repo"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and (.instances | length == 1)
    and .instances[0].action == "login-required"
    and .instances[0].processState == "unknown"
    and .instances[0].runningVersion == ""
  ' <<<"$status" >/dev/null \
    || fail "login failure must be classified separately from start-failed: $status"
  for needle in \
    "Claude 원격 제어 재로그인 필요 · test-host" \
    "• $repo: login-required" \
    "원인: 재로그인 필요 — claude.ai 로그인 자격이 없거나 거부돼" \
    "조치: test-host에서 'claude auth login'"; do
    grep -Fq -- "$needle" "$CLAUDE_RC_ALERT_LOG" \
      || fail "login alert missing '$needle': $(cat "$CLAUDE_RC_ALERT_LOG")"
  done
  lock_path="$CLAUDE_RC_STATE/$(_claude_rc_slug "$repo")/lock"
  "$CLAUDE_RC_REAL_FLOCK" -n "$lock_path" true \
    || fail "login failure must not leave the instance lock held: $out"
}

# server.log는 append-only라 과거 실행의 로그인 오류가 남아 있다. 그 흔적으로 이번의 다른
# 실패를 login-required로 오분류하면 재로그인해도 풀리지 않는 알림이 된다.
test_claude_remote_control_maint_start_ignores_stale_login_error() {
  local sandbox repo slug status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  slug="$(_claude_rc_slug "$repo")"
  mkdir -p "$CLAUDE_RC_STATE/$slug"
  _claude_rc_login_error_text >"$CLAUDE_RC_STATE/$slug/server.log"

  rc=0
  out="$(_claude_rc_run_maint "$repo" env \
    STARTED_IDENTITY_POLL_ATTEMPTS=2 \
    STARTED_IDENTITY_POLL_INTERVAL_SECONDS=0.01 \
    FAKE_CLAUDE_RC=1 \
    FAKE_CLAUDE_ERR="fake claude failure" \
    bash "$(_claude_rc_maint_script)" ensure 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "generic launch failure must fail ensure: $out"
  grep -Fq "fake claude failure" "$CLAUDE_RC_STATE/$slug/server.log" \
    || fail "fixture launch did not reach the fake claude: $(cat "$CLAUDE_RC_STATE/$slug/server.log")"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '.instances[0].action == "start-failed"' <<<"$status" >/dev/null \
    || fail "stale login error must not classify a new failure: $status"
}

test_claude_remote_control_login_required_log_scan_uses_attempt_bytes() (
  local sandbox log offset
  # shellcheck source=/dev/null
  source "$(_claude_rc_maint_script)"
  sandbox="$(new_sandbox)"
  log="$sandbox/server.log"

  if server_log_reports_login_required "$log" 0; then
    fail "missing log must not report login required"
  fi
  _claude_rc_login_error_text >"$log"
  server_log_reports_login_required "$log" 0 \
    || fail "login error written by this attempt must be detected"
  offset="$(log_size_bytes "$log")"
  printf 'fake claude failure\n' >>"$log"
  if server_log_reports_login_required "$log" "$offset"; then
    fail "login error before the attempt offset must be ignored"
  fi
  # 기준점 뒤 회전으로 파일이 줄었으면 새 파일 전체가 이번 시도의 출력이다.
  _claude_rc_login_error_text >"$log"
  server_log_reports_login_required "$log" $((offset * 10)) \
    || fail "rotated log must be scanned from the beginning"
  # 실행 중 401로 끊긴 bridge도 같은 안내를 붙인다.
  printf '%s\n' 'Error: Poll: Authentication failed (401): OAuth access token has expired. Re-authenticate to continue.. Remote Control is only available with claude.ai subscriptions. Please use `/login` to sign in with your claude.ai account.' >"$log"
  server_log_reports_login_required "$log" 0 \
    || fail "401 bridge error must be detected"
)

test_claude_remote_control_slug_uses_hash_for_same_basename() {
  local sandbox repo_a repo_b slug_a slug_b status
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo_a="$sandbox/a/project"
  repo_b="$sandbox/b/project"
  _claude_rc_make_repo "$repo_a" "$CLAUDE_RC_HOME"
  _claude_rc_make_repo "$repo_b" "$CLAUDE_RC_HOME"
  : > "$CLAUDE_RC_HOLD_FILE"

  _claude_rc_run "$repo_a" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  _claude_rc_run "$repo_b" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  slug_a="$(_claude_rc_slug "$repo_a")"
  slug_b="$(_claude_rc_slug "$repo_b")"
  [ "$slug_a" != "$slug_b" ] || fail "same basename paths should produce distinct slugs"
  [ -d "$CLAUDE_RC_STATE/$slug_a" ] || fail "missing state dir for $repo_a"
  [ -d "$CLAUDE_RC_STATE/$slug_b" ] || fail "missing state dir for $repo_b"
  status="$(cat "$CLAUDE_RC_STATE/instances.json")"
  jq -e --arg a "$repo_a" --arg b "$repo_b" '.instances | has($a) and has($b)' <<<"$status" >/dev/null \
    || fail "both same-basename repos should be registered: $status"

  rm -f "$CLAUDE_RC_HOLD_FILE"
  _claude_rc_wait_lock_free "$CLAUDE_RC_STATE/$slug_a/lock" || fail "repo_a lock remained held"
  _claude_rc_wait_lock_free "$CLAUDE_RC_STATE/$slug_b/lock" || fail "repo_b lock remained held"
}

test_claude_remote_control_cleanup_removes_only_orphan_worktrees() {
  local sandbox repo live_dir orphan_dir
  sandbox="$(_claude_rc_new_sandbox)"
  repo="$sandbox/repo"
  create_git_fixture_repo "$repo"
  _claude_rc_setup "$sandbox"
  live_dir="$repo/.claude/worktrees/feature_one"
  orphan_dir="$repo/.claude/worktrees/orphan_one"
  mkdir -p "$orphan_dir"

  _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" cleanup >/dev/null
  [ -d "$live_dir" ] || fail "registered worktree should be preserved"
  [ ! -e "$orphan_dir" ] || fail "orphan worktree dir should be removed"
}

# git이 기록한 등록 상태를 NUL 경계 그대로 읽는다: 등록돼 있고 디렉터리가 살아 있으면
# live, 등록은 남았지만 git이 prunable로 보면 prunable, 목록에 없으면 missing.
# cleanup은 prune을 목록 조회보다 먼저 하므로, 잘못 지운 등록 worktree는 정리 직후
# 목록에서 사라지지 않고 prunable로 남는다.
_claude_rc_worktree_registration_state() {
  local repo="$1" expected="$2" field state=missing in_target=false
  while IFS= read -r -d '' field; do
    if [ "$in_target" = true ]; then
      case "$field" in
        '') break ;;
        prunable*) state=prunable ;;
      esac
    elif [ "$field" = "worktree $expected" ]; then
      in_target=true
      state=live
    fi
  done < <(
    HOME="$(dirname "$repo")/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
      git -C "$repo" worktree list --porcelain -z
  )
  printf '%s\n' "$state"
}

_claude_rc_install_rm_spy() {
  local log="$1" real_rm
  real_rm="$(_claude_rc_find_tool rm)" || fail "required test tool not found: rm"
  : >"$log"
  {
    printf '#!/usr/bin/env bash\nREAL_RM=%q\nRM_SPY_LOG=%q\n' "$real_rm" "$log"
    cat <<'EOS'
set -euo pipefail
printf '%s\n' "$*" >>"$RM_SPY_LOG"
exec "$REAL_RM" "$@"
EOS
  } >"$CLAUDE_RC_FAKE_BIN/rm"
  chmod +x "$CLAUDE_RC_FAKE_BIN/rm"
}

# 목록 조회(`worktree list`)만 대역 출력과 종료 상태로 바꾸고 나머지 git 호출은 그대로 넘긴다.
_claude_rc_install_worktree_list_stub() {
  local status="$1" payload="$2" real_git
  real_git="$(_claude_rc_find_tool git)" || fail "required test tool not found: git"
  {
    printf '#!/usr/bin/env bash\nREAL_GIT=%q\nSTUB_STATUS=%q\nSTUB_PAYLOAD=%q\n' \
      "$real_git" "$status" "$payload"
    cat <<'EOS'
set -euo pipefail
prev=""
for arg in "$@"; do
  if [ "$prev" = worktree ] && [ "$arg" = list ]; then
    cat "$STUB_PAYLOAD"
    [ "$STUB_STATUS" -eq 0 ] || echo "fatal: synthetic worktree list failure" >&2
    exit "$STUB_STATUS"
  fi
  prev="$arg"
done
exec "$REAL_GIT" "$@"
EOS
  } >"$CLAUDE_RC_FAKE_BIN/git"
  chmod +x "$CLAUDE_RC_FAKE_BIN/git"
}

# 등록 worktree(feature_one)에 표식을 두고 rm 대역을 설치한 뒤, 정상 목록으로 한 번
# 정리해 orphan 삭제가 이 rm 대역을 거친다는 것을 먼저 보인다. 이후 guard 단언의
# "삭제 0회"가 대역이 연결되지 않아서 나온 값이 아님을 보장하기 위한 것이다.
_claude_rc_cleanup_guard_fixture() {
  local sandbox="$1" repo wt_root
  repo="$sandbox/repo"
  wt_root="$repo/.claude/worktrees"
  create_git_fixture_repo "$repo"
  _claude_rc_setup "$sandbox"
  CLAUDE_RC_RM_SPY_LOG="$sandbox/rm-calls.log"
  _claude_rc_install_rm_spy "$CLAUDE_RC_RM_SPY_LOG"
  printf 'marker:feature_one\n' >"$wt_root/feature_one/marker.txt"
  mkdir "$wt_root/orphan_control"

  _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" cleanup >/dev/null
  [ ! -e "$wt_root/orphan_control" ] || fail "control orphan dir should be removed"
  [ "$(_claude_rc_rm_calls_under "$wt_root/")" = 1 ] \
    || fail "control orphan removal should go through the rm spy: $(cat "$CLAUDE_RC_RM_SPY_LOG")"
  : >"$CLAUDE_RC_RM_SPY_LOG"
}

_claude_rc_rm_calls_under() {
  grep -cF -- "$1" "$CLAUDE_RC_RM_SPY_LOG" || true
}

_claude_rc_assert_cleanup_guard_kept_everything() {
  local repo="$1" label="$2" wt_root
  wt_root="$repo/.claude/worktrees"
  [ -d "$wt_root/orphan_guard" ] || fail "$label: orphan dir must survive a skipped sweep"
  [ "$(cat "$wt_root/feature_one/marker.txt")" = "marker:feature_one" ] \
    || fail "$label: registered worktree marker must survive"
  [ "$(_claude_rc_worktree_registration_state "$repo" "$wt_root/feature_one")" = live ] \
    || fail "$label: registered worktree must stay live"
  [ "$(_claude_rc_rm_calls_under "$wt_root/")" = 0 ] \
    || fail "$label: no rm under worktrees expected: $(cat "$CLAUDE_RC_RM_SPY_LOG")"
}

test_claude_remote_control_cleanup_preserves_special_character_worktrees() {
  local sandbox repo wt_root path i
  local -a names markers
  sandbox="$(_claude_rc_new_sandbox)"
  repo="$sandbox/repo"
  wt_root="$repo/.claude/worktrees"
  create_git_fixture_repo "$repo"
  _claude_rc_setup "$sandbox"
  names=(
    "feature_one"
    "with space"
    "한글-작업"
    $'tab\there'
    "quote'and\"double"
    'back\slash'
    $'new\nline'
    $'trailing-newline\n'
  )
  markers=(
    "marker:plain"
    "marker:space"
    "marker:hangul"
    "marker:tab"
    "marker:quotes"
    "marker:backslash"
    "marker:newline"
    "marker:trailing-newline"
  )
  for ((i = 0; i < ${#names[@]}; i++)); do
    path="$wt_root/${names[$i]}"
    if [ "$i" -gt 0 ]; then
      add_fixture_worktree "$repo" "$path" "special-$i" || fail "fixture worktree add failed: ${names[$i]}"
    fi
    printf '%s\n' "${markers[$i]}" >"$path/marker.txt"
    [ "$(_claude_rc_worktree_registration_state "$repo" "$path")" = live ] \
      || fail "fixture worktree should be registered before cleanup: ${names[$i]}"
  done
  mkdir "$wt_root/orphan_empty"

  _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" cleanup >/dev/null

  [ ! -e "$wt_root/orphan_empty" ] || fail "unregistered empty orphan dir should be removed"
  for ((i = 0; i < ${#names[@]}; i++)); do
    path="$wt_root/${names[$i]}"
    [ -d "$path" ] || fail "registered worktree dir removed: ${names[$i]}"
    [ "$(cat "$path/marker.txt")" = "${markers[$i]}" ] \
      || fail "untracked marker changed or removed: ${names[$i]}"
    [ "$(_claude_rc_worktree_registration_state "$repo" "$path")" = live ] \
      || fail "registered worktree should stay live: ${names[$i]}"
  done
}

# 등록 worktree는 `.claude/worktrees` 아래 여러 단계 깊이에 있을 수 있다. cleanup은 첫
# 단계 디렉터리만 보므로, 등록 worktree를 품은 디렉터리는 그 안의 미등록 잔재까지 통째로
# 남기고 어떤 등록 worktree도 품지 않은 디렉터리만 지운다.
test_claude_remote_control_cleanup_preserves_nested_worktrees() {
  local sandbox repo wt_root rel path i
  local -a live_rels kept_rels removed_rels
  sandbox="$(_claude_rc_new_sandbox)"
  repo="$sandbox/repo"
  wt_root="$repo/.claude/worktrees"
  create_git_fixture_repo "$repo"
  _claude_rc_setup "$sandbox"
  live_rels=(
    "feature_one"
    "feat/x"
    "deep/a/b"
    "with space/inner"
    $'new\nline/inner'
    $'trailing-newline\n/inner'
    "gx/y"
  )
  kept_rels=("feat/junk" "deep/a/junk" "deep/stray")
  # `fea`는 `feat`의 문자열 접두사, `g*`는 패턴으로 읽으면 `gx`와 맞는 이름이다.
  removed_rels=("orphan_one" "fea" 'g*' $'orphan\nline' "orphan space/inner")
  for ((i = 0; i < ${#live_rels[@]}; i++)); do
    path="$wt_root/${live_rels[$i]}"
    if [ "$i" -gt 0 ]; then
      add_fixture_worktree "$repo" "$path" "nested-$i" || fail "fixture worktree add failed: ${live_rels[$i]}"
    fi
    printf 'marker:%s\n' "${live_rels[$i]}" >"$path/marker.txt"
    [ "$(_claude_rc_worktree_registration_state "$repo" "$path")" = live ] \
      || fail "fixture worktree should be registered before cleanup: ${live_rels[$i]}"
  done
  for rel in "${kept_rels[@]}" "${removed_rels[@]}"; do
    mkdir -p "$wt_root/$rel"
    printf 'marker:%s\n' "$rel" >"$wt_root/$rel/marker.txt"
  done

  _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" cleanup >/dev/null

  for rel in "${live_rels[@]}"; do
    path="$wt_root/$rel"
    [ -d "$path" ] || fail "registered worktree dir removed: $rel"
    [ "$(cat "$path/marker.txt")" = "marker:$rel" ] || fail "untracked marker changed or removed: $rel"
    [ "$(_claude_rc_worktree_registration_state "$repo" "$path")" = live ] \
      || fail "registered worktree should stay live: $rel"
  done
  for rel in "${kept_rels[@]}"; do
    [ "$(cat "$wt_root/$rel/marker.txt")" = "marker:$rel" ] \
      || fail "stray dir inside a registered worktree's ancestor should be kept: $rel"
  done
  for rel in "${removed_rels[@]}"; do
    [ ! -e "$wt_root/${rel%%/*}" ] || fail "orphan dir holding no registered worktree should be removed: $rel"
  done
}

# 목록에 적힌 경로가 심링크나 `..`를 거쳐도 실제 위치로 풀어 조상을 판정한다.
test_claude_remote_control_cleanup_resolves_nested_worktree_paths() {
  local sandbox repo wt_root payload head rel
  sandbox="$(_claude_rc_new_sandbox)"
  repo="$sandbox/repo"
  wt_root="$repo/.claude/worktrees"
  create_git_fixture_repo "$repo"
  _claude_rc_setup "$sandbox"
  ln -s "$repo" "$sandbox/repo-link"
  for rel in "lnk/x" "dot/y" "orphan_one"; do
    mkdir -p "$wt_root/$rel"
    printf 'marker:%s\n' "$rel" >"$wt_root/$rel/marker.txt"
  done
  head="HEAD 0000000000000000000000000000000000000000"
  payload="$sandbox/list-payload"
  {
    printf 'worktree %s\0%s\0branch refs/heads/main\0\0' "$repo" "$head"
    printf 'worktree %s\0%s\0branch refs/heads/feature-one\0\0' "$wt_root/feature_one" "$head"
    printf 'worktree %s\0%s\0detached\0\0' "$sandbox/repo-link/.claude/worktrees/lnk/x" "$head"
    printf 'worktree %s\0%s\0detached\0\0' "$wt_root/feature_one/../dot/y" "$head"
  } >"$payload"
  _claude_rc_install_worktree_list_stub 0 "$payload"

  _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" cleanup >/dev/null

  for rel in "lnk/x" "dot/y"; do
    [ "$(cat "$wt_root/$rel/marker.txt")" = "marker:$rel" ] \
      || fail "worktree listed through a symlink or '..' should be preserved: $rel"
  done
  [ ! -e "$wt_root/orphan_one" ] || fail "orphan dir holding no registered worktree should be removed"
}

# 디렉터리를 가리키는 심링크 항목은 링크만 지우고 링크 대상은 건드리지 않는다.
test_claude_remote_control_cleanup_removes_symlink_entries_only() {
  local sandbox repo wt_root link
  sandbox="$(_claude_rc_new_sandbox)"
  repo="$sandbox/repo"
  wt_root="$repo/.claude/worktrees"
  create_git_fixture_repo "$repo"
  _claude_rc_setup "$sandbox"
  mkdir -p "$sandbox/external" "$wt_root/feature_one/src" "$wt_root/orphan_one"
  printf 'marker:external\n' >"$sandbox/external/keep.txt"
  printf 'marker:work\n' >"$wt_root/feature_one/src/work.txt"
  ln -s "$sandbox/external" "$wt_root/link"
  ln -s "$wt_root/feature_one/src" "$wt_root/current"

  _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" cleanup >/dev/null

  [ "$(cat "$sandbox/external/keep.txt" 2>/dev/null)" = "marker:external" ] \
    || fail "external symlink target must survive"
  [ "$(cat "$wt_root/feature_one/src/work.txt" 2>/dev/null)" = "marker:work" ] \
    || fail "registered worktree content behind a symlink must survive"
  [ "$(_claude_rc_worktree_registration_state "$repo" "$wt_root/feature_one")" = live ] \
    || fail "registered worktree should stay live"
  for link in link current; do
    if [ -L "$wt_root/$link" ] || [ -e "$wt_root/$link" ]; then
      fail "orphan symlink should be removed: $link"
    fi
  done
  [ ! -e "$wt_root/orphan_one" ] || fail "plain orphan dir should be removed"
}

# 잠긴 채 디렉터리가 옮겨진 등록처럼 실제 위치로 풀 수 없는 등록 경로는 적힌 그대로
# 조상을 판정한다. 그런 등록이 있어도 무관한 고아는 지운다.
test_claude_remote_control_cleanup_keeps_ancestors_of_unresolvable_worktrees() {
  local sandbox repo wt_root path
  sandbox="$(_claude_rc_new_sandbox)"
  repo="$sandbox/repo"
  wt_root="$repo/.claude/worktrees"
  create_git_fixture_repo "$repo"
  _claude_rc_setup "$sandbox"
  for path in "$wt_root/stale/x" "$sandbox/elsewhere/y"; do
    add_fixture_worktree "$repo" "$path" "locked-$(basename "$path")" \
      || fail "fixture worktree add failed: $path"
    lock_fixture_worktree "$repo" "$path" "fixture" || fail "fixture worktree lock failed: $path"
    mv "$path" "$sandbox/moved-$(basename "$path")"
  done
  # `stal`은 등록 경로 `stale/x`의 문자열 접두사다.
  mkdir -p "$wt_root/stale/junk" "$wt_root/stal" "$wt_root/orphan_one"
  printf 'marker:junk\n' >"$wt_root/stale/junk/marker.txt"

  _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" cleanup >/dev/null

  [ "$(cat "$wt_root/stale/junk/marker.txt" 2>/dev/null)" = "marker:junk" ] \
    || fail "ancestor of an unresolvable registered worktree should be kept"
  [ ! -e "$wt_root/stal" ] || fail "orphan sharing a string prefix with an unresolvable worktree should be removed"
  [ ! -e "$wt_root/orphan_one" ] || fail "unrelated unresolvable worktree must not block orphan removal"
}

test_claude_remote_control_cleanup_skips_sweep_when_worktree_list_fails() {
  local sandbox repo payload out rc
  sandbox="$(_claude_rc_new_sandbox)"
  repo="$sandbox/repo"
  _claude_rc_cleanup_guard_fixture "$sandbox"
  # 실패한 조회가 형식상 온전한 부분 목록(main만)을 내더라도 종료 상태로 막아야 한다.
  payload="$sandbox/list-payload"
  printf 'worktree %s\0HEAD 0000000000000000000000000000000000000000\0branch refs/heads/main\0\0' \
    "$repo" >"$payload"
  _claude_rc_install_worktree_list_stub 128 "$payload"
  mkdir "$repo/.claude/worktrees/orphan_guard"

  rc=0
  out="$(_claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" cleanup 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "cleanup must fail when worktree list fails: $out"
  assert_contains "$out" "git worktree list 실패 — orphan sweep 건너뜀"
  _claude_rc_assert_cleanup_guard_kept_everything "$repo" "list failure"
}

test_claude_remote_control_cleanup_skips_sweep_on_unparseable_worktree_list() {
  local sandbox repo payload out rc label main_record
  sandbox="$(_claude_rc_new_sandbox)"
  repo="$sandbox/repo"
  _claude_rc_cleanup_guard_fixture "$sandbox"
  payload="$sandbox/list-payload"
  # 온전한 main 레코드 하나. 이 뒤에서 목록이 끊기거나 어긋나면, 앞부분만으로는
  # 형식이 맞아 보여도 feature_one이 빠진 목록이 된다.
  main_record="worktree $repo"$'\n'"HEAD 0000000000000000000000000000000000000000"$'\n'"branch refs/heads/main"$'\n'$'\n'
  for label in nul-less truncated-field unterminated-record empty bad-header; do
    case "$label" in
      nul-less) printf '%s' "$main_record" >"$payload" ;;
      truncated-field)
        { printf '%s' "$main_record" | tr '\n' '\0'; printf 'worktree %s/.claude/work' "$repo"; } >"$payload"
        ;;
      unterminated-record)
        printf 'worktree %s\0HEAD 0000000000000000000000000000000000000000\0' "$repo" >"$payload"
        ;;
      empty) : >"$payload" ;;
      bad-header)
        { printf '%s' "$main_record" | tr '\n' '\0'; printf 'HEAD 0000000000000000000000000000000000000000\0\0'; } \
          >"$payload"
        ;;
    esac
    _claude_rc_install_worktree_list_stub 0 "$payload"
    mkdir -p "$repo/.claude/worktrees/orphan_guard"
    : >"$CLAUDE_RC_RM_SPY_LOG"

    rc=0
    out="$(_claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" cleanup 2>&1)" || rc=$?
    [ "$rc" -ne 0 ] || fail "$label: cleanup must fail on unparseable worktree list: $out"
    assert_contains "$out" "orphan sweep 건너뜀"
    _claude_rc_assert_cleanup_guard_kept_everything "$repo" "$label"
  done
}

test_claude_remote_control_maint_reconciles_declared_instances() {
  local sandbox declared_path manual_path payload status registered_at
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  declared_path="$sandbox/missing-project"
  payload="$(jq -n -c --arg path "$declared_path" '[{path: $path, spawn: "worktree", capacity: null, permissionMode: "bypassPermissions"}]')"

  CLAUDE_RC_DECLARED_INSTANCES="$payload" _claude_rc_run_maint "$sandbox" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  status="$(cat "$CLAUDE_RC_STATE/instances.json")"
  jq -e --arg path "$declared_path" '
    .instances[$path].source == "declared"
    and .instances[$path].spawn == "worktree"
    and .instances[$path].capacity == null
    and .instances[$path].permissionMode == "bypassPermissions"
  ' <<<"$status" >/dev/null || fail "declared seed schema mismatch: $status"
  registered_at="$(jq -r --arg path "$declared_path" '.instances[$path].registeredAt' <<<"$status")"

  payload="$(jq -n -c --arg path "$declared_path" '[{path: $path, spawn: "same-dir", capacity: 9, permissionMode: "plan"}]')"
  CLAUDE_RC_DECLARED_INSTANCES="$payload" _claude_rc_run_maint "$sandbox" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  status="$(cat "$CLAUDE_RC_STATE/instances.json")"
  jq -e --arg path "$declared_path" --arg registeredAt "$registered_at" '
    .instances[$path].source == "declared"
    and .instances[$path].spawn == "same-dir"
    and .instances[$path].capacity == 9
    and .instances[$path].permissionMode == "plan"
    and .instances[$path].registeredAt == $registeredAt
  ' <<<"$status" >/dev/null || fail "declared instance should reconcile to current declaration: $status"

  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  manual_path="$sandbox/manual-project"
  _claude_rc_write_instance "$manual_path" "same-dir" "9" "plan" "manual"
  payload="$(jq -n -c --arg path "$manual_path" '[{path: $path, spawn: "worktree", capacity: null, permissionMode: "bypassPermissions"}]')"
  CLAUDE_RC_DECLARED_INSTANCES="$payload" _claude_rc_run_maint "$sandbox" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  status="$(cat "$CLAUDE_RC_STATE/instances.json")"
  jq -e --arg path "$manual_path" '
    .instances[$path].source == "declared"
    and .instances[$path].spawn == "worktree"
    and .instances[$path].capacity == null
    and .instances[$path].permissionMode == "bypassPermissions"
  ' <<<"$status" >/dev/null || fail "declared path should override manual registry entry: $status"

  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  manual_path="$sandbox/manual-project"
  declared_path="$sandbox/declared-project"
  _claude_rc_write_instance "$manual_path" "same-dir" "9" "plan" "manual"
  payload="$(jq -n -c --arg path "$declared_path" '[{path: $path, spawn: "worktree", capacity: null, permissionMode: "bypassPermissions"}]')"
  CLAUDE_RC_DECLARED_INSTANCES="$payload" _claude_rc_run_maint "$sandbox" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  status="$(cat "$CLAUDE_RC_STATE/instances.json")"
  jq -e --arg path "$manual_path" --arg declared "$declared_path" '
    .instances[$path].source == "manual"
    and .instances[$path].spawn == "same-dir"
    and .instances[$path].capacity == 9
    and .instances[$path].permissionMode == "plan"
    and .instances[$declared].source == "declared"
  ' <<<"$status" >/dev/null || fail "undeclared manual instance should remain untouched: $status"
}

test_claude_remote_control_maint_uses_effective_spawn_for_drift_gate() {
  local sandbox repo slug lock_path lock_pid status mode
  local -a server_argv parent_argv

  for mode in explicit-spawn default-spawn
  do
    sandbox="$(_claude_rc_new_sandbox)"
    _claude_rc_setup "$sandbox"
    _claude_rc_install_running_server_mocks
    repo="$sandbox/repo"
    _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
    _claude_rc_write_instance "$repo" "same-dir" "null" "bypassPermissions" "manual"
    _claude_rc_make_recent_worktree_transcript "$repo"
    slug="$(_claude_rc_slug "$repo")"
    mkdir -p "$CLAUDE_RC_STATE/$slug"
    lock_path="$CLAUDE_RC_STATE/$slug/lock"

    _claude_rc_acquire_synthetic_lock "$lock_path" "effective spawn"
    lock_pid="$CLAUDE_RC_SYNTHETIC_LOCK_PID"
    if [ "$mode" = explicit-spawn ]; then
      server_argv=(claude remote-control --spawn worktree --permission-mode bypassPermissions --no-create-session-in-dir)
    else
      server_argv=(claude remote-control --permission-mode bypassPermissions --no-create-session-in-dir)
    fi
    parent_argv=(flock -n "$lock_path" "${server_argv[@]}")
    _claude_rc_write_pid_argv_fixture 6262 "${server_argv[@]}"
    _claude_rc_write_pid_argv_fixture 6261 "${parent_argv[@]}"

    CLAUDE_RC_DRIFT_POLICY=automatic \
    FAKE_SERVER_CWD="$repo" \
    FAKE_SERVER_EXE="$CLAUDE_RC_VERSIONS/claude-old" \
    FAKE_SERVER_LOCK_PATH="$lock_path" \
    FAKE_SERVER_FLOCK_EXE="$CLAUDE_RC_REAL_FLOCK" \
      _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null
    _claude_rc_release_synthetic_lock "$lock_pid"
    status="$(cat "$CLAUDE_RC_STATE/status.json")"
    jq -e '
      .action == "completed"
      and .instances[0].action == "deferred-active-sessions"
    ' <<<"$status" >/dev/null || fail "effective spawn drift gate mismatch for [$mode]: $status"
  done
}

test_claude_remote_control_maint_accepts_previous_generation_flock() {
  local family sandbox repo slug lock_path lock_pid status fake_hash previous_flock
  local -a server_argv parent_argv
  fake_hash="$(printf '%032d' 0)"
  for family in util-linux flock; do
    sandbox="$(_claude_rc_new_sandbox)"
    _claude_rc_setup "$sandbox"
    _claude_rc_install_running_server_mocks
    repo="$sandbox/repo"
    _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
    _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
    _claude_rc_make_recent_worktree_transcript "$repo"
    slug="$(_claude_rc_slug "$repo")"
    mkdir -p "$CLAUDE_RC_STATE/$slug"
    lock_path="$CLAUDE_RC_STATE/$slug/lock"
    previous_flock="/nix/store/${fake_hash}-${family}-0/bin/flock"
    [ "$previous_flock" != "$CLAUDE_RC_REAL_FLOCK" ] \
      || fail "previous-generation $family fixture must differ from the current runtime"

    _claude_rc_acquire_synthetic_lock "$lock_path" "previous-generation $family flock"
    lock_pid="$CLAUDE_RC_SYNTHETIC_LOCK_PID"
    server_argv=(claude remote-control --spawn worktree --permission-mode bypassPermissions --no-create-session-in-dir)
    parent_argv=(flock -n "$lock_path" "${server_argv[@]}")
    _claude_rc_write_pid_argv_fixture 6262 "${server_argv[@]}"
    _claude_rc_write_pid_argv_fixture 6261 "${parent_argv[@]}"

    CLAUDE_RC_DRIFT_POLICY=automatic \
    FAKE_SERVER_CWD="$repo" \
    FAKE_SERVER_EXE="$CLAUDE_RC_VERSIONS/claude-old" \
    FAKE_SERVER_LOCK_PATH="$lock_path" \
    FAKE_SERVER_FLOCK_EXE="$previous_flock" \
      _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null
    _claude_rc_release_synthetic_lock "$lock_pid"
    status="$(cat "$CLAUDE_RC_STATE/status.json")"
    jq -e '
      .action == "completed"
      and .instances[0].action == "deferred-active-sessions"
      and .instances[0].processState == "running"
    ' <<< "$status" >/dev/null \
      || fail "previous-generation $family flock lineage was not preserved: $status"
  done
}

test_claude_remote_control_maint_rejects_bridge_with_separate_lock_holder() {
  local mode sandbox repo slug lock_path lock_pid status rc lock_remained_held
  local flock_exe
  local -a server_argv parent_argv

  for mode in unlocked-target wrong-lock untrusted-flock; do
    sandbox="$(_claude_rc_new_sandbox)"
    _claude_rc_setup "$sandbox"
    _claude_rc_install_running_server_mocks
    repo="$sandbox/repo"
    _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
    _claude_rc_write_instance "$repo" "same-dir" "null" "bypassPermissions" "manual"
    slug="$(_claude_rc_slug "$repo")"
    mkdir -p "$CLAUDE_RC_STATE/$slug"
    lock_path="$CLAUDE_RC_STATE/$slug/lock"

    _claude_rc_acquire_synthetic_lock "$lock_path" "separate holder $mode"
    lock_pid="$CLAUDE_RC_SYNTHETIC_LOCK_PID"

    server_argv=(claude remote-control --spawn same-dir --permission-mode bypassPermissions --no-create-session-in-dir)
    flock_exe="$CLAUDE_RC_REAL_FLOCK"
    case "$mode" in
      unlocked-target) parent_argv=(flock -u "$lock_path" "${server_argv[@]}") ;;
      wrong-lock) parent_argv=(flock -n "$sandbox/other.lock" "${server_argv[@]}") ;;
      untrusted-flock)
        parent_argv=(flock -n "$lock_path" "${server_argv[@]}")
        flock_exe="$sandbox/untrusted/flock"
        ;;
    esac
    _claude_rc_write_pid_argv_fixture 6262 "${server_argv[@]}"
    _claude_rc_write_pid_argv_fixture 6261 "${parent_argv[@]}"

    rc=0
    FAKE_SERVER_CWD="$repo" \
    FAKE_SERVER_EXE="$CLAUDE_RC_VERSIONS/claude-old" \
    FAKE_SERVER_LOCK_PATH="$lock_path" \
    FAKE_SERVER_FLOCK_EXE="$flock_exe" \
      _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || rc=$?
    lock_remained_held=false
    if ! "$CLAUDE_RC_FAKE_BIN/flock" -n "$lock_path" true; then
      lock_remained_held=true
    fi
    _claude_rc_release_synthetic_lock "$lock_pid"

    [ "$rc" -ne 0 ] || fail "maint must reject unproven lock lineage: $mode"
    [ "$lock_remained_held" = true ] || fail "maint must not disturb separate lock holder: $mode"
    status="$(cat "$CLAUDE_RC_STATE/status.json")"
    jq -e '
      .action == "failed"
      and .instances[0].action == "no-server-process"
    ' <<<"$status" >/dev/null || fail "separate lock holder status mismatch ($mode): $status"
  done
}

_claude_rc_install_delayed_free_flock() {
  unlink "$CLAUDE_RC_FAKE_BIN/flock"
  {
    printf '#!/usr/bin/env bash\nREAL_FLOCK=%q\n' "$CLAUDE_RC_REAL_FLOCK"
    cat <<'EOS'
set -euo pipefail
if [ "$#" -eq 3 ] \
  && [ "$1" = "-n" ] \
  && [ -n "${FAKE_FLOCK_DELAY_PATH:-}" ] \
  && [ "$2" = "$FAKE_FLOCK_DELAY_PATH" ] \
  && [ "$3" = "true" ]; then
  if "$REAL_FLOCK" "$@"; then
    remaining=0
    if [ -f "${FAKE_FLOCK_DELAY_STATE:-}" ]; then
      remaining=$(cat "$FAKE_FLOCK_DELAY_STATE")
    fi
    if [ "${remaining:-0}" -gt 0 ]; then
      printf '%s\n' "$((remaining - 1))" > "$FAKE_FLOCK_DELAY_STATE"
      exit 1
    fi
    exit 0
  fi
  exit 1
fi
exec "$REAL_FLOCK" "$@"
EOS
  } > "$CLAUDE_RC_FAKE_BIN/flock"
  chmod +x "$CLAUDE_RC_FAKE_BIN/flock"
}

test_claude_remote_control_maint_rejects_invalid_declared_instances() {
  local sandbox repo payload status rc

  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  rc=0
  CLAUDE_RC_DECLARED_INSTANCES='{"path":"/path/to/project"}' \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "non-array declared instances should fail"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '.action == "declared-instances-invalid" and .exitCode != 0' <<<"$status" >/dev/null \
    || fail "non-array invalid status mismatch: $status"

  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  payload='[{"path":"relative/project","spawn":"worktree","capacity":null}]'
  rc=0
  CLAUDE_RC_DECLARED_INSTANCES="$payload" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "relative declared path should fail"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '.action == "declared-instances-invalid" and .exitCode != 0' <<<"$status" >/dev/null \
    || fail "relative path invalid status mismatch: $status"

  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  payload="$(jq -n -c --arg path "$repo" '[{path: $path, spawn: "bad-spawn", capacity: null}]')"
  rc=0
  CLAUDE_RC_DECLARED_INSTANCES="$payload" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "invalid declared spawn should fail"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '.action == "declared-instances-invalid" and .exitCode != 0' <<<"$status" >/dev/null \
    || fail "invalid spawn status mismatch: $status"
}

test_claude_remote_control_transcript_gate_scopes_to_worktree_dirs() {
  local sandbox repo copy out
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  copy="$(_claude_rc_maint_script)"
  cat > "$CLAUDE_RC_FAKE_BIN/pgrep" <<'EOS'
#!/usr/bin/env bash
exit 1
EOS
  chmod +x "$CLAUDE_RC_FAKE_BIN/pgrep"

  out="$(
    HOME="$CLAUDE_RC_HOME" STATE_DIR="$CLAUDE_RC_STATE" PATH="$CLAUDE_RC_FAKE_BIN:$PATH" \
      bash -c '
        set -euo pipefail
        # shellcheck source=/dev/null
        . "$1"
        repo="$2"
        prefix="$(normalized_instance_prefix "$repo")"
        mkdir -p "$PROJECTS_DIR/$prefix"
        : > "$PROJECTS_DIR/$prefix/root.jsonl"
        root_count="$(count_recent_instance_transcripts "$repo")"
        root_gate=0
        restart_gate "$repo" || root_gate=$?
        mkdir -p "$PROJECTS_DIR/${prefix}--claude-worktrees-bridge-cse-1"
        : > "$PROJECTS_DIR/${prefix}--claude-worktrees-bridge-cse-1/worktree.jsonl"
        worktree_count="$(count_recent_instance_transcripts "$repo")"
        worktree_gate=0
        restart_gate "$repo" || worktree_gate=$?
        printf "root_count=%s root_gate=%s worktree_count=%s worktree_gate=%s\n" \
          "$root_count" "$root_gate" "$worktree_count" "$worktree_gate"
      ' _ "$copy" "$repo"
  )"
  [ "$out" = "root_count=0 root_gate=0 worktree_count=1 worktree_gate=1" ] \
    || fail "transcript gate scope mismatch: $out"
}

test_claude_remote_control_session_matcher_honors_option_terminator() {
  local sandbox repo copy rc decoy
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  copy="$(_claude_rc_wrapper_script)"

  _claude_rc_write_pid_argv_fixture 5252 \
    /path/to/versions/2.0.0 --print --sdk-url https://example.invalid
  _claude_rc_run "$repo" bash -c '
    # shellcheck source=/dev/null
    . "$1"
    pid_is_session_proc 5252
  ' _ "$copy" || fail "split sdk-url session shape must be recognized"

  _claude_rc_write_pid_argv_fixture 5252 \
    /path/to/versions/2.0.0 --print --sdk-url=https://example.invalid
  _claude_rc_run "$repo" bash -c '
    # shellcheck source=/dev/null
    . "$1"
    pid_is_session_proc 5252
  ' _ "$copy" || fail "joined sdk-url session shape must be recognized"

  for decoy in split joined; do
    if [ "$decoy" = split ]; then
      _claude_rc_write_pid_argv_fixture 5252 \
        /path/to/versions/2.0.0 --print -- --sdk-url https://example.invalid
    else
      _claude_rc_write_pid_argv_fixture 5252 \
        /path/to/versions/2.0.0 --print -- --sdk-url=https://example.invalid
    fi
    rc=0
    _claude_rc_run "$repo" bash -c '
      # shellcheck source=/dev/null
      . "$1"
      pid_is_session_proc 5252
    ' _ "$copy" || rc=$?
    [ "$rc" -eq 1 ] || fail "$decoy sdk-url prompt decoy must not be a session process, got $rc"
  done

  _claude_rc_write_pid_argv_fixture 5252 /path/to/versions/2.0.0 --print --sdk-url
  rc=0
  _claude_rc_run "$repo" bash -c '
    # shellcheck source=/dev/null
    . "$1"
    pid_is_session_proc 5252
  ' _ "$copy" || rc=$?
  [ "$rc" -eq 1 ] || fail "sdk-url without a value must not be a session process, got $rc"
}

test_claude_remote_control_maint_reaps_orphan_sessions_before_start() {
  local sandbox repo orphan_dir term_mark orphan_pid out status rc non_versioned_reaped
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  orphan_dir="$repo/.claude/worktrees/orphan-session"
  term_mark="$sandbox/orphan.term"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  mkdir -p "$orphan_dir"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  _claude_rc_install_orphan_session_mocks
  : > "$CLAUDE_RC_HOLD_FILE"

  bash -c '
    set -euo pipefail
    cd "$1"
    trap '\''printf term >"$2"; exit 0'\'' TERM
    while :; do sleep 0.1; done
  ' _ "$orphan_dir" "$term_mark" &
  orphan_pid=$!
  _claude_rc_write_pid_argv_fixture "$orphan_pid" \
    /path/to/versions/2.0.0 --print --sdk-url https://example.invalid

  rc=0
  FAKE_ORPHAN_PID="$orphan_pid" \
  FAKE_ORPHAN_CWD="$orphan_dir" \
  FAKE_ORPHAN_EXE="$CLAUDE_RC_VERSIONS/claude-session" \
  FAKE_ORPHAN_PPID=1 \
    out="$(_claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1)" || rc=$?

  for _ in {1..20}; do
    [ -f "$term_mark" ] && break
    sleep 0.1
  done
  kill "$orphan_pid" 2>/dev/null || true
  wait "$orphan_pid" 2>/dev/null || true

  [ "$rc" -eq 0 ] || fail "maint should continue after orphan reap, got $rc: $out"
  assert_contains "$out" "reaped 1 orphan session process(es)"
  [ -f "$term_mark" ] || fail "orphan session did not receive SIGTERM before start"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "completed"
    and .instances[0].action == "started"
  ' <<<"$status" >/dev/null || fail "orphan reap should continue into started status: $status"

  _claude_rc_release_server "$repo"

  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  orphan_dir="$repo/.claude/worktrees/non-versioned-session"
  term_mark="$sandbox/non-versioned.term"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  mkdir -p "$orphan_dir"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  _claude_rc_install_orphan_session_mocks
  : > "$CLAUDE_RC_HOLD_FILE"

  bash -c '
    set -euo pipefail
    cd "$1"
    trap '\''printf term >"$2"; exit 0'\'' TERM
    while :; do sleep 0.1; done
  ' _ "$orphan_dir" "$term_mark" &
  orphan_pid=$!
  _claude_rc_write_pid_argv_fixture "$orphan_pid" \
    /path/to/versions/2.0.0 --print --sdk-url https://example.invalid

  rc=0
  FAKE_ORPHAN_PID="$orphan_pid" \
  FAKE_ORPHAN_CWD="$orphan_dir" \
  FAKE_ORPHAN_EXE="$sandbox/outside/not-claude" \
  FAKE_ORPHAN_PPID=1 \
    out="$(_claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1)" || rc=$?

  sleep 0.3
  non_versioned_reaped=false
  [ -f "$term_mark" ] && non_versioned_reaped=true
  kill "$orphan_pid" 2>/dev/null || true
  wait "$orphan_pid" 2>/dev/null || true

  [ "$rc" -eq 0 ] || fail "maint should continue when non-versioned sdk-url process is ignored, got $rc: $out"
  assert_not_contains "$out" "reaped"
  [ "$non_versioned_reaped" = false ] || fail "non-versioned --sdk-url process must not be reaped"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "completed"
    and .instances[0].action == "started"
  ' <<<"$status" >/dev/null || fail "ignored non-versioned process should still allow start: $status"

  _claude_rc_release_server "$repo"
}

test_claude_remote_control_maint_status_schema() {
  local sandbox repo status log
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  : > "$CLAUDE_RC_HOLD_FILE"

  _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  _claude_rc_wait_fake_claude_log "remote-control --spawn worktree" \
    || fail "fake claude log did not appear before status assertion"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    (.timestamp | type == "string")
    and (.exitCode | type == "number")
    and (.action | type == "string")
    and (.instances | type == "array")
    and (.instances[0].action == "started")
    and .instances[0].processState == "running"
    and .instances[0].runningVersion == "claude-new"
    and .instances[0].observedVersion == "claude-new"
    and .instances[0].desiredVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "status schema mismatch: $status"

  log="$(cat "$CLAUDE_RC_LOG")"
  assert_contains "$log" $'\t'"$CLAUDE_RC_VERSIONS/claude-new"$'\tremote-control'
  assert_contains "$log" "remote-control --spawn worktree --permission-mode bypassPermissions --no-create-session-in-dir"
  assert_not_contains "$log" "--capacity"

  _claude_rc_release_server "$repo"
}

test_claude_remote_control_maint_executes_canonical_nonstandard_launcher_target() {
  local sandbox repo launcher status log
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  launcher="$CLAUDE_RC_MANAGED_BIN/bridge-entrypoint"
  ln -sf "$CLAUDE_RC_FAKE_BIN/claude" "$launcher"
  : > "$CLAUDE_RC_HOLD_FILE"

  CLAUDE_RC_TEST_MAINT_BIN="$launcher" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "completed"
    and .instances[0].action == "started"
    and .instances[0].processState == "running"
    and .instances[0].runningVersion == "claude-new"
    and .instances[0].observedVersion == "claude-new"
    and .instances[0].desiredVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "nonstandard launcher status mismatch: $status"
  log="$(cat "$CLAUDE_RC_LOG")"
  assert_contains "$log" $'\t'"$CLAUDE_RC_VERSIONS/claude-new"$'\tremote-control'

  _claude_rc_release_server "$repo"
}

test_claude_remote_control_maint_rejects_launcher_outside_versions_before_exec() {
  local sandbox repo launcher external marker status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  launcher="$CLAUDE_RC_MANAGED_BIN/bridge-entrypoint"
  external="$sandbox/outside/claude-external"
  marker="$sandbox/external-launcher-ran"
  mkdir -p "$(dirname "$external")"
  cat > "$external" <<EOF
#!/usr/bin/env bash
printf 'ran\n' > "$marker"
exit 0
EOF
  chmod +x "$external"
  ln -sf "$external" "$launcher"

  rc=0
  out="$(
    CLAUDE_RC_TEST_MAINT_BIN="$launcher" \
    FAKE_CLAUDE_RESOLVED_EXE_OVERRIDE="$external" \
      _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1
  )" || rc=$?
  [ "$rc" -ne 0 ] || fail "external launcher target must fail before exec: $out"
  assert_contains "$out" "outside VERSIONS_DIR"
  [ ! -e "$marker" ] || fail "external launcher ran before the versions boundary rejected it"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "desired-version-unresolvable"
    and .exitCode != 0
    and (.instances | length) == 0
  ' <<<"$status" >/dev/null || fail "external launcher rejection status mismatch: $status"
}

test_claude_remote_control_maint_rejects_unverifiable_started_server() {
  local sandbox repo lock_path status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  _claude_rc_install_no_process_mocks
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  : > "$CLAUDE_RC_HOLD_FILE"

  rc=0
  out="$(_claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1)" || rc=$?
  lock_path="$CLAUDE_RC_STATE/$(_claude_rc_slug "$repo")/lock"
  "$CLAUDE_RC_REAL_FLOCK" -n "$lock_path" true \
    || fail "unverifiable start must stop its exact guardian-owned replacement: $out"
  _claude_rc_release_server "$repo"

  [ "$rc" -ne 0 ] || fail "maint must reject a held lock without a verifiable server process: $out"
  assert_contains "$out" "server process/version unresolvable"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .exitCode != 0
    and (.instances | length == 1)
    and .instances[0].action == "start-version-unresolvable-cleaned"
    and .instances[0].processState == "stopped"
    and .instances[0].runningVersion == ""
    and .instances[0].observedVersion == ""
    and .instances[0].desiredVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "unverifiable start cleanup status mismatch: $status"
}

test_claude_remote_control_unverifiable_cleanup_does_not_claim_competitor_stopped() {
  local sandbox repo lock_path marker competitor_hold_file competitor_pid competitor_status timeout_bin status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  _claude_rc_install_no_process_mocks
  _claude_rc_install_owned_lock_marker_flock
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  : > "$CLAUDE_RC_HOLD_FILE"
  lock_path="$CLAUDE_RC_STATE/$(_claude_rc_slug "$repo")/lock"
  marker="$sandbox/owned-lock.marker"
  competitor_hold_file="$sandbox/competitor.hold"
  timeout_bin="$(command -v timeout)" || fail "GNU timeout is required"
  : > "$competitor_hold_file"

  # shellcheck disable=SC2329 # invoked by the EXIT trap on fixture failure
  cleanup_unverifiable_competitor_fixture() {
    rm -f "$competitor_hold_file"
    if [ -n "${competitor_pid:-}" ]; then
      kill -TERM "$competitor_pid" 2>/dev/null || true
      wait "$competitor_pid" 2>/dev/null || true
    fi
    rm -f "$CLAUDE_RC_HOLD_FILE"
  }
  trap cleanup_unverifiable_competitor_fixture EXIT

  (
    for _ in {1..3000}; do
      [ -e "$marker" ] && break
      sleep 0.01
    done
    [ -e "$marker" ] || exit 98
    "$CLAUDE_RC_REAL_FLOCK" "$lock_path" \
      "$timeout_bin" -k 1s 300s bash -c \
      'while [ -e "$1" ]; do sleep 0.05; done' _ "$competitor_hold_file"
  ) &
  competitor_pid=$!

  rc=0
  out="$(_claude_rc_run_maint "$repo" env \
    STOPPED_LOCK_POLL_ATTEMPTS=2 \
    STOPPED_LOCK_POLL_INTERVAL_SECONDS=0.01 \
    FAKE_FLOCK_LAUNCH_PATH="$lock_path" \
    FAKE_FLOCK_OWNED_MARKER="$marker" \
    bash "$(_claude_rc_maint_script)" ensure 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "unverifiable launch with a successor lock owner must fail: $out"
  if ! kill -0 "$competitor_pid" 2>/dev/null; then
    competitor_status=0
    wait "$competitor_pid" 2>/dev/null || competitor_status=$?
    fail "successor lock owner exited early (status=$competitor_status, hold=$([ -e "$competitor_hold_file" ] && echo present || echo missing))"
  fi
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .instances[0].action == "start-version-unresolvable"
    and .instances[0].processState == "unknown"
  ' <<<"$status" >/dev/null \
    || fail "competitor-held lock must not be reported as stopped: $status"

  cleanup_unverifiable_competitor_fixture
  competitor_pid=""
  trap - EXIT
}

test_claude_remote_control_maint_rejects_mismatched_started_version() {
  local sandbox repo lock_path status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "worktree" "null" "bypassPermissions" "manual"
  : > "$CLAUDE_RC_HOLD_FILE"

  rc=0
  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_VERSIONS/claude-old" \
    out="$(_claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1)" || rc=$?
  lock_path="$CLAUDE_RC_STATE/$(_claude_rc_slug "$repo")/lock"
  "$CLAUDE_RC_FAKE_BIN/flock" -n "$lock_path" true \
    || fail "mismatched start must terminate the wrong bridge and release its lock: $out"
  _claude_rc_release_server "$repo"

  [ "$rc" -ne 0 ] || fail "maint must reject a newly started wrong version: $out"
  assert_contains "$out" "start version mismatch"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .exitCode != 0
    and .instances[0].action == "start-version-mismatch"
    and .instances[0].processState == "stopped"
    and .instances[0].runningVersion == ""
    and .instances[0].observedVersion == "claude-old"
    and .instances[0].desiredVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "mismatched start must fail closed: $status"
}

test_claude_remote_control_maint_restart_records_verified_version() {
  local sandbox repo status
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  : > "$CLAUDE_RC_HOLD_FILE"

  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_SERVER_EXE" \
    _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  _claude_rc_wait_fake_claude_log "remote-control --spawn worktree" \
    || fail "initial fake server did not start before restart test"

  CLAUDE_RC_DRIFT_POLICY=automatic \
  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_VERSIONS/claude-new" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "completed"
    and .exitCode == 0
    and .instances[0].action == "restarted-version-drift"
    and .instances[0].processState == "running"
    and .instances[0].runningVersion == "claude-new"
    and .instances[0].observedVersion == "claude-new"
    and .instances[0].desiredVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "restart must record the verified new version: $status"

  _claude_rc_release_server "$repo"
}

test_claude_remote_control_maint_default_policy_preserves_live_drift() {
  local sandbox repo status lock_path
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  : > "$CLAUDE_RC_HOLD_FILE"

  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_SERVER_EXE" \
    _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  _claude_rc_wait_fake_claude_log "remote-control --spawn worktree" \
    || fail "initial fake server did not start before deferred drift test"

  unset CLAUDE_RC_DRIFT_POLICY
  _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "completed"
    and .exitCode == 0
    and .instances[0].action == "deferred-restart-confirmation"
    and .instances[0].processState == "running"
    and .instances[0].runningVersion == "claude-server"
    and .instances[0].observedVersion == "claude-server"
    and .instances[0].desiredVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "default drift policy must preserve the verified live version: $status"
  lock_path="$CLAUDE_RC_STATE/$(_claude_rc_slug "$repo")/lock"
  if "$CLAUDE_RC_FAKE_BIN/flock" -n "$lock_path" true; then
    fail "deferred drift must leave the existing bridge lock held"
  fi

  _claude_rc_release_server "$repo"
}

test_claude_remote_control_maint_confirmed_drift_binds_exact_snapshot() {
  local sandbox repo status approval bad_approval env_log lock_path out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  env_log="$sandbox/bridge-env.log"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  : > "$CLAUDE_RC_HOLD_FILE"

  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_SERVER_EXE" \
    _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  _claude_rc_wait_fake_claude_log "remote-control --spawn worktree" \
    || fail "initial fake server did not start before confirmed drift test"

  CLAUDE_RC_DRIFT_POLICY=defer \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  approval="$(jq -c '
    [.instances[]
      | select(.action == "deferred-restart-confirmation")
      | {path, runningVersion, desiredVersion}]
    | sort_by([.path, .runningVersion, .desiredVersion])
  ' <<<"$status")"
  [ "$(jq 'length' <<<"$approval")" = "1" ] \
    || fail "confirmed drift fixture must produce exactly one approval: $approval"
  bad_approval="$(jq -c '.[0].desiredVersion = "claude-unapproved"' <<<"$approval")"

  rc=0
  out="$(
    CLAUDE_RC_DRIFT_POLICY=confirmed \
    CLAUDE_RC_DRIFT_APPROVAL_JSON="$bad_approval" \
      _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1
  )" || rc=$?
  [ "$rc" -ne 0 ] || fail "mismatched drift approval must fail closed: $out"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "invalid-drift-approval"
    and .exitCode != 0
    and (.instances | length) == 0
  ' <<<"$status" >/dev/null || fail "mismatched drift approval status mismatch: $status"
  lock_path="$CLAUDE_RC_STATE/$(_claude_rc_slug "$repo")/lock"
  if "$CLAUDE_RC_FAKE_BIN/flock" -n "$lock_path" true; then
    fail "mismatched drift approval must not restart or release the existing bridge"
  fi

  CLAUDE_RC_DRIFT_POLICY=confirmed \
  CLAUDE_RC_DRIFT_APPROVAL_JSON="$approval" \
  FAKE_CLAUDE_ENV_LOG="$env_log" \
  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_VERSIONS/claude-new" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "completed"
    and .exitCode == 0
    and .instances[0].action == "restarted-version-drift"
    and .instances[0].runningVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "exact confirmed drift approval did not restart: $status"
  grep -Fxq 'drift_policy=unset	drift_approval=unset' "$env_log" \
    || fail "restarted bridge inherited one-shot drift approval environment"

  _claude_rc_release_server "$repo"
}

test_claude_remote_control_maint_reports_lock_setup_failure() {
  local sandbox status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  mkdir -p "$CLAUDE_RC_STATE/ensure.lock"

  rc=0
  out="$(_claude_rc_run_maint "$sandbox" bash "$(_claude_rc_maint_script)" ensure 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "lifecycle lock setup failure must fail ensure: $out"
  assert_contains "$out" "lifecycle lock setup failed"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "lock-setup-failed"
    and .exitCode != 0
    and (.instances | length) == 0
  ' <<<"$status" >/dev/null || fail "lock setup failure status mismatch: $status"
}

test_claude_remote_control_maint_waits_for_parent_lock_release() {
  local sandbox repo lock_path delay_state status
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  : > "$CLAUDE_RC_HOLD_FILE"

  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_SERVER_EXE" \
    _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  _claude_rc_wait_fake_claude_log "remote-control --spawn worktree" \
    || fail "initial fake server did not start before delayed lock-release test"

  lock_path="$CLAUDE_RC_STATE/$(_claude_rc_slug "$repo")/lock"
  delay_state="$sandbox/delayed-free-probes"
  printf '%s\n' 2 > "$delay_state"
  _claude_rc_install_delayed_free_flock

  CLAUDE_RC_DRIFT_POLICY=automatic \
  FAKE_FLOCK_DELAY_PATH="$lock_path" \
  FAKE_FLOCK_DELAY_STATE="$delay_state" \
  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_VERSIONS/claude-new" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null

  [ "$(cat "$delay_state")" = "0" ] \
    || fail "restart did not consume delayed lock-release probes"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "completed"
    and .exitCode == 0
    and .instances[0].action == "restarted-version-drift"
  ' <<<"$status" >/dev/null || fail "delayed lock release must still restart cleanly: $status"

  _claude_rc_release_server "$repo"
}

test_claude_remote_control_maint_restart_rejects_mismatched_version() {
  local sandbox repo lock_path status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  : > "$CLAUDE_RC_HOLD_FILE"

  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_SERVER_EXE" \
    _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  _claude_rc_wait_fake_claude_log "remote-control --spawn worktree" \
    || fail "initial fake server did not start before mismatch restart test"

  rc=0
  out="$(
    CLAUDE_RC_DRIFT_POLICY=automatic \
    FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_VERSIONS/claude-wrong" \
      _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1
  )" || rc=$?
  [ "$rc" -ne 0 ] || fail "restart must reject a wrong replacement version: $out"
  assert_contains "$out" "restart version mismatch"
  lock_path="$CLAUDE_RC_STATE/$(_claude_rc_slug "$repo")/lock"
  "$CLAUDE_RC_FAKE_BIN/flock" -n "$lock_path" true \
    || fail "mismatched restart must terminate the wrong replacement and release its lock: $out"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .exitCode != 0
    and .instances[0].action == "restart-version-mismatch"
    and .instances[0].processState == "stopped"
    and .instances[0].runningVersion == ""
    and .instances[0].observedVersion == "claude-wrong"
    and .instances[0].desiredVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "mismatched restart must fail closed: $status"

  _claude_rc_release_server "$repo"
}

test_claude_remote_control_maint_restart_rejects_unverifiable_version() {
  local sandbox repo lock_path status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  : > "$CLAUDE_RC_HOLD_FILE"

  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_SERVER_EXE" \
    _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  _claude_rc_wait_fake_claude_log "remote-control --spawn worktree" \
    || fail "initial fake server did not start before unverifiable restart test"

  rc=0
  out="$(
    CLAUDE_RC_DRIFT_POLICY=automatic \
    FAKE_CLAUDE_STARTED_EXE="UNRESOLVABLE" \
      _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1
  )" || rc=$?
  [ "$rc" -ne 0 ] || fail "restart must reject an unverifiable replacement version: $out"
  assert_contains "$out" "server process/version unresolvable"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .exitCode != 0
    and .instances[0].action == "restart-version-unresolvable-cleaned"
    and .instances[0].processState == "stopped"
    and .instances[0].runningVersion == ""
    and .instances[0].observedVersion == ""
    and .instances[0].desiredVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "unverifiable restart cleanup status mismatch: $status"
  lock_path="$CLAUDE_RC_STATE/$(_claude_rc_slug "$repo")/lock"
  "$CLAUDE_RC_FAKE_BIN/flock" -n "$lock_path" true \
    || fail "unverifiable replacement must be stopped through its exact guardian: $out"

  _claude_rc_release_server "$repo"
}

# drift 재시작의 교체 서버가 로그인 오류로 죽어도 restart-failed가 아니라 재로그인 안내가 나가야 한다.
test_claude_remote_control_maint_restart_classifies_login_required() {
  local sandbox repo status out rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  : > "$CLAUDE_RC_HOLD_FILE"

  FAKE_CLAUDE_STARTED_EXE="$CLAUDE_RC_SERVER_EXE" \
    _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  _claude_rc_wait_fake_claude_log "remote-control --spawn worktree" \
    || fail "initial fake server did not start before login restart test"

  rc=0
  out="$(
    CLAUDE_RC_DRIFT_POLICY=automatic \
      _claude_rc_run_maint "$repo" env \
      STARTED_IDENTITY_POLL_ATTEMPTS=2 \
      STARTED_IDENTITY_POLL_INTERVAL_SECONDS=0.01 \
      FAKE_CLAUDE_RC=1 \
      FAKE_CLAUDE_ERR="$(_claude_rc_login_error_text)" \
      bash "$(_claude_rc_maint_script)" ensure 2>&1
  )" || rc=$?
  [ "$rc" -ne 0 ] || fail "restart with a logged-out replacement must fail: $out"
  assert_contains "$out" "restart failed; Claude login required: $repo"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .action == "failed"
    and .instances[0].action == "login-required"
    and .instances[0].processState == "unknown"
    and .instances[0].runningVersion == ""
    and .instances[0].observedVersion == "claude-server"
    and .instances[0].desiredVersion == "claude-new"
  ' <<<"$status" >/dev/null || fail "restart login failure status mismatch: $status"

  _claude_rc_release_server "$repo"
}

test_claude_remote_control_maint_action_taxonomy() {
  local script operator_doc actual action expected_state expected_failure
  local expected_snapshot expected_keys actual_keys
  local expected_global_snapshot expected_global_keys actual_global_keys
  local expected_diagnostic_snapshot expected_diagnostic_keys actual_diagnostic_keys
  local global_doc diagnostic_doc instance_doc
  script="$(_claude_rc_maint_script)"
  operator_doc="$REPO_ROOT/.claude/skills/managing-claude-rc/references/troubleshooting.md"

  (
    # shellcheck source=/dev/null
    source "$script"
    expected_snapshot="$(cat <<'EOF'
path-missing	stopped	false
path-missing-lock-held	unknown	true
started	running	false
healthy	running	false
restarted-version-drift	running	false
deferred-restart-confirmation	running	false
restart-approval-mismatch	running	true
deferred-active-sessions	running	false
deferred-unknown-activity	running	false
start-version-mismatch	stopped	true
restart-version-mismatch	stopped	true
restart-gate-failed	running	true
start-failed	dynamic	true
login-required	unknown	true
invalid-spawn	dynamic	true
invalid-capacity	unknown	true
invalid-permission-mode	unknown	true
unmanaged-server-present	unknown	true
start-version-unresolvable	unknown	true
start-version-unresolvable-cleaned	stopped	true
start-version-mismatch-cleanup-failed	unknown	true
no-server-process	unknown	true
running-version-unresolvable	unknown	true
restart-failed	unknown	true
restart-version-unresolvable	unknown	true
restart-version-unresolvable-cleaned	stopped	true
restart-version-mismatch-cleanup-failed	unknown	true
EOF
)"
    expected_keys="$(cut -f1 <<<"$expected_snapshot" | LC_ALL=C sort)"
    actual_keys="$(instance_action_metadata_table | cut -f1 | LC_ALL=C sort)"
    [ "$actual_keys" = "$expected_keys" ] \
      || fail "production action keys differ from expected snapshot: expected=[$expected_keys] actual=[$actual_keys]"

    expected_global_snapshot="$(cat <<'EOF'
flock-missing
lock-acquire-timeout
lock-setup-failed
declared-instances-invalid
invalid-drift-policy
invalid-drift-approval
desired-version-unresolvable
instances-read-failed
no-instances
completed
failed
EOF
)"
    expected_global_keys="$(LC_ALL=C sort <<<"$expected_global_snapshot")"
    actual_global_keys="$(global_status_action_keys | LC_ALL=C sort)"
    [ "$actual_global_keys" = "$expected_global_keys" ] \
      || fail "production global action keys differ from expected snapshot: expected=[$expected_global_keys] actual=[$actual_global_keys]"

    expected_diagnostic_snapshot="status-write-failed"
    expected_diagnostic_keys="$(LC_ALL=C sort <<<"$expected_diagnostic_snapshot")"
    actual_diagnostic_keys="$(global_diagnostic_action_keys | LC_ALL=C sort)"
    [ "$actual_diagnostic_keys" = "$expected_diagnostic_keys" ] \
      || fail "production diagnostic action keys differ from expected snapshot: expected=[$expected_diagnostic_keys] actual=[$actual_diagnostic_keys]"
    [ "$(global_action_keys | LC_ALL=C sort)" = "$(printf '%s\n%s\n' "$expected_global_snapshot" "$expected_diagnostic_snapshot" | LC_ALL=C sort)" ] \
      || fail "global action setter vocabulary differs from status plus diagnostic snapshots"

    global_doc="$(awk '
      /^### Top-level `status.action`$/ { inside = 1; next }
      inside && /^### / { exit }
      inside { print }
    ' "$operator_doc")"
    diagnostic_doc="$(awk '
      /^### Status publication failure$/ { inside = 1; next }
      inside && /^### / { exit }
      inside { print }
    ' "$operator_doc")"
    instance_doc="$(awk '
      /^### Per-instance `status.instances\[\]\.action`$/ { inside = 1; next }
      inside && /^### / { exit }
      inside { print }
    ' "$operator_doc")"

    while IFS= read -r action; do
      [ -n "$action" ] || continue
      grep -Fq "| \`$action\` |" <<<"$global_doc" \
        || fail "top-level status table omits production action: $action"
    done <<<"$expected_global_snapshot"

    while IFS= read -r action; do
      [ -n "$action" ] || continue
      grep -Fq "\`$action\`" <<<"$diagnostic_doc" \
        || fail "status publication failure docs omit diagnostic action: $action"
      if grep -Fq "| \`$action\` |" <<<"$global_doc"; then
        fail "non-publishable diagnostic action appears in top-level status table: $action"
      fi
    done <<<"$expected_diagnostic_snapshot"

    GLOBAL_ACTION="none"
    set_global_action completed \
      || fail "registered global action must be assignable"
    [ "$GLOBAL_ACTION" = "completed" ] \
      || fail "registered global action assignment mismatch: $GLOBAL_ACTION"
    if set_global_action unregistered-action >/dev/null 2>&1; then
      fail "unknown global action must not be assignable"
    fi
    [ "$GLOBAL_ACTION" = "completed" ] \
      || fail "unknown global action must not mutate the previous value"

    # 승인 snapshot의 불일치는 일회성 재확인 대상이다. 전역 실패 알림도
    # 선언 오류와 구별해 현재 전체 tuple의 재승인을 안내해야 한다.
    (
      GLOBAL_ACTION="invalid-drift-approval"
      actual="$(failure_alert_body 1)"
      assert_contains "$actual" "새 defer snapshot"
      assert_contains "$actual" "전체 path/version"
      assert_contains "$actual" "작업 직전 승인을 다시"
      assert_not_contains "$actual" "Nix에서 확인"

      GLOBAL_ACTION="invalid-drift-policy"
      actual="$(failure_alert_body 1)"
      assert_contains "$actual" "launchd/systemd 환경변수 선언을 Nix에서 확인"
    )

    while IFS=$'\t' read -r action expected_state expected_failure; do
      [ -n "$action" ] || continue
      actual="$(instance_action_metadata "$action")" \
        || fail "missing action metadata: $action"
      [ "$actual" = "${expected_state}"$'\t'"${expected_failure}" ] \
        || fail "unexpected metadata for $action: $actual"
      grep -Fq "| \`$action\` |" <<<"$instance_doc" \
        || fail "per-instance status table omits production action: $action"
      if [ "$expected_failure" = "true" ]; then
        is_failure_action "$action" || fail "failure action classified healthy: $action"
      elif is_failure_action "$action"; then
        fail "healthy action classified failed: $action"
      fi
    done <<<"$expected_snapshot"

    if instance_action_metadata unregistered-action >/dev/null 2>&1; then
      fail "unknown action must not acquire implicit metadata"
    fi
    is_failure_action unregistered-action \
      || fail "unknown action must remain fail-closed"
  )
}

# no-server-process는 살아 있는 bridge를 술어 하나가 놓쳐도 난다. 원 스캔이 탈락시킨
# 술어(transient 실패의 유일한 증거)와 재스캔 raw 값, 타임스탬프가 로그에 남아야
# 라인 수 역산 없이 조사할 수 있다.
test_claude_remote_control_maint_logs_no_server_process_diagnostics() {
  local sandbox repo slug lock_path lock_pid rc stderr_file leftover
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  _claude_rc_install_running_server_mocks
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "same-dir" "null" "bypassPermissions" "manual"
  slug="$(_claude_rc_slug "$repo")"
  mkdir -p "$CLAUDE_RC_STATE/$slug"
  lock_path="$CLAUDE_RC_STATE/$slug/lock"

  _claude_rc_acquire_synthetic_lock "$lock_path" "diag"
  lock_pid="$CLAUDE_RC_SYNTHETIC_LOCK_PID"
  # joined token은 bridge_argv/managed_argv 술어에서 탈락하고 나머지는 통과하는 형태
  _claude_rc_write_pid_argv_fixture 6262 \
    claude 'remote-control --no-create-session-in-dir' \
    --spawn same-dir --permission-mode bypassPermissions
  _claude_rc_write_pid_argv_fixture 6261 \
    flock -n "$lock_path" claude 'remote-control --no-create-session-in-dir' \
    --spawn same-dir --permission-mode bypassPermissions

  stderr_file="$sandbox/maint.stderr"
  rc=0
  FAKE_SERVER_CWD="$repo" \
  FAKE_SERVER_EXE="$CLAUDE_RC_VERSIONS/claude-old" \
  FAKE_SERVER_LOCK_PATH="$lock_path" \
  FAKE_SERVER_FLOCK_EXE="$CLAUDE_RC_REAL_FLOCK" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>"$stderr_file" || rc=$?
  _claude_rc_release_synthetic_lock "$lock_pid"

  [ "$rc" -ne 0 ] || fail "diag scenario must still fail with no-server-process"
  grep -Eq '^\[claude-rc-maint [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{4}\] ERROR: lock held but server process not found: ' "$stderr_file" \
    || fail "timestamped no-server-process error missing: $(cat "$stderr_file")"
  # 원 스캔 기록: joined token은 find_bridge_pids_for_path의 bridge_argv 술어에서 탈락한다
  grep -Eq 'ERROR:   scan-rejects pid=6262:bridge_argv$' "$stderr_file" \
    || fail "original-scan rejection record missing: $(cat "$stderr_file")"
  grep -Eq 'rescan pid=6262 cwd=ok cwd_raw=.* bridge_argv=FAIL flock_exe=FAIL versions_exe=ok exe_raw=.*claude-old txt_list=.*claude-old managed_argv=FAIL parent=6261 ' "$stderr_file" \
    || fail "per-candidate rescan line mismatch: $(cat "$stderr_file")"
  grep -Eq 'pid_holds_lock=ok$' "$stderr_file" \
    || fail "diag must evaluate lock-holder predicates: $(cat "$stderr_file")"
  grep -Eq 'rescan candidates=1 lock_free=FAIL lock=' "$stderr_file" \
    || fail "rescan summary missing: $(cat "$stderr_file")"
  # 탈락 기록은 실행별 스크래치에만 쓰고 끝나면 지운다 — 공유 고정 경로가 있으면
  # lock 없는 claude-rc ls가 진행 중인 ensure의 기록을 덮어쓴다.
  [ ! -e "$CLAUDE_RC_STATE/scan-rejects.last" ] || fail "shared scan-rejects file must not exist"
  for leftover in "$CLAUDE_RC_STATE"/results.*.scan; do
    [ ! -e "$leftover" ] || fail "per-run scan scratch file must be cleaned up: $leftover"
  done
}

# launchd StandardOutPath는 append-only라 maint가 자기 로그를 LOG_MAX_BYTES 기준으로 rotate한다.
test_claude_remote_control_maint_rotates_ensure_log() {
  local sandbox repo log_file
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  log_file="$sandbox/ensure.log"

  head -c $((5 * 1024 * 1024 + 1)) /dev/zero >"$log_file"
  CLAUDE_RC_ENSURE_LOG="$log_file" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || true
  [ -f "$log_file.1" ] || fail "oversized ensure log must rotate to .1"
  [ ! -f "$log_file" ] || fail "rotated ensure log must not remain at the original path"

  rm -f "$log_file.1"
  printf 'small\n' >"$log_file"
  CLAUDE_RC_ENSURE_LOG="$log_file" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || true
  [ ! -f "$log_file.1" ] || fail "ensure log under the limit must not rotate"
  [ -f "$log_file" ] || fail "ensure log under the limit must remain"

  rm -f "$log_file" "$log_file.1"
  _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || true
  [ ! -e "$log_file" ] && [ ! -e "$log_file.1" ] || fail "unset CLAUDE_RC_ENSURE_LOG must not touch any log"
}

# 실패 알림만 보고도 어느 인스턴스가 왜 실패했고 무엇을 해야 하는지, 탈락 술어까지
# 읽혀야 한다 (2026-09 no-server-process 알림 폭주 때 "failed=<path>: no-server-process"가 전부였다).
test_claude_remote_control_maint_alert_body_explains_cause() {
  local sandbox repo slug lock_path lock_pid rc needle leftover
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  _claude_rc_install_running_server_mocks
  _claude_rc_make_alerting "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  _claude_rc_write_instance "$repo" "same-dir" "null" "bypassPermissions" "manual"
  slug="$(_claude_rc_slug "$repo")"
  mkdir -p "$CLAUDE_RC_STATE/$slug"
  lock_path="$CLAUDE_RC_STATE/$slug/lock"
  printf 'healthy\n' >"$CLAUDE_RC_STATE/last-health-state"

  _claude_rc_acquire_synthetic_lock "$lock_path" "alert-body"
  lock_pid="$CLAUDE_RC_SYNTHETIC_LOCK_PID"
  _claude_rc_write_pid_argv_fixture 6262 \
    claude 'remote-control --no-create-session-in-dir' \
    --spawn same-dir --permission-mode bypassPermissions
  _claude_rc_write_pid_argv_fixture 6261 \
    flock -n "$lock_path" claude 'remote-control --no-create-session-in-dir' \
    --spawn same-dir --permission-mode bypassPermissions

  rc=0
  FAKE_SERVER_CWD="$repo" \
  FAKE_SERVER_EXE="$CLAUDE_RC_VERSIONS/claude-old" \
  FAKE_SERVER_LOCK_PATH="$lock_path" \
  FAKE_SERVER_FLOCK_EXE="$CLAUDE_RC_REAL_FLOCK" \
  ALERT_LOG="$CLAUDE_RC_ALERT_LOG" \
  SERVICE_LIB="$CLAUDE_RC_SERVICE_LIB" \
  PUSHOVER_CRED_FILE="$CLAUDE_RC_PUSHOVER_CRED" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || rc=$?
  _claude_rc_release_synthetic_lock "$lock_pid"

  [ "$rc" -ne 0 ] || fail "no-server-process scenario must fail"
  [ -f "$CLAUDE_RC_ALERT_LOG" ] || fail "failure must send an alert"
  for needle in \
    "Claude 원격 제어 실패 · " \
    "의 Claude 원격 제어 점검이 실패했습니다 (exit=1, 전체: failed" \
    "• $repo: no-server-process" \
    "원인: lock은 잡혀 있는데 관리 대상 bridge 프로세스를 식별하지 못함" \
    "조치: 'claude-rc ls'로 실제 생존 확인" \
    "근거: 탈락 술어: pid=6262:bridge_argv"; do
    grep -Fq -- "$needle" "$CLAUDE_RC_ALERT_LOG" \
      || fail "alert body missing '$needle': $(cat "$CLAUDE_RC_ALERT_LOG")"
  done
  grep -Fq -- "Claude RC Ensure Failed" "$CLAUDE_RC_ALERT_LOG" && fail "english title must be gone"
  [ "$(cat "$CLAUDE_RC_STATE/last-health-state")" = failed ] || fail "failure must record failed state"
  for leftover in "$CLAUDE_RC_STATE"/results.*.detail; do
    [ ! -e "$leftover" ] || fail "detail scratch file must be cleaned up: $leftover"
  done
  return 0
}

test_claude_remote_control_maint_alert_recovery_is_korean() {
  local sandbox repo rc
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  _claude_rc_make_alerting "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  printf 'failed\n' >"$CLAUDE_RC_STATE/last-health-state"

  rc=0
  ALERT_LOG="$CLAUDE_RC_ALERT_LOG" \
  SERVICE_LIB="$CLAUDE_RC_SERVICE_LIB" \
  PUSHOVER_CRED_FILE="$CLAUDE_RC_PUSHOVER_CRED" \
    _claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || fail "ensure with no registered instances must succeed (rc=$rc)"
  grep -Fq -- "Claude 원격 제어 복구 · " "$CLAUDE_RC_ALERT_LOG" \
    || fail "recovery title missing: $(cat "$CLAUDE_RC_ALERT_LOG" 2>/dev/null)"
  grep -Fq -- "의 Claude 원격 제어 점검이 정상으로 돌아왔습니다 (desired=" "$CLAUDE_RC_ALERT_LOG" \
    || fail "recovery body missing: $(cat "$CLAUDE_RC_ALERT_LOG")"
  [ "$(cat "$CLAUDE_RC_STATE/last-health-state")" = healthy ] || fail "recovery must record healthy state"
}

# 한글 본문을 바이트 예산으로 자를 때 3바이트 문자가 쪼개지면 안 된다 (Pushover는 UTF-8 요구).
test_claude_remote_control_maint_alert_truncation_keeps_valid_utf8() {
  local sandbox ga out
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  ga="$(printf '가%.0s' $(seq 1 100))"
  _claude_rc_truncate() {
    STATE_DIR="$CLAUDE_RC_STATE" bash -c 'set -uo pipefail; source "$1"; shift; truncate_utf8 "$@"' _ "$(_claude_rc_maint_script)" "$@"
  }
  out="$(_claude_rc_truncate "$ga" 100)"
  [ "$(printf '%s' "$out" | wc -c | tr -d ' ')" = 99 ] || fail "lead byte at boundary must be dropped"
  printf '%s' "$out" | python3 -c 'import sys; sys.stdin.buffer.read().decode("utf-8")' 2>/dev/null \
    || fail "truncated body must stay valid UTF-8"
  out="$(_claude_rc_truncate "$ga" 102)"
  [ "$(printf '%s' "$out" | wc -c | tr -d ' ')" = 102 ] || fail "complete chars must be kept"
  out="$(_claude_rc_truncate "short" 100)"
  [ "$out" = short ] || fail "short text must pass through"
}

# macOS lsof는 vnode에 캐시된 이름 하나만 주므로, 실행 바이너리에 VERSIONS_DIR 밖
# 하드링크가 있으면(설치 프로그램이 만드는 ClaudeCode.app 번들) exe 경로가 그쪽으로
# 보고된다. 프로세스는 그대로인데 경로 문자열만 경계를 벗어나 살아 있는 bridge가
# no-server-process로 오판되던 회귀를 고정한다.
test_claude_remote_control_maint_accepts_hardlink_aliased_exe() {
  local sandbox repo status alias_dir alias_exe out
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  repo="$sandbox/repo"
  _claude_rc_make_repo "$repo" "$CLAUDE_RC_HOME"
  : > "$CLAUDE_RC_HOLD_FILE"

  # VERSIONS_DIR 안의 실파일과 그 밖의 하드링크 별칭. 둘은 같은 dev:ino다.
  alias_dir="$sandbox/ClaudeCode.app/Contents/MacOS"
  mkdir -p "$alias_dir"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$CLAUDE_RC_VERSIONS/claude-aliased"
  chmod +x "$CLAUDE_RC_VERSIONS/claude-aliased"
  alias_exe="$alias_dir/claude"
  ln "$CLAUDE_RC_VERSIONS/claude-aliased" "$alias_exe" \
    || fail "hardlink alias fixture could not be created"

  FAKE_CLAUDE_STARTED_EXE="$alias_exe" \
    _claude_rc_run "$repo" bash "$(_claude_rc_wrapper_script)" start >/dev/null
  _claude_rc_wait_fake_claude_log "remote-control --spawn worktree" \
    || fail "fake server did not start before hardlink alias test"

  out="$(_claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1)" \
    || fail "ensure must not fail when exe is reported through a hardlink alias: $out"
  status="$(cat "$CLAUDE_RC_STATE/status.json")"
  jq -e '
    .exitCode == 0
    and (.instances[0].action != "no-server-process")
    and .instances[0].processState == "running"
    and .instances[0].runningVersion == "claude-aliased"
  ' <<<"$status" >/dev/null \
    || fail "hardlink-aliased exe must resolve to its VERSIONS_DIR name: $status"
  grep -Fq -- "하드링크 별칭" <<<"$out" \
    || fail "alias observation must be logged once on transition: $out"
  [ -s "$CLAUDE_RC_STATE/last-exe-alias" ] || fail "alias transition state must be recorded"

  # 전이에서만 남기므로 같은 상태의 두 번째 실행은 조용해야 한다.
  out="$(_claude_rc_run_maint "$repo" bash "$(_claude_rc_maint_script)" ensure 2>&1)" \
    || fail "second ensure must also succeed: $out"
  grep -Fq -- "하드링크 별칭" <<<"$out" \
    && fail "unchanged alias state must not repeat the warning every run: $out"

  _claude_rc_release_server "$repo"
}

# dev:ino 판정은 경계를 넓히는 게 아니라 더 강한 동일성 증명으로 바꾸는 것이다 —
# VERSIONS_DIR 밖의 무관한 바이너리는 여전히 탈락해야 한다 (#1060 오탐 방지 유지).
test_claude_remote_control_exe_identity_rejects_unrelated_binary() {
  local sandbox out
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  printf 'versioned\n' > "$CLAUDE_RC_VERSIONS/claude-real"
  printf 'unrelated\n' > "$sandbox/decoy"
  ln "$CLAUDE_RC_VERSIONS/claude-real" "$sandbox/aliased"

  _claude_rc_exe_identity() {
    VERSIONS_DIR="$CLAUDE_RC_VERSIONS" \
      bash -c 'set -uo pipefail; source "$1"; shift; "$@"' _ "$(_claude_rc_maint_script)" "$@"
  }

  _claude_rc_exe_identity exe_is_claude_versions_binary "$CLAUDE_RC_VERSIONS/claude-real" \
    || fail "a path inside VERSIONS_DIR must pass"
  _claude_rc_exe_identity exe_is_claude_versions_binary "$sandbox/aliased" \
    || fail "a hardlink alias of a VERSIONS_DIR binary must pass"
  if _claude_rc_exe_identity exe_is_claude_versions_binary "$sandbox/decoy"; then
    fail "an unrelated binary outside VERSIONS_DIR must still be rejected"
  fi
  if _claude_rc_exe_identity exe_is_claude_versions_binary "$sandbox/missing"; then
    fail "a nonexistent path must be rejected"
  fi
  out="$(_claude_rc_exe_identity claude_versions_entry_for_exe "$sandbox/aliased")"
  [ "$out" = "claude-real" ] || fail "alias must map back to its VERSIONS_DIR name (got: $out)"
  # 삭제된 바이너리는 비교할 inode가 없다 — 경로 기반 판정과 (deleted) 표식이 그대로 살아야 한다.
  _claude_rc_exe_identity exe_is_claude_versions_binary "$CLAUDE_RC_VERSIONS/gone (deleted)" \
    || fail "a deleted binary inside VERSIONS_DIR must still pass on its path"
}

# 별칭 경고는 상태 전이에서만 남긴다. "별칭이 없다"와 "이번 실행은 아무것도 관측하지
# 못했다"를 구분하지 못하면, no-server-process나 no-instances 실행이 한 번 끼는 것만으로
# 해소/재발 로그가 번갈아 나오는 플래핑이 된다.
test_claude_remote_control_exe_alias_transition_needs_observation() {
  local sandbox state_file results out
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  state_file="$CLAUDE_RC_STATE/last-exe-alias"
  results="$sandbox/results"

  # RESULTS_FILE 은 maint 본문 상단에서 "" 로 초기화되므로 source 뒤에 설정해야 한다.
  _claude_rc_alias_transition() {
    STATE_DIR="$CLAUDE_RC_STATE" \
      bash -c 'set -uo pipefail; source "$1"; RESULTS_FILE="$2"; log_exe_alias_transition' \
        _ "$(_claude_rc_maint_script)" "$results" 2>&1
  }

  printf '%s\t%s\n' "/repo" "/outside/claude" > "$results.alias"
  out="$(_claude_rc_alias_transition)"
  grep -Fq -- "하드링크 별칭으로 보고됨" <<<"$out" || fail "alias observation must warn once: $out"
  grep -Fq -- "/outside/claude" "$state_file" || fail "alias state must be recorded"

  rm -f "$results.alias"
  out="$(_claude_rc_alias_transition)"
  [ -z "$out" ] || fail "an ensure that observed nothing must stay silent: $out"
  grep -Fq -- "/outside/claude" "$state_file" \
    || fail "state must survive an ensure that observed nothing"

  # 관측은 했고 별칭만 사라진 경우에만 해소로 기록한다.
  printf '%s\t\n' "/repo" > "$results.alias"
  out="$(_claude_rc_alias_transition)"
  grep -Fq -- "별칭 관측이 해소됨" <<<"$out" || fail "cleared alias must be logged once: $out"
  if grep -Fq -- "/outside/claude" "$state_file"; then
    fail "cleared alias must drop the alias path from the state file"
  fi

  out="$(_claude_rc_alias_transition)"
  [ -z "$out" ] || fail "unchanged cleared state must stay silent: $out"
}

# 전이 판정은 instance 단위여야 한다. 관측 집합 전체를 하나의 상태로 비교하면 instance
# 하나가 no-server-process로 빠지는 것만으로 나머지 instance의 WARN이 재출력되고, 별칭
# instance가 빠진 실행은 "해소됨"까지 오기록한다.
test_claude_remote_control_exe_alias_transition_is_per_instance() {
  local sandbox state_file results out
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  state_file="$CLAUDE_RC_STATE/last-exe-alias"
  results="$sandbox/results"

  _claude_rc_alias_transition() {
    STATE_DIR="$CLAUDE_RC_STATE" \
      bash -c 'set -uo pipefail; source "$1"; RESULTS_FILE="$2"; log_exe_alias_transition' \
        _ "$(_claude_rc_maint_script)" "$results" 2>&1
  }

  {
    printf '%s\t%s\n' "/a" "/outside/claude"
    printf '%s\t\n' "/b"
    printf '%s\t\n' "/c"
  } > "$results.alias"
  out="$(_claude_rc_alias_transition)"
  [ "$(grep -c -- "하드링크 별칭으로 보고됨" <<<"$out")" = "1" ] \
    || fail "only the aliased instance must warn: $out"
  grep -Fq -- "/a" <<<"$out" || fail "the warning must name the aliased instance: $out"

  # /a 를 관측하지 못한 실행(no-server-process)이 끼어도 상태와 로그는 흔들리지 않는다.
  {
    printf '%s\t\n' "/b"
    printf '%s\t\n' "/c"
  } > "$results.alias"
  out="$(_claude_rc_alias_transition)"
  [ -z "$out" ] || fail "an instance dropping out must not log anything: $out"
  grep -Fq -- "/outside/claude" "$state_file" \
    || fail "an unobserved instance must keep its previous alias state"

  # 다시 전부 관측해도 값이 그대로면 재출력하지 않는다.
  {
    printf '%s\t%s\n' "/a" "/outside/claude"
    printf '%s\t\n' "/b"
    printf '%s\t\n' "/c"
  } > "$results.alias"
  out="$(_claude_rc_alias_transition)"
  [ -z "$out" ] || fail "an unchanged alias must not warn again: $out"

  # 실제로 해소된 instance만 한 줄 남긴다.
  {
    printf '%s\t\n' "/a"
    printf '%s\t\n' "/b"
    printf '%s\t\n' "/c"
  } > "$results.alias"
  out="$(_claude_rc_alias_transition)"
  [ "$(grep -c -- "별칭 관측이 해소됨" <<<"$out")" = "1" ] \
    || fail "only the recovered instance must log a clear: $out"
  grep -Fq -- "/a" <<<"$out" || fail "the clear must name the recovered instance: $out"
}

# 전이 기록은 ensure lock 밖에서 돈다. 겹친 실행이 같은 이전 상태를 읽으면 같은 전이를
# 양쪽이 출력하고 나중 rename이 다른 실행의 관측을 덮어쓰므로 전용 lock으로 직렬화한다.
test_claude_remote_control_exe_alias_transition_serializes_on_lock() {
  local sandbox state_file results lock out holder
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  state_file="$CLAUDE_RC_STATE/last-exe-alias"
  lock="$CLAUDE_RC_STATE/last-exe-alias.lock"
  results="$sandbox/results"

  _claude_rc_alias_transition() {
    ALIAS_LOCK_TIMEOUT_SECONDS="${1:-5}" STATE_DIR="$CLAUDE_RC_STATE" \
      bash -c 'set -uo pipefail; source "$1"; RESULTS_FILE="$2"; log_exe_alias_transition' \
        _ "$(_claude_rc_maint_script)" "$results" 2>&1
  }

  printf '%s\t%s\n' "/repo" "/outside/claude" > "$results.alias"

  # 다른 실행이 전이를 기록하는 중인 상태를 흉내낸다.
  flock "$lock" sleep 2 >/dev/null 2>&1 &
  holder=$!
  sleep 0.3
  # lock 획득 실패는 non-zero다 — 프로덕션 호출부(cmd_ensure)도 같은 방식으로 흡수한다.
  out="$(_claude_rc_alias_transition 1 || true)"
  [ -z "$out" ] || fail "a contended transition must stay silent: $out"
  [ ! -s "$state_file" ] || fail "a contended transition must not write state"
  wait "$holder" 2>/dev/null || true

  # 건너뛴 전이는 유실되지 않는다 — 다음 실행이 같은 관측을 그대로 기록한다.
  out="$(_claude_rc_alias_transition)"
  grep -Fq -- "하드링크 별칭으로 보고됨" <<<"$out" \
    || fail "a skipped transition must be observed by the next run: $out"
  grep -Fq -- "/outside/claude" "$state_file" || fail "alias state must be recorded"
}

# flock launcher 판정도 같은 하드링크 별칭에 노출된다 — nix.optimise가 동일 내용 store
# 파일을 합치면 lsof가 `<store>/.links/<hash>` 이름을 보고한다. 이 술어는
# pid_is_managed_server_for_path에서 parent 에 대한 accept 조건이라 false negative가 곧
# no-server-process다.
test_claude_remote_control_flock_identity_accepts_hardlink_alias() {
  local sandbox store
  sandbox="$(_claude_rc_new_sandbox)"
  _claude_rc_setup "$sandbox"
  store="$sandbox/store"
  mkdir -p "$store/aaaa-flock-0.4.0/bin" "$store/bbbb-util-linux-2.42.2-bin/bin" "$store/.links"
  printf 'flock\n' > "$store/aaaa-flock-0.4.0/bin/flock"
  printf 'util\n' > "$store/bbbb-util-linux-2.42.2-bin/bin/flock"
  printf 'unrelated\n' > "$sandbox/decoy"
  ln "$store/aaaa-flock-0.4.0/bin/flock" "$store/.links/deadbeef"
  ln "$store/bbbb-util-linux-2.42.2-bin/bin/flock" "$store/.links/cafebabe"

  _claude_rc_flock_identity() {
    NIX_STORE_DIR="$store" \
      bash -c 'set -uo pipefail; source "$1"; shift; "$@"' \
        _ "$(_claude_rc_maint_script)" exe_is_flock_store_binary "$1"
  }

  _claude_rc_flock_identity "$store/aaaa-flock-0.4.0/bin/flock" \
    || fail "a store flock path must pass"
  _claude_rc_flock_identity "$store/.links/deadbeef" \
    || fail "a hardlink alias of the store flock must pass"
  _claude_rc_flock_identity "$store/.links/cafebabe" \
    || fail "a hardlink alias of the util-linux flock must pass"
  if _claude_rc_flock_identity "$sandbox/decoy"; then
    fail "an unrelated binary outside the store must still be rejected"
  fi
  printf 'inside\n' > "$store/decoy"
  if _claude_rc_flock_identity "$store/decoy"; then
    fail "an unrelated binary inside the store must still be rejected"
  fi
  if _claude_rc_flock_identity "$store/missing"; then
    fail "a nonexistent path must be rejected"
  fi
  # 삭제된 바이너리는 비교할 inode가 없다 — 경로 기반 판정이 그대로 살아야 한다.
  _claude_rc_flock_identity "$store/cccc-flock-0.4.0/bin/flock" \
    || fail "a deleted store flock must still pass on its path"
}
