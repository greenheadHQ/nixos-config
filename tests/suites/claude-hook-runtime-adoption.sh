# tests/suites/claude-hook-runtime-adoption.sh — hook-runtime parser adoption fixtures
# shellcheck shell=bash
# shellcheck disable=SC2154,SC2164

_chra_hook_runtime_lib() {
  printf '%s' "$REPO_ROOT/modules/shared/programs/claude/files/lib/hook-runtime.sh"
}

_chra_session_state_lib() {
  printf '%s' "$REPO_ROOT/modules/shared/programs/claude/files/lib/session-state.sh"
}

_chra_hook_path() {
  printf '%s' "$REPO_ROOT/modules/shared/programs/claude/files/hooks/$1"
}

_chra_run_hook() {
  local hook_name="$1" input="$2"
  shift 2
  printf '%s' "$input" | \
    env HOOK_RUNTIME_LIB="$(_chra_hook_runtime_lib)" "$@" bash "$(_chra_hook_path "$hook_name")" 2>&1
}

_chra_git_init() {
  local repo="$1"
  GIT_CONFIG_GLOBAL=/dev/null \
    GIT_CONFIG_NOSYSTEM=1 \
    git -C "$repo" -c init.templateDir= init -b main >/dev/null 2>&1
}

# 환경에 전역 ignore가 있을 수 있으므로(git은 core.excludesFile 미설정 시
# $XDG_CONFIG_HOME/git/ignore를 보며 GIT_CONFIG_GLOBAL로는 무력화되지 않는다) HOME·
# XDG_CONFIG_HOME을 sandbox로 돌리고 -f로 무조건 track한다. 실제 repo의 README.md도
# 같은 이유로 force-add된 상태라 fixture가 현실과 일치한다.
_chra_git_add_forced() {
  local repo="$1"
  shift
  HOME="$repo" \
    XDG_CONFIG_HOME="$repo/.xdg-void" \
    GIT_CONFIG_GLOBAL=/dev/null \
    GIT_CONFIG_NOSYSTEM=1 \
    git -C "$repo" add -f -- "$@" >/dev/null
}

_chra_make_old_file() {
  local path="$1"
  printf '%s\n' "old transient buffer" > "$path"
  touch -d '10 days ago' "$path" 2>/dev/null || touch -t 200001010000 "$path"
}

# GNU 전용 상대시간 표기가 없는 환경(BSD touch)에서는 고정 과거 시각으로 대체한다.
_chra_backdate() {
  local path="$1" days="$2"
  touch -d "$days days ago" "$path" 2>/dev/null || touch -t 200001010000 "$path"
}

# 회수된 buffer는 삭제가 아니라 .trash/<YYYY-MM-DD>/ 아래로 옮겨져 복구 가능해야 한다.
_chra_trash_has() {
  local plans="$1" name="$2"
  find "$plans/.trash" -mindepth 2 -maxdepth 2 -type f -name "$name" 2>/dev/null \
    | grep -q .
}

_chra_marker_path() {
  local home="$1" cwd="$2"
  HOME="$home" SESSION_STATE_LIB="$(_chra_session_state_lib)" CWD_FOR_MARKER="$cwd" \
    bash -c '. "$SESSION_STATE_LIB"; marker_path_for_cwd "$CWD_FOR_MARKER"'
}

test_nrs_session_cleanup_hook_empty_malformed_and_nonrepo_input_noop() {
  local sandbox home input out
  sandbox=$(new_sandbox)
  home="$sandbox/home"
  mkdir -p "$home"

  out=$(_chra_run_hook "nrs-session-cleanup.sh" "" HOME="$home")
  [[ -z "$out" ]] || fail "expected nrs cleanup empty stdin to noop, got: $out"

  out=$(_chra_run_hook "nrs-session-cleanup.sh" '{"cwd":' HOME="$home")
  [[ -z "$out" ]] || fail "expected nrs cleanup malformed JSON to noop, got: $out"

  input=$(jq -n --arg cwd "$sandbox/not-a-git-repo" '{cwd:$cwd}')
  out=$(_chra_run_hook "nrs-session-cleanup.sh" "$input" HOME="$home")
  [[ -z "$out" ]] || fail "expected nrs cleanup non-repo cwd to noop, got: $out"
}

