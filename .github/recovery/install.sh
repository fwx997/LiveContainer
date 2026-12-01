#!/bin/sh
# Prepared from the validated package; no payload download takes place here.
set -eu
umask 077
build='__BUILD__'
ipa_hash='__IPA_SHA256__'
core_hash='__CORE_SHA256__'
state="${SIBOOT_HOME:-$HOME/.siboot}"
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source_ipa="$source_dir/assets/LiveContainer+SideStore+SideInstaller.ipa"
stage=
lock_stage=
child=
lock_owned=0
fail() { printf '%s\n' "$1" >&2; exit 1; }
matches() { [ -f "$1" ] && [ "$(sha256sum "$1" | cut -d ' ' -f 1)" = "$2" ]; }
try_lock() {
  lock_stage=$(mktemp -d "$state/recovery-lock.XXXXXX")
  printf '%s\n' "$$" > "$lock_stage/pid"
  # Publish a populated directory atomically; a killed initializer never
  # leaves an empty active lock. Linux mv -T also replaces an old empty lock.
  if mv -T "$lock_stage" "$state/recovery.lock" 2>/dev/null; then lock_stage=; return 0; fi
  rm -f "$lock_stage/pid"
  rmdir "$lock_stage"
  lock_stage=
  return 1
}
cleanup() {
  if [ -n "$child" ]; then kill "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true; fi
  [ -z "$stage" ] || rm -rf "$stage"
  if [ -n "$lock_stage" ]; then rm -f "$lock_stage/pid"; rmdir "$lock_stage" 2>/dev/null || true; fi
  if [ "$lock_owned" = 1 ]; then rm -f "$state/recovery.lock/pid" "$state/recovery.lock/core.pid"; rmdir "$state/recovery.lock" 2>/dev/null || true; fi
}
trap cleanup 0
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
mkdir -p "$state/bin" "$state/recovery-work"
state=$(CDPATH= cd -- "$state" && pwd)
if ! try_lock; then
  owner=$(cat "$state/recovery.lock/pid" 2>/dev/null || true)
  case "$owner" in ''|*[!0-9]*) fail '另一次安装正在初始化，请稍后重试。' ;; esac
  kill -0 "$owner" 2>/dev/null && fail '另一次安装仍在进行。请在原终端退出后重试。'
  core_pid=$(cat "$state/recovery.lock/core.pid" 2>/dev/null || true)
  case "$core_pid" in ''|*[!0-9]*) ;; *) kill -0 "$core_pid" 2>/dev/null && fail '上一次签名仍在进行，请在原终端退出后重试。' ;; esac
  rm -f "$state/recovery.lock/pid" "$state/recovery.lock/core.pid"
  rmdir "$state/recovery.lock" || fail '无法释放上次安装的锁。'
  try_lock || fail '另一次安装已取得锁，请稍后重试。'
fi
lock_owned=1
printf '%s\n' "$$" > "$state/recovery.lock/pid"
for abandoned in "$state"/recovery-stage.*; do
  [ -d "$abandoned" ] && [ ! -L "$abandoned" ] || continue
  [ -f "$abandoned/.lc-recovery-stage" ] || continue
  rm -rf "$abandoned"
done
matches "$source_ipa" "$ipa_hash" || fail '本地 IPA 校验失败，原缓存已保留。'
stage=$(mktemp -d "$state/recovery-stage.XXXXXX")
printf '%s\n' 'livecontainer-recovery-v1' > "$stage/.lc-recovery-stage"
cp "$source_ipa" "$stage/LiveContainer+SideStore+SideInstaller.ipa"
cp "$source_dir/assets/siboot-aarch64" "$stage/siboot-core" || fail '恢复 ZIP 缺少完整的 BariStore 安装器。'
matches "$stage/siboot-core" "$core_hash" || fail 'BariStore 安装器校验失败。'
matches "$stage/LiveContainer+SideStore+SideInstaller.ipa" "$ipa_hash" || fail 'IPA 缓存校验失败。'
chmod 755 "$stage/siboot-core"
cat > "$stage/runner.sh" <<'RUNNER'
#!/bin/sh
set -eu
umask 077
cache=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
state=$(CDPATH= cd -- "$cache/.." && pwd)
core="$cache/siboot-core"
ipa="$cache/LiveContainer+SideStore+SideInstaller.ipa"
work=
lock_stage=
child=
locked=0
inherited=0
try_lock() {
  lock_stage=$(mktemp -d "$state/recovery-lock.XXXXXX")
  printf '%s\n' "$$" > "$lock_stage/pid"
  if mv -T "$lock_stage" "$state/recovery.lock" 2>/dev/null; then lock_stage=; return 0; fi
  rm -f "$lock_stage/pid"
  rmdir "$lock_stage"
  lock_stage=
  return 1
}
cleanup() {
  if [ -n "$child" ]; then kill "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true; fi
  [ -z "$work" ] || rm -rf "$work"
  if [ -n "$lock_stage" ]; then rm -f "$lock_stage/pid"; rmdir "$lock_stage" 2>/dev/null || true; fi
  if [ "$locked" = 1 ] || [ "$inherited" = 1 ]; then rm -f "$state/recovery.lock/core.pid"; fi
  if [ "$locked" = 1 ]; then rm -f "$state/recovery.lock/pid"; rmdir "$state/recovery.lock" 2>/dev/null || true; fi
}
trap cleanup 0
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
owner=$(cat "$state/recovery.lock/pid" 2>/dev/null || true)
if [ -n "${SIBOOT_RECOVERY_LOCK_PID:-}" ] && [ "$owner" = "$SIBOOT_RECOVERY_LOCK_PID" ] && kill -0 "$owner" 2>/dev/null; then
  inherited=1 # The preparing installer owns this lock while it waits for us.
