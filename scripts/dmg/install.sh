#!/bin/zsh
# 由 DJOneHub.app 的安装入口调用：install.sh <DJOneHub.app 路径>
# 把 App 内置的后端运行时和 App 本身装到用户目录，并注册开机自启。
set -eu
SRC_APP="$1"

DEST="$HOME/Library/Application Support/DJOneHub"
RUNTIME="$DEST/runtime"
NOTIFIER_DIR="$DEST/notifier"
NOTIFIER_APP="$NOTIFIER_DIR/DJOneHubNotifier.app"
AGENTS="$HOME/Library/LaunchAgents"
LOGS="$HOME/Library/Logs/DJOneHub"
UID_NUM=$(id -u)
MULTI_MODULE=0
if /usr/libexec/PlistBuddy -c 'Print :ProgramArguments' "$AGENTS/com.jamie.djonehub.plist" 2>/dev/null | /usr/bin/grep -Eq '^[[:space:]]*--?multi-module(=true)?[[:space:]]*$'; then
  MULTI_MODULE=1
fi

echo "DJOneHub 安装：$SRC_APP -> $DEST"

# 1. 停止旧的服务与通知助手
launchctl bootout "gui/$UID_NUM/com.jamie.djonehub" >/dev/null 2>&1 || true
launchctl bootout "gui/$UID_NUM/com.jamie.djonehub-notifier" >/dev/null 2>&1 || true
# bootout returns before launchd has removed the service; bootstrapping too
# early fails with "5: Input/output error", so wait for both to be gone.
i=0
while [ "$i" -lt 50 ]; do
  launchctl print "gui/$UID_NUM/com.jamie.djonehub" >/dev/null 2>&1 || \
    launchctl print "gui/$UID_NUM/com.jamie.djonehub-notifier" >/dev/null 2>&1 || break
  sleep 0.2
  i=$((i + 1))
done

# 2. 复制主程序与运行库（先拷到临时目录再原子替换，避免拷贝失败后旧版丢失）
mkdir -p "$DEST" "$NOTIFIER_DIR"
RUNTIME_STAGE="${RUNTIME}.new.$$"
RUNTIME_OLD="${RUNTIME}.old.$$"
rm -rf "$RUNTIME_STAGE" "$RUNTIME_OLD"
mkdir -p "$RUNTIME_STAGE"
ditto --norsrc --noextattr --noqtn --noacl "$SRC_APP/Contents/Resources/djonehub" "$RUNTIME_STAGE"
chmod 755 "$RUNTIME_STAGE/djonehub" "$RUNTIME_STAGE/bin/djonehub-macos" "$RUNTIME_STAGE/lib/libusb-1.0.0.dylib"
if [ -e "$RUNTIME" ]; then
  mv "$RUNTIME" "$RUNTIME_OLD"
fi
if mv "$RUNTIME_STAGE" "$RUNTIME"; then
  rm -rf "$RUNTIME_OLD"
else
  if [ -e "$RUNTIME_OLD" ]; then
    mv "$RUNTIME_OLD" "$RUNTIME" || true
  fi
  rm -rf "$RUNTIME_STAGE"
  exit 1
fi

# 3. 复制通知助手（优先使用内置独立签名的轻量 DJOneHubNotifier.app，既保持代码签名完整又避免重复占用 ~30 MB）
NOTIFIER_STAGE="${NOTIFIER_APP}.new.$$"
NOTIFIER_OLD="${NOTIFIER_APP}.old.$$"
rm -rf "$NOTIFIER_STAGE" "$NOTIFIER_OLD"
if [ -d "$SRC_APP/Contents/Resources/DJOneHubNotifier.app" ]; then
  ditto --norsrc --noextattr --noqtn --noacl "$SRC_APP/Contents/Resources/DJOneHubNotifier.app" "$NOTIFIER_STAGE"
else
  ditto --norsrc --noextattr --noqtn --noacl "$SRC_APP" "$NOTIFIER_STAGE"
fi
/usr/bin/xattr -cr "$NOTIFIER_STAGE" >/dev/null 2>&1 || true
if [ -e "$NOTIFIER_APP" ]; then
  mv "$NOTIFIER_APP" "$NOTIFIER_OLD"
