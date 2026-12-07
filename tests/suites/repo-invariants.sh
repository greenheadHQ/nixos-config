# tests/suites/repo-invariants.sh — 저장소 배치·호출 규칙의 정적 가드 (sourced; aggregator가 lib/test-common.sh 후 source)
# shellcheck shell=bash
# SC2154: REPO_ROOT 등 공통 변수는 aggregator가 정의.
# shellcheck disable=SC2154

# 추적 파일만 git grep으로 본다. 모든 스캔이 "검출 0"으로 통과하므로, 정규식이나 pathspec이
# 무력화되면 조용히 통과한다 — 맨 아래 fixture 테스트가 정탐과 허용 경로를 함께 박제한다.

# SSH 공개키 정본은 libraries/constants.nix(sshKeys·hostKeys·sshDeviceKeys)다. 다른 코드는 상수를
# 참조해야 하며, 리터럴이 흩어지면 키 교체 때 일부만 바뀐다. 주석 속 리터럴도 같은 하드코딩이라 막는다.
_REPO_INVARIANT_SSH_PUBKEY_RE='(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) AAAA'

# 하드웨어 식별자는 hosts/<hostname>/에만 둔다. 공용 modules/·libraries/에 들어가면 다른 호스트로
# 옮길 때 조용히 틀린 장치를 가리킨다. 대상: 예측 가능 인터페이스명(enp2s0·eno1·wlp1s0 등),
# 디스크 장치 경로(/dev/nvme*·/dev/sd*·/dev/disk/by-*), PCI 주소(0000:02:00.0, PCI:0:2:0).
_REPO_INVARIANT_HARDWARE_ID_RE='(^|[^A-Za-z0-9_])(en|wl)(o[0-9]+|s[0-9]+|p[0-9]+s[0-9]+)|/dev/(nvme[0-9]|sd[a-z])|/dev/disk/by-(uuid|id|partuuid|label|path)/|[0-9a-fA-F]{4}:[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\.[0-7]|PCI:[0-9]+:[0-9]+:[0-9]+'

# service-lib.sh의 fetch_github_release는 결과를 전역변수로 돌려준다. 명령 치환($(...)·백틱)은
# 서브셸이라 그 전역변수가 호출자에게 돌아오지 않는다.
_REPO_INVARIANT_FETCH_RELEASE_SUBSHELL_RE='(\$\([^)]*|`[^`]*)fetch_github_release'

# devShell·CI의 비대화형 bash에는 compgen 같은 completion 내장 명령이 없다. 없는 명령은 127로 끝나
# `if compgen ...`는 늘 거짓이 되고 `done < <(compgen ...)`는 빈 입력이 되어, 검사·정리가 조용히 사라진다.
_REPO_INVARIANT_COMPGEN_RE='(^|[^A-Za-z0-9_.-])compgen([[:space:]]|$)'

_repo_invariant_git_grep() {
  # $1 = git repo 경로, 나머지 = 정규식과 pathspec. 매치 줄(path:line:text)을 출력한다.
  # git grep rc: 0=매치, 1=무매치, >1=스캔 실패. >1을 "검출 0"으로 삼키면 가드가 공허하게
  # 통과하므로 실패로 올린다. stderr는 원인 확인을 위해 그대로 둔다.
  local repo="$1" out rc=0
  shift
  out="$(git -C "$repo" grep -nIE "$@")" || rc=$?
  [ "$rc" -le 1 ] || fail "저장소 불변식 스캔이 실패했다 (git grep rc=$rc, repo=$repo)"
  printf '%s' "$out"
}

_repo_invariant_drop_comment_lines() {
  # 줄 전체가 주석인 매치(#, //, Lua "-- ", 블록 주석 연속 줄)를 뺀다. 줄 끝 주석은 문자열 안의
  # '#'과 구분할 수 없어 코드로 취급한다 — 그 자리의 언급은 hosts/로 옮기라는 신호로 본다.
  awk '!/^[^:]*:[0-9]+:[[:space:]]*(#|\/\/|--([[:space:]]|$)|\/\*|\*([[:space:]]|$))/'
}

