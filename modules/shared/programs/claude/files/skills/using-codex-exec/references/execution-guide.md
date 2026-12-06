# 실행 방식별 예제

실행 전 [실행 계약](execution-contracts.md)을 적용한다. 플래그 조합은 [CLI 참조](cli-reference.md)를 따른다.

## 표준 실행 절차

NixOS의 bubblewrap 의존은 [known-issues.md §16](known-issues.md#16-nixos-bwrap-의존)을 참조한다.

### 일반 exec — Claude Code·headless 자동화

프롬프트를 파일로 작성하고, stdin 파이프로 전달하며, `-o`로 결과를 저장한다.
아래 고정 `/tmp` 경로는 단일 수동 실행 데모다 — 동시/병렬 실행은 결과·로그를 서로 덮어쓰므로
세션별 네임스페이스 디렉토리로 격리한다 ([known-issues.md §12](known-issues.md#12-동시-다중-세션-간-tmpda--경쟁-상태);
경로 격리 시 임의 suffix의 literal 재사용 규칙은 [#632 절](known-issues.md#literal-재사용-시-random-suffix-환각-금지-issue-632)을 따른다):

```bash
cat > /tmp/prompt.md <<'PROMPT'
이 변경의 배포 리스크를 3개 이내로 지적한다.
PROMPT
```

⚠️ `run_in_background` 환경: 여기서 Bash tool 호출을 종료하고, 아래를 별도 호출로 실행한다 ([§11](known-issues.md) 하위 항목).

```zsh
# marker must apply to `codex`, not `cat` (issue #585): Codex 0.124+ user-level hooks의 early-exit 신호.
[ -s /tmp/prompt.md ] || { echo "missing/empty prompt" >&2; exit 1; }
rm -f /tmp/result.md || exit 1   # 이전 실행의 non-empty 잔존 결과로 인한 오판 방지
set -o pipefail
if cat /tmp/prompt.md | env CODEX_PROGRAMMATIC=1 CODEX_EXEC_REQUIRE_NONEMPTY=/tmp/result.md codex-exec-supervised \
  -s workspace-write -o /tmp/result.md - \
  > /tmp/stdout.log 2> /tmp/stderr.log; then
  pipe_rcs=("${pipestatus[@]}")
else
  pipe_rcs=("${pipestatus[@]}")
fi
# zsh 1-base. Bash로 옮길 때는 PIPESTATUS와 0-base를 함께 사용한다. cat 실패도 판정에 포함.
[ "${pipe_rcs[1]}" -eq 0 ] && [ "${pipe_rcs[2]}" -eq 0 ]
# wrapper rc에는 결과 파일 검증이 포함된다. 위가 실패했을 때만 /tmp/stderr.log를 원인 분류에 사용한다
# (성공 계약 조건 3; ANSI·프롬프트 에코 함정과 분류 절차는 known-issues.md §0-1).
```

이 문서의 exec·resume 예시는 빈 결과 검증을 wrapper에 위임한다 (issue #1228).
`CODEX_EXEC_REQUIRE_NONEMPTY=<결과 파일 절대경로>`를 설정하면 codex가 exit 0인데 그 경로가
non-empty regular file이 아닐 때 wrapper가 rc 3 + stderr 식별자
`codex-exec-supervised: empty output`으로 실패한다.

- 판별은 rc 3 단독이 아니라 rc 3 + 해당 stderr 식별자 조합으로 한다 — codex passthrough
  규약상 codex 자체도 3을 반환할 수 있다 (식별자 부재 = codex의 3).
- 호출자 계약: 실행 전 대상 파일을 삭제/초기화해야 한다. 이전 실행의 stale 파일이 있으면
  이번 실행이 아무것도 안 써도 통과한다 (위 예시의 `rm -f /tmp/result.md`가 그 역할).
- timeout rc(124/137)와 codex 오류 rc는 덮어쓰지 않는다 — 검사는 codex rc 0일 때만 수행된다.
- 값은 절대경로만 허용 (빈 값·상대경로는 invalid env 규약대로 exit 127).

이 변수를 지원하지 않는 구 wrapper 또는 위임할 수 없는 환경에서는 변수 없이 호출하고,
각 예시의 rc 검사에 `test -f <결과 파일> && test -s <결과 파일>`을 추가해 직접 확인한다.
이 fallback도 실행 전 `rm -f` 초기화와 resume의 session id·응답 context 검사를 유지한다.

wrapper 계약(정본 env 5개·기본값/상한·exit code·`--check` 범위)의 정본은 `modules/shared/scripts/codex-exec-supervised.sh`
헤더이고, 런타임에서는 `codex-exec-supervised --check`가 같은 목록을 stderr로 출력한다 (wrapper에는 자체
`--help`가 없다 — `--help`는 codex exec로 passthrough). `CODEX_EXEC_*`는 파이프 오른쪽 wrapper 호출 앞에만
붙인다. 정본 스크립트 수정 후 재배포(activation) 전에는 배포본 live 검증을 하지 않는다 (shim이 구 버전을 가리킴).
상세 계약은 [known-issues.md §15](known-issues.md#15-codex-exec-supervised-wrapper로-14-위에-timeout-budget-한계-보강-issue-593)를 참조한다.

사용자가 literal raw 실행을 요청한 1회성 수동 진단에서는 인라인 프롬프트도 가능하다:

```bash
env CODEX_PROGRAMMATIC=1 codex exec -s workspace-write "git diff 기준으로 회귀 가능성 한 줄 요약"
```

### 코드 리뷰 — scope flag만 사용 (Claude Code·headless 자동화)

scope별 택일 예제는 [patterns.md](patterns.md) 패턴 2, 실패 시 stderr 원인 분류는
[known-issues.md §0-1](known-issues.md#0-1-stderr-원인-분류-절차)을 따른다.

### 코드 리뷰 — 커스텀 지시 필요

PROMPT과 scope flag이 상호 배타이므로, 두 가지 대안 중 선택한다:

방법 A — AGENTS.md 활용 (영구 지시, review diff 스코핑 유지)

프로젝트 `AGENTS.md` 또는 `~/.codex/AGENTS.override.md`에 리뷰 정책을 배치한 뒤,
scope flag으로 review를 실행하면 지시가 적용된다 — 단 적용 범위가 제한적이다
(재확인: 2026-08-15, 0.147.0 — 임시 repo marker 실측 4회):

| 지시 유형 | `codex exec` | `codex exec review` |
|-----------|-------------|---------------------|
| 내용·스코프 ("보안만 지적, 스타일 금지") | 적용 | 적용 (대조군 대비 스타일 지적 억제 확인) |
| 출력 형식 (첫 줄 marker, 항목 끝 태그) | 적용 | 미적용 (2회 일관) |

즉 방법 A로는 리뷰의 관점·범위를 바꿀 수 있지만 출력 형식은 강제할 수 없다. review에서
`--output-schema`도 silent no-op이므로(gotcha 11), 형식·구조화 출력이 필요하면 방법 B가 유일하다.
(지시 파일 우선순위: [references/patterns.md](patterns.md) 패턴 3 참조 — 깊이별 우선순위는 재검증 미수행)

방법 B — exec 우회 (1회성 지시, 최대 유연성): [references/patterns.md](patterns.md) 패턴 4

### 세션 재개

Claude Code/headless의 programmatic 재개는 supervised 경로를 사용한다:

```bash
SESSION="<session-id>"   # 재개할 세션 id
rm -f /tmp/resume-result.md || exit 1
resume_rc=0
env CODEX_PROGRAMMATIC=1 CODEX_EXEC_REQUIRE_NONEMPTY=/tmp/resume-result.md codex-exec-supervised resume "$SESSION" \
  -o /tmp/resume-result.md > /tmp/resume-stdout.log 2> /tmp/resume-stderr.log || resume_rc=$?

# silent fallback 검증: 반환된 session id가 요청한 세션과 일치해야 하며, 최종 판정에 연결한다.
# 배너의 "session id:"에는 ANSI escape가 낄 수 있다(하네스가 FORCE_COLOR를 주입하는 환경 실측 —
# ESC[1msession id:ESC[0m <uuid> 형태라 평문 grep -F가 항상 실패). resume에는 --color 플래그가
# 없으므로(exec 전용) ANSI 제거 후 매치가 유일한 일반해다.
sed $'s/\x1b\\[[0-9;]*m//g' /tmp/resume-stderr.log > /tmp/resume-stderr.plain
# 배너에서 값을 추출해 문자열 그대로 비교한다 — `grep -E "...$SESSION"`은 (a) 값이 ERE로
# 해석되고(thread name 수용 이후 메타문자 위험) (b) 뒤 경계가 없어 접두사 일치도 통과시킨다.
banner_session=$(sed -n 's/.*session id:[[:space:]]*\([^[:space:]]*\).*/\1/p' \
  /tmp/resume-stderr.plain | head -1)
[ "$resume_rc" -eq 0 ] \
  && [ "$banner_session" = "$SESSION" ]
# 위 판정 실패, 또는 응답(/tmp/resume-result.md)이 원 세션의 context를 잇지 않으면 재개 실패로 처리한다.
# --json 사용 시 stderr 배너 자체가 사라진다 — stdout의 thread.started 이벤트 `thread_id`를 비교한다.
```

programmatic 자동화에서는 `--last`를 쓰지 말고 세션 id를 명시한다 — [실행 계약 Gotchas](execution-contracts.md#gotchas) 4번.
실패 시그니처: [known-issues.md §20](known-issues.md#20-resume-실패-시그니처).
