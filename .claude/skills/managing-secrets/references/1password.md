# 1Password 운영 (SA 발급 / 인증 상태 점검 / op CLI / gh 무인 / SSH device key)

agenix(.age 정적 시크릿)와 별개로, 1Password를 동적 시크릿(github-pat) / SSH device key / Service Account(SA) token의 저장소로 사용한다. 본 문서는 1Password 운영 절차 본문을 담당하며, 통합 inventory는 SKILL.md에 있다.

평문 금지: SA token / PAT(`ghp_`, `github_pat_`) / SSH private key / 공개키 본체는 이 문서에 포함하지 않는다. item 이름·vault·경로·comment 식별자만 기록한다.

## Service Account(SA) 발급 — Mac / MiniPC 격리 SA 2개

SSOT: `secrets/secrets.nix`(`opnix-service-account-token*.age` 선언 주석), `modules/shared/programs/secrets/default.nix`, `modules/nixos/programs/opnix/default.nix`.

## SA 실제 비밀 조회 상태 점검 — Mac launchd + MiniPC systemd

기존 90일 날짜 비교 알림(#875)은 실제 토큰 만료 설정을 조회하지 않았다. 두 SA가 1Password 웹의 서비스 계정 표에서 `만료되지 않음`으로 설정되어 있으므로, 날짜 기록과 교체 알림을 제거하고 실제 비밀 조회 점검으로 대체한다. 토큰 자체와 vault 권한은 변경하지 않는다. 만료 설정은 웹에서 다시 확인하며, 조회 실패를 토큰 만료로 단정하지 않는다.

| 호스트 | 스케줄·검사 | 상태 기록 |
|--------|-------------|-----------|
| MiniPC | `opnix-health-check.service` + hourly timer (`Persistent=true`, 최대 5분 지연). 기존 root SA로 `opnix env` 실행 | `/var/lib/opnix-health/status.json` |
| 개인 Mac | `opnix-health-mac` launchd agent (`StartInterval=3600`, `RunAtLoad=true`). 기존 SA로 `op read` 실행 | `~/.local/state/opnix-health/status.json` |

공통 동작: `op://Automation/github-pat/token`을 조회하고 결과는 메모리에서만 확인한다. 검사당 20초 제한, 실패 시 5초 후 한 번 재시도한다. 비밀·원문 stderr는 출력하지 않으며 데스크탑 인증으로 폴백하지 않는다. `opnix env`의 상속 SA 환경값은 제거해 지정한 배포 파일만 검사한다. 비밀 materialization·서비스 재시작·GitHub API 검증은 수행하지 않는다.

기존 Pushover 채널로 장애 최초(priority=1), 복구(priority=0)를 알리고, 지속 장애는 마지막 성공한 알림으로부터 24시간 후 다시 알린다. 정상 시 알리지 않는다. 전송 실패는 알림 완료로 기록하지 않아 다음 검사 때 재시도한다. 상태 파일은 마지막 검사·성공·알림 시각과 상태만 저장하며 비밀은 포함하지 않는다. Mac 잠자기·종료 중에는 검사하지 않는다.

SSOT: `modules/{darwin,nixos}/programs/opnix-health.nix`, `modules/shared/lib/opnix-health-check.nix`, `modules/shared/scripts/opnix-health-check.py`, `constants.onePassword`.

## Mac 무인 gh 인증 (방식 B: SA token → github-pat per-user temp 캐시)

SSOT: `modules/shared/programs/shell/darwin.nix` (`gh-pat-mac`, `gh-auth`, `mkOrder 1600` c/codex 런처).

## op CLI / op read — vault·item 라우팅

- Mac: `onePassword.account` = 개인 sign-in 도메인이 biometric unlock 경로 전용 account로 고정 (멀티 계정 환경).
- MiniPC: op CLI를 직접 쓰지 않고 opnix(Go SDK)가 `op://Automation/github-pat`을 `/run/opnix/<user>/github-pat`으로 materialize한다(`OP_SERVICE_ACCOUNT_TOKEN`이 account 결정). 아래 라우팅은 Mac/수동 op CLI 경로 기준.
- 라우팅: 자동화/시스템 토큰 = `Automation` vault(`github-pat` 등), 디바이스 SSH 키 = `SSH` vault(`mac-ssh`/`emergency-ssh`; `mobile-ssh`는 Termius keychain이라 제외), 개인 항목 = `Personal` vault. SA(Automation read-only)는 SSH vault `op read` 차단.

### op_get 해석 순서 (SA-first, 무인 폴백)

`op_get <name> <field> [<vault>]`(zsh initContent, `modules/shared/programs/shell/default.nix`)는 3단계로 해석한다:

1. `OP_SERVICE_ACCOUNT_TOKEN` env가 이미 있으면 그대로 `op read` (SA env가 account를 결정 — `--account` 미전달).
2. Mac SA token(`~/.config/op/sa-token-mac`, 방식 B #873 재사용)이 읽히면 SA로 `op read` — biometric 0회, 데스크탑 앱·잠금·원격 여부 무관(SaaS 직행). SA 도달 범위(Automation read-only) 밖 vault(Personal/SSH)는 권한 오류로 즉시 실패하고 3단계로 넘어간다. LLM이 프롬프트 없이 읽어야 할 시크릿은 Automation vault에 두면 이 경로를 탄다.
3. biometric(데스크탑 앱 연동) — 기본 차단(positive-gate). SA 경로 실패 시 시도 없이 fail-fast한다 — `op read`의 승인 팝업은 Mac 로컬 화면에만 떠서 무인·원격 컨텍스트에서 진입하면 무한 hang하기 때문(#1041). TTY denylist로는 표식 없는 PTY 자동화를 못 잡으므로(gh-auth가 같은 이유로 biometric fallback을 제거한 #876 F3 선례), 사람이 Mac 화면 앞에 있을 때만 켜는 `OP_GET_BIOMETRIC=1 op_get ...` opt-in에서만 biometric을 허용한다.

SA 경로(1·2단계)는 서브셸에서 `OP_CONNECT_HOST`/`OP_CONNECT_TOKEN`을 제거하고 SA token은 `env`로 감싼 단일 command subtree에만 주입한다 — Connect env가 SA token보다 우선하는 op 공식 우선순위 때문이며, 이 repo는 Connect 서버 미도입(NG-1)이라 잔존 Connect env는 항상 오염이다. 같은 계약을 `gh-pat-mac`(darwin.nix)도 공유한다. 경로 단일 소스는 `constants.onePassword.saTokenMacRelPath`.

회귀 핀: `tests/eval-tests.nix` Test D18 (SA 경로 상수 배선 + `OP_GET_BIOMETRIC` opt-in 마커).

SSOT: `libraries/constants.nix`(onePassword), `modules/shared/programs/shell/default.nix`(op_get), `modules/shared/programs/shell/darwin.nix`(gh 무인).

## SSH device key 운영

- 운영 모델: `mobile-ssh` 공유 키 rotate + Termius 디바이스 해제.

SSOT: `libraries/constants.nix`(sshDeviceKeys), `modules/darwin/programs/ssh/default.nix`, `secrets/secrets.nix`.

## 트러블슈팅 — 1Password 함정 (#1041)

agenix 계열 트러블슈팅은 [troubleshooting.md](troubleshooting.md) 참조.

### SA 비밀 조회 실패 알림

증상: 재시도 후에도 필요한 비밀 조회가 실패하거나 제한 시간을 초과한다.

원인: 네트워크, SA 파일 누락, 자격 취소, vault 권한, 참조 항목 변경 등을 구분해 조사해야 한다. CLI/SDK의 일반 실패 코드는 인증 오류와 네트워크 오류를 구분하지 못하므로 알림만으로 만료를 단정하지 않는다.

해결: 상태 파일의 마지막 성공과 알림 사유를 확인하고 대상 호스트에서 배포 SA를 명시해 조사한다. Mac은 `op whoami`와 `op read`, MiniPC는 `opnix env`를 사용하며 비밀 값은 출력하지 않는다. 실제 만료 설정은 개인 계정의 웹 Developer → 서비스 계정 표에서 확인한다. 교체가 필요하다고 확인되기 전에는 토큰을 재발급하지 않는다.

### 1Password 데스크탑 (재)기동 후 SSH 키 승인 팝업 반복 (Mac 전용)

증상: 1Password 데스크탑 앱이 재기동될 때마다 (그리고 기본 설정 "Until 1Password locks"에서는 잠금해제 후에도) SSH 실행 시 키 사용 승인 팝업이 다시 뜬다. 원격/무인 세션에서는 이 팝업이 Mac 로컬 화면에만 떠서 보이지 않는 무한 대기가 된다 (#1094 실측: `BatchMode`/`ConnectTimeout`은 agent 서명 승인 대기에 상한을 주지 못해 40초+ hang).

원인: `agent.toml`(SSH vault 노출, `modules/darwin/programs/ssh/default.nix`가 박제)로 agent에 노출된 키는 1Password의 클라이언트 앱별(per-app) 승인 모델을 따르는데, 승인 기억이 agent session(앱 실행 단위)에 묶여 앱 quit·재부팅 시 리셋된다. 시간 기반 승인(4·12·24h)은 잠금 자체는 견디지만 앱 재기동에는 무효이고, "Approve for all applications"는 지속시간이 아니라 그 session에서 키를 쓸 수 있는 애플리케이션 범위를 넓히는 옵션이다. `onepassword-autostart` launchd가 로그인마다 앱을 재기동하므로, 재로그인 후 첫 서명 요청부터 승인 팝업이 반복 출현한다 (#1094에서 승인 기억 연장안(A/B)을 기각한 사유 — 외출 후 재로그인·재부팅이 기본 상태라 앱 재기동으로 무효).

해결: 로컬 대화형에서는 이 팝업이 정상 보안 경계다 — 끄지 않는다. Claude Remote Control과 Codex Desktop의 non-TTY child는 launcher marker + private PATH를 통해 `minipc-headless` key(`IdentityAgent none`)와 auth-phase deadline을 사용한다 (#1094 C·D, `modules/darwin/programs/ssh/headless-dispatcher.nix`). interactive Ghostty의 `ssh()`는 기존 1Password 경로를 유지한다. agent.toml 노출 vault는 SSH vault 한정으로 좁게 유지한다 — 노출을 넓히면 승인 대상 키만 늘어난다.
