# Copyparty 설치 및 설정

## 초기 설치 과정

### 시크릿 생성

`secrets/secrets.nix`의 `copyparty-password.age` 선언과 `publicKeys`를 확인한다. 암호화는 [managing-secrets 워크플로](../../managing-secrets/references/workflows.md)의 ".age 파일 생성/암호화" 절차를 따르고, 파일명은 `copyparty-password.age`로 지정한다. 에이전트는 명령·경로·공개키만 준비하고, 비밀번호 입력은 사람이 대화형 터미널에서 한다.

## Copyparty 설정 파일 형식

정본: `modules/nixos/programs/docker/copyparty.nix`의 `configScript`.

주의사항:
- 루트 `[/]` -> `/data` 볼륨 하나만 사용 (하위 경로 별도 마운트 시 충돌)
- `r:` = 읽기 전용, `rwmda:` = 전체 권한 (`m` = move — 빠지면 파일 이름 변경/이동 불가)
- 들여쓰기는 2칸 스페이스 (탭 불가)

## Docker 이미지 정보

### initcfg 내용 (참고용 - 우리는 사용하지 않음)
```ini
[global]
  chdir: /w
  no-crt
% /cfg
```
- `% /cfg`: `/cfg` 디렉토리를 루트 `/`에 볼륨 마운트 (우리 `[/]`와 충돌)
- `no-crt`: HTTPS 비활성 → 우리 config에 직접 포함
- `chdir: /w`: 작업 디렉토리 변경 → 불필요

### 왜 ENTRYPOINT를 오버라이드하는가?
Copyparty의 `-c` 플래그는 설정값(global, accounts)은 오버라이드하지만,
볼륨 매핑(`%`, `[/path]`)은 병합(누적)된다. initcfg의 `% /cfg`가
루트에 볼륨을 생성하므로, 우리 `[/]` -> `/data` 매핑과 충돌한다.
initcfg를 완전히 건너뛰는 것이 유일한 해결책.

## 리소스 설정 근거

- 메모리 1GB + swap 1GB: FFmpeg 썸네일 생성 시 300-500MB 스파이크 대비
- CPU 1코어: 단일 사용자, 다른 서비스의 CPU 경합 최소화
- 썸네일 캐시 90일: 적절한 캐시 재활용과 디스크 사용 균형
- 검색 인덱싱(`e2dsa`) 추가 후에도 한도 유지: `no-hash`로 해시 계산을 생략해 스캔이 메타데이터 확인
  위주라 메모리 증가가 작다. 단 CPU 제한은 디스크 I/O 경합을 제한하지 않으므로, 스캔과 `-e2d`가
  넓힌 썸네일 생성이 만드는 HDD 부하는 같은 디스크를 쓰는 Immich·Karakeep에 그대로 나타난다
- `re-maxage` 재스캔은 캘린더가 아니라 컨테이너 기동 시각 기준 인터벌이라 실행 시각이 고정되지 않는다
  (`nrs`나 이미지 업데이트로 재시작할 때마다 표류). 04:00~05:30에 stagger 배치된 다른 HDD 작업과
  겹칠 수 있으며, 겹침을 피해야 하면 `re-maxage: 0`으로 끄고 `?scan` 엔드포인트를 호출하는
  systemd timer로 옮긴다

## WebDAV 연결 (Mac Finder)

1. Finder > 이동 > 서버에 연결 (Cmd+K)
2. `https://copyparty.greenhead.dev` 입력
3. `greenhead` / 비밀번호로 인증
4. Finder에서 직접 파일 탐색/복사/이동 가능

Tailscale VPN 연결 필수 (Caddy가 Tailscale IP에만 바인딩).
