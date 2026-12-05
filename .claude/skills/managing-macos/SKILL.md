---
name: managing-macos
description: |
  Configure macOS/nix-darwin: Dock, Finder, Homebrew Cask, Folder Actions.
  Trigger: 'darwin-rebuild', 'shottr 설정', 'Folder Actions', 'compress-video', 'upload-immich'.
---

# macOS 관리 (nix-darwin)

nix-darwin 및 macOS 시스템 설정 가이드입니다.

## 빠른 참조

> nrs/nrp 소스: `modules/shared/scripts/rebuild-common.sh`, `modules/darwin/scripts/{nrs,nrp}.sh`

### TCC / Files & Folders / Full Disk Access

앱 설치와 일반 preference는 Nix로 관리할 수 있지만, macOS TCC decision은 별도 host
state다. `nrs`나 `defaults`가 Files & Folders 또는 Full Disk Access를 부여한다고
간주하지 않는다.

- 수동 정책: System Settings에서 운영자가 승인·rollback하고 실제 launcher E2E로 확인한다.
- managed 정책: Apple PPPC payload를 사용할 수 있지만 user-approved MDM enrollment와
  MDM delivery가 필요하다. 독립 `.mobileconfig` 수동 설치로 PPPC grant를 우회하지 않는다.
- sandbox app preference를 읽고 쓰는 `defaults`도 `SystemPolicyAppData`를 유발할 수 있으므로
  remote activation 경로에서는 outer deadline과 kill-after를 둔다.
- 금지: TCC DB 직접 수정, SIP 비활성화, 무차별 `tccutil reset`.

identity 확인, bounded fixture, rollback, update/reboot 재검증 절차는
[references/tcc.md](references/tcc.md)를 따른다.

### Homebrew 관리

정본: `modules/darwin/programs/homebrew.nix` (공통/personal 분리, cleanup·upgrade 정책, adopt 가이드는 파일 주석).

### Shottr 선언 관리 (Nix + agenix)

정본: `modules/darwin/programs/shottr/default.nix`, `modules/darwin/configuration.nix`(postActivation의 symbolic hotkeys·Shottr 재시작).

크레덴셜 이중 저장 구조(Keychain + defaults), HM activation 주의사항, defaults 테스트 절차 상세: [references/shottr-credentials.md](references/shottr-credentials.md)

### Folder Actions (launchd WatchPaths)

정본: `modules/darwin/programs/folder-actions/default.nix`.

`upload-immich`는 Nix가 선언한 bun·mise 실행 도구를 사용하고 Node는 기존 mise 설정으로
선택한다. 새 personal Mac에서는 설정을 확인한 뒤 `mise install`로 Node를 먼저 설치한다.

## 1Password 단축키

정본: `modules/darwin/programs/onepassword`, `libraries/constants.nix`의 `onePassword`.

앱 실행 중에는 SSH agent를 중단하지 않고 갱신을 미루므로, 1Password를 완전히 종료한 뒤 `onepassword-shortcuts`를 실행하고 다시 연다.
helper 실행 중에는 앱을 종료한 상태로 유지하고 다른 도구로 같은 파일을 편집하지 않는다.
교체 직전 재비교는 관측된 변경을 감지하지만 원자적 비교·교체를 보장하지는 않는다.

macOS AppData 권한은 별도다. 접근 거부/timeout은 적용 성공이 아니다.
권한 거부의 실행 주체는 helper를 띄운 셸의 TCC 책임 프로세스다 — 보통 터미널 앱이지만,
Codex App이나 Claude Remote Control처럼 launchd 계열 launcher에서 실행했다면 그 launcher다.
기본 복구는 승인된 Ghostty direct 셸에서 재시도한다. 원격 launcher 접근이 필요한 경우에는
Mac 앞에서 정확한 launcher에 대해 수동 승인·검증 절차를 별도로 따른다.
책임 프로세스 확인 명령, App Data/Full Disk Access 승인 경로, 정책(#1093 C+D)은
[references/tcc.md](references/tcc.md)가 소유한다. 승인 뒤에도 거부가 계속되면 파일·디렉터리의
mode/ACL(`ls -le`)도 확인한다. 설정 파일 전체를 Nix store에 복사하거나
symlink로 대체하지 않는다. 검증은 `python3 tests/onepassword-shortcuts-tests.py`,
`bash tests/run-shell-script-tests.sh`(wrapper 스위트 포함)와 양쪽 Darwin 평가를 사용하고,
실제 적용 뒤에는 1Password 설정 UI·HomeRow·Figma의 키 동작을 확인한다.

## 자주 발생하는 문제

1. sudo 권한 필요: darwin-rebuild는 시스템 파일 수정에 sudo 필요
2. /etc/bashrc 충돌: 기존 설정 파일과 nix-darwin 충돌
3. 스크롤 방향 롤백: cfprefsd 재시작 시 설정 초기화

## 레퍼런스

- 트러블슈팅: [references/troubleshooting.md](references/troubleshooting.md)
- 기능 목록: [references/features.md](references/features.md)
