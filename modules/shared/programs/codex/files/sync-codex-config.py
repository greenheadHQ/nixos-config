#!/usr/bin/env python3
"""Merge repo template into ~/.codex/config.toml and check for drift.

USAGE
-----
- `sync-codex-config.py <template> <target>`               -> merge mode (backward compat)
  배포된 구버전 rebuild helper(~/.local/lib/rebuild/codex.sh) 호환용. 모든 호스트가
  `sync` 서브커맨드 호출로 갱신되면 제거한다 (저장소 안 유일한 소비자는
  tests/suites/codex-config.sh 의 bare_sync_compat fixture).
- `sync-codex-config.py sync <template> <target>`          -> merge mode (explicit)
- `sync-codex-config.py check <template> <target>`         -> read-only drift check

`sync`/`check` 모두 `--unset <dotted.key>`를 반복해서 받는다 (RETIRED KEYS 참고).

OWNERSHIP POLICY (recursive, leaf-level)
----------------------------------------
* Template-owned leaves: every leaf key the template defines, including leaves
  nested inside template-declared tables (e.g. `[features].prevent_idle_sleep`,
  `[plugins."github@openai-curated"].enabled`). These are (re-)applied from the
  template on each activation, and compared by `check` mode.
* User-owned: everything the template does NOT declare at the same path —
  sibling leaves inside the same table, and any top-level key absent from the
  template (`[projects.*]`, future Codex CLI tables). Preserved semantically;
  the rare out-of-order `hooks` repair, or a semantic-guard rebuild (below), may
  normalize that subtree while keeping user-owned values.

On a same-path conflict the template ALWAYS wins. Checker and writer share the
`_walk_template_leaves` iterator so their ownership judgement cannot drift.

SEMANTIC WRITE GUARD (sync mode)
--------------------------------
tomlkit keeps comments and layout, but its handling of tables split across the
file (out-of-order tables) has changed between releases: one release raised on
access, a later one returns a proxy whose writes silently drop sibling entries.
So sync never trusts the round-trip alone. Before writing, it re-reads its own
output with the stdlib parser and compares it with the same merge applied to the
stdlib view of the target. Top-level roots that differ are rebuilt from that
semantic view and merged again (layout of those roots is normalized); if they
still differ, sync refuses to write and exits non-zero. The extra stdlib parses
cost a few ms on a ~28 KB config, small next to the tomlkit parse itself.

RETIRED KEYS (`--unset <dotted.key>`, repeatable)
-------------------------------------------------
Ownership policy 의 필연적 귀결로, 템플릿에서 키를 지워도 배포본에 이미 쓰인 값은
user-owned 로 남아 영원히 살아남는다. `--unset` 은 그 잔존분을 정책적으로 회수하는
유일한 경로다.

* sync : target 에 그 leaf 가 있으면 제거하고 `retired key removed` 를 로그한다.
         없으면 no-op (로그 없음).
* check: target 에 그 leaf 가 남아 있으면 `retired_key_present` drift 로 보고하고
         EXIT_DRIFT 를 낸다.

계약 세부:
* leaf 전용이다. 경로가 컨테이너(table / inline table / array-of-tables)를 가리키면
  sync 는 제거하지 않고 경고만 남기며, check 는 `retired_key_not_a_leaf` drift 로 보고한다
  (컨테이너 통째 삭제는 user-owned sibling · AoT entry 를 같이 날리므로 정책 밖).
  조용한 no-op 이 되면 잘못 등록한 키가 영원히 회수되지 않은 채 감사도 초록불이 되므로,
  check 쪽을 drift 로 승격해 verify-ai-compat.sh 가 반드시 잡게 한다.
* `[projects.*]` 는 runtime-owned(사용자 승인이 만든 trust 엔트리)라 회수 대상이 될 수 없다 —
  `--unset projects...` 는 인자 파싱 단계에서 EXIT_ERROR 로 거부한다.
* 키를 지운 뒤 빈 table 이 남아도 그 table 은 제거하지 않는다 (다음 sync 가 template
  leaf 를 다시 채울 수 있는 자리이고, 빈 table 은 codex 동작에 영향이 없다).
* template 이 같은 경로를 (leaf 로든 table 로든) 선언하고 있으면 EXIT_ERROR 로 죽는다.
  선언과 회수가 동시에 걸리면 sync 는 매번 썼다 지우고 check 는 영원히 drift 를
  내므로, 수렴하지 않는 설정을 조용히 굴리는 대신 즉시 실패시킨다.

목록의 단일 소스는 `modules/shared/programs/codex/files/retired-config-keys.txt` 이며,
activation(default.nix) · nrs NO_CHANGES 복구(lib/rebuild/codex.sh) ·
verify-ai-compat.sh 가 그 파일을 읽어 같은 `--unset` 인자를 만든다. 템플릿 TOML 자체는
순수하게 유지한다 (메타 테이블을 넣지 않는다).

JSON OUTPUT SCHEMA (check mode)
-------------------------------
    {
      "template": "<template file path>",
      "target": "<target file path>",
      "target_state": "present" | "missing",
      "drift": [
        {"path": "model", "reason": "value_mismatch", "expected": "...", "actual": "..."},
        ...
      ]
    }

`target_state="missing"` always pairs with `drift=[]` (file-level, not leaf-level).
Hard errors (template missing/parse error, target parse error) produce no JSON
and exit with EXIT_ERROR.

REASON ENUM (leaf-only, 5 values)
---------------------------------
  missing_leaf            target lacks the template leaf path (actual == null)
  value_mismatch          both sides have the leaf, values differ
  type_mismatch           both sides have the leaf, types differ
  retired_key_present     `--unset` 대상 leaf 가 target 에 아직 남아 있다
                          (expected == null, actual == 잔존 값)
  retired_key_not_a_leaf  `--unset` 경로가 target 에서 컨테이너를 가리킨다 — 회수 불가한
                          잘못된 등록 (expected == null, actual == "table" |
                          "array-of-tables")

EXIT CODES
----------
  EXIT_OK    = 0  target_state="present" AND drift=[]
  EXIT_DRIFT = 1  target_state="present" AND drift!=[]  OR  target_state="missing"
  EXIT_ERROR = 2  template missing/parse failure, target parse failure, invalid
                  `--unset` argument (template still declares it, or `projects.*`)
                  (JSON not emitted; stderr carries a human-readable reason)

ATOMIC WRITE (sync mode)
------------------------
Write is atomic (tempfile + os.replace) so a codex process reading the file
concurrently sees either the old or new content, never a partial merge.

If the existing target can be read but is malformed TOML / invalid UTF-8, it is
quarantined to <target>.bad-<ts> and regenerated from the template — a stray
hand-edit must not brick the whole home-manager generation. The same quarantine
path also handles legacy structural states that cannot be read as a regular
file: ``ELOOP`` (symlink loops), ``EISDIR`` (directories or
symlinks-to-directories), and any non-regular ``stat`` result (FIFO, socket,
block/char device, symlink-to-special-file detected via the pre-read
``path.stat()`` check). The generation does not abort just because the target
has drifted from its regular-file invariant. Hard read failures that indicate
permission/I/O problems on a real file (``EACCES``/``EPERM``/``EIO``) still
abort, because silently replacing an unreadable regular file would destroy
user trust and MCP data — except when the path itself is a symlink, in which
case the entry is treated as legacy and quarantined regardless of the
referent's errno.

Symlink semantics: a symlink whose referent is a *readable regular file* is
followed by ``path.read_bytes()``; that referent's user-owned sections (e.g.
``[mcp_servers.*]``, ``[projects.*]``) are merged with the template and
written into the new regular ``~/.codex/config.toml``. The symlink itself is
then replaced via ``os.replace`` in ``write_atomic`` (the no-op probe sees
``ELOOP`` through ``O_NOFOLLOW`` and forces the write path). This is intentional
self-heal behavior: legacy symlinks are upgraded to regular files while
preserving their effective contents. If you want a fresh template-only file,
remove the symlink before running sync.

No-op suppression: sync skips the atomic write (and the summary log) only when
three invariants all hold — the target is a regular file (not a symlink), its
mode is exactly 0o600, and its bytes already equal the serialized merge result.
Any of them failing routes back through write_atomic so that legacy symlinks,
mode drift, and content drift are all repaired in a single code path.
"""