_scan_repo_invariant_ssh_pubkeys() {
  _repo_invariant_git_grep "$1" "$_REPO_INVARIANT_SSH_PUBKEY_RE" -- \
    modules hosts secrets libraries ':(glob)*.nix' ':(exclude)libraries/constants.nix'
}

# 아래 두 스캔은 git grep 결과를 한 번 더 거른다. 호출자의 명령 치환 안에서는 errexit가 꺼져
# 있으므로, 안쪽 스캔 실패를 `|| return 1`로 명시 전파하지 않으면 실패가 "검출 0"이 된다.
_scan_repo_invariant_hardware_ids() {
  local hits
  hits="$(_repo_invariant_git_grep "$1" "$_REPO_INVARIANT_HARDWARE_ID_RE" -- \
    modules libraries ':(exclude,glob)**/*.md')" || return 1
  printf '%s\n' "$hits" | _repo_invariant_drop_comment_lines
}

_scan_repo_invariant_fetch_release_subshells() {
  local hits
  # 스킬 문서(.md)는 금지 예시를 인용하므로 범위 밖이다. tests/는 이 가드의 정규식 자체를 담는다.
  hits="$(_repo_invariant_git_grep "$1" "$_REPO_INVARIANT_FETCH_RELEASE_SUBSHELL_RE" -- \
    modules hosts libraries scripts ':(glob)*.nix' ':(exclude,glob)**/*.md')" || return 1
  printf '%s\n' "$hits" | awk '!/^[^:]*:[0-9]+:[[:space:]]*#/'
}

_scan_repo_invariant_compgen() {
  local hits
  # 문서(.md)는 설명으로 인용할 수 있고, 이 파일은 가드의 정규식과 fixture를 담는다.
  hits="$(_repo_invariant_git_grep "$1" "$_REPO_INVARIANT_COMPGEN_RE" -- \
    ':(exclude,glob)**/*.md' ':(exclude)tests/suites/repo-invariants.sh')" || return 1
  printf '%s\n' "$hits" | _repo_invariant_drop_comment_lines
}

test_repo_invariant_ssh_public_keys_only_in_constants() {
  local hits
  hits="$(_scan_repo_invariant_ssh_pubkeys "$REPO_ROOT")"
  [[ -z "$hits" ]] || fail "SSH 공개키 리터럴은 libraries/constants.nix에만 둔다 — 상수를 참조할 것:
$hits"
}

test_repo_invariant_hardware_identifiers_only_in_hosts() {
  local hits
  hits="$(_scan_repo_invariant_hardware_ids "$REPO_ROOT")"
  [[ -z "$hits" ]] || fail "인터페이스명·디스크 장치·PCI 주소는 hosts/<hostname>/에만 둔다:
$hits"
}

test_repo_invariant_fetch_github_release_not_in_command_substitution() {
  local hits
  hits="$(_scan_repo_invariant_fetch_release_subshells "$REPO_ROOT")"
  [[ -z "$hits" ]] || fail "fetch_github_release를 명령 치환 안에서 부르면 결과 전역변수가 사라진다 — 직접 호출할 것:
$hits"
}

test_repo_invariant_no_compgen_in_scripts() {
  local hits
  hits="$(_scan_repo_invariant_compgen "$REPO_ROOT")"
  [[ -z "$hits" ]] || fail "compgen은 devShell·CI의 비대화형 bash에 없어 조용히 실패한다 — 변수 이름은 \${!PREFIX@}, 파일 존재는 glob 루프로 확인할 것:
$hits"
}

