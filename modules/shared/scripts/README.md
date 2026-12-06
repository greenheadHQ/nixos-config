# Shared Script Layout

운영 엔트리포인트는 top-level 파일명과 CLI surface를 유지하고, 실제 구현은 책임별 helper로 분리한다.

## Contract Source

- 테스트의 `register_*` 함수는 Nix wiring assertion과 fixture install을 함께 수행한다. 이는 fixture 생성 편의를 위한 것이지, authoritative source가 아니다. Nix 선언(`default.nix`, `darwin.nix`, `nixos.nix`)이 배포 계약의 authoritative source다.

## Helper 배포 누락 복구

`rebuild helper directory not found` 오류가 출력한 expected location과 required helpers를 현재 Home Manager generation의
배포 매핑과 대조한다. loader와 같은 generation의 helper set임을 확인할 수 있을 때만
누락·손상된 배포 entry를 해당 generation에서 복원하고, 필수 파일이 모두 읽히는지
확인한 뒤 `nrs`를 다시 실행한다. generation 근거가 없거나 전체 set을 확인할 수 없으면
복구 원본부터 확인한다. 임의의 인접 디렉터리나 다른 버전의 helper를 섞지 않는다.

## Worktree 링크 보존

activation이 충돌을 보고하면 해당 링크와 worktree 선언을 확인한 뒤 별도로
옮겨 둔다. worktree 경로 전체를 근거로 한 자동 삭제는 하지 않는다.

Git 등록까지 제거된 외부 worktree를 가리키는 링크도 소유 근거를 확인할 수 없어
`restore`가 보존한다. 그래서 worktree를 지우기 전에 `nrs-relink restore`로 먼저
되돌려야 한다. 이미 끊긴 링크가 남았다면 `nrs-relink status`의 `[DANGLING]` 항목을
확인하고, 그 대상이 더는 필요 없을 때 해당 링크만 지운 뒤 `nrs-relink restore`를
실행한다. 해결 전까지 셸 프롬프트의 자동 복구가 매번 restore를 다시 시도하므로
프롬프트가 느려질 수 있다.

## Rules

- Top-level entrypoints stay thin. New runtime logic belongs in a helper file unless it is dispatch/help text.
- Helpers are grouped by change reason, not by arbitrary line counts.
- If a new helper is added under an existing helper directory, update the entrypoint helper manifest and tests together. `modules/shared/programs/shell/default.nix` only needs changes for new top-level entrypoints or new helper directories. New deployment entries must add a `register_*` call in `install_deployed_layout()` or `install_platform_rebuild_entrypoint()`.
- Public surface smoke를 유지하되, ordered helper manifest/order contract를 검증하는 최소 fixture test도 유지한다.
