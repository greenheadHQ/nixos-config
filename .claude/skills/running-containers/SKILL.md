---
name: running-containers
description: |
  Manage Podman containers and shared NixOS homeserver infrastructure: Caddy, networking, updates, backups, and resource limits.
  Service-specific application workflows use hosting-copyparty or hosting-karakeep.
---

# 컨테이너 관리 (Podman/홈서버)

모듈: `modules/nixos/options/homeserver.nix` (옵션 정의 + 서비스 모듈 import 목록), 상수: `libraries/constants.nix`.

## Known Issues

- OCI 백엔드 명시 필수: `runtime.nix`의 `backend = "podman"` 누락 시 Docker fallback 에러

## 빠른 참조

### Podman 명령어

```bash
podman ps -a                              # 컨테이너 목록
podman logs <container-name>              # 로그 확인
podman restart <container-name>           # 컨테이너 재시작
systemctl status podman-<container-name>  # systemd 서비스 상태
```

### 서비스 활성화/비활성화

```nix
# modules/nixos/configuration.nix에서 변경 후 nrs 실행
```

### 백업 타이머

| 서비스 | systemd 서비스 | 타이머 | 백업 위치 |
|--------|---------------|--------|-----------|
| Immich 원본 미러 | `immich-originals-mirror` | 04:30 | HDD (`/mnt/data/backups/immich-originals`, SSD upload-cache rsync 미러) |
| Karakeep | `karakeep-backup` | 05:00 | HDD (`/mnt/data/backups/karakeep`) |
| Immich DB | `immich-db-backup` | 05:30 | HDD (`/mnt/data/backups/immich`) |
| Anki (headless) | `anki-host-backup` | 04:15 (`homeserver.ankiHost.backupTime`) | HDD (`/mnt/data/backups/anki-host/<instance>`, 인스턴스별 일일 `.colpkg`만; `backup.enable = false`인 검증용 `lab`은 제외. 복구점 `restore-points/`의 보존 계약은 [Anki 호스트 README](../../../modules/nixos/programs/anki-host/README.md)의 복구점 절) |

Immich DB 백업: `immich-db-backup` 서비스가 매일 05:30에 `podman exec immich-postgres pg_dump -Fc`로 커스텀 포맷 백업 생성. 대상 HDD(`mediaData`) 마운트 가드(`RequiresMountsFor` + 스크립트 `mountpoint` 검사), 디스크 공간 검사, pg_restore --list 무결성 검증, 원자적 파일 이동, 30일 보관. 실패 시 Pushover 알림 (`pushover-immich` 재사용). `sudo systemctl start immich-db-backup`으로 수동 실행. 복구는 별도 DB에 복원·검증한 뒤 이름을 맞바꾼다 — 절차: [references/immich-update.md](references/immich-update.md)의 "DB 백업/복원" 절.

Immich 원본 미러·Anki(headless) 백업도 대상 HDD(`mediaData`) 마운트를 `RequiresMountsFor`로 요구한다 (`immich-originals-mirror`는 스크립트 자체에도 `mountpoint` 검사가 있다) — HDD는 `nofail`이라 미마운트여도 부팅은 계속되므로, 마운트 없이 쓰기·삭제·성공 기록이 진행되지 않도록 막는 가드다. `RequiresMountsFor`가 막으면 스크립트가 아예 실행되지 않아 실패 Pushover 알림도 나가지 않는다 — 그 무실행은 스모크 테스트의 백업 신선도 검사(아래 "런타임 스모크 테스트" 절)로 드러난다. 원본 미러(`immich-originals-mirror`)도 활성화되어 있으면 마지막 완료 기록의 누락·읽기 실패·잘못된 형식·미래 시각·최대 경과 시간 초과를 검사한다. 완료 시점의 신선도 검사이며 개별 파일의 복구 가능성까지 검증하지는 않는다.

### 런타임 스모크 테스트

`homeserver.smokeTest.enable = true` (`modules/nixos/programs/smoke-test.nix`, 본체
`modules/nixos/programs/smoke-test/files/smoke-test.sh`). 매일 06:00에 활성 서비스의 HTTPS
엔드포인트 헬스체크 + 백업·원본 미러 신선도(기본 상한 초과 여부) + 실패한 systemd 유닛을 검사하고,
실패 시 Pushover 요약 알림(`pushover-system-monitor` 공유) 뒤 유닛도 failed로 끝난다 — 수동
`systemctl start`도 0이 아닌 코드를 낸다. `immich-cleanup`의 삭제 실패도 유닛 failed로 남아
다음 날 이 검사가 한 번 더 알린다(실패를 숨기지 않기 위한 의도된 동작). 수동 실행:

```bash
sudo systemctl start homeserver-smoke-test
journalctl -u homeserver-smoke-test --no-pager -n 30
```

### FolderAction 자동 업로드

macOS에서 `~/FolderActions/upload-immich/`에 파일을 넣으면 Immich에 자동 업로드. 상세: [references/folder-action.md](references/folder-action.md)

### 모바일 SSH 이미지 전달

모바일 SSH 환경에서 Immich를 활용하여 AI 에이전트(Claude Code · Codex CLI 등)에 이미지 전달. 상세: [references/mobile-ssh-image.md](references/mobile-ssh-image.md)

## 자주 발생하는 문제

1. OCI 백엔드 미설정: `runtime.nix`의 `backend = "podman"` 확인
2. IP 바인딩 실패: `tailscale-wait.nix`가 올바르게 import 되었는지 확인
3. DB 비밀번호 오류: `secrets/immich-db-password.age` 존재 확인, recipient가 바뀌었으면 그 항목만 재암호화 ([managing-secrets workflows.md](../managing-secrets/references/workflows.md) "호스트 추가")
4. Caddy HTTPS 인증서 발급 실패: Cloudflare API 토큰 키 존재 확인 (원문 미출력, `sudo grep -q '^CLOUDFLARE_API_TOKEN=.' /run/caddy/env && echo 설정됨 || echo 없음` — `generate-env.sh`는 `set -euo pipefail`로 입력 읽기·생성 실패 시 중단하고, 원자적 교체 전까지 기존 파일을 유지한다. 빈 입력 자체를 거부하지는 않으므로 `=` 뒤 문자 존재도 확인), `systemctl status caddy-env`

## 레퍼런스

- 트러블슈팅: [references/troubleshooting.md](references/troubleshooting.md)
- Scriptable 업로드: [references/scriptable-immich-upload.md](references/scriptable-immich-upload.md)
- Immich 업데이트·DB 복구: [references/immich-update.md](references/immich-update.md)
- 통합 서비스 업데이트: [references/service-update-system.md](references/service-update-system.md)
- FolderAction 자동 업로드: [references/folder-action.md](references/folder-action.md)
- 모바일 SSH 이미지 전달: [references/mobile-ssh-image.md](references/mobile-ssh-image.md)