test_plans_gc_hook_removes_old_transient_buffer() {
  local sandbox home repo old input out
  sandbox=$(new_sandbox)
  home="$sandbox/home"
  repo="$sandbox/repo"
  mkdir -p "$home" "$repo/.claude/plans"
  _chra_git_init "$repo"
  old="$repo/.claude/plans/demo-1a2b3c4d.md"
  _chra_make_old_file "$old"

  input=$(jq -n --arg cwd "$repo" '{cwd:$cwd}')
  out=$(_chra_run_hook "plans-gc.sh" "$input" HOME="$home")
  [[ -z "$out" ]] || fail "expected plans-gc normal input to produce no stdout, got: $out"
  [ ! -e "$old" ] || fail "expected plans-gc to retire old transient buffer"
  _chra_trash_has "$repo/.claude/plans" "demo-1a2b3c4d.md" || \
    fail "expected retired buffer to be recoverable under .trash/<date>/"
}

test_plans_gc_hook_empty_and_malformed_input_noop() {
  local sandbox home repo keep out
  sandbox=$(new_sandbox)
  home="$sandbox/home"
  repo="$sandbox/repo"
  mkdir -p "$home" "$repo/.claude/plans"
  _chra_git_init "$repo"
  keep="$repo/.claude/plans/demo-1a2b3c4d.md"
  _chra_make_old_file "$keep"

  out=$(_chra_run_hook "plans-gc.sh" "" HOME="$home")
  [[ -z "$out" ]] || fail "expected plans-gc empty stdin to noop, got: $out"
  [ -f "$keep" ] || fail "expected plans-gc empty stdin not to remove files"

  out=$(_chra_run_hook "plans-gc.sh" '{"cwd":' HOME="$home")
  [[ -z "$out" ]] || fail "expected plans-gc malformed JSON to noop, got: $out"
  [ -f "$keep" ] || fail "expected plans-gc malformed JSON not to remove files"
}

_chra_plans_gc_preserves_unsafe_destination() {
  local level="$1" kind sandbox home repo plans day dest external input out link
  day=$(date +%Y-%m-%d)
  for kind in symlink dangling file; do
    sandbox=$(new_sandbox)
    home="$sandbox/home"
    repo="$sandbox/repo"
    plans="$repo/.claude/plans"
    external="$sandbox/external"
    mkdir -p "$home" "$plans" "$external/expired"
    _chra_git_init "$repo"
    _chra_make_old_file "$plans/demo-1a2b3c4d.md"
    printf '%s\n' "external sentinel" > "$external/sentinel"
    printf '%s\n' "expired sentinel" > "$external/expired/sentinel"
    _chra_backdate "$external/expired" 40

    dest="$plans/.trash"
    link="../../../external"
    if [[ "$level" == date ]]; then
      mkdir -p "$dest"
      dest="$dest/$day"
      link="../../../../external"
    fi
    case "$kind" in
      symlink) ln -s "$link" "$dest" ;;
      dangling)
        link="${link%external}missing"
        ln -s "$link" "$dest"
        ;;
      file) printf '%s\n' "destination sentinel" > "$dest" ;;
    esac

    input=$(jq -n --arg cwd "$repo" '{cwd:$cwd}')
    out=$(_chra_run_hook "plans-gc.sh" "$input" HOME="$home")
    [[ -z "$out" ]] || fail "expected $level $kind destination to quietly noop, got: $out"
    [ -f "$plans/demo-1a2b3c4d.md" ] || \
      fail "expected plans-gc to preserve source at $level $kind destination"
    assert_file_contains "$plans/demo-1a2b3c4d.md" "old transient buffer"
    if [[ "$kind" == file ]]; then
      assert_file_contains "$dest" "destination sentinel"
    else
      [[ -L "$dest" && "$(readlink "$dest")" == "$link" ]] || \
        fail "expected plans-gc to preserve $level $kind destination link"
    fi
    assert_file_contains "$external/sentinel" "external sentinel"
    assert_file_contains "$external/expired/sentinel" "expired sentinel"
    [[ ! -e "$external/demo-1a2b3c4d.md" && ! -e "$external/$day" ]] || \
      fail "expected plans-gc not to move source through $level $kind destination"
    [[ ! -e "$sandbox/missing" ]] || fail "expected plans-gc not to create dangling link target"
  done
}