from __future__ import annotations

import argparse
import contextlib
import copy
import datetime as _dt
import errno
import fcntl
import json
import math
import os
import re
import stat
import sys
import tempfile
import tomllib
from pathlib import Path
from typing import Any, Iterator, NoReturn, Optional

PREFIX = "sync-codex-config"

EXIT_OK = 0
EXIT_DRIFT = 1
EXIT_ERROR = 2

# read failure 정책의 단일 정의 지점.
# - _SELF_HEAL_ERRNOS        : legacy 구조(symlink loop / plain directory /
#                              symlink-to-directory) — quarantine 후 template 재생성.
# - _UNREADABLE_REGULAR_ERRNOS: 일반 파일의 permission / I/O 장애 — abort 하여
#                              데이터 보존. self-heal path 로 보내지 않는다.
# errno 분류 정책의 authoritative 설명은 모듈 docstring 의 "ATOMIC WRITE (sync mode)"
# 블록(quarantine + self-heal 정책)을 참고한다. "No-op suppression" 블록은 별개로
# regular file/0o600/byte-identical 3조건만 다룬다.
_SELF_HEAL_ERRNOS = (errno.ELOOP, errno.EISDIR)
_UNREADABLE_REGULAR_ERRNOS = (errno.EACCES, errno.EPERM, errno.EIO)


def _errno_tag(e: OSError) -> str:
    # `errno=13/EACCES` 처럼 숫자 + 심볼명을 한 토큰으로 묶어 stderr/quarantine reason 의
    # read-failure 메시지 포맷을 단일화한다.
    return f"errno={e.errno}/{errno.errorcode.get(e.errno, '?')}"


_LOG_MUTED = False


def log(msg: str) -> None:
    if not _LOG_MUTED:
        print(f"{PREFIX}: {msg}", file=sys.stderr)


@contextlib.contextmanager
def _muted_logs() -> Iterator[None]:
    # 같은 merge를 기대값 계산·재시도에 다시 돌릴 때 사용자에게 같은 로그를 두 번 보이지 않는다.
    global _LOG_MUTED
    previous, _LOG_MUTED = _LOG_MUTED, True
    try:
        yield
    finally:
        _LOG_MUTED = previous


def die(msg: str, code: int = EXIT_ERROR) -> NoReturn:
    print(f"{PREFIX}: {msg}", file=sys.stderr)
    sys.exit(code)


try:
    import tomlkit
    from tomlkit.exceptions import TOMLKitError
except ImportError:
    # lazy: tomlkit은 sync/check 실제 실행 시점에만 필요하다. argparse만 쓰는 `--help`는
    # tomlkit 없이도 docstring을 출력할 수 있어야 한다.
    tomlkit = None

    class TOMLKitError(Exception):
        pass


def _require_tomlkit() -> None:
    if tomlkit is None:
        die("tomlkit module required (nix: pkgs.python3Packages.tomlkit)")


def load_required_toml(path: Path):
    # Template 또는 필수 입력: 모든 실패를 EXIT_ERROR로 통일.
    try:
        data = path.read_bytes()
    except FileNotFoundError:
        die(f"template not found: {path}")
    except OSError as e:
        die(f"cannot read template {path}: {e}")
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as e:
        die(f"template not valid UTF-8 ({path}): {e}")
    try:
        return tomlkit.parse(text)
    except TOMLKitError as e:
        die(f"template parse failed ({path}): {e}")


def _parse_plain_toml_best_effort(text: str) -> Optional[dict]:
    """Best-effort semantic view for tomlkit-hostile hooks repair.

    The caller owns hardened file reading and authoritative tomlkit parse errors.
    This fallback is only used to rebuild a valid TOML `hooks` root when tomlkit's
    round-trip container cannot expose it.
    """
    try:
        data = tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return None
    return data if isinstance(data, dict) else None


