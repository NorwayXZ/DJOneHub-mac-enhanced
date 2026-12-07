#!/bin/zsh
set -eu
UID_NUM=$(id -u)
DATA_DIR="$HOME/Library/Application Support/DJOneHub"
LOGS_DIR="$HOME/Library/Logs/DJOneHub"

echo "即将卸载 DJOneHub 应用程序和开机自启后台服务。"
printf "确认卸载 DJOneHub？[y/N] "
read -r CONFIRM_UNINSTALL
case "$CONFIRM_UNINSTALL" in
  y|Y|yes|YES) ;;
  *)
    echo "已取消卸载。"
    exit 0
    ;;
esac

echo "正在停止并移除 DJOneHub 服务..."
launchctl bootout "gui/$UID_NUM/com.jamie.djonehub" >/dev/null 2>&1 || true
launchctl bootout "gui/$UID_NUM/com.jamie.djonehub-notifier" >/dev/null 2>&1 || true
rm -f "$HOME/Library/LaunchAgents/com.jamie.djonehub.plist" "$HOME/Library/LaunchAgents/com.jamie.djonehub-notifier.plist"
rm -rf /Applications/DJOneHub.app
rm -rf "$DATA_DIR/runtime" "$DATA_DIR/notifier"

echo
echo "以下目录包含个人配置、IP 历史、朋友共享账号、日志和界面偏好："
echo "  - $DATA_DIR"
echo "  - $LOGS_DIR"
echo "  - com.jamie.djonehub.notifier 偏好设置"
printf "是否一并彻底删除所有用户数据、日志和偏好设置？[y/N] "
read -r CONFIRM_WIPE
case "$CONFIRM_WIPE" in
  y|Y|yes|YES)
    rm -rf "$DATA_DIR" "$LOGS_DIR"
    defaults delete com.jamie.djonehub.notifier >/dev/null 2>&1 || true
    echo "已清除用户数据、日志和偏好设置。"
    ;;
  *)
    echo "已保留用户数据和日志。"
    ;;
esac

echo "卸载完成。"
sleep 1
