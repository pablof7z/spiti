#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_SCRIPT="$SCRIPT_DIR/spiti-cpu-sampler.py"

DIAG_DIR="$HOME/.spiti/diagnostics"
INSTALLED_SCRIPT="$DIAG_DIR/spiti-cpu-sampler.py"
SAMPLES_DIR="$DIAG_DIR/cpu-samples"
PLIST_PATH="$HOME/Library/LaunchAgents/app.pfer.spiti.cpu-sampler.plist"
LABEL="app.pfer.spiti.cpu-sampler"
UID_NUM="$(id -u)"

mkdir -p "$DIAG_DIR" "$SAMPLES_DIR" "$HOME/Library/LaunchAgents"
install -m 755 "$SOURCE_SCRIPT" "$INSTALLED_SCRIPT"

cat >"$PLIST_PATH" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>EnvironmentVariables</key>
	<dict>
		<key>HOME</key>
		<string>${HOME}</string>
		<key>PATH</key>
		<string>${HOME}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
	</dict>
	<key>KeepAlive</key>
	<true/>
	<key>Label</key>
	<string>${LABEL}</string>
	<key>LowPriorityIO</key>
	<true/>
	<key>ProcessType</key>
	<string>Background</string>
	<key>ProgramArguments</key>
	<array>
		<string>/usr/bin/python3</string>
		<string>${INSTALLED_SCRIPT}</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>StandardErrorPath</key>
	<string>${DIAG_DIR}/cpu-sampler.err.log</string>
	<key>StandardOutPath</key>
	<string>${DIAG_DIR}/cpu-sampler.out.log</string>
	<key>ThrottleInterval</key>
	<integer>10</integer>
	<key>Umask</key>
	<integer>63</integer>
</dict>
</plist>
PLIST

launchctl bootout "gui/${UID_NUM}/${LABEL}" >/dev/null 2>&1 || true
for _ in 1 2 3 4 5; do
    if ! launchctl print "gui/${UID_NUM}/${LABEL}" >/dev/null 2>&1; then
        break
    fi
    sleep 0.5
done
launchctl bootstrap "gui/${UID_NUM}" "$PLIST_PATH"
launchctl kickstart -k "gui/${UID_NUM}/${LABEL}"

echo "Installed and started ${LABEL}"
echo "  script:  ${INSTALLED_SCRIPT}"
echo "  plist:   ${PLIST_PATH}"
echo "  samples: ${SAMPLES_DIR}"