def load_optional_toml_with_semantic(path: Path, *, quarantine: bool):
    # errno 정책 요약 (단일 정의: _SELF_HEAL_ERRNOS / _UNREADABLE_REGULAR_ERRNOS).
    # 아래 분류는 path.read_bytes() 가 실패한 경우에만 적용된다. 읽기 가능한 symlink/regular
    # 파일은 정상 read 흐름을 타고, 읽기 가능한 symlink 의 regular file 치환은 이후
    # _noop_probe_target 의 ELOOP/symlink detection 경유 write_atomic 에서 수행된다.
    # - ENOENT                                       -> empty document (첫 실행)
    # - _SELF_HEAL_ERRNOS                            -> quarantine 후 template 재생성
    # - 그 외 read 실패 + path.is_symlink()           -> quarantine 후 template 재생성
    #                                                   (legacy symlink referent 상태와 무관)
    # - 그 외 read 실패 (_UNREADABLE_REGULAR_ERRNOS) -> hard fail (regular file 데이터 보존)
    # - UnicodeDecodeError / TOML 오류                -> quarantine 후 empty (self-heal)

    def _quarantine(reason: str):
        # symlink loop 는 path.exists() 가 False 로 돌아오지만 symlink 엔트리 자체는 존재한다.
        # is_symlink() 또는 exists() 중 하나라도 참이면 rename 시도한다.
        if quarantine and (path.is_symlink() or path.exists()):
            # stamp에 PID를 덧붙여 동일 초에 두 activation이 나란히 quarantine할 때도
            # 고유 경로가 되도록 한다 (초 해상도 stamp만으로는 race 발생 가능).
            stamp = _dt.datetime.now().strftime("%Y%m%dT%H%M%S")
            bad = path.with_name(f"{path.name}.bad-{stamp}-{os.getpid()}")
            try:
                path.rename(bad)
                log(
                    f"existing {path} {reason}; quarantined to {bad}, "
                    f"regenerating from template"
                )
            except OSError as mv_err:
                log(
                    f"existing {path} {reason}; quarantine to {bad} "
                    f"also failed ({mv_err}); regenerating in place"
                )
        else:
            log(f"existing {path} {reason}; regenerating from template")
        return tomlkit.document(), None

    # TOCTOU-safe single-fd inspection + read: symlink 를 follow 한 referent 까지
    # regular file 인지 확인하고 같은 fd 로 read 해야 path re-lookup race 가 사라진다.
    # stat → read_bytes 두 단계 조회는 그 사이 target 이 FIFO/socket 으로 swap 되면 read
    # 가 여전히 block 될 수 있다 (이전 구현의 한계). 여기서는 O_NONBLOCK 으로 open 하여
    # special file 에서도 즉시 open 이 성공하고, fstat S_ISREG 체크가 false 면 read 없이
    # 바로 quarantine 으로 빠진다. O_NOFOLLOW 는 쓰지 않는다 — readable symlink referent
    # 의 내용 import 는 기존 계약(docstring Symlink semantics) 이므로 symlink 는 follow
    # 한다 (special referent 는 fstat 에서 잡힌다).
    fd = None
    try:
        fd = os.open(str(path), os.O_RDONLY | os.O_NONBLOCK)
        pre_st = os.fstat(fd)
        if not stat.S_ISREG(pre_st.st_mode):
            kind = oct(stat.S_IFMT(pre_st.st_mode))
            return _quarantine(f"target is not a regular file (st_ifmt={kind})")
        parts: list[bytes] = []
        while True:
            buf = os.read(fd, 65536)
            if not buf:
                break
            parts.append(buf)
        raw = b"".join(parts)
    except FileNotFoundError:
        return tomlkit.document(), None
    except OSError as e:
        tag = _errno_tag(e)
        if e.errno in _SELF_HEAL_ERRNOS:
            return _quarantine(f"not readable as regular file ({tag})")
        # open 이 실패했지만 direct entry 가 non-regular / non-symlink 이면 self-heal
        # 대상이다. 특히 Unix socket (S_IFSOCK) 은 Linux 에서 open 이 ENXIO 로 실패해
        # _SELF_HEAL_ERRNOS/_UNREADABLE_REGULAR_ERRNOS 어느 분류에도 들어가지 않으므로,
        # errno 대신 lstat 으로 file kind 를 확인해 S_ISREG/S_ISLNK 가 아니면 quarantine.
        try:
            _lst = path.lstat()
        except OSError:
            _lst = None
        if _lst is not None and not (stat.S_ISREG(_lst.st_mode) or stat.S_ISLNK(_lst.st_mode)):
            return _quarantine(f"not readable as regular file ({tag})")
        # symlink 자체가 존재하면 referent의 상태(EACCES/EPERM/EIO 포함)와 무관하게 self-heal.
        # legacy symlink는 원본 referent를 신뢰하지 않고 template으로 재생성하는 것이 안전.
        if path.is_symlink():
            return _quarantine(f"legacy symlink referent not readable ({tag})")
        if e.errno in _UNREADABLE_REGULAR_ERRNOS:
            die(
                f"cannot read existing {path} ({tag}): {e} — refusing to "
                f"overwrite to avoid data loss. Fix permissions then re-run."
            )
        die(f"cannot read existing {path}: {e}")
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass

    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as e:
        return _quarantine(f"not valid UTF-8 ({e})")
    try:
        return tomlkit.parse(text), text
    except TOMLKitError as e:
        return _quarantine(f"TOML parse failed ({e})")


def load_optional_toml(path: Path, *, quarantine: bool):
    parsed, _semantic_text = load_optional_toml_with_semantic(path, quarantine=quarantine)
    return parsed


def load_target_for_check_with_semantic(path: Path):
    # check 모드 전용. target 부재는 target_state="missing"으로 처리 (drift 아님).
    # 읽기 실패(EACCES 등)와 TOML/UTF-8 파싱 실패는 EXIT_ERROR (writer처럼 quarantine하지 않음).
    # TOCTOU-safe: load_optional_toml 과 동일하게 fd 기반 single open + fstat + read 로
    # path 재조회 race 를 차단한다. cmd_sync self-heal 과 달리 check 는 read-only contract
    # 라 non-regular/unreadable 은 quarantine 하지 않고 die 한다. symlink 는 follow.
    fd = None
    try:
        fd = os.open(str(path), os.O_RDONLY | os.O_NONBLOCK)
        pre_st = os.fstat(fd)
        if not stat.S_ISREG(pre_st.st_mode):
            kind = oct(stat.S_IFMT(pre_st.st_mode))
            die(f"target is not a regular file (st_ifmt={kind}): {path}")
        parts: list[bytes] = []
        while True:
            buf = os.read(fd, 65536)
            if not buf:
                break
            parts.append(buf)
        data = b"".join(parts)
    except FileNotFoundError:
        return None, None
    except OSError as e:
        tag = _errno_tag(e)
        # Unix socket 등 non-regular entry 는 open 이 ENXIO 로 실패할 수 있다. load_optional_toml
        # 과 동일한 lstat 기반 non-regular 감지로 명시적 메시지를 낸다 (check 는 read-only
        # 라 quarantine 없이 die).
        try:
            _lst = path.lstat()
        except OSError:
            _lst = None
        if _lst is not None and not (stat.S_ISREG(_lst.st_mode) or stat.S_ISLNK(_lst.st_mode)):
            kind = oct(stat.S_IFMT(_lst.st_mode))
            die(f"target is not a regular file (st_ifmt={kind}): {path}")
        die(f"cannot read target {path} ({tag}): {e}")
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as e:
        die(f"target not valid UTF-8 ({path}): {e}")
    try:
        return tomlkit.parse(text), text
    except TOMLKitError as e:
        die(f"target parse failed ({path}): {e}")


