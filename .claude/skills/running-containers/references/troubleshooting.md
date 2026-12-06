# 트러블슈팅

## 컨테이너 관련

### immich OOM으로 인한 시스템 불안정

원인:

immich-ml 컨테이너가 OpenVINO 버전 (`ghcr.io/immich-app/immich-machine-learning:release-openvino`)을 사용 중이었음. OpenVINO ML 모델은 메모리를 많이 사용하여 4GB 제한을 초과 → OOM Killer 작동 → 컨테이너 재시작 → 다시 OOM → 무한 루프.

해결:

1. 즉시 조치 (OOM 루프 탈출):
```bash
sudo systemctl stop podman-immich-server podman-immich-ml podman-immich-postgres podman-immich-redis
sudo systemctl restart tailscaled
```

교훈:

- Intel N100 같은 저전력 시스템에서 OpenVINO는 메모리 부담이 큼
- immich ML 작업은 사진 업로드 시에만 발생하므로 속도 저하 체감이 적음
- 컨테이너 메모리 제한 설정 시 실제 사용량 모니터링 필요:
```bash
sudo podman stats --no-stream
```

### Tailscale IP 바인딩 부팅 순서 이슈

증상: 부팅 직후 IP 할당 타이밍 문제로 서비스가 실패:

```
bind: cannot assign requested address
```

원인:

`tailscaled.service`가 started 상태여도 Tailscale IP가 실제 인터페이스에 준비되기 전일 수 있습니다.
그래서 단순 `after = [ "tailscaled.service" ]`만으로는 충분하지 않았습니다.

공통 대기 로직은 `modules/nixos/lib/tailscale-wait.nix`를 사용합니다.

검증:

```bash
# 컨테이너는 localhost 포트에 열려 있어야 함
curl -I http://127.0.0.1:2283  # immich
curl -I http://127.0.0.1:3002  # uptime-kuma

# Tailscale IP bind 서비스 상태
systemctl status caddy
```

### Scriptable 공유 시트에서 스크립트 실행 시 무반응

증상: Scriptable 스크립트를 사진 앱 → 공유 → Scriptable로 실행하면 아무 알림이나 팝업이 표시되지 않음. 앱 내에서 직접 실행하면 정상 작동.

원인:

Scriptable 스크립트 설정에서 Share Sheet Inputs의 Images만 체크한 경우 발생할 수 있음.

해결:

1. Scriptable 앱에서 스크립트 편집 화면 열기
2. 우측 하단 설정 아이콘 (⚙️) 탭
3. Share Sheet Inputs 섹션에서 다른 항목들(Text, URLs, File URLs)도 체크
4. 저장 후 다시 테스트

교훈:
- Share Sheet 동작은 체크된 입력 타입 조합에 따라 달라질 수 있음
- 문제 발생 시 모든 항목을 체크해보는 것이 디버깅에 도움됨

---

### Claude Code Read 도구 이미지 처리 실패

증상: Immich에 업로드된 이미지를 Claude Code Read 도구로 읽으려고 할 때 에러 발생:

```
API Error: 400
{"type":"error","error":{"type":"invalid_request_error","message":"Could not process image"}}
```

원인:

| 이미지 유형 | 크기 | 결과 |
|------------|------|------|
| 테스트용 1x1 픽셀 PNG | 69 bytes | ❌ 에러 |
| 실제 스크린샷 | 128KB+ | ✅ 성공 |

Claude API는 너무 작은 이미지(1x1 픽셀 등)를 처리할 수 없습니다. 이것은 의미 있는 컨텐츠가 없는 이미지에 대한 API 제한입니다.

해결:

실제 사용 시에는 스크린샷이나 사진 등 의미 있는 크기의 이미지를 업로드하므로 문제없습니다. 테스트 시에만 주의하면 됩니다.

검증:

```bash
# 이미지 크기 확인
file /path/to/image.png
# 정상: PNG image data, 1290 x 1012, ...
# 문제: PNG image data, 1 x 1, ...
```

교훈:
- API 테스트 시 실제 이미지 파일 사용 권장
- 최소 이미지 크기 제한이 존재함을 인지

---

### Redis RDB 저장 실패 (Permission denied)

증상:

1. Redis 로그에서 Permission denied 에러:
```
Failed opening the temp RDB file temp-*.rdb (in server root dir /data)
for saving: Permission denied
```

2. Immich 서버 로그에서 MISCONF 에러:
```
ReplyError: MISCONF Redis is configured to save RDB snapshots, but it's
currently unable to persist to disk. Commands that may modify the data set
are disabled, because this instance is configured to report errors during
writes if RDB snapshotting fails (stop-writes-on-bgsave-error option).
```

3. Immich 웹 UI에서 Job 실행 실패:
   - "메타데이터 갱신", "썸네일 재생성" 등 버튼 클릭 시 500 에러
   - 에러 메시지: "Failed to run asset jobs (Immich Server Error)"

해결:

Redis 볼륨 마운트 완전 제거 (공식 Immich 설정과 동일)

이유:

- Redis는 Immich에서 Job Queue/캐싱 용도로만 사용 (영속성 불필요)
- 공식 Immich docker-compose에서도 Redis 볼륨 없음
- 원본 사진/동영상, PostgreSQL 데이터는 영향 없음
- Job Queue 손실 시 웹 UI에서 재생성 버튼으로 복구 가능

검증:

```bash
# Redis 쓰기 테스트
sudo podman exec immich-redis redis-cli SET test "hello"
# 예상: OK (이전에는 MISCONF 에러)

# Immich 웹 UI에서 "메타데이터 갱신" 테스트
# 예상: 성공 (이전에는 500 에러)
```

교훈:

- 컨테이너 볼륨 권한 설정 시 컨테이너 내부 실행 사용자 UID 확인 필수
- 공식 설정을 참고하여 불필요한 영속성 설정 제거 검토
- 주석이 실제 동작과 일치하는지 검증 필요
- `stop-writes-on-bgsave-error` 옵션으로 인해 RDB 실패가 전체 쓰기 차단으로 이어질 수 있음

---

## NixOS systemd 설정

### agenix 시크릿 파일 형식 주의

증상: API 호출 시 401 Unauthorized:

```
{"message":"Invalid API key","error":"Unauthorized","statusCode":401}
```

원인:

시크릿 파일이 `KEY=value` 형식으로 저장되어 있는데, `cat`으로 읽으면 전체 문자열이 됨:

```bash
# 파일 내용
IMMICH_API_KEY=<YOUR_KEY>...

# cat으로 읽으면
API_KEY="IMMICH_API_KEY=<YOUR_KEY>..."  # ❌ 전체가 API 키가 됨
```

해결:

`source`로 로드 후 변수 사용:

```bash
# 올바른 방식
source "$API_KEY_FILE"
API_KEY="$IMMICH_API_KEY"  # ✅ 실제 값만 사용
```

교훈:

| 파일 형식 | 읽기 방식 |
|----------|----------|
| 순수 값 (`<YOUR_KEY>`) | `cat "$FILE"` |
| 변수 할당 (`KEY=value`) | `source "$FILE"` 후 `$KEY` |

시크릿 파일 생성 시 형식을 문서화하고 일관성 유지가 중요함.
