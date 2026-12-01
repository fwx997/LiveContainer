#!/bin/sh
# Synchronize one verified local recovery kit, then install from it.
set -eu
umask 077
BASE="${SIBOOT_BASE:-__SIBOOT_PRIMARY__}"
MIRRORS="${SIBOOT_MIRRORS-__SIBOOT_SECONDARY__}"
EXPECTED='__SIBOOT_PACKAGE_SHA256__'
ENTRY_EXPECTED='__SIBOOT_LOCAL_ENTRY_SHA256__'
IPA_EXPECTED='__SIBOOT_IPA_SHA256__'
INSTALLER_EXPECTED='__SIBOOT_INSTALLER_SHA256__'
CORE_EXPECTED='__SIBOOT_CORE_SHA256__'
BUILD='__SIBOOT_BUILD__'
ARCHIVE='LiveContainer-triple-local.zip'
PACKAGE_DIR="${SIBOOT_PACKAGE_DIR:-/var/minis/mounts/livecontainer}"
RETRIES="${SIBOOT_RETRIES:-3}"
RETRY_DELAY="${SIBOOT_RETRY_DELAY:-2}"
stage=
locked=0
fail() { printf '%s\n' "$1" >&2; exit 1; }
cleanup() {
  [ -z "$stage" ] || rm -rf "$stage"
  if [ "$locked" = 1 ]; then rm -f "$PACKAGE_DIR/.livecontainer-write-lock/owner.json"; rmdir "$PACKAGE_DIR/.livecontainer-write-lock" 2>/dev/null || true; fi
}
trap cleanup 0
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
case "$(uname -m)" in aarch64|arm64) ;; *) fail '请在 iPhone 或 iPad 的 Open Minis 终端中运行。' ;; esac
case "$RETRIES:$RETRY_DELAY" in [1-9]:[0-9]) ;; *) fail '重试参数有误。' ;; esac
command -v sha256sum >/dev/null 2>&1 || fail '终端缺少 sha256sum。'
command -v unzip >/dev/null 2>&1 || fail '终端缺少 unzip。'
[ -d "$PACKAGE_DIR" ] || fail '请先在 Open Minis 中挂载 livecontainer 文件夹，或将 SIBOOT_PACKAGE_DIR 指向已挂载的目录。'
PACKAGE_DIR=$(CDPATH= cd -- "$PACKAGE_DIR" && pwd)
mkdir "$PACKAGE_DIR/.livecontainer-write-lock" 2>/dev/null || fail '另一次保存正在进行。如果已确认上次保存中断，可移除该文件夹中的 .livecontainer-write-lock 后重试。'
locked=1
printf '{"kind":"cloud","pid":%s,"createdAt":%s}\n' "$$" "$(date +%s)" > "$PACKAGE_DIR/.livecontainer-write-lock/owner.json"
matches() { [ -f "$1" ] && [ "$(sha256sum "$1" | cut -d ' ' -f 1)" = "$2" ]; }
fetch() {
  case "$1" in https://*|http://127.0.0.1:*/*) ;; *) fail '请使用 HTTPS 镜像地址。' ;; esac
  if command -v curl >/dev/null 2>&1; then
    curl -fL --connect-timeout 10 --max-time 300 --speed-time 30 --speed-limit 1024 --output "$stage/$ARCHIVE" "$1"
  else
    wget -T 30 -O "$stage/$ARCHIVE" "$1"
  fi
}
download() {
  for origin in "$BASE" $MIRRORS; do
    attempt=1
    while [ "$attempt" -le "$RETRIES" ]; do
      printf '正在下载版本 %s，第 %s/%s 次尝试\n' "$BUILD" "$attempt" "$RETRIES"
      if fetch "${origin%/}/$ARCHIVE" && matches "$stage/$ARCHIVE" "$EXPECTED"; then return 0; fi
      attempt=$((attempt + 1))
      [ "$attempt" -gt "$RETRIES" ] || sleep "$RETRY_DELAY"
    done
  done
  return 1
}
verified_local_zip() {
  [ -f "$PACKAGE_DIR/$ARCHIVE" ] || return 1
  cp "$PACKAGE_DIR/$ARCHIVE" "$stage/$ARCHIVE" || return 1
  unzip -p "$stage/$ARCHIVE" 'siboot-local/assets/LiveContainer+SideStore+SideInstaller.ipa' > "$stage/local-ipa" || return 1
  unzip -p "$stage/$ARCHIVE" siboot-local/install.sh > "$stage/local-installer" || return 1
  unzip -p "$stage/$ARCHIVE" siboot-local/install-local.sh > "$stage/local-entry" || return 1
  unzip -p "$stage/$ARCHIVE" siboot-local/assets/siboot-aarch64 > "$stage/local-core" || return 1
  matches "$stage/local-ipa" "$IPA_EXPECTED" && matches "$stage/local-installer" "$INSTALLER_EXPECTED" && matches "$stage/local-entry" "$ENTRY_EXPECTED" && matches "$stage/local-core" "$CORE_EXPECTED"
}
stage="$PACKAGE_DIR/.livecontainer-pending-cloud"
[ ! -L "$stage" ] || fail '临时恢复目录不能是符号链接。'
[ ! -e "$stage" ] || rm -rf "$stage"
mkdir "$stage"
if matches "$PACKAGE_DIR/$ARCHIVE" "$EXPECTED"; then
  archive="$PACKAGE_DIR/$ARCHIVE"
  printf '%s\n' '已复用校验通过的本地 ZIP。'
elif verified_local_zip; then
  archive="$stage/$ARCHIVE"
  printf '%s\n' '已复用本地保存的 IPA 和匹配的安装器。'
elif [ -n "${SIBOOT_ARCHIVE:-}" ]; then
  matches "$SIBOOT_ARCHIVE" "$EXPECTED" || fail '所选本地 ZIP 与本次更新不匹配。'
  cp "$SIBOOT_ARCHIVE" "$stage/$ARCHIVE"
  archive="$stage/$ARCHIVE"
else
  download || fail '未能下载有效更新包，原恢复包已保留。'
  archive="$stage/$ARCHIVE"
fi
unzip -p "$archive" siboot-local/install-local.sh > "$stage/install-local.sh" || fail '恢复包缺少本地入口脚本。'
matches "$stage/install-local.sh" "$ENTRY_EXPECTED" || fail '本地入口脚本校验失败。'
if [ ! -f "$PACKAGE_DIR/install-local.sh" ]; then mv "$stage/install-local.sh" "$PACKAGE_DIR/install-local.sh"; fi
# The ZIP is the commit point: the local entry reads only this complete file.
if [ "$archive" != "$PACKAGE_DIR/$ARCHIVE" ]; then mv -f "$archive" "$PACKAGE_DIR/$ARCHIVE"; fi
printf '版本 %s 已保存到 %s\n' "$BUILD" "$PACKAGE_DIR"
cleanup
stage=
locked=0
exec sh "$PACKAGE_DIR/install-local.sh" "$@"