def as_table_or_warn(value, *, where: str) -> Optional[dict]:
    if value is None:
        return None
    try:
        iter(value.keys())  # type: ignore[attr-defined]
        return value  # type: ignore[return-value]
    except Exception:
        log(f"ignoring {where}: expected a table, got {type(value).__name__}")
        return None


def _is_table(value) -> bool:
    # tomlkit Table / Inline Table / dict는 모두 Mapping 프로토콜을 따른다.
    try:
        value.keys  # type: ignore[attr-defined]
        return True
    except Exception:
        return False


def _unwrap_toml(value):
    # 배열 안의 Bool·날짜를 포함해 tomlkit 포장을 원시 값으로 벗긴다.
    # 포장 클래스가 달라도 같은 TOML 타입이면 같은 값으로 비교한다.
    return value.unwrap() if hasattr(value, "unwrap") else value


def _values_equal(a, b) -> bool:
    # TOML 의미 비교: bool·int·float 같은 TOML 타입 차이는 다르게, NaN끼리는 같게 본다
    # (Python ==는 True == 1, nan != nan).
    try:
        a, b = _unwrap_toml(a), _unwrap_toml(b)
        if not _types_compatible(a, b):
            return False
        if isinstance(a, (list, tuple)):
            return len(a) == len(b) and all(_values_equal(x, y) for x, y in zip(a, b))
        if _is_table(a):
            return a.keys() == b.keys() and all(_values_equal(a[key], b[key]) for key in a)
        if isinstance(a, float) and math.isnan(a):
            return math.isnan(b)
        return a == b
    except Exception:
        return False


def _walk_template_leaves(tmpl, *, path: tuple[str, ...] = ()) -> Iterator[tuple[tuple[str, ...], Any]]:
    """Yield (path_segments, value) for every template-declared leaf.

    Writer(`merge_template_into`)와 checker(`collect_drift`)가 동일 ownership
    view를 공유하도록 이 helper를 유일 진입점으로 사용한다.

    Leaf 판정은 `_is_table()`로 한다 — 일반 table과 inline table(`{ key = value }`)
    모두 `_is_table` True로 취급되어 재귀 대상이 된다. 따라서 yield되는 값은
    scalar(str/int/float/bool/datetime), array(`[...]`), 그리고 기타 non-mapping TOML
    값이다. 예: `[features] prevent_idle_sleep = true`의 `prevent_idle_sleep`은
    yield되고, `[plugins.\"github@openai-curated\"] enabled = true`는 `plugins`/`github@...`
    테이블을 재귀한 뒤 `enabled`가 yield된다.

    Path는 `tuple[str, ...]`로 유지한다 — TOML key는 `"gpt-5.2"`처럼 literal `.`를
    포함할 수 있으므로, 내부 canonical contract를 문자열로 평탄화하면 key-space가
    깨진다 (writer/checker가 같은 key를 nested path로 오해). JSON 출력 시점에만
    `_render_dotted_path`로 TOML-quoted key 문법으로 렌더링한다.
    """
    for key in list(tmpl.keys()):
        full_path = path + (key,)
        value = tmpl[key]
        if _is_table(value):
            yield from _walk_template_leaves(value, path=full_path)
        else:
            yield full_path, value


def _get_at_path(doc, path_segments: tuple[str, ...]):
    """path segments를 따라 leaf를 조회. 없으면 (False, None), 있으면 (True, value)."""
    cur = doc
    for part in path_segments:
        if not _is_table(cur) or part not in cur:
            return False, None
        cur = cur[part]
    return True, cur


def _set_at_path(doc, path_segments: tuple[str, ...], value) -> None:
    """path segments에 value 설정. 중간 table이 없으면 생성."""
    cur = doc
    for part in path_segments[:-1]:
        if part not in cur or not _is_table(cur[part]):
            cur[part] = tomlkit.table()
        cur = cur[part]
    cur[path_segments[-1]] = copy.deepcopy(value)


def _to_tomlkit(value):
    if isinstance(value, dict):
        table = tomlkit.table()
        for key, item in value.items():
            table[key] = _to_tomlkit(item)
        return table
    if isinstance(value, list):
        return [_to_tomlkit(item) for item in value]
    return copy.deepcopy(value)


def _tomlkit_key_already_present(exc: Exception) -> bool:
    return exc.__class__.__name__ == "KeyAlreadyPresent"


def _needs_hooks_root_repair(doc) -> bool:
    try:
        if "hooks" not in doc:
            return False
        doc["hooks"]
        return False
    except Exception as exc:
        if _tomlkit_key_already_present(exc):
            return True
        raise


def repair_out_of_order_hooks_root(result, semantic_text: Optional[str], *, log_message: str) -> None:
    """Rebuild a tomlkit-hostile hooks root without deciding ownership.

    tomlkit can parse valid TOML where the same hooks event array appears in
    separate out-of-order groups, but later access to the parent `hooks` table can
    fail while constructing an OutOfOrderTableProxy.  On that rare shape we
    lazily parse the same safely-read text with the stdlib parser and rebuild
    only the `hooks` root from that semantic view.  The existing leaf-level
    ownership policy remains centralized in merge_template_into() and
    collect_drift().
    """
    if not _needs_hooks_root_repair(result):
        return
    if semantic_text is None:
        die("hooks table is not accessible and semantic fallback is unavailable")
    plain_existing = _parse_plain_toml_best_effort(semantic_text)
    if plain_existing is None:
        die("hooks table is not accessible and semantic fallback parse failed")

    plain_hooks = plain_existing.get("hooks")
    if not isinstance(plain_hooks, dict):
        del result["hooks"]
        return

    rebuilt = tomlkit.table()
    for key, value in plain_hooks.items():
        rebuilt[key] = _to_tomlkit(value)

    del result["hooks"]
    if rebuilt:
        result["hooks"] = rebuilt
    log(log_message)


