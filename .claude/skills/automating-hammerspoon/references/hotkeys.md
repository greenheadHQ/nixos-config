# Hammerspoon 단축키

Hammerspoon을 사용한 키보드 자동화 및 단축키 설정입니다.

## 목차

- [터미널 Ctrl/Opt 단축키 (한글 입력소스 문제 해결)](#터미널-ctrlopt-단축키-한글-입력소스-문제-해결)
- [Finder → Ghostty 터미널 열기](#finder--ghostty-터미널-열기)
- [Split 키보드(NocFree &) F키](#split-키보드nocfree--f키)

---

`modules/darwin/programs/hammerspoon/files/init.lua`에서 관리됩니다.

## 터미널 Ctrl/Opt 단축키 (한글 입력소스 문제 해결)

Claude Code 2.1.0+에서 한글 입력소스일 때 Ctrl/Opt 단축키가 동작하지 않는 문제를 Hammerspoon에서 시스템 레벨로 해결합니다.

문제 원인:

- Claude Code가 enhanced keyboard 모드(CSI u)를 활성화
- 한글 입력소스에서 Ctrl/Opt+알파벳 키가 다르게 처리됨
- Ghostty keybind 설정도 CSI u 모드에서 우회됨

해결 방식: Hammerspoon이 시스템 레벨에서 키 입력을 가로채서 영어로 전환 후 키 전달

> 참고: 자세한 트러블슈팅은 [`references/troubleshooting.md`의 "한글 입력소스에서 Ctrl/Opt 단축키가 동작하지 않음"](troubleshooting.md#한글-입력소스에서-ctrlopt-단축키가-동작하지-않음) 섹션을 참고하세요.

## Finder → Ghostty 터미널 열기

`nix develop --command bash tests/run-finder-ghostty-tests.sh`는 실제 `init.lua`를 대역 API로 검증한다.
이 검사는 실제 앱·클립보드·권한을 조작하지 않는다. 적용 후 새 창의 한글·특수문자 경로와 대표 비텍스트 클립보드는 macOS에서 별도로 확인한다.

> 참고: 구현 과정에서 발생한 문제와 해결 방법은 [`references/troubleshooting.md`의 "Hammerspoon 관련"](troubleshooting.md#hammerspoon-관련) 섹션을 참고하세요.

## Split 키보드(NocFree &) F키

F11 → 바탕화면 보기 eventtap과 장치 구분·한계: `init.lua`의 `splitKeyboardShowDesktopTap`과 그 위 주석.

### F3 입력 불일치와 해결

이 키보드의 F키 대역은 펌웨어가 macOS 기본 레이아웃대로 할당해 두었지만, 일부 기능은 macOS에 신호가 도달하지 않거나 잘못 구현되어 있습니다. 키보드 설정 도구(`link.nocfree.com`)의 할당과 eventtap 실측을 대조한 결과:

| 물리 키 | 펌웨어 할당 | macOS가 실제로 받는 신호 |
| ------- | ----------- | ------------------------ |
| `F1` / `F2` | 밝기 -/+ | 밝기 다운 / 밝기 업 (정상) |
| `F3` | Mission Control | `Ctrl+Up` — 현재 macOS 단축키 설정과 불일치 |
| `F3` | Basic의 일반 `F3`로 교체 후 | Mission Control 정상 동작 (유선/Bluetooth/2.4GHz) |
| `F4` | Spotlight | `Cmd+S` (한글 입력 상태에서 "ㄴ"이 입력됨) |
| `F5` | 키보드 백라이트 - | 없음 — 신호가 도달하지 않음 |
| `F10` / `F11` / `F12` | 음소거 / Vol- / Vol+ | 음소거 / 볼륨 다운 / 볼륨 업 (정상) |

`Mission Control` 할당은 실제로 `Ctrl+Up`을 보내지만, 이 저장소는 macOS Mission Control 단축키를 `Fn+F3`(`AppleSymbolicHotKeys` 32번 = keycode 99 + fn 마스크 `0x800000`)로 선언합니다. 또한 `Ctrl+Up`은 Neovim 창 높이 조절에 사용하므로, 이를 전역 Mission Control 단축키로 되돌리거나 Hammerspoon에서 가로채면 기존 편집기 조작과 충돌합니다. 키보드 백라이트 F5는 기존 기록에서 신호가 관측되지 않았지만 이번 작업에서는 다시 검증하지 않았으므로 F3와 같은 원인이라고 단정하지 않습니다.

해결: 설정 도구에서 `layer 1`의 물리 F3 한 자리만 선택하고 `Basic`의 일반 `F3`로 바꿉니다. 그러면 현재 macOS Mission Control 단축키와 맞아 정상 동작합니다. 유선에서 변경한 뒤 Bluetooth와 2.4GHz로 전환해도 설정이 유지되는 것을 실측했습니다. 펌웨어 설정만으로 해결되며 Hammerspoon 개입은 필요 없습니다.

설정 도구는 키보드를 wired 모드로 전환한 뒤 `link.nocfree.com`에 접속해 사용합니다 (NocFree Lite의 Vial과 달리 이 모델은 전용 웹 도구를 사용). 같은 계열인 NocFree Lite 문서에는 유선/무선 설정이 분리 저장된다는 서술이 있으나, 이 모델에서는 유선으로 재할당한 뒤 도구를 닫고 Bluetooth로 되돌려도 설정이 유지되는 것을 실측 확인했습니다.

> F11도 같은 방식(일반 `F11` 키로 교체)으로 macOS 기본 "데스크탑 보기" 단축키에 걸릴 가능성이 있습니다. 다만 현재는 펌웨어가 `Vol -`를 보내는 상태를 전제로 `init.lua`의 eventtap이 처리하며, 이쪽이 실측 검증을 마친 경로입니다.
>
> 미디어키 이벤트의 `data1` 디코딩: `NX_KEYTYPE = data1 >> 16` (0=볼륨 업, 1=볼륨 다운, 2=밝기 업, 3=밝기 다운, 7=음소거)
