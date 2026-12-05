# 상태와 세션 수명주기

## 환경과 세션 수명주기

아래 수명주기와 Issue #1093의 C no-grant matrix는 당시 지원 버전에서 실측했다. Claude Code
또는 launcher identity가 바뀌면 현재 version을 repo에 고정 기록하지 말고
`../../managing-macos/references/tcc.md`의 update matrix를 다시 실행한다.

- 서버 1개 = claude.ai 환경 1개.
- 환경 표시명은 upstream이 호스트명 + 디렉토리 basename으로 정한다.
- 환경 회수 조건: 환경은 디렉토리 경로 기준으로 서버측에 보존되지만, 재기동이 같은
  환경을 회수하는 것은 보존된 세션이 1개 이상 있을 때만이다 (종료 시
  "Environment preserved" 메시지도 이 경우에만 출력). 세션 0개인 서버의 재기동은
  매번 새 환경을 만들고 이전 항목은 비활성으로 목록에 남는다.
  - 함의: 상시 인스턴스(`--no-create-session-in-dir`)는 세션이 없는 동안의 재시작
    (버전 drift 등)마다 목록에 비활성 항목을 남긴다. 세션 손실이 없는 정상 동작이며
    실해는 목록 노이즈뿐이다.
- 같은 디렉토리에 서버 2개가 동시에 뜨면 두 번째가 새 환경을 만든다. 유령(비활성)
  환경은 삭제 UI가 없고 죽은 직후 온라인으로 보일 수 있으나, 보존 세션 유무와 무관하게
  나중에 목록에서 자연 소멸한다. 목록 노이즈는 자가 치유되므로 별도 조치가 필요 없다.
- same-dir 스폰 세션은 서버 재시작 후 자동 재연결된다. 같은 세션 ID가 재스폰되고
  대화는 보존된다. 단 실행 중이던 백그라운드 작업/도구 프로세스는 유실된다 —
  프로세스가 서버와 함께 죽고 재스폰 세션의 작업 레지스트리도 초기화된다. 앱 UI는
  재시작 직후 stale "실행 중" 표시를 유지하다가 다음 상호작용 때 "중지됨"으로
  동기화되며, 완료 알림은 오지 않는다.
- worktree 스폰 세션만 tombstone된다. 재시작 후 재스폰되지 않고 원격 메시지가 로컬에
  도달하지 않는 무한 hang 상태가 된다. 서버 자체가 죽은 경우와 증상이 다르다 —
  서버 사망은 앱이 "원격 제어 연결 끊김" 에러 카드로 감지·표시한다.
- tombstone 복구: 해당 worktree에서 `claude remote-control --session-id <cse_...>`를
  실행하면 pending 프롬프트까지 처리된다.
- 복구 프로세스도 cwd 기준 환경을 하나 등록한다. worktree 경로가 환경 이름으로 목록에
  추가되는 오염 부작용이 있으므로 필요한 경우에만 쓴다.
- claude.ai/모바일 앱 환경 상세의 "N 중 M" 탭에는 "세션 종료" UI가 있어 capacity 슬롯을
  직접 해제할 수 있다.
- capacity는 소프트 리밋이다. 서버가 세션 N개를 보존한 상태에서 더 작은 `--capacity`로
  재기동하면 오버부킹(세션 수 > capacity)이 성립하고 환경 목록에 주황색 "N개 중 M개"로
  경고 표시된다. 만석/초과 상태에서 앱의 새 대화로 프롬프트를 보내면 에러 없이 기존
  활성 세션으로 조용히 라우팅된다 — 새 세션이라 생각한 프롬프트가 기존 대화에 섞이는
  함정에 주의.
- 서버는 네트워크 약 10분 단절 시 자기 종료할 수 있다. macOS는 login 직후 transient
  종료도 실제 관측됐으므로 1분 ensure가 부활을 담당한다. 성공한 ensure 결과는
  `status.json` top-level `.action == "completed"`와 대상 `.instances[]`의
  성공 action, `.processState == "running"`, non-empty `.runningVersion`을 함께
  확인한다. 성공 action은 정책별로 다르다: 정상 경로는 `"started"`/`"healthy"`,
  NixOS의 자동 drift 재시작은 `"restarted-version-drift"`, macOS의 의도적 보류는
  `"deferred-restart-confirmation"`/`"deferred-active-sessions"`/`"deferred-unknown-activity"`로
  기록된다 (실패만 `"failed"`). `started`/`healthy`만 성공으로 보면 drift 재시작과
  defer를 실패로 오판한다. `.observedVersion`은 마지막으로 식별한 버전이라
  이미 멈춘 mismatch process에도 남을 수 있다. `.runningVersion`은 각 instance 처리 시점에
  live identity를 검증했을 때만 채우지만, top-level timestamp를 쓰기 직전에 모든 instance를
  다시 검증하지는 않는다. 따라서 현재 생존 여부는 별도로 `claude-rc ls`의 `RUNNING=yes`와
  `VERSION` 열을 확인한다.
- 서버가 정상 종료(SIGTERM/Ctrl-C)하면 자식 세션 프로세스를 함께 정리한다. SIGKILL로
  죽으면 자식이 고아(ppid=1)로 잔존한다 (ensure의 고아 정리는 #1061).

## 관련 파일

구현: `modules/nixos/scripts/claude-rc*`, `modules/nixos/programs/claude-remote-control/files/claude-rc-maint.sh`, 배선 `modules/{nixos,darwin}/programs/claude-remote-control.nix`, 테스트 `tests/suites/claude-remote-control-*.sh`.
