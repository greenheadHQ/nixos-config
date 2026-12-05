---
name: managing-claude-rc
description: |
  Manage Claude Code Remote Control bridge (claude-rc): headless multi-instance,
  instance lifecycle, version drift ensure, tombstone recovery, troubleshooting.
  Trigger: 'claude-rc', 'remote control', '리모트 컨트롤', 'bridge 서버', '모바일 세션',
  'claude-rc-ensure', 'claude-rc-maint', '세션 tombstone', 'bridge 재시작'.
  NOT for Codex remote control (use configuring-codex / issuing-codex-pairing-code).
---

# Claude Code Remote Control (claude-rc) 관리

Claude 모바일 앱/claude.ai에서 이 flake가 관리하는 머신의 Claude Code 세션을
원격 조종하는 `claude remote-control` 서버 운영 가이드.

## 사용자 래퍼

명령·옵션은 `claude-rc --help`로 확인한다 (구현 `modules/nixos/scripts/claude-rc.sh`, `claude-rc-lib.sh`).

이미 실행 중인 인스턴스에 다른 옵션으로 `start`하면 옵션은 반영되지 않는다.
`source=manual`은 `claude-rc stop` 후 다시 시작한다. `source=declared`는 CLI 변경이나
`stop`을 다음 ensure가 선언값으로 되돌린다(macOS는 최대 1분). 옵션은 Nix 선언에서 바꾸고
`nrs`로 적용한다. 지속 중지는 먼저 Nix에서 ensure agent/timer를 disable해 적용한 뒤
`claude-rc stop`을 실행한다. wrapper 자체에는 pause 명령이 없다.

## 필요한 문서 선택

| 작업 | 참조 |
|------|------|
| claude.ai 환경·세션 수명주기 조사 | [lifecycle.md](references/lifecycle.md) |
| 재시작·같은 cwd의 unmanaged 서버 정리 | [recovery.md](references/recovery.md) |
| action 코드·tombstone 복구·상태 게시 실패·장애 증상 해석 | [troubleshooting.md](references/troubleshooting.md) |

## 운영 경계

- 한 디렉터리에 bridge 하나만 둔다. `pgrep`만으로 관리 대상을 판정하거나 식별 불가 PID를 signal하지 않는다.
- 재시작은 same-dir 작업 유실과 worktree 세션 tombstone을 유발할 수 있다. 실행 전에 recovery 문서의 exact path·version 및 작업 직전 승인 계약을 적용한다.
- macOS periodic ensure는 죽은 bridge만 복구하고 live drift를 보존한다. NixOS 수동 ensure는 재시작까지 할 수 있으므로 lifecycle/recovery 계약을 먼저 확인한다.
- `source=declared`는 다음 ensure가 선언값으로 되돌린다. 지속 중지·옵션 변경은 Nix 선언에서 한다.
- `cleanup`은 Git 등록이 끊긴 잔해만 대상으로 한다. 등록된 worktree·dirty/unpushed 작업·live lock을 우회하지 않으며 lock 해제 확인 전 정리 성공을 주장하지 않는다.
- `cleanup`은 `.claude/worktrees`의 첫 단계 디렉터리 단위로 판정한다. 등록 worktree를 하위에 품은 디렉터리는 그 안의 미등록 잔해째 보존하고, `.claude/worktrees` 아래의 심링크는 링크 자체만 지운다.
- status 파일은 과거 snapshot이다. 현재 생존은 `claude-rc ls`로 판별한다.
- persistent root는 `~/Workspace`다. 보호 폴더는 활성 세션의 `/add-dir` opt-in으로 접근하며 선언 launcher에 임의 `--add-dir`를 넣지 않는다.

## macOS TCC 운영 경계

Issue #1093의 Remote Control 전용 결론은 persistent root를 `~/Workspace`로 유지하고 보호
폴더는 활성 session의 `/add-dir`로 opt-in하는 것이다. `claude-rc` wrapper는 `--add-dir`를
전달하지 않으므로 declared launcher argv에 임의로 추가하지 않는다. macOS periodic ensure는
죽은 bridge를 1분 안에 자동 복구하지만 live version drift는
`deferred-restart-confirmation`으로 유지한다. bridge 재시작은 worktree session을 tombstone시킬
수 있어 action-time confirmation 없이 수행하지 않는다.

TCC grant 경계, `/add-dir` deadline과 원격 복구, launcher identity, A/B/PPPC 판단,
no-grant matrix, 적용·rollback은 단일 운영 SoT인
[`managing-macos/references/tcc.md`](../managing-macos/references/tcc.md)를 따른다. 특히
[`C: Workspace-only와 보호 폴더 opt-in`](../managing-macos/references/tcc.md#c-workspace-only와-보호-폴더-opt-in)과
[`/add-dir deadline 경계와 원격 복구`](../managing-macos/references/tcc.md#add-dir-deadline-경계와-원격-복구)를
먼저 확인한다.
