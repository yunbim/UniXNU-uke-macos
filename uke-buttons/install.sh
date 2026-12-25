#!/bin/bash
# Install UKEButtons.app into /Applications and load its background daemon.
# Usage: sudo ./install.sh /path/to/UKEButtons.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="${1:-}"
if [ -z "$APP" ]; then
  if [ -d "$ROOT/build/UKEButtons.app" ]; then APP="$ROOT/build/UKEButtons.app"; fi
fi
if [ "$(id -u)" -ne 0 ]; then
  echo "请使用 sudo 运行：sudo $0 [UKEButtons.app 路径]" >&2
  exit 1
fi
if [ -z "$APP" ] || [ ! -d "$APP" ]; then
  echo "找不到 UKEButtons.app，请传入从 Release 解压出的 UKEButtons.app 路径" >&2
  exit 1
fi

TARGET_USER="${SUDO_USER:-$(stat -f '%Su' /dev/console)}"
TARGET_UID="$(id -u "$TARGET_USER")"
STAGE="$(mktemp -d /tmp/UKEButtons.install.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/UKEButtons.app"
xattr -dr com.apple.quarantine "$STAGE/UKEButtons.app" 2>/dev/null || true

rm -rf /Applications/UKEButtons.app
ditto "$STAGE/UKEButtons.app" /Applications/UKEButtons.app
chown -R root:wheel /Applications/UKEButtons.app
cp "$ROOT/org.unixnu.uke-buttons.plist" /Library/LaunchAgents/org.unixnu.uke-buttons.plist
chown root:wheel /Library/LaunchAgents/org.unixnu.uke-buttons.plist
chmod 644 /Library/LaunchAgents/org.unixnu.uke-buttons.plist

launchctl bootout "gui/$TARGET_UID/org.unixnu.uke-buttons" 2>/dev/null || true
launchctl bootstrap "gui/$TARGET_UID" /Library/LaunchAgents/org.unixnu.uke-buttons.plist
launchctl kickstart "gui/$TARGET_UID/org.unixnu.uke-buttons"

echo "已安装 /Applications/UKEButtons.app，后台守护已启动（用户 $TARGET_USER）。"
echo "首次全屏截图时请在 系统设置 → 隐私与安全性 → 录屏与系统录音 中允许 UKEButtonsDaemon。"
echo "手动打开 /Applications/UKEButtons.app 可查看按键说明窗口。"