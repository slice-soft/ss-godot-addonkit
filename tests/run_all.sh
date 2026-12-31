#!/usr/bin/env bash
# Runs every tests/test_*.gd headlessly, then the headless boot and registry checks. Usage: GODOT=/path/to/godot bash tests/run_all.sh
cd "$(dirname "$0")/.." || exit 1
GODOT="${GODOT:-godot}"

if [ ! -d .godot ]; then
	"$GODOT" --headless --path . --import >/dev/null 2>&1 || true
fi

fail=0
summary=""
for f in tests/test_*.gd; do
	name="$(basename "$f")"
	out="$("$GODOT" --headless --path . -s "res://tests/$name" 2>&1)"
	code=$?
	echo "$out"
	last="$(echo "$out" | grep '^RESULT:' | tail -n 1)"
	errs="$(echo "$out" | grep -c -E 'SCRIPT ERROR|Parse Error')"
	if [ "$errs" -gt 0 ]; then
		fail=1
		summary+="$name ... FAILED ($errs SCRIPT ERROR/Parse Error lines in output) ${last:-no RESULT line}"$'\n'
	elif [ $code -ne 0 ] || [[ "$last" != "RESULT: PASS"* ]]; then
		fail=1
		summary+="$name ... FAILED (exit $code) ${last:-no RESULT line}"$'\n'
	else
		summary+="$name ... $last"$'\n'
	fi
done

echo "----- headless boot -----"
if bash tests/headless_boot.sh; then
	summary+="headless_boot.sh ... PASS"$'\n'
else
	fail=1
	summary+="headless_boot.sh ... FAILED"$'\n'
fi

echo "----- registry -----"
if bash tests/registry.sh; then
	summary+="registry.sh ... PASS"$'\n'
else
	fail=1
	summary+="registry.sh ... FAILED"$'\n'
fi

echo "----- summary -----"
printf '%s' "$summary"
exit $fail
