# 실행·결과 회수·격리 계약

## 셸 transport 계약

- stdout, stderr, `-o` 결과를 서로 다른 파일에 저장한다. JSON/JSONL parser 앞에서 `2>&1`로
  stderr를 합치면 파싱이 깨진다.
- pipeline에는 `set -o pipefail`을 적용한다. zsh에서 Codex 자체 exit가 필요하면 pipeline 직후
  `codex_rc=$pipestatus[2]`로 보존한다.
- 좌측 명령(`cat` 등)의 실패까지 판정에 포함하려면 pipeline 직후 배열을 먼저 스냅샷한다
  (`pipe_rcs=("${PIPESTATUS[@]}")`; zsh는 `("${pipestatus[@]}")`) — `$?`나 개별 원소를 나중에
  읽으면 그 사이 명령이 PIPESTATUS를 리셋한다.
- `| head`, `| tail`, 뒤이은 `; echo $?`는 원래 exit를 가릴 수 있으므로 판정 경로에 두지 않는다.

적용 예: [patterns.md](patterns.md) 패턴 1.

## 성공 계약

프로세스 exit만으로 업무 성공을 판정하지 않는다. 실패 판정의 정본은 ① rc → ② 결과 파일
순서이며, stderr는 실패 판정 입력이 아니라 원인 분류 입력이다 (조건 3; 재확인: 2026-08-15, 0.147.0).
실행 전에 이전 결과 파일을 삭제·초기화하고, 실패하면 호출하지 않는다. 이전 결과의 존재나
내용이 이번 실행의 성공 근거가 되어서는 안 된다.

1. wrapper/CLI exit가 0이다.
2. 기대 산출물이 존재하고 비어 있지 않으며(`test -s "$RESULT"`) 내용이 형식 계약을 만족한다:
   - 완료 표식을 요구한 작업은 결과 본문에 그 표식이 있다 (프롬프트에서 마지막 줄 단일 판정 토큰을
     강제하면 판정이 단순해진다).
   - 첫 줄이 `VIOLATION` 등 자기신고 실패 선언이면 실패다 — read-only 리뷰어가 sandbox 거부를
     본문으로 보고해 exit 0 + non-empty를 통과한 실측 사례가 있다.
   - JSON을 요구한 작업은 코드 펜스 제거 후 `jq -e` 파싱과 필수 키 존재까지 확인한다. `-o` 파일에
     ` ```json ` 펜스·대화체 서문이 혼입되거나, 스키마 정의(`$schema` 키)가 인스턴스 대신 반환된
     실측 사례가 있다. "펜스 없이"라는 프롬프트 지시는 비결정적이라 판정식의 대체재가 아니다.
   - 결과 회수 경로는 `-o` 파일 또는 rollout의 `task_complete.last_agent_message`로 한정한다.
     stdout의 첫 유효 JSON을 취하는 파싱은 금지 — 도구 호출 전 조기 `{"issues":[]}` 선방출 실측이 있다.
   - 결과 파일 바이트 수 하한 휴리스틱은 금지한다 — 정상 판정 응답이 13~19바이트일 수 있다.
3. stderr는 rc 또는 조건 2가 실패했을 때 원인 분류에만 쓴다. `! grep -q "ERROR:"`를 1차 실패
   판정으로 쓰지 마라 — 오탐·미탐 근거와 분류 절차는
   [known-issues.md §0-1](known-issues.md#0-1-stderr-원인-분류-절차)를 따른다.
4. 반복 라운드라면 직전 결과 대비 새 finding·수정·판정 같은 진척 delta가 있다.

진척 없는 pass가 연속되면 circuit breaker로 중단하고 같은 호출을 증식시키지 않는다.
fan-out은 패턴 8 스모크를 한 번 통과한 뒤 시작한다.

실패 분류·재시도 정책(non-retryable 포함)은 [known-issues.md §0](known-issues.md#0-공통-진단) 오류 분류표가 정본이다.

### background 발사의 rc 계약

Bash tool `run_in_background` 완료 알림의 exit code는 codex가 아니라 래핑 셸의 최종 rc다
(2026-08-15, Claude Code 2.1.233 하네스 A/B 실측). 발사 명령 말미에 echo·cat 같은 꼬리 명령을
두면 전건 실패도 `completed (exit code 0)`으로 통지된다 — 독립 10세션의 background 발사 317건 중
86%가 이 형태였고, codex 전건 실패(결과 파일 0건)를 성공 알림으로 받은 사고가 실재한다.
꼬리 `echo "EXIT=$?"`는 관측성조차 제공하지 못한다(알림에서 값이 회수된 사례 0건). 표준 발사 형태:

```zsh
rm -f -- "$OUT" "$OUT.rc" || exit 1
[ -s "$PROMPT" ] || { echo "missing/empty prompt" >&2; exit 1; }
set -o pipefail
if cat "$PROMPT" | env CODEX_PROGRAMMATIC=1 codex-exec-supervised \
  -s workspace-write -o "$OUT" - > "$OUT.stdout" 2> "$OUT.stderr"; then
  pipe_rcs=("${pipestatus[@]}")