fi
if mv "$NOTIFIER_STAGE" "$NOTIFIER_APP"; then
  rm -rf "$NOTIFIER_OLD"
else
  if [ -e "$NOTIFIER_OLD" ]; then
    mv "$NOTIFIER_OLD" "$NOTIFIER_APP" || true
  fi
  rm -rf "$NOTIFIER_STAGE"
  exit 1
fi

# 4. 准备日志目录与权限，使用 plutil 安全写入 LaunchAgent plist（避免路径 XML 转义问题）
mkdir -p "$AGENTS" "$LOGS"
chmod 700 "$LOGS"
for logfile in "$LOGS/launchd.log" "$LOGS/notifier.log" "$LOGS/install.log"; do
  [ -e "$logfile" ] || touch "$logfile"
  chmod 600 "$logfile"
done

DAEMON_PLIST_STAGE="$AGENTS/com.jamie.djonehub.plist.new.$$"
rm -f "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -create xml1 "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert Label -string "com.jamie.djonehub" "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert ProgramArguments -array "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert ProgramArguments.0 -string "$RUNTIME/bin/djonehub-macos" "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert ProgramArguments.1 -string "-listen" "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert ProgramArguments.2 -string "127.0.0.1:7575" "$DAEMON_PLIST_STAGE"
if [ "$MULTI_MODULE" -eq 1 ]; then
  /usr/bin/plutil -insert ProgramArguments.3 -string "--multi-module" "$DAEMON_PLIST_STAGE"
fi
/usr/bin/plutil -insert RunAtLoad -bool true "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert KeepAlive -bool true "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert ThrottleInterval -integer 5 "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert ProcessType -string "Standard" "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert StandardOutPath -string "$LOGS/launchd.log" "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert StandardErrorPath -string "$LOGS/launchd.log" "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -insert WorkingDirectory -string "$RUNTIME" "$DAEMON_PLIST_STAGE"
/usr/bin/plutil -lint "$DAEMON_PLIST_STAGE" >/dev/null
chmod 644 "$DAEMON_PLIST_STAGE"
mv -f "$DAEMON_PLIST_STAGE" "$AGENTS/com.jamie.djonehub.plist"

NOTIFIER_PLIST_STAGE="$AGENTS/com.jamie.djonehub-notifier.plist.new.$$"
rm -f "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -create xml1 "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -insert Label -string "com.jamie.djonehub-notifier" "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -insert ProgramArguments -array "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -insert ProgramArguments.0 -string "$NOTIFIER_APP/Contents/MacOS/DJOneHubNotifier" "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -insert RunAtLoad -bool true "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -insert KeepAlive -bool true "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -insert ProcessType -string "Interactive" "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -insert ThrottleInterval -integer 10 "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -insert StandardOutPath -string "$LOGS/notifier.log" "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -insert StandardErrorPath -string "$LOGS/notifier.log" "$NOTIFIER_PLIST_STAGE"
/usr/bin/plutil -lint "$NOTIFIER_PLIST_STAGE" >/dev/null
chmod 644 "$NOTIFIER_PLIST_STAGE"
mv -f "$NOTIFIER_PLIST_STAGE" "$AGENTS/com.jamie.djonehub-notifier.plist"

bootstrap() {
  j=0
  while [ "$j" -lt 10 ]; do
    launchctl bootstrap "gui/$UID_NUM" "$AGENTS/$1.plist" 2>/dev/null && return 0
    launchctl print "gui/$UID_NUM/$1" >/dev/null 2>&1 && return 0
    sleep 0.5
    j=$((j + 1))
  done
  launchctl bootstrap "gui/$UID_NUM" "$AGENTS/$1.plist"
}
bootstrap com.jamie.djonehub
bootstrap com.jamie.djonehub-notifier

# 5. 等待服务就绪并打开控制台
k=0
while [ "$k" -lt 150 ]; do
  if curl -fsS --max-time 1 http://127.0.0.1:7575/ >/dev/null 2>&1; then
    open "$NOTIFIER_APP" --args --show-window
    echo "安装完成"
    exit 0
  fi
  sleep 0.2
  k=$((k + 1))
done
echo "后台服务未能就绪，请查看 $LOGS/launchd.log" >&2
exit 1