test_plans_gc_hook_preserves_source_for_unsafe_trash_root() {
  _chra_plans_gc_preserves_unsafe_destination trash
}

test_plans_gc_hook_preserves_source_for_unsafe_date_destination() {
  _chra_plans_gc_preserves_unsafe_destination date
}

test_plans_gc_hook_preserves_existing_trash_entries() {
  local sandbox home repo plans dest input out
  sandbox=$(new_sandbox)
  home="$sandbox/home"
  repo="$sandbox/repo"
  plans="$repo/.claude/plans"
  dest="$plans/.trash/$(date +%Y-%m-%d)"
  mkdir -p "$home" "$dest"
  _chra_git_init "$repo"
  _chra_make_old_file "$plans/demo-1a2b3c4d.md"
  printf '%s\n' "previously retired buffer" > "$dest/demo-1a2b3c4d.md"
  ln -s missing "$dest/demo-1a2b3c4d.md.1"

  input=$(jq -n --arg cwd "$repo" '{cwd:$cwd}')
  out=$(_chra_run_hook "plans-gc.sh" "$input" HOME="$home")
  [[ -z "$out" ]] || fail "expected plans-gc collision run to produce no stdout, got: $out"
  [ ! -e "$plans/demo-1a2b3c4d.md" ] || fail "expected plans-gc to retire old buffer"
  assert_file_contains "$dest/demo-1a2b3c4d.md" "previously retired buffer"
  [[ -L "$dest/demo-1a2b3c4d.md.1" && "$(readlink "$dest/demo-1a2b3c4d.md.1")" == missing ]] || \
    fail "expected plans-gc not to overwrite existing dangling destination link"
  assert_file_contains "$dest/demo-1a2b3c4d.md.2" "old transient buffer"
}

