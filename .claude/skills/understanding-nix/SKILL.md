---
name: understanding-nix
description: |
  Resolve Nix fundamentals: flake, derivation, substituter, direnv.
  Trigger: 'Nix 빌드 느림', 'flake 인식 안 됨', 'substituter', 'direnv', 'pre-commit hook 실패'.
  NOT for NixOS MiniPC (use managing-minipc). NOT for nix-darwin (use managing-macos).
---

# Nix 공통 이슈

NixOS와 nix-darwin 모두에 해당하는 Nix 공통 개념 및 이슈입니다.

## 목적과 범위

flake 평가, derivation 해석, substituter/빌드 성능, 공통 오류 복구 절차를 다룬다.

## 빠른 참조

### 에러 디버깅

```bash
nix build --show-trace                                   # 상세 빌드 로그
nix derivation show .#darwinConfigurations.<host>.system  # derivation 확인
```

## 핵심 절차

### Flake 변경 반영

1. `git add .` — Nix flakes는 git-tracked 파일만 인식한다.
2. `nrs`로 빌드. lock 무변경 재적용이면 `nrs --offline`도 가능하다.

외부 input 갱신이 필요하면 raw `nix flake update` 대신 `nfu`를 쓴다 —
update → FOD hash fix → nrs를 원자적으로 수행한다. FOD hash 단계를 건너뛰면
input 업데이트로 깨진 hash가 빌드 실패로 이어진다. 2번째 호스트 절차와
`--offline` 제약은 [references/features.md](references/features.md) 참조.

### 빌드 실패 진단

1. `--show-trace`로 에러 원인 모듈을 좁힌다.
2. `nix derivation show`로 derivation 구조를 확인한다.
3. 수정 후 `nrs`로 재검증한다.

## direnv + nix-direnv

프로젝트 디렉토리 진입 시 devShell 환경을 자동 활성화한다.

```bash
echo "use flake" > .envrc    # .envrc 생성 (nixos-config은 이미 커밋됨)
direnv allow                 # 최초 1회 허용 (~/Workspace 하위는 whitelist로 자동 허용)
cd ~/Workspace/nixos-config  # 자동 활성화 (이후 이탈 시 자동 해제)
```

- nix-direnv가 `.direnv/`에 결과를 캐싱 (첫 로드 ~수 초, 이후 ~100ms)
- direnv 또는 `nix develop`으로 gitleaks·lefthook 등 표준 도구 환경을 준비한다. gitleaks의 PATH/Nix bootstrap과 pre-push runtime 경로도 있으므로 direnv 미활성만으로 hook 실패를 단정하지 않는다.

## Pre-commit Hooks (lefthook)

Hook 실행 명령과 조건은 `lefthook.yml`, staged snapshot과 설치 정책은 [references/features.md](references/features.md#pre-commit-hooks)에서 확인한다.

- hook 실패 시 해당 도구의 PATH·bootstrap·runtime profile 오류를 확인한다. 표준 개발 환경은 direnv(`~/Workspace` 하위는 whitelist로 자동 허용)로 활성화하거나 `nix develop`으로 진입한다.

## 자주 발생하는 문제

1. flake 인식 안 됨: `git add` 필요 (untracked 파일은 무시됨)
2. experimental features 비활성화: `nix-command flakes` 활성화 필요
3. 빌드 느림: `nrs --offline` 사용 또는 substituter 설정 확인
4. gitleaks/lefthook not found: 실패한 도구의 PATH와 bootstrap 로그 확인 → direnv/devShell 환경 준비
5. builtins.toJSON 한 줄 출력: `pkgs.formats.json` 사용으로 pretty-print

## 레퍼런스

- 트러블슈팅: [references/troubleshooting.md](references/troubleshooting.md)
- 기능 목록: [references/features.md](references/features.md)
