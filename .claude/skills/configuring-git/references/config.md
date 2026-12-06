# Git 설정

Git 관련 설정 및 도구 구성입니다.

## 목차

- [delta pager 설정](#delta-pager-설정)
- [lazygit delta 통합](#lazygit-delta-통합)
- [Interactive Rebase 역순 표시](#interactive-rebase-역순-표시)

---

## delta pager 설정

> 모바일 제약: `--mouse`는 데스크톱 마우스 휠 전용. iOS SSH 앱(Termius 등)의 터치 스크롤은 앱 레벨에서 처리되어 less에 전달되지 않음. 모바일에서는 `j`/`k`(한 줄), `Space`/`b`(한 페이지), `G`(맨 끝)로 이동.

## lazygit delta 통합

lazygit 제한사항:

| 제한 | 설명 |
|------|------|
| staging 뷰 pager 미적용 | line-by-line staging에서 delta 미사용 (lazygit issue #2117) |
| `--navigate` 미지원 | lazygit 키바인딩과 충돌 |
| 터미널 리사이즈 | diff pager가 리사이즈에 재실행되지 않음 (issue #4415) |

## Interactive Rebase 역순 표시

주의사항:

- 화면 위쪽 최신 커밋에 지정한 squash/fixup은 화면 아래쪽의 이전 실행 커밋에 합쳐집니다.
- `git rebase --edit-todo`에서도 역순 표시가 적용됩니다

예를 들어 화면에 최신 변경을 다음처럼 표시하면:

```text
fixup NEWER 최신 변경
pick  OLDER 오래된 변경
```

에디터 종료 후 실행 순서는 아래처럼 복원됩니다.

```text
pick  OLDER 오래된 변경
fixup NEWER 최신 변경
```

따라서 NEWER의 변경이 OLDER에 합쳐집니다. squash도 결합 방향은 같으며 커밋 메시지를
처리하는 방식만 다릅니다. NEWER와 OLDER는 설명용 표기입니다.
