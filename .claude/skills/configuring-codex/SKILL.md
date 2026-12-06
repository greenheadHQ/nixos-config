---
name: configuring-codex
description: |
  Configure Codex CLI settings and troubleshoot AGENTS.md/.agents/skills symlink projection.
  Trigger: 'Codex 설정', 'codex 스킬 인식', 'AGENTS.md 심링크', '.agents/skills 심링크', 'verify-ai-compat',
  'codex 권한', 'codex 업데이트', 'AI 도구 호환', 'codex 바이너리', 'approval_policy', 'sandbox_mode',
  'Codex 권한 프롬프트'.
  NOT for codex exec 실행. Direct Codex는 native subagent를 우선하며, Claude/headless subprocess 계약은 아래 런타임 SoT를 참조.
---

# Codex CLI 설정

Codex CLI 호환 레이어와 프로젝트 스킬 발견 문제를 다룹니다.

## 작성 기준

- CLI 설치·업데이트는 OpenAI 공식 native installer와 CLI가 소유한다. Nix는 설정·훅·스킬과 최초 설치를 관리한다.
- 확인 날짜: 2026-11-12
- 확인 버전: codex-cli 0.167.2 (공식 installer의 임시 설치본에서 `--version`·`--help`·`update --help` 확인; 배포 상태와 구분)
- 재검증: `command codex --version && command codex --help && command codex update --help`

## 목적과 범위

- `~/.codex/config.toml` 실행 정책(`approval_policy`, `sandbox_mode`) 및 모델 설정
- `AGENTS.md`/`.agents/skills` 투영 구조
- `.agents/skills/*` 디렉토리 심링크 검증
- `nrs`(또는 동등 activation) 이후 결과 검증
- Claude Code / Codex CLI 등 AI 에이전트별 동작 차이 정리

## 빠른 진단 체크리스트

1. `.agents/skills/*`이 디렉토리 심링크인지 확인 (`ls -la .agents/skills/`)
2. 프로젝트 루트 `AGENTS.md -> CLAUDE.md` 심링크 확인 (git-tracked)
3. `./scripts/ai/verify-ai-compat.sh` 실행
4. 문서화된 runtime recognition 검사로 `codex exec`에서 스킬 이름이 보이는지 확인
5. 권한 프롬프트 이슈는 `approval_policy`, `sandbox_mode` 설정으로 분리 진단

## 런타임 라우팅과 노출 경계

| 세션 | 기본 실행 경로 |
|------|----------------|
| Direct Codex | native subagent. `using-codex-exec`은 자기 참조 방지를 위해 의도적으로 노출하지 않으며 직접 호출 대상이 아니다. |
| Claude Code | `codex exec` subprocess. `using-codex-exec`은 이 경로를 위한 adapter 문서다. |
| headless | `codex exec` subprocess를 foreground serial로 실행한다. |

위임 권한과 실행 경계는 프로젝트의 [AGENTS.override.md](../../../AGENTS.override.md)를 따른다. 현재 세션이 제공하는 도구와 동시 실행 상한을 확인한다.

## `request_user_input` Default Mode 활성화

