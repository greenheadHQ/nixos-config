# macOS 시스템 설정

macOS 관련 시스템 설정 및 Homebrew 관리입니다.

## 목차

- [원격 접속 (SSH)](#원격-접속-ssh)
  - [SSH 세션 로케일 설정](#ssh-세션-로케일-설정)
- [보안](#보안)
- [Finder](#finder)
- [키보드 단축키 (Symbolic Hotkeys)](#키보드-단축키-symbolic-hotkeys)
- [키 바인딩 (백틱/원화)](#키-바인딩-백틱원화)
- [폰트 관리](#폰트-관리)
- [GUI 앱 (Homebrew Casks)](#gui-앱-homebrew-casks)
- [폴더 액션 (launchd)](#폴더-액션-launchd)

---

`modules/darwin/configuration.nix`에서 관리됩니다.

## 원격 접속 (SSH)

`modules/darwin/programs/sshd/`에서 관리됩니다.

Termius 등 외부 기기에서 맥북에 SSH로 원격 접속할 수 있도록 설정합니다.

구성 요소:

| 모듈 | 파일 | 설명 |
|------|------|------|
| SSH 서버 보안 | `programs/sshd/default.nix` | 공개키 인증만 허용, 비밀번호 비활성화 |
| authorized_keys | `configuration.nix` | SSH 접속 허용 키 등록 |

SSH 서버 보안 설정:

```nix
environment.etc."ssh/sshd_config.d/200-security.conf".text = ''
  PubkeyAuthentication yes
  PasswordAuthentication no
  KbdInteractiveAuthentication no
  PermitRootLogin no
  PermitEmptyPasswords no
  X11Forwarding no
  ClientAliveInterval 60
  ClientAliveCountMax 3
'';
```

사전 준비 (1회):

macOS 원격 로그인은 nix-darwin으로 활성화할 수 없으므로 수동 설정이 필요합니다:

```bash
# 방법 1: 명령어
sudo launchctl load -w /System/Library/LaunchDaemons/ssh.plist

# 방법 2: 시스템 설정
# 시스템 설정 → 일반 → 공유 → 원격 로그인 → 켜기
```

Termius 연결 정보:

| 항목 | 값 |
|------|-----|
| Host | Tailscale IP (예: `100.65.50.98`) |
| Port | `22` |
| Username | `greenhead` |
| Auth | SSH Key (`mobile-ssh`, Ed25519) |

### SSH 세션 로케일 설정

`modules/shared/programs/shell/darwin.nix`에서 관리됩니다.

검증:

```bash
# SSH 접속 후
locale          # LANG=en_US.UTF-8 확인
locale charmap  # UTF-8 확인
```

## 보안

- 선언과 실제 적용 상태는 별개입니다. 의심스러우면 대상 명령의 `sudo -n -ll <명령>`
  출력에서 `Options: !authenticate`를 확인합니다. 조회 성공 코드만으로 인증 면제를
  판단하거나 무관한 `sudo -n true`의 결과를 다른 명령에 적용하지 않습니다.

## Finder

- 네트워크 볼륨 `.DS_Store` 생성 방지: `DSDontWriteNetworkStores = true`
  - NAS/SMB/WebDAV 등 네트워크 볼륨에만 적용 (로컬 디스크 무관)
  - 네트워크 폴더별 Finder 보기 설정(아이콘 크기, 정렬)이 저장되지 않는 트레이드오프 있음

## 키보드 단축키 (Symbolic Hotkeys)

`modules/darwin/configuration.nix`의 `system.activationScripts.postActivation`에서 `defaults write -dict-add`로 관리됩니다.

적용 흐름 (`nrs` 실행 시):
1. nix-darwin defaults write (시스템 설정) → 2. HM activation (Shottr 앱 설정) → 3. postActivation (symbolic hotkeys + cfprefsd kill + activateSettings + Shottr 재시작)

> HM activation의 `activateSettings -u`는 `launchctl asuser + sudo` 컨텍스트에서
> WindowServer와 통신하지 못합니다. 따라서 root 컨텍스트인 postActivation에서 실행합니다.

Modifier 비트마스크 참조:

| Modifier | 값                 |
| -------- | ------------------ |
| Shift    | 131072 (0x20000)   |
| Control  | 262144 (0x40000)   |
| Option   | 524288 (0x80000)   |
| Command  | 1048576 (0x100000) |
| Fn       | 8388608 (0x800000) |

설정 확인:

```bash
defaults read com.apple.symbolichotkeys AppleSymbolicHotKeys | grep -A 5 '"61"'
```

## 키 바인딩 (백틱/원화)

`modules/darwin/programs/keybindings/`에서 관리됩니다.

한국어 키보드에서 백틱(`) 키 입력 시 원화(₩)가 입력되는 문제를 해결합니다. macOS Cocoa Text System의 `DefaultKeyBinding.dict`를 사용합니다.

| 입력         | 출력    | 설명                       |
| ------------ | ------- | -------------------------- |
| `₩` 키       | `` ` `` | 백틱 입력 (기본 동작 변경) |
| `Option + 4` | `₩`     | 원화 기호 입력 (필요시)    |

설정 파일 위치: `~/Library/KeyBindings/DefaultKeyBinding.dict`

참고:

- 적용 후 앱 재시작 필요 (일부 앱은 로그아웃/재로그인 필요)
- 참고 자료: [ttscoff/KeyBindings](https://github.com/ttscoff/KeyBindings)

## 폰트 관리

`modules/darwin/configuration.nix`에서 관리됩니다.

확인 방법:

```bash
# 설치된 폰트 확인
ls "/Library/Fonts/Nix Fonts/"

# 폰트 목록에서 확인 (fc-list에 안 보이면 fc-cache -fv 먼저 실행)
fc-list | grep -i "JetBrains"
fc-list | grep -i "D2Coding"
```

## GUI 앱 (Homebrew Casks)

`modules/darwin/programs/homebrew.nix`에서 선언적으로 관리됩니다.

### 서드파티 Tap Formula 주의사항

서드파티 tap의 formula는 전체 경로로 지정해야 자동 설치됩니다:

```nix
taps = [ "laishulu/homebrew" ];
brews = [ "laishulu/homebrew/macism" ];  # ✅ 전체 경로
# brews = [ "macism" ];  # ❌ homebrew/core에서 찾으려고 함 → 설치 안 됨
```

### 직접 설치 앱의 adopt 전환

`nrs`가 실행하는 `brew bundle`은 cask 설치 명령에 `--force`를 전달하지 않을 때 `--adopt`를 자동으로 추가하므로(`Homebrew bundle/cask.rb`), 직접 설치된 앱도 대개 자동으로 adopt됩니다. `nrs --force`는 wrapper 내부의 우회·확인 생략 옵션이며 `brew bundle`이나 cask 설치 명령의 `--force`로 전달되지 않습니다. 아래는 자동 adopt가 실패하는 경우(번들 버전 충돌 등)나 동작을 이해할 때 참고용입니다.

`--adopt`가 하는 일:

Homebrew Cask는 `/Applications`에 동일 앱이 이미 존재하면 `--adopt` 없는 `brew install`을 거부합니다:

```text
Error: It seems there is already an App at '/Applications/Raycast.app'
```

`--adopt` 없이는 두 가지 선택지뿐입니다:
1. 기존 앱 삭제 후 `brew install` → 앱 설정, 로그인 상태 유실 위험
2. homebrew.nix에서 해당 cask 제거 → 선언적 관리 포기

`--adopt`는 세 번째 선택지를 제공합니다:

```text
일반 brew install --cask raycast:
  1. Raycast 다운로드
  2. /Applications/Raycast.app 이미 있음 → 에러, 중단

brew install --cask --adopt raycast:
  1. Raycast 다운로드
  2. /Applications/Raycast.app 이미 있음 → 기존 앱을 그대로 채택, 백업 안 함
     (Raycast는 auto_updates cask라 버전 비교 생략; auto_updates 아닌 cask만 source와 번들 버전 비교)
  3. Homebrew 메타데이터에 "raycast는 내가 관리 중"으로 등록
  4. 이후 brew upgrade raycast로 업데이트 가능
```

기존 앱을 삭제하지 않으므로 설정/로그인 상태가 보존됩니다. adopt 후 `nrs`를 실행하면 homebrew.nix 선언과 실제 설치 상태가 일치합니다.

실행 방법:

```bash
# 개별 앱 adopt
brew install --cask --adopt raycast

# 여러 앱 일괄 adopt (Nix 패키지로 관리하는 shottr, vscode 제외)
for cask in ghostty raycast rectangle hammerspoon homerow fork monitorcontrol whatcable 1password 1password-cli; do
  brew install --cask --adopt "$cask" || echo "FAILED: $cask"
done

# adopt 결과 확인
brew list --cask
```

adopt 실패 시 오류를 읽고 xattr·앱 소유권 등 파일 권한 문제와 sudo 인증 문제를 구분합니다.
현재 NOPASSWD 규칙이 대상 사용자·명령에 적용됐다면 인증 프롬프트를 실패 원인으로
가정하지 않습니다. 규칙 적용이 의심스러우면 위 보안 절의 조회 기준으로 확인합니다.
Mac 터미널에서 직접 재시도하더라도 파일 권한 문제가 해결된다고 보장하지 않습니다.

## 폴더 액션 (launchd)

`modules/darwin/programs/folder-actions/`에서 관리됩니다.

### 사용 방법

1. 감시 폴더에 파일을 드래그 앤 드롭
2. 자동으로 스크립트가 실행됨
3. 로컬 처리 액션(compress-rar, compress-video, rename-asset, convert-video-to-gif)의 결과물은 `~/Downloads/`에 저장됨
   - compress-rar는 `~/Downloads/<이름>/<이름>.rar`를 만든다 (`<이름>`은 확장자를 뺀 파일명).
     그 이름이 이미 있으면 앞선 결과를 건드리지 않고 `<이름>_2/<이름>_2.rar`, `<이름>_3/<이름>_3.rar`처럼
     폴더와 보관본에 같은 번호를 붙인다. 보관본 안의 항목은 원래 파일명(`sample.txt`) 그대로다 (#1403).
   - 번호 붙은 이름과 원래 이름은 같은 이름 공간을 쓴다. 두 번째 `sample.txt`가 `sample_2`를 차지한 뒤
     들어온 `sample_2.txt`는 `sample_2_2`가 되고, 순서가 반대면 두 번째 `sample.txt`가 `sample_3`이 된다.
   - `<이름>_N.rar`도 APFS 파일 이름 한도(UTF-16 단위 255자. 영문·완성형 한글은 1자, 이모지는 2자) 안이어야
     하므로, `<이름>`이 약 247자 이상이면(번호 자릿수에 따라 다르며 `_2`는 250자부터) 번호 붙은 결과를
     만들 수 없어 압축 실패가 된다. 이렇게 긴 파일명은 아래 격리 이름도 한도를 넘어 격리되지 않고,
     watch dir에 남은 채 run이 중단된다.

4. upload-immich는 서버에 업로드하고 저장 결과와 남은 로컬 원본을 알림으로 안내함

### 처리 실패 시 격리 (compress-rar / compress-video / rename-asset / convert-video-to-gif)

처리 중 ffmpeg/rar/mv가 실패한 파일은 watch dir에 남기지 않고
`~/FolderActions/.failed/<액션명>/` 으로 격리된다 (#374).
compress-rar는 결과 폴더 이름 하나만 만들 수 없을 때(이름 길이 초과 등)도 압축하지 않고 격리한다.
`~/Downloads` 자체를 쓸 수 없는 경우는 격리하지 않는다 (아래 환경 오류 절, #1403).

복구 절차:
1. `ls -la ~/FolderActions/.failed/<액션명>/` 으로 격리 파일 확인
2. 원인을 파악한 뒤 (ffmpeg 로그는 `~/Library/Logs/folder-actions/*.error.log` 참조),
   파일명 prefix(`<timestamp>_<pid>_<rand>_`)를 제거하고 watch dir로 다시 옮기면 재처리.

### 실행 도구를 찾지 못하거나 결과 위치에 쓸 수 없을 때

실행 도구(`rar`·`ffmpeg`)는 launchd `PATH`에 `libraries/packages.nix`로 선언한 Nix 패키지
bin만 연결되고 Homebrew 경로는 쓰지 않는다 (#1402). 도구를 찾지 못하면 입력 결함이 아니라
환경 오류로 보고, 파일을 격리·삭제하지 않은 채 watch dir에 남기고 run을 중단한다.
`*.error.log`에 `환경 오류: 필수 실행파일 없음`을 남기고, 격리와 같은 경로로 Pushover 알림을
보낸다. 파일은 `.failed`로 가지 않으므로 위 복구 절차는 해당하지 않는다. `nrs`로 설정을 다시
적용한 뒤 파일을 watch dir 밖으로 뺐다가 다시 넣으면 처리된다 (`WatchPaths`는 폴더가 바뀌어야
작업을 깨운다. 도구가 없는 동안 파일을 빼는 변경에도 작업이 깨어나 같은 알림이 한 번 더 갈 수 있다).

compress-rar는 결과 위치 `~/Downloads`가 디렉터리가 아니거나 끊어진 링크이거나 쓸 수 없을 때,
또는 쓰기 권한은 있어도 새 폴더 생성이 거부될 때(TCC, 용량 부족 등. 짧은 이름의 탐침 폴더를
만들어 보고 판단한다)도 같은 환경 오류로 처리한다 (#1403). `환경 오류: 결과 폴더 위치에 쓸 수 없음`을
남기고 알림을 한 번 보낸 뒤 run을 중단하며, 입력은 watch dir에 그대로 둔다. `~/Downloads`를 고친 뒤
위와 같이 파일을 뺐다가 다시 넣으면 처리된다.

### 로그 확인

```bash
cat ~/Library/Logs/folder-actions/*.log
```

## Nix CLI 패키지 (darwin-only)

`libraries/packages.nix`의 `darwinOnly` 리스트에서 관리됩니다.

Homebrew가 GUI 앱(Cask)을 담당하는 반면, CLI 도구는 원칙적으로 Nix로 선언적 관리합니다.

예외는 Nix 경로가 실제로 동작하지 않는 도구뿐이며, 각 예외는 `homebrew.nix` 주석에 사유와 환원 조건을 함께 남깁니다.

Shared HM 모듈로 관리하는 CLI 도구:

| 패키지 | 모듈 경로 | 비고 |
|--------|-----------|------|
| `broot` | `modules/shared/programs/broot/` | Darwin + NixOS 공통 |

`nrs`로 적용. 새 패키지 추가 시 `nrs --offline`은 사용 불가 (다운로드 필요).
