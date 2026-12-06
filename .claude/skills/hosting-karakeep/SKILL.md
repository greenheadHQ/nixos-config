---
name: hosting-karakeep
description: |
  Manage Karakeep web archiver/bookmarks service on archive.greenhead.dev.
  Trigger: 'Karakeep', '웹 아카이브', '북마크', '아카이빙', 'archive.greenhead.dev', 'karakeep-update',
  'Meilisearch', '웹훅 알림', 'AI 태깅', '아카이브 백업', '북마크 검색', 'SingleFile'.
  NOT for general 컨테이너/Podman 관리 (use running-containers).
---

# Hosting Karakeep

모듈: `modules/nixos/programs/docker/karakeep*.nix`, `modules/nixos/programs/karakeep-update/` (활성화는 `modules/nixos/configuration.nix`의 `homeserver.karakeep*`).

## 핵심 절차

1. `karakeep.nix`로 3컨테이너/네트워크를 적용한다.
2. SingleFile 확장에서 REST Form API와 필수 field name(`file`, `url`)을 설정한다.
3. `karakeep-singlefile-bridge` 서비스가 active인지 확인한다.
4. 웹훅 브리지와 `CRAWLER_ALLOWED_INTERNAL_HOSTNAMES` 설정을 검증한다.
5. 백업 타이머와 업데이트 체크 타이머 상태를 확인한다.

### SingleFile Integration

브라우저 SingleFile 확장으로 페이지를 Karakeep에 push:

1. SingleFile 확장 -> Destinations -> "Upload to a REST Form API"
2. URL: `https://archive.greenhead.dev/api/v1/bookmarks/singlefile`
3. Token: Karakeep UI -> User Settings -> API Keys에서 발급
4. archive data field name: `file` (필수 -- 누락 시 ZodError)
5. archive URL field name: `url` (필수 -- 누락 시 ZodError)

### Webhook Notification

`karakeep-webhook-bridge.service` (socat TCP:9999):
- 웹훅은 Karakeep UI에서 사용자별로 설정 (Settings -> Webhooks)
- URL: `http://host.containers.internal:9999`, Events: crawled 등
- `CRAWLER_ALLOWED_INTERNAL_HOSTNAMES` 필수 (v0.30.0+ 내부 IP SSRF 차단)

### Fallback Auto Relink

본체: `modules/nixos/programs/docker/karakeep-fallback-sync/files/fallback-sync.sh` (판정 계약은 `tests/suites/karakeep-fallback-sync.sh`).

## 자주 발생하는 문제

1. CSS 렌더링 깨짐: Caddy CSP 제거로 해결. 상세: [references/troubleshooting.md](references/troubleshooting.md) 항목 1
2. SingleFile ZodError: `file`, `url` field name 확인. 상세: [references/troubleshooting.md](references/troubleshooting.md) 항목 3
3. 컨테이너 OOM: Meilisearch 최소 1GB 확보 필요. 상세: [references/troubleshooting.md](references/troubleshooting.md) 항목 4
4. 업데이트 후 로그 모니터 패턴 깨짐: [references/update-guide.md](references/update-guide.md) 참조

## 런타임 환경 전제

공통 NixOS MiniPC 호스트 전제는 [`../managing-minipc/references/host-prerequisites.md`](../managing-minipc/references/host-prerequisites.md) 참조.

## 참조

- 트러블슈팅 상세: [references/troubleshooting.md](references/troubleshooting.md)
- 업데이트 가이드: [references/update-guide.md](references/update-guide.md)
- CSS 이슈: https://github.com/karakeep-app/karakeep/issues/1977
