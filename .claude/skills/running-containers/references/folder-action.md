# Immich FolderAction 자동 업로드 (macOS)

본체: `modules/darwin/programs/folder-actions/files/scripts/upload-immich.sh` (설계·제약은 스크립트 주석), launchd 배선: `modules/darwin/programs/folder-actions/default.nix`.

## 디버깅

```bash
# 로그 확인
tail -f ~/Library/Logs/folder-actions/upload-immich.log

# agent 상태
launchctl list | grep upload-immich

# 수동 실행 테스트
~/.local/bin/upload-immich.sh
```
