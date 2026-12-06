#!/usr/bin/env bash
# PreToolUse Hook: Bash tool 명령 가드
# 차단 대상: (1) 시스템 bash 3.2 강제 호출 (2) zsh에서 실패하는 bash 전용 확장
# (3) darwin-rebuild/nixos-rebuild 직접 실행 (4) `sudo -n true` 프록시 확인 (5) 자기 머신 SSH.
# 각 규칙의 근거는 해당 검사 위 [WHY] 주석에 둔다.
# [WHY] macOS /bin/bash는 Apple의 GPLv3 회피로 3.2.x에 고정되어
# `declare -A` 등 bash 4+ 기능이 `invalid option`으로 실패. Nix bash 5.x가
# PATH 최상단에 있으므로 `/bin/bash` 절대경로 호출과 `#!/bin/bash` shebang을
# 차단해 PATH-resolved bash로 유도한다.

command -v jq >/dev/null 2>&1 || exit 0

HOOK_RUNTIME_LIB="${HOOK_RUNTIME_LIB:-$HOME/.claude/lib/hook-runtime.sh}"
[ -f "$HOOK_RUNTIME_LIB" ] || exit 0
# shellcheck source=../lib/hook-runtime.sh
. "$HOOK_RUNTIME_LIB"

INPUT=$(cat)
TOOL_NAME=$(printf '%s' "$INPUT" | hook_parse_tool_name)

_deny() {
  # [WHY] 공식 최신 PreToolUse 스펙: hookSpecificOutput.permissionDecision
  # (top-level {decision:"block"}은 legacy). permissionDecisionReason은 "deny"에서
  # Claude에 전달되어 다음 시도를 교정한다.
  jq -n --arg reason "$1" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $reason}}'
  exit 0
}

