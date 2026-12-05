---
name: configuring-neovim
description: |
  Configure Neovim/LazyVim plugins, LSP, formatting, themes, and input methods through Nix.
  Use for Neovim problems and generic editor configuration requests; Neovim is this project's default editor.
  Explicit VSCode requests use managing-vscode.
---

# Neovim (LazyVim) 설정

## 목적과 범위

LazyVim 기반 Neovim 구성에서 Nix 경계, 플러그인 경계, 입력기 관련 운영 포인트를 다룬다.

## 핵심 절차

1. `modules/shared/programs/neovim/default.nix`에서 런타임 도구(`extraPackages`)를 선언한다.
2. `files/nvim/lua/plugins/*.lua`에서 LazyVim 플러그인 동작을 조정한다.
3. Mason 비활성화 원칙을 유지하고 LSP/formatter/linters는 Nix 패키지로 관리한다.
4. 변경한 기능을 확인한다. 설정 반영에 필요하면 Neovim을 재시작하고, LSP·tree-sitter·im-select 검사는 해당 기능이나 공통 런타임을 바꾼 경우에 수행한다.

## 제약사항

- `default.nix` 함수 시그니처에 `nixosConfigPath` 명시 필수
- `ripgrep`, `fd`는 `libraries/packages.nix`에서 설치한다. `fzf`는 `modules/shared/programs/shell/default.nix`의 `programs.fzf`, `lazygit`은 `modules/shared/programs/lazygit/default.nix`의 `programs.lazygit`으로 설치한다 — 중복 추가 금지

## 트러블슈팅

빌드 지연, 한국어 입력, tree-sitter 오류는 [references/troubleshooting.md](references/troubleshooting.md)를 우선 확인한다.

## 참조
- 패키지/extras: `modules/shared/programs/neovim/default.nix`(`extraPackages`), `files/nvim/lua/config/lazy.lua`(extras)
- 키맵/치트시트: `cheat nvim/{topic}` 명령으로 조회 — 소스: `modules/shared/programs/cheat/cheatsheets/nvim/`
- 한국어 입력: [references/korean-input.md](references/korean-input.md)
- 트러블슈팅: [references/troubleshooting.md](references/troubleshooting.md)
