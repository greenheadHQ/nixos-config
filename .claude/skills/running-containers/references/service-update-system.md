# 통합 서비스 업데이트 시스템

## 공통 라이브러리 (service-lib.sh)

### 주의사항

- `[ ] && action` 패턴 금지: `set -e`에서 조건 불일치 시 exit 1. 반드시 `if`문 사용
- PUSHOVER_TOKEN/USER 사전 로드: ERR trap보다 먼저 `source "$PUSHOVER_CRED_FILE"` 필요

## 서비스별 차이점

### Karakeep

- ⚠️ 업데이트 후 필수 확인: `karakeep-log-monitor` 서비스가 의존하는 로그 패턴 검증 필요 — [hosting-karakeep update-guide.md](../../hosting-karakeep/references/update-guide.md) 참조. 로그 형식 변경 시 모니터 regex 수정 + 서비스 재시작 필요.
- ⚠️ fallback 자동 재연결 점검: `karakeep-fallback-sync`가 URL 추출/매칭을 사용하므로, 업데이트 후 `journalctl -u karakeep-fallback-sync`로 재연결 성공/보류 로그 확인 필요.
- ⚠️ SingleFile 대용량 분기 점검: `karakeep-singlefile-bridge`가 `/api/v1/bookmarks/singlefile`를 우회 처리하므로, 업데이트 후 `systemctl status karakeep-singlefile-bridge` 및 `journalctl -u karakeep-singlefile-bridge` 확인 필요.

## agenix 시크릿

`age.identityPaths`는 `modules/nixos/configuration.nix`에서 시스템 공통으로 정의한다. 새 서비스 모듈에서 중복 정의하지 않는다.

## 트러블슈팅

### 공통

```bash
# 수동 실행 + 로그 확인
sudo systemctl start <서비스>-version-check.service
journalctl -u <서비스>-version-check --no-pager

# dry-run
sudo <서비스>-update --dry-run

# 타이머 확인
systemctl list-timers | grep version-check

# 시크릿 확인
sudo ls -la /run/agenix/ | grep pushover
```

### 새 서비스 추가 시

1. `modules/nixos/programs/<서비스>-update/` 디렉토리 생성
2. `default.nix`에서 `import ../../lib/mk-update-module.nix { ... }` 사용 (copyparty-update 참고)
3. `files/update-script.sh` 작성 (서비스별 업데이트 로직)
4. `secrets/pushover-<서비스>.age` 시크릿 생성 + `secrets/secrets.nix` 추가
5. `homeserver.nix`에 옵션 + import 추가
6. `configuration.nix`에 enable 추가
