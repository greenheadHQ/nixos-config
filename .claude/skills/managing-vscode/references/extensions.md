# VSCode 확장 관리

Nix(Home Manager `programs.vscode` 모듈)로 VSCode 확장을 선언적으로 관리하는 가이드.

확장 목록은 `modules/darwin/programs/vscode/default.nix`의 `profiles.default.extensions`가 정본이다.

## 확장 소스 선택 기준

| 소스 | 용도 | 예시 |
|------|------|------|
| `open-vsx` | 오픈소스 확장 (대부분) | ESLint, Prettier |
| `open-vsx-release` | pre-release 만료 회귀를 피해야 하는 Open-VSX 확장 | GitLens |
| `vscode-marketplace` | MS 전용/open-vsx에 없는 확장 | TypeScript, C# |

선택 방법:
1. 먼저 https://open-vsx.org 에서 검색
2. pre-release 만료나 기능 잠김 회귀가 있는 확장은 `pkgs.open-vsx-release` variant 사용
3. 없으면 https://marketplace.visualstudio.com 사용

## 확장 ID 찾는 방법

1. VSCode Marketplace 또는 Open-VSX에서 확장 검색
2. URL에서 ID 확인: `marketplace.visualstudio.com/items?itemName=<publisher>.<name>`
3. 예: `dbaeumer.vscode-eslint`

## 확장 버전 업데이트

### 단일 input 업데이트

```bash
# 확장 소스만 업데이트 (다른 input에 영향 없음)
nix flake update nix-vscode-extensions

# 빌드 및 적용
nrs
```

전체 `nix flake update`는 nixpkgs/home-manager 등 무관한 input까지 함께 갱신하므로 IDE 작업 PR에서는 사용하지 않는다.
`nix flake lock --update-input <name>`은 deprecated이므로 `nix flake update <name>`만 사용한다.

### 권장 워크플로우

```bash
# 1. flake input 업데이트
nix flake update nix-vscode-extensions

# 2. 변경사항 확인
git diff flake.lock

# 3. 빌드 및 적용
nrs

# 4. VSCode 재시작
```
