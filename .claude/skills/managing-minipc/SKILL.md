---
name: managing-minipc
description: |
  Manage NixOS MiniPC: disko, rollback, config placement, hardware.
  Trigger: 'MiniPC', '미니PC', 'nixos-rebuild', '설정 배치', 'WoL', 'smartd', '온도 모니터링'.
  NOT for nix-darwin (use managing-macos). NOT for flake (use understanding-nix).
---

# NixOS MiniPC 관리

NixOS MiniPC 설치, 설정, 유지보수, 설정 배치 가이드입니다. (NixOS 전용)

## 설정 배치 규칙

새 NixOS 설정을 추가할 때 반드시 아래 기준에 따라 배치 위치를 결정할 것.

### 판단 기준: "다른 NixOS 호스트에서도 동일하게 적용할 수 있는가?"

| 배치 위치 | 기준 | 예시 |
|-----------|------|------|
| `hosts/<hostname>/default.nix` | 특정 하드웨어에 종속된 설정 | WoL |
| `hosts/<hostname>/disko.nix` | 디스크 파티셔닝 | NVMe 파티션 레이아웃 |
| `hosts/<hostname>/hardware-configuration.nix` | 자동 생성 하드웨어 감지 | 커널 모듈, CPU 마이크로코드 |
| `modules/nixos/configuration.nix` | 모든 NixOS 호스트에 공통 적용 | watchdog, kernel.panic, sudo, nix-ld |
| `modules/nixos/programs/*.nix` | 공통 서비스/프로그램 모듈 | Tailscale, SSH 서버, Caddy |
| `libraries/constants.nix` | 여러 모듈에서 참조하는 값 | IP, 포트, 경로, SSH 키, UID |

### 하드웨어 종속 설정 판별 체크리스트

다음 중 하나라도 해당하면 `hosts/<hostname>/`에 배치:

- 특정 하드웨어 모델/드라이버에 의존
- `fileSystems.*` 마운트 포인트 (disko가 관리하지 않는 추가 디스크)

## 빠른 참조

> nrs/nrp 소스: `modules/shared/scripts/rebuild-common.sh`(+ `lib/rebuild/`), `modules/nixos/scripts/{nrs,nrp}.sh`

### 홈서버 서비스 활성화

`modules/nixos/configuration.nix`에서 `homeserver.*` 옵션으로 관리됩니다.

현행 활성화 목록은 `modules/nixos/configuration.nix`의 `# 홈서버 서비스 활성화` 블록을 정본으로 확인합니다. 문서에는 옵션 열거를 복사하지 않습니다.

```bash
grep -n "homeserver\\." modules/nixos/configuration.nix
```

모든 옵션 정의와 모듈 import는 `modules/nixos/options/homeserver.nix`에 있습니다.

### MiniPC 접속 (Mac에서만 필요)

Platform이 `darwin`(Mac)일 때만 SSH 접속 필요:
```bash
ssh minipc      # ~/.ssh/config에 정의됨 (macOS 전용)
```
Platform이 `linux`이면 이미 MiniPC — SSH 금지. 명령어를 직접 실행할 것.

## 시스템 복구

`nixos-rebuild switch --rollback` 또는 systemd-boot 메뉴에서 이전 세대 선택.
상세 내용: [references/installation.md](references/installation.md)

## 원격 복원력

설정 정본: `modules/nixos/configuration.nix`(`kernel.panic`, `systemd.settings.Manager`), `hosts/greenhead-minipc/default.nix`(WoL).
두 watchdog 기한은 연속된 대기 시간이 아니며, 실제 동작은 하드웨어 watchdog 지원에 달려 있다.

### Wake-on-LAN (hosts/greenhead-minipc/default.nix — 하드웨어 종속)

```nix
networking.interfaces.enp2s0.wakeOnLan.enable = true;
```

- NIC: Intel igc (PCI 0000:02:00.0), MAC: 84:47:09:5a:43:31
- systemd .link 파일로 매 부팅 시 `WakeOnLan=magic` 적용 (ethtool 불필요)

제한사항:
- Layer 2 브로드캐스트라 같은 LAN에서만 동작 (원격 불가)
- 원격 전원 투입이 필요하면 스마트 플러그 + BIOS "Restore on AC Power Loss" 사용

확인 명령어:

```bash
nix-shell -p ethtool --run "sudo ethtool enp2s0 | grep Wake"
# Wake-on: g  ← magic packet 활성화 확인
```

## 하드웨어 모니터링

### S.M.A.R.T. 디스크 건강 모니터링 (smartd)

설정 정본: `modules/nixos/programs/smartd.nix`.

```bash
systemctl status smartd            # 서비스 상태
sudo smartctl -a /dev/nvme0n1      # NVMe SMART 데이터
sudo smartctl -a /dev/sda          # HDD SMART 데이터
```

### 온도 모니터링 (temp-monitor)

설정 정본: `modules/nixos/programs/temp-monitor/`, 임계값·쿨다운은 `libraries/constants.nix`의 `tempMonitor`.

```bash
sensors                                        # 수동 온도 확인
sensors -j                                     # JSON 출력 (스크립트가 사용하는 형식)
systemctl status temp-monitor.service          # 서비스 상태
systemctl list-timers | grep temp-monitor      # 타이머 확인
journalctl -u temp-monitor.service -n 20       # 최근 로그
ls -la /var/lib/temp-monitor/                  # 상태 파일 (쿨다운 기록)
```

## 자주 발생하는 문제

1. nixos-install 시 flake 캐시 문제: 최신 로컬 checkout의 flake 경로 사용 (`nixos-install`은 `--refresh` 미지원). [상세 절차](references/troubleshooting.md#nixos-install-시-github-flake-캐시-문제) 참조
2. hardware-configuration.nix 충돌: disko와 fileSystems 중복 확인
3. 부팅 불가: systemd-boot에서 이전 세대 선택 후 롤백

## 런타임 환경 전제

이 스킬은 NixOS MiniPC 호스트 환경 전제다. AI 에이전트 세션(Claude Code · Codex CLI · headless)이 어디서 실행되든 다음 의존을 충족하지 못하면 명령은 실행 불가하다.

- `nixos-rebuild`, `nrs`, `nrp` 등 NixOS 전용 명령은 NixOS 호스트에서만 동작 (macOS 호스트는 `nrs` 입력 시 nix-darwin 경로로 분기됨 — `managing-macos` 사용)
- `sudo` 권한으로 systemd/smartd/temp-monitor 명령 실행
- BIOS/UEFI WoL 설정, 하드웨어 인터페이스명(`enp2s0`), 디스크 UUID는 `hosts/greenhead-minipc/`에 호스트 종속으로 박혀 있음 — 다른 NixOS 호스트로 이식 시 직접 수정 필요
- `~/.local/lib/`의 `rebuild-common.sh` 등 user-scope helper는 home-manager activation에 의해 설치되며 host 외부에선 부재

본 스킬을 macOS Codex 세션이나 다른 NixOS 호스트에서 호출하면 호스트 종속 부분(인터페이스명/UUID/하드웨어 모니터링)이 실패할 수 있다.

## 레퍼런스

- 트러블슈팅: [references/troubleshooting.md](references/troubleshooting.md)
- 설치 가이드: [references/installation.md](references/installation.md)
- 호스트 환경 전제 (hosting-copyparty/karakeep 공유): [references/host-prerequisites.md](references/host-prerequisites.md)