test_repo_invariant_scans_detect_regressions() {
  # 가드 자기검증: 각 스캔이 금지 경로의 위반을 잡고, 허용 경로·주석·직접 호출은 통과시키는지
  # fixture repo로 함께 박제한다.
  local sandbox repo hits
  sandbox="$(new_sandbox)"
  repo="$sandbox/repo"
  create_git_fixture_repo "$repo"
  mkdir -p "$repo/modules/svc" "$repo/hosts/box" "$repo/libraries" "$repo/secrets"

  printf 'macbook = "ssh-ed25519 AAAAsyntheticConstant user";\n' > "$repo/libraries/constants.nix"
  printf 'keys = [ "ssh-ed25519 AAAAsyntheticModule user" ];\n' > "$repo/modules/svc/key-literal.nix"
  printf 'keys = [ "ssh-ed25519 AAAAsyntheticHost user" ];\n' > "$repo/hosts/box/key-literal.nix"
  printf 'u = [ "ecdsa-sha2-nistp256 AAAAsyntheticSecret" ];\n' > "$repo/secrets/secrets.nix"

  printf 'networking.interfaces.enp2s0.wakeOnLan.enable = true;\n' > "$repo/modules/svc/iface.nix"
  printf 'device = "/dev/nvme0n1";\n' > "$repo/modules/svc/disk-path.nix"
  printf 'busId = "0000:02:00.0";\n' > "$repo/libraries/pci-addr.nix"
  printf '  # NIC enp2s0, /dev/disk/by-uuid/x 는 hosts에 둔다\n' > "$repo/modules/svc/hw-comment.nix"
  printf 'networking.interfaces.enp2s0.wakeOnLan.enable = true;\n' > "$repo/hosts/box/iface-host.nix"

  # shellcheck disable=SC2016 # 셸 확장이 아니라 fixture 파일의 리터럴 본문이다.
  printf 'tag=$(fetch_github_release "$REPO")\n' > "$repo/modules/svc/subshell-call.sh"
  # shellcheck disable=SC2016
  printf 'fetch_github_release "$REPO"\n' > "$repo/modules/svc/direct-call.sh"
  # shellcheck disable=SC2016
  printf '# $(fetch_github_release) 금지\n' > "$repo/modules/svc/comment-call.sh"

  mkdir -p "$repo/scripts"
  # shellcheck disable=SC2016
  printf 'if compgen -G "$DIR/*.tmp" >/dev/null; then echo left; fi\n' > "$repo/modules/svc/compgen-glob.sh"
  printf 'done < <(compgen -e)\n' > "$repo/scripts/compgen-env.sh"
  printf '# compgen 대신 이름 확장을 쓴다\n' > "$repo/modules/svc/compgen-comment.sh"
  printf 'compgen -e 는 비대화형 bash에 없다\n' > "$repo/compgen-note.md"

  git -C "$repo" add -A

  hits="$(_scan_repo_invariant_ssh_pubkeys "$repo")"
  assert_contains "$hits" "modules/svc/key-literal.nix"
  assert_contains "$hits" "hosts/box/key-literal.nix"
  assert_contains "$hits" "secrets/secrets.nix"
  assert_not_contains "$hits" "libraries/constants.nix"

  hits="$(_scan_repo_invariant_hardware_ids "$repo")"
  assert_contains "$hits" "modules/svc/iface.nix"
  assert_contains "$hits" "modules/svc/disk-path.nix"
  assert_contains "$hits" "libraries/pci-addr.nix"
  assert_not_contains "$hits" "hw-comment.nix"
  assert_not_contains "$hits" "iface-host.nix"

  hits="$(_scan_repo_invariant_fetch_release_subshells "$repo")"
  assert_contains "$hits" "subshell-call.sh"
  assert_not_contains "$hits" "direct-call.sh"
  assert_not_contains "$hits" "comment-call.sh"

  hits="$(_scan_repo_invariant_compgen "$repo")"
  assert_contains "$hits" "modules/svc/compgen-glob.sh"
  assert_contains "$hits" "scripts/compgen-env.sh"
  assert_not_contains "$hits" "compgen-comment.sh"
  assert_not_contains "$hits" "compgen-note.md"
}
