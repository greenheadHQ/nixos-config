---
name: hosting-anki
description: |
  Manage the MiniPC headless Anki host, AnkiWeb sync, backups, private Anki MCP connector and safe Mac Anki GUI automation.
  Use for Anki MCP errors, host sync status, operation receipts, restore points or root-approved note-type changes.
  Personal card content and study rules belong to the user's study project.
---

# Hosting Anki

운영 계약과 API 지원표의 정본은 [Anki 호스트 README](../../../modules/nixos/programs/anki-host/README.md)다.
장애·미리보기·복구·노트 타입 변경을 다룰 때 해당 절을 읽고 소스와 실제 배포 버전을 대조한다.
과거 도입 기록의 무인증 호출 예시는 현재 인증 배선에 사용하지 않는다.

## 먼저 확인할 것

- `anki_status`와 `anki_operation_status`/`anki_recent_operations`에서 적용·동기화·알림 상태를 따로 확인한다.
- 대상은 MiniPC `main`인지 격리 `lab`인지 명시한다. Mac의 loopback AnkiConnect와 혼동하지 않는다.
- 배포 버전·서비스 상태는 실측한다. 소스에 도구가 있다는 사실만으로 운영 배포를 완료했다고 하지 않는다.

## Mac GUI 자동화 안전 경계

- Computer History 관찰 설정에서 Anki(`net.ankiweb.anki`)를 항상 제외한다. 이 제외는 명시적인 Computer Use까지 막지 않는다.
- Computer Use는 일반 덱 선택·복습·동기화 화면과 iPhone Mirroring에서 사용할 수 있다. 다만 독립·내장 편집 창 또는
  선택 행이 있는 `탐색` 창을 Computer Use로 열거나 그 안에서 조회·클릭·키 입력·스크롤 등 어떤 조작도 하지 않는다.
  격리 임시 프로필 A/B 검증 전에는 MCP/API나 사용자 수동 조작을 사용하고, 위험 창을 닫은 뒤 Computer Use를 재개한다.
- 자세한 충돌 근거와 재검증 경계는 [README](../../../modules/nixos/programs/anki-host/README.md)의 `Mac GUI 자동화 안전 경계` 절을 따른다.

## 변경·재개 판단

- ID·`request_id`·영수증 상태(`partial`/`unknown` 포함): [README](../../../modules/nixos/programs/anki-host/README.md)의 `변경 요청과 결과 확인` 절.
- 검토 대기열(`marked`)·`검토 메모` 정리: [README](../../../modules/nixos/programs/anki-host/README.md)의 `검토 표시와 메모` 절.
  Codex에서는 현재 세션에 제공된 `request_user_input` 또는 `request_user_input_async` 중
  이 확인에 사용하도록 허용된 질문 도구로 묻는다. 그 도구 설명이 권하는 선택지 2~3개는
  검사하지 않는 관례이므로(`configuring-codex` 스킬 참고) 네 선택지를 줄이거나 합치지 않는다.
- 파괴·일정·잊기·20건 초과·공유 프리셋 변경은 반환된 preview 전체 영향과 경고를 사용자에게 보여 주고,
  그 대상에 대한 확인 후 같은 인자·ID·토큰과 `confirm=true`로 실행한다. 요청 자체가 이미 정확한 변경을
  승인했는지 판단하되, 서버의 preview 토큰 절차를 건너뛰지는 않는다.
- 노트 타입 구조 변경: [README](../../../modules/nixos/programs/anki-host/README.md)의 `구조 변경과 승인 Upload` 절.
- 일반 미디어 API는 base64 신규 파일 추가만 지원한다. 일반 복구점은 미디어 제외이므로 덮어쓰기·삭제로 범위를 넓히지 않는다.
  아래 제한 복구만 별도 검증·보존한 등록 JS/CSS를 다룬다.

## 관리 노트 유형의 차이와 복구

- 기준·차이 판정, 제한 복구, 최초 등록·원장 반영, 사건 보존·재알림: [README](../../../modules/nixos/programs/anki-host/README.md)의 `관리 노트 유형: 기준·차이·제한 복구` 절과 하위 절.
- 최초 등록 전이나 `drift`/`unavailable` 상태에서는 해당 유형의 MCP 노트 추가·필드 쓰기가 차단된다.
  서버는 실제 쓰기 직전 lock 안에서 모델과 자산을 다시 검사한다. 차단 대상이 섞인 일괄 요청은 전체 거절되므로
  다른 유형을 먼저 처리하려면 분리한다. 기준 삭제·임의 등록으로 보호를 우회하지 않는다. 읽기와 앱 복습은 계속 가능하다.
- 최근 호스트 동기화와 관측 시각을 함께 읽는다. 호스트 정상은 아직 올리지 않은 Mac/iPhone 변경이나 각 기기 화면의 증거가 아니다.
  기준 손상·읽기/동기화 실패를 예전 정상 결과로 덮지 않는다. GitHub 최신본 조회 실패는 로컬 기준 비교와 따로 보고한다.
- 배포 뒤 실제 ChatGPT Chat의 Git 기준 조회→MCP 차이→대화 확인→복구→상태 재조회와 Mac/AnkiMobile의 수신·화면을
  각각 검증한다. 카드 ID 복사·노트 링크·코드 강조·코드 블록 복사·본문 글자 크기 조작부도 확인하고, 미확인 구간은 서버 성공으로 대신하지 않는다.

## 호스트 조사

배선은 `modules/nixos/programs/anki-host/`·`anki-mcp/`, 값은 `libraries/constants.nix`를 확인한다.
키·준비 중 카드 본문·미디어를 출력하지 않는다.
일반 sync가 막히면 먼저 영수증과 서비스 로그를 조사하고 `sync-status.json` 삭제로 급감 게이트를 해제하지 않는다.

운영 적용은 `nrs` 경로를 따른다. 검증은 README의 격리 테스트와 배포 후 lab/main 확인을 구분해 보고한다.
특정 배포의 재시작 여부는 실제 서비스 상태와 로그로 확인한다.