test_plans_gc_hook_removes_slug_buffers_and_preserves_docs() {
  local sandbox home repo plans input out
  sandbox=$(new_sandbox)
  home="$sandbox/home"
  repo="$sandbox/repo"
  plans="$repo/.claude/plans"
  mkdir -p "$home" "$plans"
  _chra_git_init "$repo"

  # GC 대상: mtime 임계 초과 + untracked인 3단어 -ing slug buffer
  _chra_make_old_file "$plans/calm-pondering-llama.md"
  # 보존: 3단어이지만 가운데가 -ing가 아닌 사용자 SSOT 문서
  _chra_make_old_file "$plans/codex-pushover-credentials.md"
  # 보존: 날짜 prefix 문서. 이름 뒷부분이 slug 형태라 정규식 앵커(^)가 실제 방어선이다
  _chra_make_old_file "$plans/2026-05-01-calm-pondering-llama.md"
  # 보존: slug 파일명이지만 본문에 SSOT 마커가 있는 사람 문서
  printf '%s\n\n%s\n' "# Plan: 사람이 쓴 문서" "## Document Status" \
    > "$plans/wise-kindling-eich.md"
  _chra_backdate "$plans/wise-kindling-eich.md" 10
  # 보존: mtime 임계 내 최근 slug buffer
  printf '%s\n' "recent slug buffer" > "$plans/eager-riding-bubble.md"
  # 보존: slug 파일명이지만 git-tracked
  _chra_make_old_file "$plans/kind-soaring-honey.md"
  _chra_git_add_forced "$repo" "$plans/kind-soaring-honey.md" || \
    fail "fixture setup: expected forced git add to track slug-named file"
  # 만료 대상: 유예를 넘긴 trash 날짜 디렉토리
  mkdir -p "$plans/.trash/2026-01-01"
  printf '%s\n' "expired" > "$plans/.trash/2026-01-01/old-1a2b3c4d.md"
  _chra_backdate "$plans/.trash/2026-01-01" 40

  input=$(jq -n --arg cwd "$repo" '{cwd:$cwd}')
  out=$(_chra_run_hook "plans-gc.sh" "$input" HOME="$home")
  [[ -z "$out" ]] || fail "expected plans-gc slug run to produce no stdout, got: $out"
  [ ! -e "$plans/calm-pondering-llama.md" ] || \
    fail "expected plans-gc to retire old three-word -ing slug buffer"
  _chra_trash_has "$plans" "calm-pondering-llama.md" || \
    fail "expected retired slug buffer to be recoverable under .trash/<date>/"
  [ -f "$plans/codex-pushover-credentials.md" ] || \
    fail "expected plans-gc to preserve non-ing three-word user doc"
  [ -f "$plans/2026-05-01-calm-pondering-llama.md" ] || \
    fail "expected plans-gc to preserve date-prefixed doc"
  [ -f "$plans/wise-kindling-eich.md" ] || \
    fail "expected plans-gc to preserve slug-named doc carrying the SSOT marker"
  [ -f "$plans/eager-riding-bubble.md" ] || \
    fail "expected plans-gc to preserve recent slug buffer"
  [ -f "$plans/kind-soaring-honey.md" ] || \
    fail "expected plans-gc to preserve git-tracked slug-named file"
  [ ! -d "$plans/.trash/2026-01-01" ] || \
    fail "expected plans-gc to expire trash date dir past TRASH_KEEP_DAYS"
}

test_record_last_session_hook_normal_input_writes_marker() {
  local sandbox home cwd sid input out marker
  sandbox=$(new_sandbox)
  home="$sandbox/home"
  cwd="$sandbox/project"
  sid="sid-abc_1"
  mkdir -p "$home" "$cwd"
  input=$(jq -n --arg sid "$sid" --arg cwd "$cwd" '{session_id:$sid,cwd:$cwd}')

  out=$(_chra_run_hook "record-last-session.sh" "$input" \
    HOME="$home" SESSION_STATE_LIB="$(_chra_session_state_lib)")
  [[ -z "$out" ]] || fail "expected record-last-session normal input to produce no stdout, got: $out"
  marker=$(_chra_marker_path "$home" "$cwd")
  assert_file_contains "$marker" "$sid"
}

test_record_last_session_hook_empty_malformed_and_subagent_noop() {
  local sandbox home cwd sid input out marker
  sandbox=$(new_sandbox)
  home="$sandbox/home"
  cwd="$sandbox/project"
  sid="sid-abc_1"
  mkdir -p "$home" "$cwd"
  marker=$(_chra_marker_path "$home" "$cwd")

  out=$(_chra_run_hook "record-last-session.sh" "" \
    HOME="$home" SESSION_STATE_LIB="$(_chra_session_state_lib)")
  [[ -z "$out" ]] || fail "expected record-last-session empty stdin to noop, got: $out"
  [ ! -e "$marker" ] || fail "expected record-last-session empty stdin not to create marker"

  out=$(_chra_run_hook "record-last-session.sh" '{"session_id":' \
    HOME="$home" SESSION_STATE_LIB="$(_chra_session_state_lib)")
  [[ -z "$out" ]] || fail "expected record-last-session malformed JSON to noop, got: $out"
  [ ! -e "$marker" ] || fail "expected record-last-session malformed JSON not to create marker"

  input=$(jq -n --arg sid "$sid" --arg cwd "$cwd" '{agent_id:"agent-1",session_id:$sid,cwd:$cwd}')
  out=$(_chra_run_hook "record-last-session.sh" "$input" \
    HOME="$home" SESSION_STATE_LIB="$(_chra_session_state_lib)")
  [[ -z "$out" ]] || fail "expected record-last-session subagent input to noop, got: $out"
  [ ! -e "$marker" ] || fail "expected record-last-session subagent input not to create marker"
}