else
  pipe_rcs=("${pipestatus[@]}")  # set -e여도 실패 rc를 보존한 뒤 .rc를 기록한다
fi
rc="${pipe_rcs[2]}"            # codex의 rc (zsh 1-base). 파이프 없는 발사는 rc=$?
[ -n "$rc" ] && [ -n "${pipe_rcs[1]}" ] || { echo "rc 캡처 실패 — 셸/배열 불일치" >&2; exit 1; }
[ "${pipe_rcs[1]}" = "0" ] || rc="${pipe_rcs[1]}"   # 좌측 cat 실패도 rc에 반영 (= 문자열 비교 — 빈 값이면 위 guard가 먼저 잡는다)
printf '%s' "$rc" > "$OUT.rc" || exit 1  # rc 영속화 — 알림 유실 대비·다수 병렬 배리어의 정본
exit "$rc"                     # 하네스 완료 알림에 codex rc가 실리게 한다
```

- Bash tool 셸은 zsh다. bash에서 재사용하려면 `pipestatus` → `PIPESTATUS`, 인덱스 1-base →
  0-base로 함께 바꾼다 — 한쪽만 바꾸면 rc가 빈 값이 되어 `.rc`가 비고 계약이 무력화된다
  (위 `[ -n "$rc" ]` 가드가 그 상태를 fail-closed로 잡는다).
- `.rc`는 매 실행 전에 지우며, 파일 부재 자체를 실패로 취급한다 — guard 조기 exit 경로를 이전
  `.rc`가 가리지 않는다. `.rc=0`만으로 작업 성공을 판정하지 않고 위 결과 파일·형식 계약도 확인한다.
- 좌측 `cat` 실패(프롬프트 파일 부재·손상)는 codex가 빈 stdin으로 exit 0을 낼 수 있어 위
  스냅샷 없이는 성공으로 오판된다 — 셸 transport 계약의 배열 스냅샷 규칙과 동일 축이다.

### foreground/background 상한 불일치 (호출 방식 계약)

wrapper 기본 timeout 1800초는 호출 방식과 무관한 wrapper의 운영 budget이지만, Claude Code 하네스의 Bash tool을 경유하는 foreground 호출에서는 안쪽 예산이 하네스 상한보다 길 때 이 budget에 도달하지 못한다 — 상한은 세션 유형이 아니라 하네스 속성이라 대화형 세션과 `claude -p` headless에 공통 적용되며, Bash tool의 foreground 대기 상한은 기본 120초, `timeout` 파라미터 명시 시 최대 600초(10분)다. 초과값을 줘도 거부되지 않고 600초로 클램프된다 (재확인: 2026-08-15, Claude Code 2.1.233 — 660초 작업에 `timeout: 900000` 지정 → 600초에 발화). 안쪽 timeout(wrapper·SSH)이 하네스 상한보다 짧으면 당연히 그쪽이 먼저 발화한다.

상한 도달 시 처리는 하네스 버전에 따라 다르므로 결과 회수 계약도 갈린다:

| 하네스 동작 | 관측 | 결과 회수 |
|---|---|---|
| background 자동 전환 | 2.1.233 실측 — `Command did not complete within its 600s timeout and was moved to the background`. 프로세스는 살아 660초를 완주하고 exit 0 | 작업이 계속되므로 완료 알림의 output 경로 또는 `-o` 결과 파일에서 회수 |
| 프로세스 종료 | 2.1.220 관측 — `Exit code 143 / Command timed out` (2026-07-10 실사례: Arbiter foreground 실행이 10분에 잘리고 background 재실행으로 8분 34초 만에 성공) | 완료 알림이 오지 않는다. 종료 시점까지 이미 파일로 영속화된 산출물만 회수 가능하므로 중간 결과를 파일에 흘려두지 않았다면 유실 |

재현: 하네스 상한을 넘는 작업(예: `python3 -c "import time; time.sleep(660)"`)을 foreground로, Bash tool `timeout` 파라미터에 상한 초과값(예: 900000)을 지정해 발사하고 어느 쪽 동작이 나오는지 관측한다 (모델 호출 0).

수 분 이상 걸릴 수 있는 programmatic 호출은 처음부터 background로 실행하고, foreground가 꼭 필요하면 Bash tool `timeout` 파라미터를 반드시 명시하되 wrapper budget이 아니라 하네스 상한이 실질 상한임을 전제한다. 어느 경우든 결과는 stdout이 아니라 파일로 받는다 — 두 동작 모두 foreground 응답은 그 시점에 끊긴다.

## Gotchas

1. `--search`는 exec에서 미동작: `error: unexpected argument '--search' found` (0.147.0 동일). web search 도구는 config·플래그 없이도 exec에 제공되어 실제 동작함을 실측 (2026-08-15, 0.147.0 라이브 1회 + rollout 교차확인). 웹검색은 sandbox tier와 무관한 서버측 별개 경로다 — `-s read-only`로 셸 네트워크를 차단해도 web_search는 동작하므로 세션 격리로 오해하지 말 것. 질의는 외부로 나가므로 fail-closed 규칙을 적용한다: 저장소·서비스명, 파일 경로, private 심볼명, 시크릿, 개인정보를 제거한 일반화 질의만 허용하고, 그렇게 일반화할 수 없는 질문이면 사용자 승인 없이 web_search를 호출하지 않는다 (프롬프트에 "필요한 외부 정보는 호출자가 미리 캡처해 주입"을 명시하는 편이 안전하다).
2. `--full-auto`는 0.147.0에서 완전 제거 — 전 서브커맨드(exec/review/resume/top-level)에서 rc 2 `unexpected argument`로 즉시 실패한다 (2026-08-15 실측). 과거 세션 로그·문서 예시의 `--full-auto`를 복사하지 마라. 새 호출은 `-s workspace-write`를 사용한다. 명시한 `-s` 값이 `config.toml`의 `sandbox_mode`를 override한다 (2026-07-03, 0.142.5 실측: `-s read-only` 지정 시 config가 `danger-full-access`여도 read-only로 실행됨; 0.144.1 재검증 미수행).
3. exec auth chain 우선순위(`CODEX_API_KEY`·`OPENAI_API_KEY`·`auth.json`): [known-issues.md §17](known-issues.md#17-exec-auth-chain-우선순위와-login-status-한계)
4. 무저장 cwd의 `resume --last`는 두 실패 축이 있다 — (a) exit 0 silent fallback: 오류 대신 새 session id로 조용히 시작 (0.144.1 관측; fallback 로직은 0.147.0에도 잔존 — 도달 불가 provider 실행에서 새 세션 발급 관측). (b) 무출력 hang: 배너 이전 단계에서 무기한 정지, stderr 0바이트 (0.147.0 실측 5/5 — 대형 세션 코퍼스 환경 시그니처, wrapper timeout rc 124가 유일 구제. stderr가 완전히 비므로 stderr 기반 판정은 이 실패를 놓친다). 어느 축이든 처방 동일: `--last` 대신 세션 id 명시, supervised 경로 필수, session id·응답 context로 판정 — session id 대조는 ANSI 제거 후 값을 추출해 문자열 비교한다 ([세션 재개 예제](execution-guide.md#세션-재개) 참조; 평문 `grep -F`는 강제 컬러 환경에서 항상 실패하고, `grep -E`에 값을 직접 넣으면 접두사·메타문자 오탐이 난다).
5. 비대화형 자동화에는 top-level `codex review`가 아니라 반드시 `codex exec review`를 사용한다 — 옵션 차이는 각 `--help`가 정본이다.
6. Bash tool에서 `&` + `$!` 미작동 — shell-level 병렬 대신 `run_in_background: true` 별도 호출 + supervised stdin pipe를 사용한다 (한 응답의 여러 foreground 호출은 직렬 실행 — [using-claude-p SKILL.md "호출 상한"](../../using-claude-p/SKILL.md#호출-상한-bash-tool-경유)). Claude Code 축 v2.1.202 관측, 재검증 미수행. 상세: [known-issues.md](known-issues.md) §11
7. stdin EOF는 pipe(`cat file | ... -`)로 보장하고 banner 단독으로 hang을 판정하지 않는다: [known-issues.md](known-issues.md) §14
8. `-c hooks.*` inline override는 stdin과 독립적으로 hang을 유발한 실측 축이다. programmatic 호출에서 제거하고 [known-issues.md §15](known-issues.md#15-codex-exec-supervised-wrapper로-14-위에-timeout-budget-한계-보강-issue-593)의 supervisor·timeout 계약을 적용한다.
9. 공개 `--json`의 빈 `receiver_thread_ids`를 spawn 실패로 오판하지 않는다 — 실제 spawn은 persisted rollout으로 확인한다: [known-issues.md §19](known-issues.md#19-codex-exec---json이-multi-agent-spawnchild-이벤트를-노출하지-않음-관측성-한계)
10. `Not inside a trusted directory and --skip-git-repo-check was not specified.` — git worktree 밖 실행은 모델 호출 전 rc 1로 즉사한다 (fan-out 전멸의 최다 단일 원인 중 하나). 판정 기준·트리거 축·프리플라이트: [known-issues.md §8](known-issues.md#8-git-저장소-체크-실패), 격리 실행 블록: [patterns.md](patterns.md) 패턴 9
11. `codex exec review`의 `--output-schema`는 인자를 받되 무시하는 silent no-op이다 (재확인: 2026-08-15, 0.147.0 실측: 스키마 required 키를 지정해도 rc 0에 결과는 자연어 리뷰 텍스트, `jq -e`로 필수 키 검사 실패, stderr에 스키마 관련 경고 0건). 즉 review 경로에서는 `--output-schema`도 AGENTS.md 형식 지시도 출력 형식을 강제하지 못한다 — 구조화 출력이 필요하면 exec 우회(방법 B)를 쓰고, CI 게이트가 review의 스키마 강제를 신뢰하지 않게 한다.
12. sandbox denial은 rc 0으로 끝난다 (재확인: 2026-08-15, 0.147.0 실측: `-s read-only`에서 쓰기 지시 → 파일 미변경, rc 0, `-o`에는 모델의 자연어 보고). stderr에는 `ERROR codex_core::tools::router: error=patch rejected: writing is blocked by read-only sandbox ...`가 남지만 리터럴 `ERROR:`는 0건이라 구 판정식으로는 미탐이고, rc·결과 파일 검사로도 잡히지 않는다. 완료 표식이나 모델의 자기신고에 의존하지 마라 — 도구 호출이 거부돼도 모델은 표식을 출력할 수 있다. 쓰기를 요구한 작업의 판정은 실행 밖에서 확인하는 결정적 postcondition이어야 한다: 기대 파일의 존재·내용·해시·`git diff --quiet` 중 작업에 맞는 것을 호출자가 직접 검사한다. 보조로 stderr를 볼 때는 ANSI 제거 후 위 tracing 문자열(`error=patch rejected`)을 찾는다.
13. child가 같은 collector/fan-out을 다시 생성하게 두지 않는다 — 무한 자기증식으로 비용과 프로세스가 폭주한다. 오케스트레이션은 부모 1계층에서만 수행한다. 진척 없는 반복을 끊는 circuit breaker는 이 재귀 생성을 막지 못한다.

## 비신뢰 입력 격리 체크리스트 (미검증 — 세션 실측 6건 기반)

`-s read-only`는 trust boundary의 완결이 아니다 — 차단되는 것은 write뿐이고 read는 그대로
허용되므로, 비신뢰 텍스트를 프롬프트에 넣는 서브프로세스가 홈 설정·SSH 키·복호화된 시크릿
경로를 읽어 자유 문자열로 출력할 수 있다. 비신뢰 입력을 다룰 때:

- env는 allowlist로 최소화해 전달한다 (시크릿 리터럴을 명령 인자로 넘기지 않는다 — 프로세스
  목록·로그 노출).
- 임시 non-git cwd + `--skip-git-repo-check`로 저장소 밖에서 실행한다.
- `--ignore-user-config`와 `--ignore-rules`는 항상 쌍으로 쓴다. 단 이 조합이 차단하지 못하는
  표면이 있다 — cwd 기반 project 축(project `AGENTS.md`, `.agents/skills` 투영)은 이 플래그의
  대상이 아니며 cwd 이동만이 유일한 차단 수단이다 (재확인: 2026-08-15, 0.147.0 —
  `codex debug prompt-input`으로 모델 가시 컨텍스트를 덤프해 대조: project cwd에서는 두 마커가
  모두 존재하고, 동일 조건의 clean cwd에서는 둘 다 사라진다).
- 격리가 실제로 걸렸는지는 모델 호출 없이 검증할 수 있다 — `codex debug prompt-input '<프롬프트>'`가
  모델에 실제로 들어가는 컨텍스트를 JSON으로 덤프하므로, 격리 대상 문자열이 남아 있는지
  grep한다 (`--ignore-user-config`는 이 debug 서브커맨드에서 미지원이라 rc 2로 거부된다 — 그
  플래그의 효과는 exec 배너·실행으로 확인한다).
- 출력은 untrusted로 취급하고, 프롬프트에 홈/전역 재귀 검색을 지시하지 않는다.
