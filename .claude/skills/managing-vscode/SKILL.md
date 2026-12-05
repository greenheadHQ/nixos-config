---
name: managing-vscode
description: |
  Configure VSCode extensions, settings, keybindings, snippets, and file associations through Nix Home Manager.
  Use for explicit VSCode requests, including open-vsx/nix-ide configuration.
  Generic editor requests use configuring-neovim.
---

# VSCode 관리

VSCode 에디터의 확장, 설정, 파일 연결을 Nix(Home Manager `programs.vscode` 모듈)로 선언적 관리하는 가이드.

## 자주 발생하는 문제

1. 확장 로드 오류: `nrs` 후 VSCode 재시작 필요
2. GUI에서 확장 설치 안 됨: `mutableExtensionsDir = false` → Nix 설정에서 추가 후 `nrs`

## 레퍼런스

- 확장 관리: [references/extensions.md](references/extensions.md)
- 설정·파일 연결(duti): `modules/darwin/programs/vscode/files/settings.json`, `modules/darwin/programs/vscode/default.nix`의 `home.activation.setVSCodeAsDefaultEditor`
- 트러블슈팅: [references/troubleshooting.md](references/troubleshooting.md)