test_session_init_icons_hook_startup_creates_state_and_context() {
  local sandbox home cwd sid input out
  sandbox=$(new_sandbox)
  home="$sandbox/home"
  cwd="$sandbox/project"
  sid="sid-start_1"
  mkdir -p "$home" "$cwd"
  input=$(jq -n --arg sid "$sid" --arg cwd "$cwd" \
    '{session_id:$sid,source:"startup",cwd:$cwd,transcript_path:""}')

  out=$(_chra_run_hook "session-init-icons.sh" "$input" \
    HOME="$home" SESSION_STATE_LIB="$(_chra_session_state_lib)")
  assert_contains "$out" '"hookEventName": "SessionStart"'
  [ -f "$home/.claude/status-icons/$sid.json" ] || fail "expected session-init-icons to create state file"
  [ -f "$home/.claude/memos/$sid.md" ] || fail "expected session-init-icons to create memo file"
}

test_session_init_icons_hook_empty_and_malformed_input_noop() {
  local sandbox home out
  sandbox=$(new_sandbox)
  home="$sandbox/home"
  mkdir -p "$home"

  out=$(_chra_run_hook "session-init-icons.sh" "" \
    HOME="$home" SESSION_STATE_LIB="$(_chra_session_state_lib)")
  [[ -z "$out" ]] || fail "expected session-init-icons empty stdin to noop, got: $out"

  out=$(_chra_run_hook "session-init-icons.sh" '{"session_id":' \
    HOME="$home" SESSION_STATE_LIB="$(_chra_session_state_lib)")
  [[ -z "$out" ]] || fail "expected session-init-icons malformed JSON to noop, got: $out"
}

test_system_bash_guard_hook_denies_bash_write_and_edit_patterns() {
  local sandbox file input out
  sandbox=$(new_sandbox)

  input=$(jq -n --arg cmd "/bin/bash -lc true" '{tool_name:"Bash",tool_input:{command:$cmd}}')
  out=$(_chra_run_hook "system-bash-guard.sh" "$input")
  assert_contains "$out" '"permissionDecision": "deny"'

  input=$(jq -n --arg content $'#!/bin/bash\nprintf ok\n' '{tool_name:"Write",tool_input:{content:$content}}')
  out=$(_chra_run_hook "system-bash-guard.sh" "$input")
  assert_contains "$out" '"permissionDecision": "deny"'

  file="$sandbox/script.sh"
  printf '%s\n' '#!/usr/bin/env bash' 'printf ok' > "$file"
  input=$(jq -n \
    --arg path "$file" \
    --arg old "#!/usr/bin/env bash" \
    --arg new "#!/bin/bash" \
    '{tool_name:"Edit",tool_input:{file_path:$path,old_string:$old,new_string:$new}}')
  out=$(_chra_run_hook "system-bash-guard.sh" "$input")
  assert_contains "$out" '"permissionDecision": "deny"'
}

_chra_bash_guard_decision() {
  # $1 = Bash tool command. stdout: deny | allow
  local input out
  input=$(jq -n --arg cmd "$1" '{tool_name:"Bash",tool_input:{command:$cmd}}')
  out=$(_chra_run_hook "system-bash-guard.sh" "$input")
  if [[ "$out" == *'"permissionDecision": "deny"'* ]]; then echo deny; else echo allow; fi
}

_chra_assert_bash_guard() {
  local expected="$1" cmd got
  shift
  for cmd in "$@"; do
    got=$(_chra_bash_guard_decision "$cmd")
    [[ "$got" == "$expected" ]] || fail "system-bash-guard expected $expected, got $got: $cmd"
  done
}

