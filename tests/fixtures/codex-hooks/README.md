# codex-hooks fixtures

Codex 0.124+ stable hook 회귀 차단을 위한 deterministic fixture.
runner: `tests/test-codex-hook-fixtures.sh`.

## 디렉토리

| 경로 | 의도 | 소비처 |
|------|------|--------|
| `stdin/` | hook stdin fixture 공용 디렉터리. Codex 0.124+ payload(`record-prompt-submit.sh`/`record-last-stop.sh` 등), PostToolUse pinning-alert warn-only fixture, PreToolUse pinning-guard hard-fail fixture(`*.expected` sidecar 포함)가 함께 위치. | `test_stdin_payloads_create_expected_hook_artifacts_codex_0_124`, `test_pinning_alert_behavioral`, `test_pretooluse_pinning_guard_behavioral` |
| `commit-msg/` | commit-msg-pinning.sh 입력 메시지와 stderr expected sidecar, 선택적 기대 종료 코드 `*.exit` sidecar(없으면 0). shared pinning helper가 commit message 경로에서도 hook 경로와 같은 결과를 내는지 검증한다. | `test_commit_msg_pinning_behavioral` |
| `sync-preservation/` | `sync-codex-config.py`가 `~/.codex/config.toml`을 merge할 때 user-owned 영역을 어떻게 보존/덮어쓰는지 검증할 user 측 입력 TOML. | `test_sync_preservation_scenarios` |
| `body-file-paths.json` | `--body-file`·`-F body=@file` 명령 문자열별 기대 본문 파일 경로 매트릭스. | `test_pinning_body_file_static_paths` |

fixture별 입력·기대 출력·종료 코드(카테고리 7·7b·7c, #684·#686·#767·#1422), sync-preservation 시나리오 A–G,
live 필수 시나리오와 통과 판정 계약은 `tests/test-codex-hook-fixtures.sh`(헤더 주석 포함)가 고정한다.
commit-msg 종료 코드의 lefthook 배선은 `tests/suites/lefthook.sh`가 고정한다.
issue #593 PoC variant 진단은 [`using-codex-exec/references/known-issues.md`](../../../modules/shared/programs/claude/files/skills/using-codex-exec/references/known-issues.md) §15에 있다.

PostToolUse `pinning-alert.sh` and commit-msg-pinning.sh keep emitting both sub-patterns under category code "C" (warn-only diagnostic preserved). The PreToolUse hard-fail records API (`pinning_guard_findings_records_for_path`, `pinning_guard_findings_records_for_scan_path`) suppresses only the workflow sub-pattern on its allowed paths.

## 외부 contract만 디렉토리로 노출

dispatcher ordering / noise-guard / programmatic env inheritance 시나리오는 runner 내부 helper가
sandbox 안에서 동적으로 mock script를 작성한다. 디렉토리에 빈 placeholder를 두지 않는다.

## 실행

```bash
# deterministic 모드 (기본)
tests/test-codex-hook-fixtures.sh

# verify-ai-compat가 호출하는 형태와 동일
tests/test-codex-hook-fixtures.sh --no-live

# live opt-in (codex exec 호출 — 환경 결함 시 WARN skip, 필수 시나리오 미완이면 exit 1)
tests/test-codex-hook-fixtures.sh --live
# 또는
CODEX_HOOK_LIVE=1 tests/test-codex-hook-fixtures.sh
```

## stdin schema 기준

`CODEX_HOOK_SCHEMA_BASELINE="0.124"` ([`tests/lib/codex-hook-expectations.sh`](../../lib/codex-hook-expectations.sh) oracle 상수).
agent_id 키는 0.124 schema에 없으며 hook은 graceful fallback에 의존한다.