_BARE_KEY_RE = re.compile(r"^[A-Za-z0-9_-]+$")


def _render_dotted_path(path_segments: tuple[str, ...]) -> str:
    """TOML dotted-key 문법으로 segments를 렌더링. bare-key는 그대로, 그 외는 "quoted"."""
    parts = []
    for seg in path_segments:
        if _BARE_KEY_RE.match(seg):
            parts.append(seg)
        else:
            # basic string escape: \" and \\.
            escaped = seg.replace("\\", "\\\\").replace("\"", "\\\"")
            parts.append(f"\"{escaped}\"")
    return ".".join(parts)


def _parse_dotted_path(spec: str) -> tuple[str, ...]:
    """`--unset` 인자의 TOML dotted-key를 segments로 파싱 (_render_dotted_path의 역함수).

    bare key(`[A-Za-z0-9_-]+`)와 basic string(`"..."`, `\\`/`\"` escape만)을 지원한다.
    문자열 경로로 평탄화하지 않고 tuple을 돌려주는 이유는 `_walk_template_leaves`
    docstring과 같다 — TOML key는 literal `.`를 포함할 수 있다.
    """
    segments: list[str] = []
    i = 0
    n = len(spec)
    while True:
        if i >= n:
            die(f"--unset: empty key segment in {spec!r}")
        if spec[i] == '"':
            i += 1
            buf: list[str] = []
            while True:
                if i >= n:
                    die(f"--unset: unterminated quoted key in {spec!r}")
                ch = spec[i]
                if ch == "\\":
                    if i + 1 >= n:
                        die(f"--unset: dangling escape in {spec!r}")
                    nxt = spec[i + 1]
                    if nxt not in ('"', "\\"):
                        die(f"--unset: unsupported escape in {spec!r} (only \\\" and \\\\)")
                    buf.append(nxt)
                    i += 2
                    continue
                if ch == '"':
                    i += 1
                    break
                buf.append(ch)
                i += 1
            segments.append("".join(buf))
        else:
            j = i
            while j < n and spec[j] != ".":
                j += 1
            seg = spec[i:j]
            if not _BARE_KEY_RE.match(seg):
                die(f"--unset: invalid bare key segment {seg!r} in {spec!r}")
            segments.append(seg)
            i = j
        if i >= n:
            return tuple(segments)
        if spec[i] != ".":
            die(f"--unset: expected '.' after quoted key in {spec!r}")
        i += 1


def parse_unset_paths(specs: Optional[list[str]]) -> list[tuple[str, ...]]:
    """`--unset` 인자 목록을 path segments 목록으로 정규화한다. 중복은 1회로 접는다.

    `projects.*`는 거부한다 — trust 엔트리는 사용자 승인이 만드는 runtime-owned 상태라
    template 도 선언하지 않고(선언 시 무시 + 경고) 회수 대상도 될 수 없다. 회수 가드는
    projects 를 떼어낸 template 사본으로 돌기 때문에 이 경로만은 template 선언 충돌로도
    걸리지 않는다 — 그래서 파싱 단계에서 막는다.
    """
    parsed: list[tuple[str, ...]] = []
    for spec in specs or []:
        segments = _parse_dotted_path(spec)
        if segments and segments[0] == "projects":
            die(
                f"--unset {_render_dotted_path(segments)}: [projects.*] is runtime-owned "
                f"(user-approved trust entries) and cannot be retired"
            )
        if segments not in parsed:
            parsed.append(segments)
    return parsed


def assert_unset_not_template_declared(tmpl, unset_paths: list[tuple[str, ...]]) -> None:
    """template이 선언한 경로를 동시에 회수 대상으로 두면 EXIT_ERROR.

    선언(template wins)과 회수(--unset)가 겹치면 sync는 매 실행마다 썼다 지우고
    check는 영원히 drift를 내 수렴하지 않는다. 조용히 굴리지 않고 즉시 실패시킨다.
    """
    for segments in unset_paths:
        present, _value = _get_at_path(tmpl, segments)
        if present:
            die(
                f"--unset {_render_dotted_path(segments)}: template still declares this "
                f"path — remove it from the template or from the retired-key list"
            )


def _retired_container_kind(value) -> Optional[str]:
    """retired 대상이 leaf가 아니면 컨테이너 종류를, leaf면 None을 돌려준다.

    table/inline table뿐 아니라 array-of-tables(`[[x.y]]`)와 inline table을 담은 array도
    컨테이너다 — `del parent[key]`로 지우면 그 안의 user-owned 엔트리가 통째로 날아간다.
    scalar array(`[1, 2]`)는 leaf로 본다 (통째 삭제해도 잃는 것이 그 값 하나뿐).
    """
    if _is_table(value):
        return "table"
    if isinstance(value, list) and any(_is_table(item) for item in value):
        return "array-of-tables"
    return None


def _retired_key_hits(doc, unset_paths: list[tuple[str, ...]]):
    """target에 남아 있는 retired 경로를 (segments, value, container_kind)로 내보낸다.

    sync(writer)와 check(checker)가 이 iterator 하나를 공유해 "무엇을 회수 대상으로
    보는가"가 갈라지지 않게 한다 (_walk_template_leaves가 ownership에 대해 하는 역할과
    같은 이유). container_kind가 None이 아니면 leaf-only 계약상 회수 불가 경로이며,
    두 소비자가 각자의 방식(sync=경고 후 보존, check=drift)으로 신호를 낸다.
    """
    for segments in unset_paths:
        present, value = _get_at_path(doc, segments)
        if not present:
            continue
        yield segments, value, _retired_container_kind(value)


def remove_retired_keys(dest, unset_paths: list[tuple[str, ...]]) -> int:
    """dest에서 retired leaf를 제거한다. 반환: 실제 제거된 leaf 개수.

    컨테이너 경로는 제거하지 않고 경고만 남긴다 — 잘못된 등록으로 사용자 데이터를 날리는
    대신 배포는 계속 굴리고(activation은 `set -eu`라 die하면 nrs 전체가 죽는다),
    `check` 쪽이 같은 상황을 `retired_key_not_a_leaf` drift로 시끄럽게 보고한다.
    """
    removed = 0
    for segments, _value, container_kind in list(_retired_key_hits(dest, unset_paths)):
        if container_kind is not None:
            log(
                f"{_render_dotted_path(segments)}: retired key path is a {container_kind}; "
                f"kept (leaf-only contract) — fix the retired-key list"
            )
            continue
        parent = dest
        for part in segments[:-1]:
            parent = parent[part]
        del parent[segments[-1]]
        log(f"{_render_dotted_path(segments)}: retired key removed (no longer template-declared)")
        removed += 1
    return removed