codex 0.106+에서 default (code) collaboration mode에서도 `request_user_input` 도구 사용 가능 (openai/codex#10384, PR openai/codex#12735). 본 nixos-config는 자기 환경 한정으로 활성화 가정.

활성화 절차:
1. `modules/shared/programs/codex/files/config.toml` 및 `config.darwin.toml`의 `[features]` 섹션에 `default_mode_request_user_input = true` 확인 (commit b94fd06에서 추가됨).
2. `codex --version`이 0.106+ 인지 확인.
3. `nrs` 후 `~/.codex/config.toml`에 flag가 반영되었는지 확인.

검증:
- codex 세션 default mode에서 `use request_user_input to ask me ...`로 invoke 시 tool call이 실제 발생하는지 (plain-text 응답이 아닌지) 관찰.
- 0.106 release 댓글에 따르면 default mode 모델은 "make assumptions and only stop if blocked" 정책으로 자동 호출하지 않으므로, 인터뷰 기반 스킬 본문에 명시적 사용 지시가 있어야 한다.
- 옵션 개수/Recommended 라벨은 schema/server enforcement가 아니라 codex tool description의 LLM convention이다 (codex 0.128 main fact-check 기준 — `tools/src/request_user_input_tool.rs`의 JSON Schema description 문자열에 "2-3 choices", "recommended option first" 가이드 존재). PR openai/codex#12735는 mode 가용성만 확장하고 schema는 미변경. prompt template 차원에서는 mode별 차이 있음 (`plan.md`만 "2-4 options + recommended default" 명시).

## 핵심 파일

- `modules/shared/programs/codex/default.nix`, `modules/shared/programs/codex/files/`
- `scripts/ai/verify-ai-compat.sh`

## 설치/업데이트 경로

CLI가 업데이트를 안내하면 사용자가 적용 여부를 선택한다. 직접 업데이트를 원할 때는
`command codex update`를 사용하며 옵션은 `command codex update --help`로 확인한다.
설치 버전은 `command codex --version`으로 확인하며 저장소 변경이나 재빌드로 버전을 맞추지 않는다.

원격 데몬 전용 실행본은 `~/.codex/packages/app-server-daemon/current/bin/codex`로 분리한다.
일반 CLI가 이 데몬 전용 경로를 가리키는 경우가 충돌이다. 설정·인증·대화 데이터는 보존한다.

### 원격 데몬과 업데이트 경계

SSH proxy가 연결되어 있으면 버전 교체와 재시작을 보류한다. 연결 유무를 검사한 뒤 새 연결이
들어오는 경합까지 원자적으로 막지는 못한다. 계획된 교체에서는 연결을 해제한 상태를 유지한다.
프로세스 소유권 판정과 정지·교체는 공식 lifecycle에 맡긴다.
소유권을 확인하지 못한 프로세스는 보고만 한다. 데몬 소켓·PID lock 파일도 직접 삭제하지 않는다.
상세 복구는 [운영 문서](references/runbook-codex-compat.md)의 원격 데몬 절차를 따른다.

설정·스킬 노출을 변경한 뒤에는 `nrs`에 이어 `./scripts/ai/verify-ai-compat.sh`로 적용 상태를 확인한다.
CLI 업데이트는 이 설정 변경 절차와 별개다.

## 진단 우선순위 (중요)

Skills 누락 이슈의 1차 원인은 `trust`보다 투영 방식이다.
Codex CLI는 디렉토리 심링크를 따라가지만 파일 심링크는 무시한다 (PR #8801).
`.agents/skills/<name>`은 반드시 디렉토리 심링크여야 하며, SKILL.md 파일 자체를 심링크하면 안 된다.

## 실행 정책 / Trust 메모

`codex-cli 0.153.4` 기준으로 `codex --help`에 `codex trust` 독립 서브커맨드는 확인되지 않았다
(재검증: `command codex --help | grep -cE '^\s+trust'` → 0).
권한 프롬프트 동작은 전역 실행 정책으로 제어한다.

### 선언 소유 vs 앱 소유 (config.toml)

| 소유 | 키 | 근거 |
|------|----|------|
| 템플릿(선언) | `approval_policy`, `sandbox_mode`, `[features]`, `[agents]`, `[[hooks.*]]`, `[notice]` | 정책·안전 경계. 사용자가 UI로 바꾸는 값이 아니다 |
| 템플릿(메모리 모델) | `memories.extract_model`, `memories.consolidation_model` | 사용자 요청으로 추출은 `gpt-6-luna`, 통합은 `gpt-6.1-terra`로 고정. 나머지 메모리 설정은 보존 |
| 앱(UI persist) | `model`, `model_reasoning_effort`, `service_tier` | Desktop/TUI 선택이 최상위 키로 기록됨. 템플릿에서 제거 |
| 앱(런타임 상태) | `[projects.*]`, `tui`, `desktop`, `memories`의 위 두 모델 외 설정, `plugins`, `skills`, `marketplaces`, `notify`, `mcp_servers` | 앱이 생성·갱신. 템플릿은 선언하지 않는다 |

`gpt-6.1-terra`는 Codex CLI 0.159.0 이상이 필요하다 ([공식 모델 문서](https://learn.chatgpt.com/docs/models)). 설치 버전은 위 재검증 명령으로 확인한다.

배포본에서까지 영구 회수해야 하는 정책 키는
[`retired-config-keys.txt`](../../../modules/shared/programs/codex/files/retired-config-keys.txt)에
등록한다.

## 트러블슈팅 / FAQ

- 스킬이 안 보임: `.agents/skills/*`가 파일 심링크인지 확인하고 디렉토리 심링크로 교정한다.
  `nrs` 출력에 `Warning: keeping .agents/skills/<name>`이 있으면 그 자리의 실디렉토리·파일이 투영을
  막고 있다 — 처리 규칙은 `modules/shared/programs/codex/files/project-codex-skills.sh` 주석을 따른다. MiniPC(NixOS)에서는 activation이
  `home-manager-<primaryUser>` 서비스로 돌아 이 경고가 `nrs` 출력이 아니라 journal로 가므로,
  `journalctl -u home-manager-<primaryUser>`에서 확인하거나 메인 체크아웃의 `verify-ai-compat.sh`로 확인한다.
- 권한 프롬프트 반복: `~/.codex/config.toml`의 `approval_policy`, `sandbox_mode`를 확인한다.
- AGENTS 불일치: `AGENTS.md` 자리가 일반 파일이나 실디렉토리면 내용을 확인해 필요한 수정은 `CLAUDE.md`에
  반영하고 해당 파일·디렉토리를 옮기거나 지운 뒤 `nrs`로 심링크를 복구한다.
- 활성화 누락: `nrs` 실행 후 `./scripts/ai/verify-ai-compat.sh`로 재검증한다.
- CLI 업데이트가 안 됨: `command codex update --help`와 `type -a codex`로 업데이트 인터페이스와 첫 실행 대상을 확인한다. 일반 CLI는 공식 native 설치본이어야 한다. 반복 `nrs`나 npm 재설치로 버전을 갱신하지 않는다.

## 활성화

원칙은 `nrs` 실행이다.  
환경 제약으로 `nrs`를 실행하지 못하면, Codex 모듈 activation과 동등한 절차로 재생성해도 된다.
그 절차는 저장소 루트에서 `DRY_RUN_CMD='' bash modules/shared/programs/codex/files/project-codex-skills.sh "$PWD"`다.

## 검증 명령

```bash
# 구조 검증
./scripts/ai/verify-ai-compat.sh

# 디렉토리 심링크 검증 (모두 심링크여야 함)
for d in .agents/skills/*; do
  [ -L "$d" ] && echo "OK: $(basename $d) -> $(readlink $d)" || echo "FAIL: $(basename $d)"
done

# 런타임 인식 검증
codex -a never exec "Answer YES or NO only: Is a skill named 'configuring-codex' available in this workspace?"
```

## 관련 계약

- Direct Codex 위임 권한과 실행 경계: [AGENTS.override.md](../../../AGENTS.override.md)

## 레퍼런스

- 회귀 체크와 원격 데몬 운영: `references/runbook-codex-compat.md`

문서와 CLI 동작이 다를 때는 CLAUDE.md의 "스킬 문서 불일치 시 행동 원칙"을 따른다.
