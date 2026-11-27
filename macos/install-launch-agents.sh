#!/bin/bash
# runner の 2 つの slot を LaunchAgent として登録し直す。この script と同じディレクトリの gha-runner-slot.sh を実行する。
# 実行中の job は止まるので、slot が job を実行していないときに使う。
set -euo pipefail

dir=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
source "$dir/lib.sh"
agents=$HOME/Library/LaunchAgents
mkdir -p "$agents"

xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' <<<"$1"; }

# 両方の plist を作って検査してから入れ替え、片方だけ新しい状態で止まらないようにする
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
for slot in 1 2; do
	cat >"$staging/local.gha-runner.$slot.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>local.gha-runner.$slot</string>
	<key>ProgramArguments</key>
	<array>
		<string>$(xml_escape "$GHA_LAUNCHD_BASH")</string>
		<string>$(xml_escape "$dir/gha-runner-slot.sh")</string>
		<string>$slot</string>
	</array>
	<key>EnvironmentVariables</key>
	<dict>
		<key>PATH</key>
		<string>/usr/bin:/bin:/usr/sbin:/sbin</string>
	</dict>
	<key>KeepAlive</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>30</integer>
	<!-- 停止の SIGTERM の後、slot の cleanup (VM の停止と runner の登録の削除) を待つ。macOS 27.2 の launchd は、既定が 5 秒で、60 秒より長い値を 60 秒にする -->
	<key>ExitTimeOut</key>
	<integer>60</integer>
	<!-- 省くと VM の CPU と I/O が絞られる -->
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>StandardOutPath</key>
	<string>$(xml_escape "$HOME/Library/Logs/gha-runner-$slot.log")</string>
	<key>StandardErrorPath</key>
	<string>$(xml_escape "$HOME/Library/Logs/gha-runner-$slot.log")</string>
</dict>
</plist>
EOF
	plutil -lint "$staging/local.gha-runner.$slot.plist" >/dev/null
done

for slot in 1 2; do
	label=local.gha-runner.$slot
	# --wait: 止めた slot の cleanup が、bootstrap した slot の同じ名前の VM を消さないよう、終わるまで待つ
	launchctl bootout --wait "gui/$(id -u)/$label" 2>/dev/null || true
	cp "$staging/$label.plist" "$agents/$label.plist"
	launchctl bootstrap "gui/$(id -u)" "$agents/$label.plist"
	echo "loaded $label"
done
