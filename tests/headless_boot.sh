#!/usr/bin/env bash
# Installs a declared-effects fixture (autoloads, extra paths) into a throwaway
# project with addonkit's core, then boots that project headless and checks the
# registered autoloads run and the extra paths resolve.
# Usage: GODOT=/path/to/godot bash tests/headless_boot.sh
cd "$(dirname "$0")/.." || exit 1
GODOT="${GODOT:-godot}"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/addonkit-boot.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

if [ ! -d .godot ]; then
	"$GODOT" --headless --path . --import >/dev/null 2>&1 || true
fi

setup="$("$GODOT" --headless --path . -s res://tests/boot_fixture.gd -- "$tmp" 2>&1)"
if ! grep -q "^RESULT: PASS" <<<"$setup"; then
	echo "$setup"
	echo "headless_boot: FAIL (fixture install)"
	exit 1
fi

"$GODOT" --headless --path "$tmp" --import >/dev/null 2>&1 || true
out="$("$GODOT" --headless --path "$tmp" --quit-after 10 2>&1)"

fail=0
for marker in "boot-fixture: SaveManager ready" "boot-fixture: GGS ready"; do
	if ! grep -q "$marker" <<<"$out"; then
		echo "headless_boot: missing '$marker' in the boot output"
		fail=1
	fi
done
if grep -q -E "SCRIPT ERROR|Parse Error|Failed to load|Cannot open file" <<<"$out"; then
	echo "headless_boot: errors in the boot output"
	fail=1
fi

if [ $fail -ne 0 ]; then
	echo "----- project.godot -----"
	cat "$tmp/project.godot"
	echo "----- boot output -----"
	echo "$out"
	echo "headless_boot: FAIL"
	exit 1
fi
echo "headless_boot: PASS"
