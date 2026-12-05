# Codex Compatibility Runbook

## 현재 운영 계약

- 설치 버전과 실제 실행 경로는 `command codex --version` 및 `type -a codex`로 확인한다. 공식 native 설치본을 사용하며 문서의 확인 버전은 검증 시점 기록이다. 버전 스탬프는 `SKILL.md`의 "작성 기준"에만 두고, CLI 업데이트 후 해당 재검증 명령을 실행한다.
- 셸 wrapper를 우회해 버전·도움말을 읽을 때는 `command codex`를 쓴다.

## codex trust 관련 메모

- `codex-cli 0.144.1` 기준 `codex --help`에 `codex trust` 독립 서브커맨드는 확인되지 않았다.
- 프로젝트 trust의 SoT는 사용자 승인에 의한 디렉토리별 runtime mutation이다. Nix template은 trust를
  하드코딩하지 않고 runtime-owned `config.toml`의 `[projects.*]` 엔트리를 보존한다.

## 회귀 방지 체크리스트

아래 전체 점검은 스킬 추가·제거·노출/설치 경로·정책 변경에 적용한다. 일반 문구나 reference 편집은 영향받는 문서·링크와 관련 검사만 실행한다. runtime 표면이 달라졌거나 구조 검사로 설명되지 않는 문제가 있을 때만 모델 호출 probe를 추가한다.

1. 노출·정책 변경 후 `nrs` 실행
2. `.agents/skills/*`이 디렉토리 심링크인지 확인 (`ls -la .agents/skills/`)
3. `./scripts/ai/verify-ai-compat.sh` 통과 확인
4. 실제 스킬 선택/로드 문제가 남으면 해당 project-scope 스킬 1개로 런타임 확인 (호출 전 실행 계약 적용)
5. `configuring-codex` 스킬 문서와 실제 구현(`default.nix`, verify script) 간 불일치 여부 점검
6. pre-commit `ai-skills-consistency` 훅 확인 (관련 staged 변경 시 fail, 긴급 우회: `SKIP_AI_SKILL_CHECK=1`)
7. 첫 PATH 매치가 공식 native CLI인지 확인한다. mise shim·npm 글로벌·오래된 Nix 설치본이 앞서지 않아야 하며, `verify-ai-compat.sh`의 PATH 검사를 함께 확인한다.
8. `cleanupManualNodeCodex`가 수동 npm 글로벌 잔재를 정리하고 native CLI를 가리지 않는지 확인한다. Node의 mise 관리는 유지한다.
9. 공식 CLI의 `packages/standalone`과 원격 데몬의 `packages/app-server-daemon`을 구분한다. 일반 CLI 링크는 전자가 정상이며 후자를 가리키면 충돌이다.

## 원격 데몬

- SSH proxy가 연결되어 있으면 버전 교체는 exit 62 / `version-update-deferred-ssh-connected`로
  보류한다. 이때 `remoteControlEnabled: null`은 미확인이지 disabled 판정이 아니다.
  `remote-control start`도 상태에 따라 재시작할 수 있어 보류 경로에서 호출하지 않는다.
- 연결 검사 후 새 proxy가 붙는 경합은 원자적으로 차단하지 못한다. 계획된 교체에서는 연결을
  해제한 상태를 유지한다. 연결 종료 후 다음 점검에서 교체한다.
- socket/daemon/PID lock 파일을 직접 삭제하지 않는다. 정지·교체와 필요한 소켓 정리는
  공식 lifecycle이 처리한다. 외부에서 lock을 unlink하면 살아 있는 flock inode를 우회할 수 있다.

운영 확인:

```bash
systemctl status codex-remote-control-ensure.service codex-remote-control-ensure.timer
journalctl -u codex-remote-control-ensure.service -n 80 --no-pager
jq '{exitCode,lastAction,lastRepairReason,authMode,operatorCli,managedCodexVersion,appServerVersion,remoteControlEnabled}' /var/lib/codex-remote-control/status.json
```

관리 상태 조회가 실패하거나 실행 중 서버의 소유권이 확인되지 않으면 진단 결과만 보고한다.
프로세스 이름이나 실행 경로·버전 차이만으로 종료 대상을 결정하지 않는다. 원시 PID에 TERM을
보내거나 소켓·lock 파일을 지워 복구하는 절차는 사용하지 않는다.

원격 연결 복구 순서:

1. 설정을 적용한 뒤 새 SSH login shell에 `CODEX_SSH_SKIP_APP_SERVER_BOOT=true`가 전달되는지 확인한다.
2. 실행 중 작업과 SSH 연결 상태를 확인한다. 연결된 proxy가 있으면 교체를 보류한다.
3. 현재 CLI 도움말과 공식 lifecycle의 상태·소유권 판정에 따라 복구한다. 소유권을 확인하지 못하면
   중단하고 보고하며, 사용자 요청 없이 기존 프로세스를 종료하지 않는다.
4. 관리 상태와 실제 `remoteControl/status/read`의 `connected`를 확인한다.
5. SSH 재연결 뒤에도 관리형 서버가 유지되는지 확인한다. 조회 성공이나 버전 일치만으로
   lifecycle 소유권이 증명되었다고 보지 않는다.

## 참고 문서

- https://developers.openai.com/blog/eval-skills
- https://developers.openai.com/codex/skills
- https://developers.openai.com/codex/guides/agents-md
- https://developers.openai.com/codex/config-basic
- https://developers.openai.com/codex/config-advanced
- https://developers.openai.com/codex/config-reference
- https://developers.openai.com/codex/security/
- https://github.com/openai/codex/issues/4392
- https://github.com/openai/codex/pull/8801
- https://github.com/openai/codex/pull/9384
- https://github.com/openai/codex/issues/9365
