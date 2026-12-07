# Nix 공통 기능

macOS와 NixOS에서 공통으로 사용되는 Nix 관련 기능입니다.

## 목차

- [direnv + nix-direnv](#direnv--nix-direnv)
- [Pre-commit Hooks](#pre-commit-hooks)
- [rebuild Alias (nrs)](#rebuild-alias-nrs)
- [패키지 변경사항 미리보기 (nvd)](#패키지-변경사항-미리보기-nvd)
- [병렬 다운로드 최적화](#병렬-다운로드-최적화)

---

`modules/shared/configuration.nix`와 `modules/shared/programs/shell/default.nix`에서 관리됩니다.

## direnv + nix-direnv

`modules/shared/programs/direnv/default.nix`에서 관리됩니다.

사용법:

```bash
# 1. 프로젝트 루트에 .envrc 파일 생성
echo "use flake" > .envrc

# 2. direnv 허용 (보안상 최초 1회 필요 — ~/Workspace 하위는 whitelist로 자동 허용)
direnv allow

# 3. 이후 디렉토리 진입 시 자동 활성화
cd ~/Workspace/nixos-config
# direnv: loading .envrc
# direnv: using flake
# direnv: nix-direnv: Using cached dev shell
```

동작 흐름:

```
디렉토리 진입
    ↓
direnv가 .envrc 감지
    ↓
"use flake" 실행
    ↓
nix-direnv가 flake.nix의 devShells.default 로드
    ↓
PATH, 환경변수 등 자동 설정
    ↓
디렉토리 이탈 시 자동 해제
```

nix-direnv 캐싱:

- devShell 평가 결과를 `.direnv/` 디렉토리에 캐싱
- `flake.nix`, `flake.lock`, `devshell.toml`, 사용자 direnvrc 등 감시 대상이 캐시보다 새롭거나 profile이 없으면 재평가 (평소에는 캐시 로드)
- 첫 로드: ~수 초 / 이후 로드: ~100ms

Pre-commit Hooks와의 관계:

| 환경 | 상태 |
|------|------|
| direnv 환경 내 | gitleaks, lefthook 등 devShell 도구 사용 가능 |
| direnv 환경 외 | 도구별 경로 사용: gitleaks는 PATH 또는 Nix bootstrap, pre-push는 검증된 runtime profile. 각 경로의 준비 상태에 따라 성공 여부가 달라짐 |

> 참고: nixos-config 프로젝트의 `.envrc`는 Git에 커밋되어 있고 `~/Workspace` 하위는 direnv whitelist(`modules/shared/programs/direnv/default.nix`)로 자동 허용되므로 `direnv allow`가 필요 없습니다.

## Pre-commit Hooks

`flake.nix`의 `devShells`와 `lefthook.yml`에서 관리됩니다.

각 hook의 실행 명령과 파일 조건은 [lefthook.yml](../../../../lefthook.yml)에서 확인한다.

staged snapshot·gitleaks policy·hook 설치 guard·commit-msg·pre-push runtime·스킬 일관성 정책은 각 스크립트 헤더 주석이 정본이다: [run-staged-snapshot.sh](../../../../scripts/ai/run-staged-snapshot.sh), [run-gitleaks-staged-policy.sh](../../../../scripts/ai/run-gitleaks-staged-policy.sh), [install-lefthook-hooks.sh](../../../../scripts/ai/install-lefthook-hooks.sh), [commit-msg-pinning.sh](../../../../scripts/ai/commit-msg-pinning.sh), [test-runtime-profile.sh](../../../../scripts/ai/test-runtime-profile.sh), [warn-skill-consistency.sh](../../../../scripts/ai/warn-skill-consistency.sh).

`git commit --no-verify`와 `LEFTHOOK=0`은 로컬 hook을 실행하지 않는다. 또한 pre-push 검사는 변경 파일 조건에 따라 일부만 실행한다. 전체 검증은 다음 명령을 사용한다.

```bash
nix develop --command bash tests/run-all-tests.sh
```

문서용 마스킹 탐지 예시:

```bash
# 차단됨 (Private Key)
-----BEGIN RSA PRIVATE KEY-----

# AWS Access Key 형태는 탐지 대상이므로 문서에는 일부 마스킹한 예시만 둔다
AKIAIOSFODNN7TEST_KEY

# 허용됨 (AWS 예시 키 - EXAMPLE로 끝남)
AKIAIOSFODNN7EXAMPLE
```

gitleaks 내장 allowlist 패턴:

gitleaks는 `aws-access-token` 규칙에 다음 [내장 allowlist](https://github.com/gitleaks/gitleaks/blob/master/config/gitleaks.toml)를 포함합니다:

```toml
[rules.allowlist]
regexes = [
    '''.+EXAMPLE$''',
]
```

이 패턴은 `EXAMPLE`로 끝나는 모든 문자열을 허용합니다. AWS 공식 문서에서 사용하는 예시 키(`AKIAIOSFODNN7EXAMPLE`)가 false positive로 탐지되는 것을 방지하기 위함입니다.

| 키 | 문서 표기 | 실제 탐지 의미 |
|----|----------|---------------|
| `AKIAIOSFODNN7EXAMPLE` | 허용 예시 | `EXAMPLE`로 끝남 |
| `AKIA222222222EXAMPLE` | 허용 예시 | `EXAMPLE`로 끝남 |
| `AKIAIOSFODNN7TEST_KEY` | 마스킹 예시 | underscore 제거 시 `EXAMPLE`로 끝나지 않아 탐지 대상 |
| `AKIAIOSFODNN7REAL_KEY` | 마스킹 예시 | underscore 제거 시 `EXAMPLE`로 끝나지 않아 탐지 대상 |

> 주의: 실제 키를 `...EXAMPLE` 형태로 위장하면 탐지를 우회할 수 있으므로, PR 리뷰 시 주의가 필요합니다.

eval-tests (E2E 보안/intent 검증):

`nix eval --impure --file tests/eval-tests.nix`로 최종 NixOS config 속성을 직접 검사합니다. Nix lazy evaluation 덕분에 ~1.2초에 완료됩니다.

주요 검증 카테고리:
- NixOS 네트워크 노출 경계: homeserver 포트 충돌, 컨테이너 localhost 바인딩, publish 우회, host network allowlist
- Caddy/Tailscale 경계: virtualHost listenAddresses, default_bind, bind 우회, subdomain vhost 완전성
- SSH/방화벽 경화: openssh 설정, trustedInterfaces, TCP/UDP 포트, 인터페이스별 포트, 수동 규칙 인젝션
- 1Password/opnix materialization: vault/account 상수, SA token 권한, tmpfs secret 경로
- Darwin intent: expected host, sudo/Touch ID, Dock/keyboard 설정, zsh compinit 단일 정본

현행 전체 테스트는 `tests/eval-tests.nix`가 정본입니다. 건수와 세부 항목은 문서에 복사하지 않고 이 파일에서 확인합니다.

```bash
rg -n 'name = "Test' tests/eval-tests.nix
```

```bash
# 직접 실행
nix eval --impure --file tests/eval-tests.nix

# lefthook 통해 실행
lefthook run pre-commit
```

주의사항:

- hook 실패 시 해당 도구의 PATH·bootstrap·runtime profile 오류를 먼저 확인한다. direnv 미활성 자체는 모든 hook의 실패 조건이 아니다.
  - 표준 도구 환경 준비: direnv 활성화(`~/Workspace` 하위는 whitelist로 자동 허용) 또는 `nix develop` 진입

## rebuild Alias (nrs)

구현: `modules/darwin/scripts/{nrs,nrp,nrh}.sh`, `modules/nixos/scripts/{nrs,nrp}.sh`, 공통 `modules/shared/scripts/lib/rebuild/` (옵션은 `nrs --help`).

사용 시나리오:

```bash
# 평소 (설정만 변경, flake.lock 동기화된 상태)
nrs --offline  # 필요한 Nix store 경로가 이미 있을 때 사용

# 새 패키지 추가 또는 flake update 후
nrs            # 일반 모드 (다운로드 필요)
```

`--offline` 플래그의 의미:

- build/switch의 Nix 명령에 `--offline`을 전달하여 substituter를 사용하지 않는다. 필요한 Nix store 경로는 미리 준비되어 있어야 한다.
- activation의 외부 동작에는 이 플래그가 적용되지 않는다. 예를 들어 native CLI 최초 설치의 installer 다운로드나 Homebrew 조회·설치는 별도 네트워크 접근이 가능하다.
- 과거 관측에서는 일반 모드 약 3분, 오프라인 모드 약 10초였지만 캐시·activation 상태에 따라 달라지며 현재 실행 시간을 보장하지 않는다.

소스 참조 방식:

`nrs`와 `nrs --offline`은 같은 로컬 root flake를 사용한다. 외부 input의 고정 revision과 로컬 구성 소스를 구분한다.

| 항목 | 설명 |
|------|------|
| root flake | 선언된 main checkout 경로. 같은 Git 저장소의 worktree에서 실행하면 감지된 worktree 경로로 전환 |
| 로컬 변경 | 선택된 checkout의 Git 추적 파일을 평가하므로 아직 push하지 않은 변경도 빌드에 반영 |
| 외부 inputs | `flake.lock`에 고정된 revision을 사용 |
| `--offline` 역할 | Nix substituter 미사용. 선택된 로컬 checkout/worktree를 바꾸지는 않음 |

주의사항:

- `nrs --offline`의 Nix 빌드는 필요한 store 경로가 로컬에 있어야 한다. activation에 외부 설치가 필요하면 별도 네트워크 조건도 충족해야 한다
- 새 패키지 추가 시에는 `nrs` 사용 필요
- `flake.lock`이 갱신된 직후에는 보통 `--offline`을 쓸 수 없다. 새 rev의 store path가 로컬에
  없으면 `--offline`은 substituter도 건너뛰므로 실패한다. 필요한 경로가 이미 로컬 store에
  있다면(다른 호스트에서 받아뒀거나 GC 전이라면) 동작할 수도 있으나 그 조건을 미리 알기
  어려우므로, lock 갱신 후에는 온라인 `nrs`를 쓰고 `--offline`은 lock 무변경 재적용에 쓴다.

## 패키지 변경사항 미리보기 (nvd)

출력 예시:

```
[U*] firefox: 132.0 → 133.0     # 업데이트 (*=의존성 변경)
[A]  new-package: 1.0            # 신규 추가
[R]  removed-package             # 제거
```

권장 워크플로우:

```bash
# 1. 첫 호스트에서 flake update (nfu가 update → FOD hash fix → nrs를 원자적으로 수행)
nfu
git switch -c "chore/update-flake-inputs-$(date +%Y%m%d-%H%M)"
git add -u && git commit -m "chore: update flake inputs" && git push -u origin HEAD
gh pr create --fill   # main은 보호 규칙상 PR의 check 통과로만 바뀐다
git switch main && git pull   # PR 머지 후

# 2. PR 머지 후 두 번째 호스트에서 pull 후 적용
git pull
./scripts/fix-fod-hashes.sh  # 이 플랫폼 전용 FOD hash 검증 (호스트마다 별도 필요)
nrs                          # --offline 금지: lock이 바뀌어 로컬에 없는 store path를 받아야 한다

# 3. hash가 수정됐다면 같은 방식의 PR로 저장소에 되돌린다
git switch -c "fix/fod-hash-$(date +%Y%m%d-%H%M)"
git add -u && git commit -m "fix: <platform> FOD hash" && git push -u origin HEAD
gh pr create --fill
git switch main && git pull   # PR 머지 후
```

3단계를 빠뜨리면 그 호스트의 working tree가 dirty로 남아 다음 `nfu`가 중단되고
(`nfu.sh`의 clean tree 게이트), 고친 hash가 다른 호스트로 전파되지 않습니다.

PR의 `check` CI는 MiniPC 시스템도 빌드합니다. 그래서 Mac에서 `nfu`를 돌렸다면 NixOS 전용 FOD의
불일치가 머지 전 PR CI에 `hash mismatch`(specified/got)로 드러나니, got 값을 PR 브랜치에 반영해 고칩니다.
MiniPC에서 `nfu`를 돌렸다면, CI가 빌드하지 않는 macOS 전용 FOD 때문에 Mac에서 2·3단계가 여전히 필요합니다.

2번째 호스트에서 `nfu`를 쓰지 않는 이유: `nfu`는 `nix flake update`를 선행하므로
1번에서 검증·커밋한 lock이 다른 rev로 재갱신되어 멀티 호스트 동기화가 깨진다.

## 병렬 다운로드 최적화

현재 값은 `modules/shared/configuration.nix`의 `nix.settings`가 정본이다.

확인 방법:

```bash
nix config show | grep -E "(max-substitution|http-connections|download-buffer)"
# 출력:
# download-buffer-size = 268435456
# http-connections = 50
# max-substitution-jobs = 128
```

> 참고: 공격적인 설정으로 네트워크 대역폭을 많이 사용합니다. 공유 네트워크에서 문제가 되면 값을 낮추세요.
