# CLI 옵션과 모델 설정

## 명령 alias

| 명령 | 설명 |
|------|------|
| `codex e` | `codex exec`의 단축 alias |
| `codex review` | top-level alias (⚠️ `codex exec review`와 다름 — [실행 계약 Gotchas](execution-contracts.md#gotchas) 5번 참조) |
| `--yolo` | `--dangerously-bypass-approvals-and-sandbox`의 숨은 alias |

사용자 셸의 `codex`는 alias가 아니라 셸 함수이며 bypass 플래그를 자동 부착할 수 있다 —
Claude Code가 shell-snapshot으로 이 함수를 비대화형 Bash tool에도 주입하므로, 에이전트
컨텍스트가 정확히 위험 구간이다 (미검증 — 세션 실측 4건: 주입된 전역 bypass 플래그는
서브커맨드와 결합해도 파싱 에러 없이 통과해 `codex exec -s read-only` 의도를 조용히
무력화했다). 확인은 `type -a codex` — 결과가 함수/alias면 raw 호출을 중단한다. 예제는
함수를 거치지 않는 `command codex` 또는 `env CODEX_PROGRAMMATIC=1 codex` 형태만 사용하고,
`zsh -ic`로 감싸는 형태는 함수 주입을 재활성화하므로 금지한다. supervised wrapper는
스크립트 직접 실행이라 함수 면역이다.

## 호환성 매트릭스

플래그 목록·설명과 서브커맨드별 지원 여부는 `codex exec --help`·`codex exec review --help`·`codex exec resume --help`가 정본이다. 아래는 help에 없는 실측만 남긴다.

### help 외 실측

| 플래그 | 실측/주의 |
|--------|-----------|
| `-s, --sandbox <SANDBOX_MODE>` (exec 전용) | 셸 명령 네트워크: read-only = 항상 차단(재개방 불가) / workspace-write = 기본 차단, `-c sandbox_workspace_write.network_access=true`로 재개방 가능 / danger-full-access = 허용. OS 중립 사실 — macOS Seatbelt·NixOS bwrap 동일 실측 (2026-08-15, 0.147.0 darwin; `codex sandbox -c sandbox_mode=... -- curl` 토큰 0 재검증). 서브프로세스 프롬프트에 원격 fetch를 지시하지 말 것 — 필요한 원격 데이터는 호출자가 미리 캡처해 주입한다 |
| `-C, --cd <DIR>` (exec 전용) | trusted directory 게이트(gotcha 10)의 판정 대상은 셸 cwd가 아니라 이 값이다 |
| `--approve-for-me` (exec 전용) | 배너 `approval: on-request` + `sandbox: workspace-write`로 확인. `-s`·`--dangerously-bypass-approvals-and-sandbox`와는 clap 하드 상호 배타(파서 즉시 실패) (0.147.0 실측) |
| `--strict-config` | capability probe는 `--ignore-user-config --strict-config`로 user config drift를 격리 |
| `-m, --model <MODEL>` | 생략 권장 — "모델 사용 원칙" 절 참조. 단 `--ignore-user-config` 동반 시 이 원칙의 예외 — 아래 행 참조 |
| `--ignore-user-config` | auth는 유지하고 사용자 override만 차단한다 — fallback 기본값으로 조용히 드리프트하므로 값을 고정할 호출은 `-c`로 명시한다 ([known-issues.md §17](known-issues.md#17-exec-auth-chain-우선순위와-login-status-한계)) |
| `--output-schema <FILE>` | exec에서 동작. review는 인자를 받되 무시하는 silent no-op (gotcha 11); resume은 미검증 |
| `-o, --output-last-message <FILE>` | review에서 `-o`·stdout 모두 정상 (0.144.1 실측) — known-issues.md §2 |

별도 `codex sandbox` subcommand의 공개 permission-profile 표기는
`-P, --permission-profile <NAME>`이다. `codex exec -s`의 대체 표기가 아니며
`--sandbox-permission-profile`은 0.144.1에서 `unexpected argument`로 거부된다.

### review 전용 플래그

| 플래그 | 설명 |
|--------|------|
| `--uncommitted` | 미커밋 변경 리뷰 |
| `--base <BRANCH>` | 베이스 브랜치 대비 리뷰 |
| `--commit <SHA>` | 특정 커밋 리뷰 |
| `--title <TITLE>` | 리뷰 요약 제목 (scope flag와 조합 가능, 상호 배타 규칙에 미참여. 단독 사용 시 `--commit <SHA>` 필요 — 재확인: 2026-07-10, 0.144.1) |

### ⚠️ review 상호 배타 규칙

PROMPT·`--base`·`--uncommitted`·`--commit` 4개 인자는 서로 배타다 (help에는 표기 없음 — 실측). 에러 문구·재검증·대안: [references/known-issues.md](known-issues.md) §1

## 입력 방법

programmatic 호출에는 `CODEX_PROGRAMMATIC=1`을 Codex 프로세스에 적용한다. 이 값은 CLI가
자동 주입하지 않는 caller 계약이다 (재확인: 2026-07-10, 0.144.1 환경변수 부재 실측).

| 방법 | 예시 |
|------|------|
| 인라인 문자열 (raw 수동) | `env CODEX_PROGRAMMATIC=1 codex exec -s workspace-write "짧은 질의"` |
| stdin 파이프 (programmatic) | `cat prompt.md \| env CODEX_PROGRAMMATIC=1 codex-exec-supervised -s workspace-write -o result.md -` |
| stdin 마커 (raw review) | `cat prompt.md \| env CODEX_PROGRAMMATIC=1 codex exec review -` |
| 파일 리다이렉트 (raw 수동) | `env CODEX_PROGRAMMATIC=1 codex exec -s workspace-write -o result.md < prompt.md` |
| here-doc (raw 수동) | `env CODEX_PROGRAMMATIC=1 codex exec -s workspace-write <<'EOF' ... EOF` |

`-` 마커는 PROMPT 인자의 대체재이므로 다른 PROMPT 인자와 동시에 쓰면
`error: unexpected argument '-' found`로 실패한다 (재확인: 2026-07-10, 0.144.1).

## 모델 사용 원칙

- 기본 모델: `~/.codex/config.toml`에 `model`이 있으면 그 값을, 없으면 codex 카탈로그의 priority 1 모델을 따른다 — 본 repo 템플릿은 2026-09-05부터 `model`을 pin하지 않는다 (재검증: `grep -Ec '^[[:space:]]*model[[:space:]]*=' ~/.codex/config.toml` — TOML의 등호 주변 공백 변형까지 센다).
- 리뷰 전용 모델: `review_model` 설정으로 분리 가능하다.
- 모델/review_model runtime과 unsupported-model exact response는 재검증 미수행 (0.142.5 기준 서술 유지).
- 실무 원칙:
  1. `-m`을 생략하고 기본 모델을 사용한다.
  2. `model is not supported` 오류 시 `-m`을 제거하고 재시도한다.
  3. 모델명을 매번 다르게 혼용하지 않는다.

### `-c model_reasoning_effort` / `-c service_tier` (재확인: 2026-08-15, 0.147.0)

실사용 programmatic 호출이 가장 자주 쓰는 두 config 키인데 값·검증 계약이 문서 밖에 있었다.

- 수용값 집합은 모델별로 다르다 — 정적 목록을 외우지 말고 `codex debug models`(모델 호출 없음,
  카탈로그 JSON 덤프)를 SSOT로 조회한다. effort는 모델에 따라 `low`~`xhigh`까지만인 것부터
  `max`·`ultra`까지 있는 것까지 다양하고, speed tier가 아예 없는 모델(`[]`)도 있다.
- `service_tier` 미지원/오타 값은 에러가 아니라 경고 후 silent omit이다 — stderr에
  `warning: Configured service tier ... is not advertised as supported ... and will be omitted from requests`
  한 줄을 내고 rc 0으로 계속한다 (실측). 오타·모델 교체 시 tier 지정이 조용히 사라지므로
  경고 부재를 확인한다.
- 검증 방법 분리: effort는 시작 배너의 `reasoning effort:` 줄로 확인한다. tier는 배너에 줄이
  없다 — 위 경고가 없는지로만 판정한다.
- effort는 tier와 달리 클라이언트 검증이 없어 미지원 값이 API까지 전달될 수 있다 (config 로드
  단계 거부 없음 실측; 라이브 재확인 미수행).
- 기본값을 상수로 기억하지 않는다 — 사용자 override의 정본은 `~/.codex/config.toml` 조회다
  (`--ignore-user-config` 드리프트는 [known-issues.md §17](known-issues.md#17-exec-auth-chain-우선순위와-login-status-한계)).
- tier 권고: 기본은 표준 tier. `fast`는 카탈로그 표기상 "1.5x speed, increased usage"로 단발
  저지연이 중요한 호출에 한정한다 — 대량 fan-out에서는 사용량 한도 창당 처리량이 표준 tier가
  유리했던 세션 실측이 있다 (배수 수치는 근거 불충분으로 미인용).
