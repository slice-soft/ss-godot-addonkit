#!/usr/bin/env bash
# Starts the Godot editor headless on a throwaway project with addonkit enabled
# and checks the plugin loads its dock without script errors.
# Usage: GODOT=/path/to/godot bash tests/editor_smoke.sh
# Never touches this repo's project.godot: the project lives in a mktemp dir.
cd "$(dirname "$0")/.." || exit 1
GODOT="${GODOT:-godot}"
FRAMES="${SMOKE_FRAMES:-300}"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/addonkit-smoke.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/addons"
cp -R addons/addonkit "$tmp/addons/addonkit"
cat > "$tmp/project.godot" <<'EOF'
; Engine configuration file.
config_version=5

[application]

config/name="addonkit-smoke"
config/features=PackedStringArray("4.3")

[editor_plugins]

enabled=PackedStringArray("res://addons/addonkit/plugin.cfg")
EOF

# The first start of a fresh project imports it; do that first so the editor
# run below loads the plugin against a ready filesystem.
"$GODOT" --headless --path "$tmp" --import >/dev/null 2>&1 || true

out="$("$GODOT" --headless --editor --path "$tmp" --quit-after "$FRAMES" 2>&1)"
code=$?

fail=0
if [ $code -ne 0 ]; then
	echo "editor_smoke: the editor exited with code $code"
	fail=1
fi
if ! grep -q "addonkit: dock ready" <<<"$out"; then
	echo "editor_smoke: 'addonkit: dock ready' not found in the editor output"
	fail=1
fi
if grep -q -E "SCRIPT ERROR|Parse Error|Failed to load script" <<<"$out"; then
	echo "editor_smoke: script errors in the editor output"
	fail=1
fi
if grep -q -E '^ERROR:.*addonkit' <<<"$out"; then
	echo "editor_smoke: errors mentioning addonkit in the editor output"
	fail=1
fi

if [ $fail -ne 0 ]; then
	echo "----- editor output (exit $code) -----"
	echo "$out"
	echo "editor_smoke: FAIL"
	exit 1
fi
echo "editor_smoke: PASS"
