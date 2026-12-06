# 트러블슈팅

Git 관련 문제와 해결 방법을 정리합니다.

## 목차

- [비대화형 SSH에서 side-by-side가 비활성화되지 않음](#비대화형-ssh에서-side-by-side가-비활성화되지-않음)
- [iOS SSH 앱에서 delta 마우스 스크롤이 안 됨](#ios-ssh-앱에서-delta-마우스-스크롤이-안-됨)
- [lazygit config.yml permission denied](#lazygit-configyml-permission-denied)
- [delta가 적용되지 않음](#delta가-적용되지-않음)
- [~/.gitconfig과 Home Manager 설정이 충돌함](#gitconfig과-home-manager-설정이-충돌함)
- [git commit 시 Author identity unknown](#git-commit-시-author-identity-unknown)

---

## 비대화형 SSH에서 side-by-side가 비활성화되지 않음

증상: iPhone SSH 등 좁은 터미널에서 `git show`/`git diff` 실행 시 side-by-side가 활성화됨

원인: 동적 side-by-side 제어(`_update_delta_features`)가 `.zshrc`의 `precmd` 훅으로 구현되어 있어, 비대화형 셸(`.zshrc` 미소싱)에서는 `DELTA_FEATURES`가 설정되지 않음. delta가 gitconfig의 `features = interactive` → `side-by-side = true`를 그대로 사용.

진단:

```bash
echo $-                          # 'i' 없으면 비대화형
echo $COLUMNS                    # 0이면 터미널 너비 미감지
echo ${DELTA_FEATURES+SET}       # 출력 없으면 DELTA_FEATURES 미설정
```

해결: `.zshenv`에서 `DELTA_FEATURES=""` 기본값 설정

---

## iOS SSH 앱에서 delta 마우스 스크롤이 안 됨

증상: delta pager에 `--mouse` 플래그를 설정했는데, Termius 등 iOS SSH 앱에서 터치 스크롤로 diff를 탐색할 수 없음. 화면 하단에 `:` 프롬프트가 표시되고 `q`로만 종료 가능.

원인: `less --mouse`는 터미널이 마우스 이벤트 이스케이프 시퀀스를 전달해야 동작합니다. iOS SSH 앱의 터치 스크롤은 앱 레벨에서 처리되어(터미널 스크롤백 버퍼 이동) less에 마우스 이벤트로 전달되지 않습니다.

```
[터치 스크롤] → iOS 앱이 가로챔 (스크롤백 버퍼) → less에 미전달
[마우스 휠]   → 터미널이 이스케이프 시퀀스 전송 → less가 수신 → 스크롤
```

대안: 모바일에서는 키보드 단축키로 탐색

| 키 | 동작 |
|----|------|
| `j` / `k` | 한 줄 아래 / 위 |
| `Space` / `b` | 한 페이지 아래 / 위 |
| `d` / `u` | 반 페이지 아래 / 위 |
| `G` | 맨 끝 (`-e` 플래그: 한 번 더 누르면 자동 종료) |
| `q` | 즉시 종료 |

> 참고: `--mouse`는 데스크톱 터미널(MacBook Ghostty, iTerm2 등)의 마우스 휠에서는 정상 동작합니다. 모바일 전용 제약사항입니다.

---

## lazygit config.yml permission denied

증상: lazygit 실행 시 `permission denied` 에러

```text
While attempting to write back migrated user config to
.../lazygit/config.yml, an error occurred:
open .../lazygit/config.yml: permission denied
```

원인: Home Manager가 config.yml을 Nix store 심링크로 관리하므로 읽기 전용. lazygit이 구 스키마를 현행 스키마로 자동 마이그레이션한 결과를 되쓰려 할 때 쓰기 실패.

해결: 처음부터 현행 형식(`git.diffRenderers` 배열)을 사용

```nix
# 구 형식 (마이그레이션 시도 발생)
git.paging = { colorArg = "always"; pager = "delta ..."; };
git.pagers = [{ colorArg = "always"; pager = "delta ..."; }];

# 현행 형식 (lazygit 0.64.0에서 개명, 마이그레이션 불필요)
git.diffRenderers = [{ colorArg = "always"; command = "delta ..."; }];
```

재검증: lazygit 업그레이드 후 `lg`를 실행해 마이그레이션 경고가 없으면 이 형식이 여전히 현행이다. 경고가 뜨면 출력의 `Renamed <구 키> to <새 키>` 줄이 새 스키마를 알려주므로, 그 키로 `lazygit/default.nix`를 갱신한다.

---

## delta가 적용되지 않음

증상: `programs.delta.enable = true`를 설정했는데 `git diff`에서 delta가 사용되지 않음

원인: `enableGitIntegration`이 명시적으로 설정되지 않음. Home Manager 최신 버전에서는 자동 활성화가 deprecated됨.

진단:
```bash
# delta 설치 확인
which delta
# 예상: /etc/profiles/per-user/<username>/bin/delta

# git pager 설정 확인
git config --get core.pager
# 비어있으면 문제
```

> 참고: `programs.delta`는 `programs.git`과 별도 모듈입니다. 이전에는 `programs.git.delta`였지만, 현재는 분리되었습니다.

---

## ~/.gitconfig과 Home Manager 설정이 충돌함

증상: NixOS로 Git 설정을 관리하는데, 수동 설정(`~/.gitconfig`)이 계속 적용됨

원인: Git은 여러 설정 파일을 병합하여 사용합니다:

| 우선순위 | 경로 | 설명 |
|---------|------|------|
| 1 | `.git/config` | 프로젝트별 로컬 |
| 2 | `~/.gitconfig` | 수동 관리 (존재하면 읽음) |
| 3 | `~/.config/git/config` | Home Manager 관리 |

Home Manager는 XDG 표준 경로(`~/.config/git/config`)를 사용하므로, `~/.gitconfig`이 있으면 두 설정이 병합됩니다.

해결: `~/.gitconfig` 삭제

```bash
# 백업 후 삭제 (권장)
mv ~/.gitconfig ~/.gitconfig.backup

# 또는 바로 삭제
rm ~/.gitconfig
```

확인:
```bash
# Home Manager가 관리하는 설정만 표시되어야 함
git config --list --show-origin | grep "\.config/git"
```

---

## git commit 시 Author identity unknown

> 발생 시점: NixOS 초기 설치 시

증상: git commit 실행 시 author 정보 없음 에러.

```
$ git commit -m "message"
Author identity unknown

*** Please tell me who you are.

Run
  git config --global user.email "you@example.com"
  git config --global user.name "Your Name"
```

원인: 새로 설치된 환경에서 git user 설정이 없음. Home Manager의 git 모듈이 아직 적용되지 않은 상태.

해결: 수동으로 git config 설정

```bash
git config --global user.email "your-email@example.com"
git config --global user.name "your-username"
```

참고: Home Manager의 `programs.git` 설정이 적용되면 이 설정은 자동으로 관리됩니다. 하지만 첫 rebuild 전에 commit이 필요한 경우 수동 설정이 필요합니다.
