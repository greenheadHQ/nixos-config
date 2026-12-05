# Codex CLI 보충 규칙

## 이 파일의 역할

AGENTS.md(= CLAUDE.md 심링크)의 프로젝트 규칙을 모두 따르되, 아래는 Codex 전용 보충이다.

## 스킬 사용

- `.agents/skills/`에서 스킬이 자동 발견된다
- `/skill-name`은 Codex에서 `$skill-name`에 대응

## 도구 차이

- Claude Code 전용 plugin/MCP UI surface는 Codex에서 그대로 대응되지 않는다
- 위임이 승인된 Codex 작업은 현재 세션의 native subagent 도구를 우선한다. 도구 지원과 동시 실행 상한은 현재 세션에 광고된 capability를 확인한다.
- native delegation이 거부되거나 지원되지 않는 경우 subprocess로 우회하지 않는다. 별도 실행은 사용자 승인 범위와 세션의 권한 경계를 따른다.
- `CODEX_CI=1`만으로 세션 유형을 구분하지 않는다.
- SKILL.md의 `allowed-tools` frontmatter는 Codex에서 무시됨

## 사용자 커스텀

### Direct Codex

- tracked workspace write, branch mutation, commit/push, GitHub write는 메인 에이전트 전용이며 explicit delegation만 예외다.
- Git worktree 생성·제거·잠금 해제·prune과 `nrs`/rebuild 계열은 메인 에이전트 전용이다.
- Shared 스킬 노출 정책의 SoT는 [modules/shared/programs/codex/default.nix](modules/shared/programs/codex/default.nix)이며, 독립 감사는 [scripts/ai/verify-ai-compat.sh](scripts/ai/verify-ai-compat.sh)가 수행한다.
- default mode `request_user_input` 활성화/검증 절차는 [.claude/skills/configuring-codex/SKILL.md](.claude/skills/configuring-codex/SKILL.md) 참조. 인터뷰 기반/사용자 확인 단계 스킬은 plain-text 대신 `request_user_input`을 명시적으로 사용한다 (default mode 모델은 자동 호출 안 함).

### 빌드

- `nrs` alias 사용. `darwin-rebuild`/`nixos-rebuild` 직접 실행 금지
- Codex 스킬 노출/정책을 바꾼 뒤에는 `nrs` 후 즉시 `./scripts/ai/verify-ai-compat.sh`로 런타임 surface를 검증한다 (`nrs`가 `~/.codex/skills/*`, `~/.codex/scripts/*` out-of-store symlink를 갱신하므로 repo-local edits만으로는 불충분).

### 셸 명령

Claude Code에서는 `modules/shared/programs/claude/files/hooks/system-bash-guard.sh`가 아래를 실행 전에 막는다. Codex에는 같은 훅이 배선되어 있지 않으므로 직접 지킨다. Codex 훅에 같은 검사를 배선하면 이 절을 지운다.

- 현재 머신에서 할 일은 로컬에서 직접 실행한다. Mac에서 `ssh mac`, MiniPC에서 `ssh minipc`처럼 자기 자신에게 SSH 하지 않는다.
- `nrs` 실행 가능 여부는 `nrs`를 실제로 실행해 확인한다. `sudo -n true`는 명령별 sudo 규칙이 달라 프록시가 되지 못한다. 적용된 규칙은 `sudo -n -ll /run/current-system/sw/bin/darwin-rebuild switch` 출력의 `Options: !authenticate`로 확인한다.
- zsh가 해석하는 inline 명령에는 zsh 문법을 쓴다: 간접 참조 `${(P)var}`, 연관 배열 키 `${(k)arr}`, 대소문자 변환 `${(U)var}`·`${(L)var}`. bash의 `${!var}`·`${!arr[@]}`·`${var^^}`·`${var,,}`는 zsh에서 `bad substitution`으로 실패한다.