test_system_bash_guard_hook_denies_zsh_incompatible_bash_expansions() {
  # Bash tool의 inline 명령은 zsh가 해석한다. zsh가 확장하는 위치의 bash 전용 확장만 막는다.
  _chra_assert_bash_guard deny \
    'v=ab; echo ${v^^}' \
    'echo "${name,,}"' \
    'echo ${v^} ${v,}' \
    'for k in "${!arr[@]}"; do echo $k; done' \
    'echo ${!var}' \
    'bash -c "echo ${v^^}"' \
    $'cat <<EOF\n${v^^}\nEOF'
  _chra_assert_bash_guard allow \
    "bash -c 'echo \${v^^}'" \
    $'bash <<\'EOF\'\nv=ab; echo ${v^^} ${!x}\nEOF' \
    $'cat > x.sh <<"EOF"\necho ${v,,}\nEOF' \
    'echo \${v^^} "${v:-a,b}" ${(U)v} ${(k)arr} ${(P)var} ${v/a/^}' \
    "grep -n '\${!' file.sh" \
    'echo ${arr[@]} ${#arr[@]} ${v:0:1}'
}

test_system_bash_guard_hook_denies_direct_rebuild_and_sudo_proxy_probe() {
  _chra_assert_bash_guard deny \
    'sudo darwin-rebuild switch --flake .' \
    'cd x && darwin-rebuild build --flake .' \
    'sudo -n /run/current-system/sw/bin/darwin-rebuild switch' \
    'nixos-rebuild switch' \
    'sudo -n true' \
    'sudo -n true && nrs' \
    'darwin-rebuild --flake . switch' \
    'sudo nixos-rebuild --flake .#greenhead-minipc switch' \
    'sudo -u root darwin-rebuild switch' \
    'sudo -uroot -E darwin-rebuild --flake . switch' \
    'sudo --user=root nixos-rebuild boot --flake .' \
    'FOO=1 env BAR=2 darwin-rebuild switch' \
    'sudo env PATH=/x /run/current-system/sw/bin/darwin-rebuild --flake . switch' \
    'cd repo; nixos-rebuild --fast --flake .#h test'
  # sudo 목록 조회는 적용 규칙을 확인하는 진단이라 통과해야 한다.
  _chra_assert_bash_guard allow \
    'sudo -n -ll /run/current-system/sw/bin/darwin-rebuild switch' \
    'sudo -n -l darwin-rebuild switch' \
    'sudo -nll darwin-rebuild --flake . switch' \
    'grep -rn "darwin-rebuild switch" modules' \
    'echo darwin-rebuild --flake . switch' \
    'darwin-rebuild --help' \
    'nixos-rebuild list-generations' \
    'nrs' \
    'sudo -n -ll true'
}

test_system_bash_guard_hook_denies_ssh_to_current_host() {
  local self other
  case "$(uname -s)" in
    Darwin) self=mac other=minipc ;;
    Linux) self=minipc other=mac ;;
    *) return 0 ;;
  esac
  _chra_assert_bash_guard deny \
    "ssh $self" \
    "ssh -o BatchMode=yes $self \"ls\"" \
    "cd /tmp && ssh $self hostname" \
    "ssh user@$self" \
    "ssh greenhead@$self hostname" \
    "ssh -p 22 -i ~/.ssh/id user@$self 'ls'" \
    "ssh -tt -l greenhead $self" \
    "ssh -p22 $self" \
    "ssh ssh://user@$self:22" \
    "ssh \"$self\" hostname" \
    "FOO=1 ssh $self"
  _chra_assert_bash_guard allow \
    "ssh $other hostname" \
    "ssh user@$other hostname" \
    "ssh -l $self $other" \
    "ssh $other \"ssh $self hostname\"" \
    "ssh ${self}book" \
    "ssh user@${self}book" \
    "man ssh; echo $self"
}

test_system_bash_guard_hook_empty_and_malformed_input_noop() {
  local out
  out=$(_chra_run_hook "system-bash-guard.sh" "")
  [[ -z "$out" ]] || fail "expected system-bash-guard empty stdin to noop, got: $out"
  out=$(_chra_run_hook "system-bash-guard.sh" '{"tool_name":')
  [[ -z "$out" ]] || fail "expected system-bash-guard malformed JSON to noop, got: $out"
}