def collect_retired_key_drift(target, unset_paths: list[tuple[str, ...]]) -> list[dict]:
    """target에 남아 있는 retired 경로를 drift 항목으로 보고한다.

    leaf면 `retired_key_present`(회수되면 사라진다), 컨테이너면
    `retired_key_not_a_leaf`(등록 자체가 잘못됐다 — nrs를 아무리 돌려도 사라지지 않는다).
    """
    drift: list[dict] = []
    for segments, value, container_kind in _retired_key_hits(target, unset_paths):
        if container_kind is not None:
            drift.append(
                {
                    "path": _render_dotted_path(segments),
                    "reason": "retired_key_not_a_leaf",
                    "expected": None,
                    "actual": container_kind,
                }
            )
            continue
        drift.append(
            {
                "path": _render_dotted_path(segments),
                "reason": "retired_key_present",
                "expected": None,
                "actual": _jsonify(value),
            }
        )
    return drift


def merge_template_into(dest, tmpl) -> int:
    """Template leaf를 dest에 덮어쓴다. template이 선언하지 않은 키는 건드리지 않는다.

    반환: 실제 교체된 leaf 개수.
    """
    changed = 0
    for path_segments, tmpl_val in _walk_template_leaves(tmpl):
        present, existing_val = _get_at_path(dest, path_segments)
        if present and _values_equal(existing_val, tmpl_val):
            continue
        if present:
            log(f"{_render_dotted_path(path_segments)}: template-managed value overriding user edit (template wins)")
        _set_at_path(dest, path_segments, tmpl_val)
        changed += 1
    return changed


def collect_drift(tmpl, target) -> list[dict]:
    """tmpl이 선언한 모든 leaf에 대해 target과 drift를 비교한다.

    reason enum: missing_leaf | value_mismatch | type_mismatch.
    target이 None이어도 이 함수는 호출되지 않는다 (target_state 처리는 cmd_check에서).
    """
    drift: list[dict] = []
    for path_segments, tmpl_val in _walk_template_leaves(tmpl):
        rendered = _render_dotted_path(path_segments)
        present, actual_val = _get_at_path(target, path_segments)
        if not present:
            drift.append({
                "path": rendered,
                "reason": "missing_leaf",
                "expected": _jsonify(tmpl_val),
                "actual": None,
            })
            continue
        if not _types_compatible(tmpl_val, actual_val):
            drift.append({
                "path": rendered,
                "reason": "type_mismatch",
                "expected": _jsonify(tmpl_val),
                "actual": _jsonify(actual_val),
            })
            continue
        if not _values_equal(tmpl_val, actual_val):
            drift.append({
                "path": rendered,
                "reason": "value_mismatch",
                "expected": _jsonify(tmpl_val),
                "actual": _jsonify(actual_val),
            })
    return drift


def _types_compatible(a, b) -> bool:
    a, b = _unwrap_toml(a), _unwrap_toml(b)
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        return True
    return type(a) is type(b)


def _jsonify(value):
    # tomlkit 값을 json-직렬화 가능한 Python primitive로 변환.
    value = _unwrap_toml(value)
    if isinstance(value, bool):
        return bool(value)
    if isinstance(value, int):
        return int(value)
    if isinstance(value, float):
        return float(value)
    if isinstance(value, str):
        return str(value)
    if isinstance(value, (list, tuple)):
        return [_jsonify(v) for v in value]
    if _is_table(value):
        return {k: _jsonify(v) for k, v in value.items()}
    return str(value)


def repair_reserved_roots(result) -> None:
    # `projects = 1` 같은 비table 최상위 선언은 이후 codex CLI의 `[projects."..."]`
    # append를 깨뜨린다 ("cannot overwrite a value"). table이 아니면 제거해서 다음
    # merge/append가 정상 table을 볼 수 있게 한다.
    for _top_key in ("projects", "mcp_servers"):
        if _top_key in result and not _is_table(result[_top_key]):
            log(
                f"existing {_top_key} is not a table "
                f"({type(result[_top_key]).__name__}); removing to allow append"
            )
            del result[_top_key]


@contextlib.contextmanager
def _sync_lock(target_path: Path) -> Iterator[None]:
    """advisory exclusive lock 으로 같은 sync-codex-config 호출들(activation +
    NO_CHANGES repair) 간 race 를 차단한다.

    POSIX ``fcntl.flock`` 기반이라 추가 의존성이 없고, lockfile 은 target 디렉터리
    안의 ``.sync-codex.lock`` 으로 둔다 (원본 파일은 건드리지 않음).

    Lockfile hardening: lockfile path 자체가 malformed (symlink, FIFO, socket,
    directory 등) 면 ``os.open`` 이 hang 하거나 잘못된 entry 를 잠글 수 있다.
    ``O_NOFOLLOW`` 로 symlink 를 ELOOP 로 차단하고, ``O_NONBLOCK`` 으로 FIFO/socket
    이 영구 block 되지 않게 하며, ``fstat`` 직후 ``S_ISREG`` 로 최종 확인한다. 이 중
    하나라도 어긋나면 lockfile 은 self-heal 대상이 아니므로 ``die`` (cmd_sync 가
    ``~/.codex/config.toml`` 본체에 대해 하는 quarantine 정책과 별개).

    Scope 한정: same-host, advisory, file-descriptor based. 같은 lockfile 을 acquire
    하지 않는 외부 writer (codex CLI 의 trust append, direct MCP config edits 등) 와의
    race 는 별개 follow-up (#511 코멘트 #4) 영역이다.
    """
    lock_path = target_path.parent / ".sync-codex.lock"
    target_path.parent.mkdir(parents=True, exist_ok=True)
    # umask 에 의존하지 않고 0o600 으로 lockfile 권한 명시.
    flags = os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        fd = os.open(str(lock_path), flags, 0o600)
    except OSError as e:
        die(f"cannot open lockfile {lock_path} ({_errno_tag(e)}): {e}")
    try:
        try:
            st = os.fstat(fd)
        except OSError as e:
            die(f"cannot fstat lockfile {lock_path} ({_errno_tag(e)}): {e}")
        if not stat.S_ISREG(st.st_mode):
            die(
                f"lockfile {lock_path} is not a regular file "
                f"(st_ifmt={oct(stat.S_IFMT(st.st_mode))}) — refusing to lock"
            )
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
        except OSError as e:
            die(f"cannot acquire lock on {lock_path} ({_errno_tag(e)}): {e}")
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass
        try:
            os.close(fd)
        except OSError:
            pass


