---
# CIR: managing-status-icons → set-icons 이름 변경 — 스킬 이름이 과도하게 길어 간결화
name: set-icons
disable-model-invocation: true
description: |
  Set session status bar icons (Jira, Slack, Figma, Memo).
  Trigger: '상태바 아이콘', 'jira 링크', 'slack 링크', 'figma 링크', '아이콘 설정', '링크 변경'.
---

# 상태바 아이콘 관리

세션별 상태바 아이콘 (Jira, Slack, Figma, Memo)의 설정, 수정, 제거를 다룬다.
SessionStart hook이 상태 파일을 초기화하고, 이 스킬로 링크를 관리한다.
Memory 아이콘(🧠)은 statusline에서 자동 감지하므로 이 스킬과 무관하게 동작한다.

## 빠른 참조

### 상태 파일 경로 확인

SessionStart hook의 `additionalContext`에 상태 파일 경로가 표시된다.
대화 컨텍스트에서 `상태 파일:` 뒤의 경로를 `STATE_FILE`로 사용한다.

```bash
# additionalContext에서 "상태 파일: /path/to/file.json"을 확인 후:
STATE_FILE="$HOME/.claude/status-icons/<session-id>.json"
```

## 핵심 절차

### 대화형 설정

사용자가 제공한 URL과 요청한 아이콘을 사용한다. 설정 대상이나 필요한 URL이 빠졌을 때만 질문 도구로 해당 정보를 묻는다. 이미 제공된 링크나 요청하지 않은 서비스의 링크를 다시 묻지 않는다.

사용자가 URL을 입력하면 아래 jq 명령어로 상태 파일을 업데이트한다.
Memo 아이콘도 스킬 호출 시 자동 등록한다 (메모 설정 섹션 참조).

> ⚠️ `jq -n` 사용 금지 — 기존 키가 덮어씌워진다.
> 반드시 기존 파일을 입력으로 사용: `tmp=$(mktemp "$(dirname "$STATE_FILE")/.${STATE_FILE##*/}.XXXXXX") && jq '...' "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"`

### Jira 설정

URL에서 이슈번호를 자동 추출한다:

```bash
# URL에서 이슈번호 추출: /browse/PROJ-123 → PROJ-123
JIRA_URL="https://example.atlassian.net/browse/PROJ-123"
JIRA_LABEL=$(echo "$JIRA_URL" | grep -oE '[A-Z]+-[0-9]+' | tail -1)

tmp=$(mktemp "$(dirname "$STATE_FILE")/.${STATE_FILE##*/}.XXXXXX") && jq --arg url "$JIRA_URL" --arg label "$JIRA_LABEL" \
  '.jira = {"url":$url,"label":$label}' \
  "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
```

### Slack 설정

```bash
tmp=$(mktemp "$(dirname "$STATE_FILE")/.${STATE_FILE##*/}.XXXXXX") && jq --arg url "https://app.slack.com/client/T.../C..." \
  '.slack = {"url":$url,"label":"Slack"}' \
  "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
```

### Figma 설정

```bash
tmp=$(mktemp "$(dirname "$STATE_FILE")/.${STATE_FILE##*/}.XXXXXX") && jq --arg url "https://www.figma.com/design/..." \
  '.figma = {"url":$url,"label":"Figma"}' \
  "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
```

### 아이콘 제거

```bash
# 특정 아이콘 제거 (예: figma)
tmp=$(mktemp "$(dirname "$STATE_FILE")/.${STATE_FILE##*/}.XXXXXX") && jq 'del(.figma)' "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
```

### 메모 설정

메모 파일은 SessionStart hook이 자동 생성하지만, 아이콘은 스킬 호출 시 등록한다:

```bash
# MEMO_FILE은 additionalContext의 "메모:" 뒤 경로
tmp=$(mktemp "$(dirname "$STATE_FILE")/.${STATE_FILE##*/}.XXXXXX") && jq --arg path "$MEMO_FILE" \
  '.memo = {"path":$path,"label":"Memo"}' \
  "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
```

- 경로: `~/.claude/memos/<session-id>.md`
- 상태바에서 📓 Memo Cmd+Click으로 `file://` URL을 통해 열 수 있다

## 동작 원리

세션 시작·`/clear` 복원·cwd 마커 동작은 `~/.claude/hooks/session-init-icons.sh`와 `~/.claude/hooks/record-last-session.sh`의 머리 주석, 디버그 로그(`CLAUDE_HOOK_DEBUG=1`)는 `~/.claude/lib/session-state.sh`를 참조한다.

## 자주 발생하는 문제

1. 아이콘 미표시: 상태 파일이 없거나 JSON 파싱 오류 → `cat "$STATE_FILE" | jq .`로 검증
2. 상태 파일 경로 불명: SessionStart hook의 `additionalContext`에서 `상태 파일:` 뒤의 경로 확인
3. memo 키 소실: `jq -n`으로 새 JSON 생성 시 기존 키가 사라짐 → 반드시 기존 파일을 입력으로 사용
4. 아이콘 순서/라인 변경 불가: 순서와 라인 배치는 `statusline.sh`에 하드코딩 (라인 구성은 파일 머리 주석 참조)
5. OSC 8 hyperlink 클릭 UX (macOS Ghostty + Claude Code fullscreen):
   - 일반 Cmd+클릭 — Plan/Memo/Memory 같은 `file://` link는 Ghostty plain-text URL fallback detector로 동작 (Jira/Slack/Figma 같은 `https://`도 동작)
   - Cmd+Shift+클릭 — Claude Code TUI(`CLAUDE_CODE_NO_FLICKER` fullscreen 모드)가 mouse capture로 일반 Cmd+클릭을 가로채는 영역에서 escape hatch. cwd (`vscode://file/<path>/`) 처럼 fallback detector가 인식 못 하는 scheme은 Cmd+Shift+클릭으로만 동작
   - 관련 upstream issue: anthropics/claude-code#26356, #37216, #45173 (mouse capture 회귀 미해결)

## 주의사항

- `statusline.sh`나 hook 스크립트 수정은 관련 소스 코드를 직접 참조한다
