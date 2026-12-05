# Statusline 환경 변수 가이드

statusline.sh 의 동작을 외부에서 조정할 수 있는 환경 변수 모음.

## `CLAUDE_STATUSLINE_COLUMNS` — 터미널 폭 명시 override

Claude Code v2.1.139 부터 hook/statusline 자식 프로세스에서 controlling tty 가
제거되어 statusline.sh 가 터미널 폭을 자동 감지하지 못한다 (`stty size </dev/tty`
실패). 그 결과 rate_limits 의 progressive disclosure 가 가장 좁은 단계로 고정된다.

```bash
# 사용자 shell rc 또는 home-manager sessionVariables 에 추가
export CLAUDE_STATUSLINE_COLUMNS=200
```

### 권장 설정

| 환경 | 권장값 |
|------|--------|
| Ghostty / iTerm2 fullscreen (~200 cols) | 200 |
| 일반 desktop terminal (~120-150 cols) | 그 값 그대로 |
| split pane (~80 cols, 비-SSH) | 80 (또는 unset → default 140 — wrap 위험 감수) |
| 좁은 ssh 세션 (~80 cols 이상) | unset → default 140 (SSH 분기에서 rate_limits gauge 가 vertical bracket `▏…▕` 으로 3-cell 압축되어 한 줄 wrap 위험 낮음). 실제 폭이 80 cols 미만이면 명시 override 권장. |