elif try_lock; then
  locked=1
else
  owner=$(cat "$state/recovery.lock/pid" 2>/dev/null || true)
  case "$owner" in ''|*[!0-9]*) echo '安装正在初始化，请稍后重试。' >&2; exit 1 ;; esac
  kill -0 "$owner" 2>/dev/null && { echo '另一次安装仍在进行。请在原终端退出后重试。' >&2; exit 1; }
  core_pid=$(cat "$state/recovery.lock/core.pid" 2>/dev/null || true)
  case "$core_pid" in ''|*[!0-9]*) ;; *) kill -0 "$core_pid" 2>/dev/null && { echo '上一次签名仍在进行，请在原终端退出后重试。' >&2; exit 1; } ;; esac
  rm -f "$state/recovery.lock/pid" "$state/recovery.lock/core.pid"
  rmdir "$state/recovery.lock"
  try_lock || { echo '另一次安装已取得锁，请稍后重试。' >&2; exit 1; }
  locked=1
fi
if [ "$locked" = 1 ]; then printf '%s\n' "$$" > "$state/recovery.lock/pid"; fi
(cd "$cache" && sha256sum -c SHA256SUMS) || { echo 'BariStore 或 IPA 缓存已损坏。' >&2; exit 1; }
mkdir -p "$state/recovery-work"
# Only our own future signing workspace is managed here.
for old in "$state"/recovery-work/sign.*; do
  [ -d "$old" ] && [ ! -L "$old" ] || continue
  rm -rf "$old"
done
work=$(mktemp -d "$state/recovery-work/sign.XXXXXX")
export TMPDIR="$work"
export BARISTORE_MANAGED_RECOVERY=1
printf '正在用 BariStore 安装三合一 %s\n' '__BUILD__'
if [ -r /dev/tty ] && (: < /dev/tty) 2>/dev/null; then
  "$core" --home "$state" --ipa "$ipa" "$@" < /dev/tty &
else
  "$core" --home "$state" --ipa "$ipa" "$@" <&0 &
fi
child=$!
printf '%s\n' "$child" > "$state/recovery.lock/core.pid"
status=0
wait "$child" || status=$?
child=
exit "$status"
RUNNER
printf '%s  %s\n' "$ipa_hash" 'LiveContainer+SideStore+SideInstaller.ipa' "$core_hash" 'siboot-core' > "$stage/SHA256SUMS"
printf '%s\n' "$build" > "$stage/build.txt"
old="$state/recovery-previous"
if [ -d "$old" ] && [ ! -e "$state/recovery-current" ]; then mv "$old" "$state/recovery-current"; fi
[ ! -e "$old" ] || rm -rf "$old"
if [ -e "$state/recovery-current" ]; then mv "$state/recovery-current" "$old"; fi
if ! mv "$stage" "$state/recovery-current"; then
  [ ! -e "$old" ] || mv "$old" "$state/recovery-current"
  fail '替换恢复缓存失败，已还原原缓存。'
fi
stage=
cat > "$state/bin/siboot.pending" <<'LAUNCHER'
#!/bin/sh
set -eu
launcher=$(readlink -f "$0")
state=$(CDPATH= cd -- "$(dirname -- "$launcher")/.." && pwd)
exec sh "$state/recovery-current/runner.sh" "$@"
LAUNCHER
chmod 755 "$state/bin/siboot.pending"
mv -f "$state/bin/siboot.pending" "$state/bin/siboot"
[ ! -e "$old" ] || rm -rf "$old"
link_dir="${SIBOOT_LINK_DIR-/usr/local/bin}"
cat > "$state/bin/baristore.pending" <<'BARISTORE'
#!/bin/sh
set -eu
launcher=$(readlink -f "$0")
state=$(CDPATH= cd -- "$(dirname -- "$launcher")/.." && pwd)
cache="$state/recovery-current"
if [ "${1:-}" = "--recover" ]; then shift; exec sh "$cache/runner.sh" "$@"; fi
export BARISTORE_MANAGED_RECOVERY=1
if [ "${1:-}" = "update" ]; then
  echo '请通过三合一云端安装命令更新整套恢复包。'
  exit 0
fi
(cd "$cache" && sha256sum -c SHA256SUMS >/dev/null) || { echo 'BariStore 缓存校验失败，请重新运行本地恢复脚本。' >&2; exit 1; }
exec "$cache/siboot-core" "$@"
BARISTORE
chmod 755 "$state/bin/baristore.pending"
mv -f "$state/bin/baristore.pending" "$state/bin/baristore"
if [ -n "$link_dir" ]; then ln -sf "$state/bin/baristore" "$link_dir/baristore" 2>/dev/null || true; fi
if [ -n "$link_dir" ]; then ln -sf "$state/bin/siboot" "$link_dir/siboot" 2>/dev/null || true; fi
printf 'BariStore 本地恢复缓存已就绪（%s）。\n' "$build"
if [ "${SIBOOT_PREPARE_ONLY:-0}" = 1 ]; then exit 0; fi
SIBOOT_RECOVERY_LOCK_PID="$$" sh "$state/bin/siboot" "$@" <&0 &
child=$!
status=0
wait "$child" || status=$?
child=
exit "$status"
