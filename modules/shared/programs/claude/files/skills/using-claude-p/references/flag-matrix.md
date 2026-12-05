# `claude -p` 플래그 호환성 매트릭스

- 버전 스탬프 정본: [`../SKILL.md`](../SKILL.md) "작성 기준".

플래그 목록과 설명은 `claude --help`·`claude -p --help`가 정본이다. 아래는 help에 없는 실측·주의만 남긴다.

## help 외 실측·주의

| 플래그 | 실측/주의 |
|--------|-----------|
| `--max-budget-usd <amount>` | 초과 시 exit code/subtype 동작은 [gotcha #4](gotchas.md) 참조 |
| `--json-schema <schema>` | 무효 schema는 모델 호출 전 즉시 오류 (v2.1.205 실측) |
| `--forward-subagent-text` | env `CLAUDE_CODE_FORWARD_SUBAGENT_TEXT` 동등. depth-2+ 중첩 subagent 전달은 v2.1.219+ |
| `--dangerously-skip-permissions` | 전면 우회가 아니다 — carve-out은 [gotcha #43](gotchas.md). `--allowed-tools`와 병용하면 allowlist 무효 ([gotcha #3](gotchas.md)) |
| `--allowedTools`, `--allowed-tools <tools...>`, `--disallowed-tools <tools...>` | variadic이므로 prompt는 stdin ([gotcha #1](gotchas.md)) |
| `--tools <tools...>` | `""` 지정 시 built-in만 비활성화, MCP는 별도 ([gotcha #5](gotchas.md)) |
| `--debug [filter]`, `--verbose` | `-p` stderr 동작은 [gotcha #22](gotchas.md) 참조. `-p` 디버그에는 `--debug-file`이 가장 안정적 |
| `--bare` | 일반 위치의 skill 자동 로드를 가정하지 않는다 ([패턴 11](patterns.md#패턴-11---bare-격리-실행)) |
| `--worktree [name]`, `-w` | 기존 이름은 조용히 reuse하고 RC 0 (v2.1.150 실측; v2.1.206 재검증 미수행) |

## 존재하지 않거나 `--help`에 없는 플래그

CLI에 없거나 `--help`에 독립 항목으로 표시되지 않는 플래그. hidden 여부는 실제 실행으로 재확인한다.

| 의도 | 플래그 | 상태/대안 |
|------|--------|-----------|
| turn 수 제한 | `--max-turns <N>` | help 미표시 hidden flag, parser 수용 — [gotcha #18](gotchas.md)·[#19](gotchas.md) |
| 작업 디렉토리 변경 | `--cwd` | help에 없음. `cd dir && claude -p` 사용 |
| 결과 파일 저장 | `--output-file` / `-o` | help에 없음. shell redirect `> file` 사용 |
| hooks 비활성화 | `--disable-hooks` | help에 없음 |
| MCP 전체 비활성화 | `--mcp-servers ""` / `--no-mcp` | help에 없음. `--mcp-config` + `--strict-mcp-config` 조합은 별도 검증 필요 |
| MCP permission UI 위임 | `--permission-prompt-tool <tool>` | 독립 help 항목은 없고 `--permission-prompts`의 `host` 설명에 이름만 나온다 (재확인: 2026-12-05, v2.1.337 help). 동작은 실제 `claude -p` 재검증 미수행 ([gotcha #33](gotchas.md)) |

## 환경변수

| 환경변수 | 설명 | 비고 |
|----------|------|------|
| `CLAUDE_CODE_MAX_RETRIES` | API 재시도 횟수 | 재검증 미수행 (v2.1.202 기준 서술 유지) |
| `ANTHROPIC_API_KEY` | API-key 인증 경로 | API key 경로 선택 시 필요. 일반 headless는 구독 로그인으로도 성공 실측 |
| *(커스텀 환경변수)* | `VAR=val claude -p` 형태로 전달 | `.env` 비자동 로드는 재검증 미수행 (v2.1.202 기준 서술 유지); [gotcha #39](gotchas.md) |

## `--permission-mode` 선택지 비교

아래 mode별 hook/permission semantics는 재검증 미수행 (v2.1.202 기준 서술 유지).

| 모드 | 권한 프롬프트 | hooks 호출 | hooks 결정 반영 | 용도 |
|------|:----------:|:--------:|:-----------:|------|
| 플래그 생략 | 표시 (TTY 필요) | O | O | 기본 동작 (비대화형에서는 TTY 없어 도구 차단 가능) |
| `manual` | 표시 (TTY 필요) | O | O | 명시적 수동 승인 모드 |
| `acceptEdits` | 편집만 허용 | O | O | 파일 편집만 자동 승인 |
| `bypassPermissions` | X 건너뜀 (carve-out 제외 — [gotcha #43](gotchas.md)) | O | X (passthrough) | = `--dangerously-skip-permissions` |
| `plan` | 계획 모드 | O | O | 읽기 전용 작업 |
| `auto` | 자동 판단 | O | O | 컨텍스트에 따라 자동 |
| `dontAsk` | X 건너뜀 | O | O | 승인 없이 실행, hooks 결정은 반영 |

핵심 차이: `bypassPermissions`는 hooks 결정을 무시하지만, `dontAsk`는 hooks 결정을 반영한다.

## `-p` 모드에서 동작하지 않는 대화형 기능

Notification hooks([gotcha #28](gotchas.md)), `--verbose`/`--debug`의 stderr 출력([gotcha #22](gotchas.md)), TTY가 필요한 권한 프롬프트([gotcha #3](gotchas.md)).