def _noop_probe_target(target_path: Path) -> tuple[bool, bool, Optional[bytes]]:
    """TOCTOU-safe inspection for `cmd_sync` no-op decision.

    반환값: ``(is_regular, is_mode_600, existing_bytes)``. ``existing_bytes``는 no-op 자격
    이 있을 때만 채워지며, ``None``이면 caller가 write 경로로 진입한다.

    경로 한 번만 조회하기 위해 ``os.open(O_RDONLY | O_NOFOLLOW)``로 얻은 단일 fd에서
    fstat + read를 수행한다. 경로 재조회가 없으므로 ``lstat`` → ``read_bytes`` 사이의
    symlink/mode swap race가 없다.

    OSError 정책은 모듈 상단의 ``_SELF_HEAL_ERRNOS`` / ``_UNREADABLE_REGULAR_ERRNOS``
    정의를 따른다. ``ENOENT`` 와 ``_SELF_HEAL_ERRNOS`` 는 ``(False, False, None)`` 으로
    돌아가 caller 가 write_atomic 경로로 진입하고, 그 외 OSError 는 ``die`` 한다.
    """
    try:
        # O_NONBLOCK 으로 FIFO/socket 등 special file 에 대한 open 이 영구 block 되지 않게
        # 한다. fstat 의 S_ISREG 체크가 그 뒤에서 special file 을 (False, False, None) 으로
        # 분류해 caller 가 write_atomic 으로 regular file 치환 경로를 타도록 한다.
        fd = os.open(str(target_path), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return False, False, None
    except OSError as e:
        if e.errno in _SELF_HEAL_ERRNOS:
            return False, False, None
        die(
            f"cannot open target {target_path} ({_errno_tag(e)}): {e} — refusing to "
            f"overwrite to avoid data loss. Fix permissions then re-run."
        )

    try:
        try:
            st = os.fstat(fd)
        except OSError as e:
            die(f"cannot fstat target {target_path} ({_errno_tag(e)}): {e}")
        is_regular = stat.S_ISREG(st.st_mode)
        is_mode_600 = stat.S_IMODE(st.st_mode) == 0o600
        if not (is_regular and is_mode_600):
            return is_regular, is_mode_600, None
        try:
            # same-fd read: 파일 시작부터 EOF까지 (방금 open한 fd라 offset=0).
            parts: list[bytes] = []
            while True:
                buf = os.read(fd, 65536)
                if not buf:
                    break
                parts.append(buf)
            return is_regular, is_mode_600, b"".join(parts)
        except OSError as e:
            die(f"cannot read target {target_path} ({_errno_tag(e)}): {e}")
    finally:
        try:
            os.close(fd)
        except OSError:
            pass


def write_atomic(target_path: Path, serialized: str) -> None:
    target_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        dir=str(target_path.parent),
        prefix=".config.toml.",
        suffix=".tmp",
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(serialized)
        os.chmod(tmp_name, 0o600)
        os.replace(tmp_name, target_path)
    except Exception as e:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        die(f"atomic write failed ({target_path}): {e}")


def _build_sync_result(existing, semantic_text: Optional[str], template_clone, unset_paths, *, rebuild_roots=()):
    """existing에 template을 merge한 tomlkit 문서를 만든다.

    rebuild_roots에 든 최상위 키는 tomlkit 사본 대신 stdlib semantic view로 다시 만든 뒤 merge한다
    (SEMANTIC WRITE GUARD의 재시도 경로).
    """
    result = copy.deepcopy(existing)
    if rebuild_roots:
        plain = _parse_plain_toml_best_effort(semantic_text) if semantic_text is not None else {}
        for root in rebuild_roots:
            if root in result:
                del result[root]
            if plain and root in plain:
                result[root] = _to_tomlkit(plain[root])
    repair_reserved_roots(result)
    repair_out_of_order_hooks_root(
        result,
        semantic_text,
        log_message="repaired out-of-order hooks table before template merge",
    )
    merge_template_into(result, template_clone)
    remove_retired_keys(result, unset_paths)
    return result


def _expected_sync_semantics(semantic_text: Optional[str], template_clone, unset_paths) -> Optional[dict]:
    """같은 merge를 stdlib로 읽은 target에 적용한 기대값. stdlib가 target을 못 읽으면 None."""
    if semantic_text is None:
        plain: Optional[dict] = {}
    else:
        plain = _parse_plain_toml_best_effort(semantic_text)
        if plain is None:
            return None
    expected = copy.deepcopy(plain)
    with _muted_logs():
        repair_reserved_roots(expected)
        merge_template_into(expected, _unwrap_toml(template_clone))
        remove_retired_keys(expected, unset_paths)
    return expected


_ABSENT = object()


def _mismatched_roots(text: str, expected: dict) -> list[str]:
    """text를 stdlib로 읽은 결과가 expected와 다른 최상위 키. 읽지 못하면 expected의 모든 키."""
    try:
        actual = tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return sorted(expected)
    keys = set(actual) | set(expected)
    return sorted(k for k in keys if not _values_equal(actual.get(k, _ABSENT), expected.get(k, _ABSENT)))


def _template_without_projects(template):
    """`[projects.*]`는 runtime-owned라 template 사본에서 항상 떼고 쓴다 (writer/checker 공통)."""
    clone = copy.deepcopy(template)
    if "projects" in clone:
        del clone["projects"]
    return clone


def cmd_sync(template_path: Path, target_path: Path, unset_paths: list[tuple[str, ...]]) -> int:
    _require_tomlkit()
    # advisory lock 으로 activation + NO_CHANGES repair 호출 간 race 차단.
    # 외부 writer (codex CLI append, direct MCP config edits) 와의 race 는 별개 follow-up.
    with _sync_lock(target_path):
        return _cmd_sync_locked(template_path, target_path, unset_paths)


def _cmd_sync_locked(template_path: Path, target_path: Path, unset_paths: list[tuple[str, ...]]) -> int:
    template = load_required_toml(template_path)
    # 인자 오류는 target을 건드리기 전에 실패해야 한다 — 아래 load는 malformed target을
    # `.bad-<ts>`로 quarantine(rename)하므로, 그 뒤에 die하면 config 파일이 아예 없는
    # 상태가 남는다. cmd_check와 같은 순서.
    assert_unset_not_template_declared(_template_without_projects(template), unset_paths)

    existing, semantic_text = load_optional_toml_with_semantic(target_path, quarantine=True)

    if template.get("projects") is not None:
        # template이 projects를 선언하면 정책 위반이라 경고만 남기고 무시.
        # user trust는 runtime mutation이 소유한다.
        log("template.projects present — ignored; [projects.*] is user-owned only")

    template_clone = _template_without_projects(template)
    result = _build_sync_result(existing, semantic_text, template_clone, unset_paths)
    new_text = tomlkit.dumps(result)

    # SEMANTIC WRITE GUARD (모듈 docstring): round-trip 결과를 stdlib로 다시 읽어 기대 merge와 비교한다.
    expected = _expected_sync_semantics(semantic_text, template_clone, unset_paths)
    if expected is None:
        log("semantic check skipped: target is not readable by the stdlib TOML parser")
    else:
        mismatched = _mismatched_roots(new_text, expected)
        if mismatched:
            with _muted_logs():
                result = _build_sync_result(
                    existing, semantic_text, template_clone, unset_paths, rebuild_roots=mismatched
                )
            new_text = tomlkit.dumps(result)
            still = _mismatched_roots(new_text, expected)
            if still:
                die(
                    f"refusing to write {target_path}: merged result differs from the expected "
                    f"merge at top-level {', '.join(still)} even after rebuilding from the semantic view"
                )
            log(
                f"rebuilt {', '.join(mismatched)} from the semantic view: tomlkit's merge changed "
                f"data outside template-owned leaves"
            )

    new_bytes = new_text.encode("utf-8")

    # No-op 3조건 계약의 authoritative 설명은 파일 docstring 의 "No-op suppression" 블록과
    # `_noop_probe_target` docstring 에 둔다. 여기서는 caller-side 의도만 간단히 적는다.
    is_regular, is_mode_600, existing_bytes = _noop_probe_target(target_path)
    if is_regular and is_mode_600 and existing_bytes is not None and existing_bytes == new_bytes:
        return EXIT_OK

    write_atomic(target_path, new_text)

    # Summary log.
    projects_tbl = as_table_or_warn(existing.get("projects"), where="existing.projects")
    template_mcps = as_table_or_warn(template.get("mcp_servers"), where="template.mcp_servers") or {}
    existing_mcps = as_table_or_warn(existing.get("mcp_servers"), where="existing.mcp_servers") or {}
    user_mcp_count = sum(1 for k in existing_mcps.keys() if k not in template_mcps)
    template_top_keys = [k for k in template.keys() if k != "projects"]
    user_top_keys = [k for k in existing.keys() if k not in template_top_keys and k != "projects"]
    log(
        f"preserved {len(projects_tbl) if projects_tbl else 0} projects entries, "
        f"{user_mcp_count} user-owned mcp_servers, "
        f"{len(user_top_keys)} unknown top-level keys "
        f"(template-managed top-level: {len(template_top_keys)})"
    )
    return EXIT_OK


def cmd_check(template_path: Path, target_path: Path, unset_paths: list[tuple[str, ...]]) -> int:
    _require_tomlkit()
    template = load_required_toml(template_path)
    assert_unset_not_template_declared(_template_without_projects(template), unset_paths)
    target, semantic_text = load_target_for_check_with_semantic(target_path)

    if target is None:
        output = {
            "template": str(template_path),
            "target": str(target_path),
            "target_state": "missing",
            "drift": [],
        }
        json.dump(output, sys.stdout, sort_keys=True)
        sys.stdout.write("\n")
        return EXIT_DRIFT

    template_clone = _template_without_projects(template)

    repair_out_of_order_hooks_root(
        target,
        semantic_text,
        log_message="normalized out-of-order hooks table in memory for drift check",
    )

    drift = collect_drift(template_clone, target)
    drift.extend(collect_retired_key_drift(target, unset_paths))
    output = {
        "template": str(template_path),
        "target": str(target_path),
        "target_state": "present",
        "drift": drift,
    }
    json.dump(output, sys.stdout, sort_keys=True)
    sys.stdout.write("\n")
    return EXIT_DRIFT if drift else EXIT_OK


def _parse_args(argv: list[str]) -> argparse.Namespace:
    # Backward-compat: first positional이 subcommand 이름이 아니면 sync로 라우팅.
    # 기존 activation 호출 `sync-codex-config.py <template> <target>`를 보존한다.
    subcommands = {"sync", "check"}
    if len(argv) >= 1 and argv[0] not in subcommands and not argv[0].startswith("-"):
        argv = ["sync", *argv]

    parser = argparse.ArgumentParser(
        prog=PREFIX,
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    sub = parser.add_subparsers(dest="subcommand", required=True)

    unset_help = (
        "retired key (TOML dotted path) to remove from the target (sync) or report as "
        "drift (check); repeatable"
    )

    p_sync = sub.add_parser("sync", help="merge template into target (atomic write)")
    p_sync.add_argument("template", type=Path)
    p_sync.add_argument("target", type=Path)
    p_sync.add_argument("--unset", action="append", metavar="KEY", default=None, help=unset_help)

    p_check = sub.add_parser("check", help="read-only drift check; emits JSON to stdout")
    p_check.add_argument("template", type=Path)
    p_check.add_argument("target", type=Path)
    p_check.add_argument("--unset", action="append", metavar="KEY", default=None, help=unset_help)

    return parser.parse_args(argv)


def main() -> int:
    args = _parse_args(sys.argv[1:])
    unset_paths = parse_unset_paths(args.unset)
    if args.subcommand == "sync":
        return cmd_sync(args.template, args.target, unset_paths)
    if args.subcommand == "check":
        return cmd_check(args.template, args.target, unset_paths)
    die(f"unknown subcommand: {args.subcommand}")
    return EXIT_ERROR  # unreachable


if __name__ == "__main__":
    sys.exit(main())