case "$TOOL_NAME" in
  Bash)
    CMD=$(printf '%s' "$INPUT" | hook_parse_json_path '.tool_input.command // empty')
    # [WHY] 명령 세그먼트 시작(라인 시작, `;`, `&&`, `||`, `|`, `(`) 뒤에서
    # `/bin/bash`가 실행되는 케이스만 매치. `grep /bin/bash README`나
    # `test -x /bin/bash` 같은 문자열 언급은 통과.
    # Trade-off: quoted path(`"/bin/bash"`), 변수 치환, `sudo /bin/bash`는 MISS —
    # 주 방어선은 shebang 마이그레이션이며 여기서는 heredoc 등 주 호출 패턴 차단이 목적.
    if printf '%s' "$CMD" | grep -Eq '(^|[;&|(])[[:space:]]*/bin/bash([[:space:]<>]|$)'; then
      _deny "[system-bash-guard] Bash command에서 /bin/bash 절대경로 호출이 감지되었습니다. macOS /bin/bash는 3.2 (GPLv3 legacy)로 'declare -A' 등 bash 4+ 기능이 실패합니다. 대안: \`bash <<'EOF'\` (PATH 기반 해석; Claude Code 세션 PATH에 있는 Nix bash 5.x가 선택됨)."
    fi

    # [WHY] Bash tool의 inline 명령은 사용자 로그인 셸(zsh)이 해석한다. 아래 bash 전용 확장은
    # zsh에서 `bad substitution`으로 실패한다(zsh -fc 실측). 셸이 확장하지 않는 구간은 검사에서
    # 뺀다: 따옴표 붙은 heredoc 태그의 본문(`bash <<'EOF'`), 한 줄 안의 작은따옴표 구간
    # (`bash -c '...'`), 백슬래시로 이스케이프한 `\${`.
    # Trade-off: 여러 줄에 걸친 작은따옴표 구간은 걸러내지 못해 오탐할 수 있다 — 그때는 안내대로
    # 따옴표 붙은 heredoc으로 옮기면 통과한다.
    ZSH_VISIBLE=$(printf '%s\n' "$CMD" | awk '
      BEGIN { tag = "" }
      {
        if (tag != "") { t = $0; sub(/^[ \t]+/, "", t); if (t == tag) tag = ""; next }
        line = $0
        if (match(line, /<<-?[ \t]*["\047][A-Za-z_][A-Za-z_0-9]*["\047]/)) {
          m = substr(line, RSTART, RLENGTH)
          gsub(/^<<-?[ \t]*["\047]|["\047]$/, "", m)
          tag = m
        }
        gsub(/\047[^\047]*\047/, "", line)
        print line
      }')
    if printf '%s' "$ZSH_VISIBLE" | grep -Eq '(^|[^\\])\$\{![A-Za-z_]'; then
      _deny "[system-bash-guard] bash 전용 간접 참조/키 열거(\${!var}, \${!arr[@]})는 Bash tool의 zsh에서 bad substitution으로 실패합니다. zsh 대안: \${(P)var} (간접 참조), \${(k)arr} (연관 배열 키). bash 문법이 필요하면 \`bash <<'EOF'\` heredoc 안에서 실행하세요."
    fi
    if printf '%s' "$ZSH_VISIBLE" | grep -Eq '(^|[^\\])\$\{[A-Za-z_][A-Za-z_0-9]*(\[[^]]*\])?(\^\^?|,,?)[^}]*\}'; then
      _deny "[system-bash-guard] bash 전용 대소문자 변환(\${var^^}, \${var,,}, \${var^}, \${var,})은 Bash tool의 zsh에서 bad substitution으로 실패합니다. zsh 대안: \${(U)var} / \${(L)var}, 첫 글자만이면 \${(U)var:0:1}\${var:1}. bash 문법이 필요하면 \`bash <<'EOF'\` heredoc 안에서 실행하세요."
    fi

    # [WHY] 재빌드 직접 실행과 자기 머신 SSH는 명령 세그먼트를 토큰으로 해석해 판정한다. 하위 명령이
    # 옵션 뒤에 오거나(`darwin-rebuild --flake . switch`), sudo가 값 있는 옵션을 받거나(`sudo -u root`),
    # 목적지에 `user@`가 붙는 형태를 정규식 한 줄로는 놓쳤다.
    # - 세그먼트 첫 명령어만 본다: 환경 변수 할당, env/command/exec/nohup/time, sudo와 그 옵션을 건너뛴
    #   실제 명령. `grep "darwin-rebuild switch"`, `echo ssh mac` 같은 인자 언급은 통과.
    # - sudo의 목록 조회(-l/-ll)는 적용 규칙을 확인하는 진단이라 통과.
    # - 호스트 alias는 상대 머신에만 정의된다: Mac에서 minipc, MiniPC에서 mac.
    # Trade-off: `bash -c '...'`처럼 따옴표 안에서 실행되는 명령은 MISS. 반대로 원격 명령 문자열 안의
    # `&&` 뒤 `ssh <자기 alias>`는 세그먼트 시작으로 보여 막힐 수 있다.
    case "$(uname -s 2>/dev/null)" in
      Darwin) SELF_SSH_ALIAS=mac ;;
      Linux) SELF_SSH_ALIAS=minipc ;;
      *) SELF_SSH_ALIAS="" ;;
    esac
    CMD_VIOLATION=$(printf '%s\n' "$CMD" | SELF="$SELF_SSH_ALIAS" awk '
      function strip(s) { gsub(/["\047]/, "", s); return s }
      {
        n = split($0, segs, /&&|\|\||[;|()]/)
        for (i = 1; i <= n; i++) {
          s = segs[i]; sub(/^[ \t]+/, "", s)
          m = split(s, t, /[ \t]+/)
          j = 1; listing = 0
          while (j <= m) {
            if (t[j] ~ /^[A-Za-z_][A-Za-z_0-9]*=/ || t[j] ~ /^(env|command|exec|nohup|time)$/) { j++; continue }
            if (t[j] == "sudo") {
              j++
              while (j <= m && t[j] ~ /^-/) {
                o = t[j]
                if (o == "--") { j++; break }
                if (o == "--list" || o == "-l" || o == "-ll") { listing = 1; j++; continue }
                if (o ~ /^--(user|group|chdir|host|prompt|role|type|other-user|command-timeout|close-from)$/) { j += 2; continue }
                if (o ~ /^--/) { j++; continue }
                if (o ~ /^-[ugCDhprtUTR]$/) { j += 2; continue }
                if (o ~ /^-[ugCDhprtUTR]./) { j++; continue }
                if (o ~ /^-[A-Za-z]*l/) listing = 1
                j++
              }
              continue
            }
            break
          }
          if (j > m || listing) continue
          base = t[j]; sub(/.*\//, "", base)
          if (base == "darwin-rebuild" || base == "nixos-rebuild" || base == "nixos-rebuild-ng") {
            for (k = j + 1; k <= m; k++)
              if (strip(t[k]) ~ /^(switch|boot|test|build|activate|dry-build|dry-activate|build-vm|build-vm-with-bootloader)$/) { print "rebuild"; exit }
            continue
          }
          if (base == "ssh" && ENVIRON["SELF"] != "") {
            k = j + 1
            while (k <= m && t[k] ~ /^-/) {
              o = t[k]
              if (o == "--") { k++; break }
              for (c = 2; c <= length(o); c++) {
                if (index("BbcDEeFIiJLlmOoPpQRSWw", substr(o, c, 1))) { if (c == length(o)) k++; break }
              }
              k++
            }
            if (k > m) continue
            dest = strip(t[k]); sub(/^ssh:\/\//, "", dest); sub(/^.*@/, "", dest); sub(/:[0-9]+$/, "", dest)
            if (dest == ENVIRON["SELF"]) { print "ssh"; exit }
          }
        }
      }')
    if [ "$CMD_VIOLATION" = rebuild ]; then
      _deny "[system-bash-guard] darwin-rebuild/nixos-rebuild를 직접 실행하지 않습니다. 시스템 적용은 \`nrs\`를 사용하세요 (preview, launchd 정리, worktree relink 포함)."
    fi
    # [WHY] `true`의 sudo 결과는 `true`에 매칭되는 규칙이 정한다. 재빌드 명령의 규칙과 다를 수
    # 있어 nrs 실행 가능 여부의 프록시로 쓰면 오진한다.
    if printf '%s' "$CMD" | grep -Eq '(^|[;&|(])[[:space:]]*sudo[[:space:]]+-n[[:space:]]+true([[:space:];&|)]|$)'; then
      _deny "[system-bash-guard] \`sudo -n true\`는 nrs 실행 가능 여부의 프록시가 아닙니다 (명령별 sudo 규칙이 다를 수 있음). 적용된 규칙은 \`sudo -n -ll /run/current-system/sw/bin/darwin-rebuild switch\` 출력의 'Options: !authenticate'로 확인하고, 실행 가능 여부는 nrs를 실제로 실행해 확인하세요 (비TTY에서는 hang 없이 즉시 실패합니다)."
    fi
    # [WHY] 자기 자신에게 SSH 하면 로컬에서 할 일을 원격 왕복으로 바꾸거나 이름 해석 실패로 끝난다.
    if [ "$CMD_VIOLATION" = ssh ]; then
      _deny "[system-bash-guard] 현재 머신 자신(${SELF_SSH_ALIAS})에게 SSH 하지 않습니다. 이 명령은 로컬에서 직접 실행하세요. 다른 머신 접속은 Mac에서 \`ssh minipc\`, MiniPC에서 \`ssh mac\`입니다."
    fi
    ;;
  Write)
    CONTENT=$(printf '%s' "$INPUT" | hook_parse_json_path '.tool_input.content // empty')
    if printf '%s' "$CONTENT" | grep -Eq '^#!/bin/bash([[:space:]]|$)'; then
      _deny "[system-bash-guard] Write content의 shebang이 #!/bin/bash입니다. macOS /bin/bash는 3.2 (GPLv3 legacy)로 bash 4+ 기능이 실패합니다. 대안: #!/usr/bin/env bash (호출 환경 PATH를 통해 bash가 해석됨; launchd/systemd처럼 PATH가 통제된 컨텍스트에서는 해당 agent의 PATH에 Nix bash 경로가 포함되는지 별도 확인 필요)."
    fi
    ;;
  Edit)
    FILE_PATH=$(printf '%s' "$INPUT" | hook_parse_json_path '.tool_input.file_path // empty')
    OLD_STR=$(printf '%s' "$INPUT" | hook_parse_json_path '.tool_input.old_string // empty')
    NEW_STR=$(printf '%s' "$INPUT" | hook_parse_json_path '.tool_input.new_string // empty')
    # [WHY] new_string만 검사하면 partial 치환(예: old="/usr/bin/env bash",
    # new="/bin/bash")이 post-edit shebang을 #!/bin/bash로 만들어도 우회된다.
    # old_string을 new_string으로 치환한 전체 결과에서 검사하여 bypass를 차단.
    # fragile-hardcoding-guard.sh:52-74의 awk 재구성 패턴을 따른다.
    POST_EDIT=""
    if [ -n "$OLD_STR" ] && [ -n "$FILE_PATH" ] && [ -f "$FILE_PATH" ]; then
      POST_EDIT=$(OLD_STR="$OLD_STR" NEW_STR="$NEW_STR" awk '
        BEGIN { RS="\0"; ORS="" }
        {
          old = ENVIRON["OLD_STR"]; new = ENVIRON["NEW_STR"]
          idx = index($0, old)
          if (idx > 0) { print substr($0, 1, idx-1) new substr($0, idx+length(old)); exit 0 }
          else { exit 1 }
        }' "$FILE_PATH" 2>/dev/null)
      [ -z "$POST_EDIT" ] && POST_EDIT="$NEW_STR"
    else
      POST_EDIT="$NEW_STR"
    fi
    if printf '%s' "$POST_EDIT" | grep -Eq '^#!/bin/bash([[:space:]]|$)'; then
      _deny "[system-bash-guard] Edit 결과 파일의 shebang이 #!/bin/bash입니다 (post-edit 재구성 검사). macOS /bin/bash는 3.2 (GPLv3 legacy)로 bash 4+ 기능이 실패합니다. 대안: #!/usr/bin/env bash (호출 환경 PATH를 통해 bash가 해석됨; launchd/systemd처럼 PATH가 통제된 컨텍스트에서는 해당 agent의 PATH에 Nix bash 경로가 포함되는지 별도 확인 필요)."
    fi
    ;;
esac

exit 0
