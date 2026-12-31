#!/usr/bin/env bash
# Installs from a private registry over real https, with a local server that
# wants a credential and redirects downloads to another one.
# Usage: GODOT=/path/to/godot bash tests/registry.sh   (needs openssl and python3)
cd "$(dirname "$0")/.." || exit 1
GODOT="${GODOT:-godot}"
repo="$PWD"
work="$(mktemp -d)"
server=""
trap '[ -n "$server" ] && kill "$server" && wait "$server" 2>/dev/null; rm -rf "$work"' EXIT
fail=0
export XDG_DATA_HOME="$work/data"
cache_name="addonkit_registry_test_$$"

ok() { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
expect() { if grep -qF -- "$2" <<<"$out"; then ok "$1"; else bad "$1; got: $out"; fi; }
ak() { out="$("$GODOT" --headless --path "$work/game" -s res://addons/addonkit/cli.gd -- "$@" 2>&1)"; code=$?; }

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=localhost -addext "subjectAltName=DNS:localhost" \
	-keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null || { echo "openssl failed"; exit 1; }
mkdir -p "$work/www" "$work/out" "$work/game/addons"
cp -R "$repo/addons/addonkit" "$work/game/addons/"
cp "$work/cert.pem" "$work/game/cert.pem"
cat > "$work/game/project.godot" <<EOF
config_version=5
[application]
config/name="$cache_name"
config/use_custom_user_dir=true
config/custom_user_dir_name="$cache_name"
[network]
tls/certificate_bundle_override="res://cert.pem"
EOF
python3 "$repo/tests/registry_server.py" "$work/www" "$work/cert.pem" "$work/key.pem" "$work/out" &
server=$!
for _ in $(seq 100); do [ -f "$work/out/ports" ] && break; sleep 0.1; done
read -r reg files < "$work/out/ports" || { echo "the server did not start"; exit 1; }
base="https://localhost:$reg"

python3 - "$work/www" "$base" <<'EOF'
import os, sys, zipfile
www, base = sys.argv[1:]
def pack(name, version, deps=""):
    os.makedirs(f"{www}/{name}", exist_ok=True)
    with zipfile.ZipFile(f"{www}/{name}/{name}-{version}.zip", "w") as z:
        z.writestr(f"addons/{name}/plugin.cfg", f'[plugin]\nname="{name}"\ndescription=""\nauthor=""\nversion="{version}"\nscript="p.gd"\n{deps}')
        z.writestr(f"addons/{name}/p.gd", "@tool\nextends EditorPlugin\n")
pack("base", "1.0.0")
pack("base", "1.1.0")
pack("hud", "2.0.0", f'\n[dependencies]\nbase={{"source": "registry:{base}/base", "version": "^1.0.0"}}\n')
EOF
unset GITHUB_TOKEN ADDONKIT_REGISTRY_TOKENS
ak index "$work/www/hud"; expect "index of hud" "(1 versions)"
ak index "$work/www/base"; expect "index of base" "(2 versions)"

ak add hud "registry:$base/hud"
expect "without a credential it says what to do" "it needs credentials for localhost:$reg"
export ADDONKIT_REGISTRY_TOKENS="other.example=x;localhost:$reg=wrong"
ak add hud "registry:$base/hud"
expect "wrong credential" "wrong credentials"
[ ! -e "$work/game/addonkit.lock" ] && ok "nothing written after the failures" || bad "a failed add wrote a lock"

export ADDONKIT_REGISTRY_TOKENS="localhost:$reg=good-token"
ak add hud "registry:$base/hud"
[ "$code" -eq 0 ] && ok "installed with a token" || bad "add failed: $out"
[ -f "$work/game/addons/hud/plugin.cfg" ] && [ -f "$work/game/addons/base/plugin.cfg" ] && ok "with its dependency" || bad "folders missing"
lock="$(cat "$work/game/addonkit.lock")"
out="$lock"; expect "lock has the registry url" "$base/hud/hud-2.0.0.zip"
if grep -rqE "good-token|signed-secret" "$work/game" --exclude-dir=.godot; then bad "a secret is in the project"; else ok "no secret in the project"; fi

wipe() { rm -rf "$work/game/addons/hud" "$work/game/addons/base"; "$GODOT" --headless --path "$work/game" -s res://wipe.gd >/dev/null 2>&1; }
cat > "$work/game/wipe.gd" <<'EOF'
extends SceneTree
func _init() -> void:
	for f in DirAccess.get_files_at("user://addonkit/cache"):
		DirAccess.remove_absolute("user://addonkit/cache/" + f)
	quit()
EOF
export ADDONKIT_REGISTRY_TOKENS="localhost:$reg=me:pass"
wipe; ak install --frozen
[ "$code" -eq 0 ] && [ -d "$work/game/addons/hud" ] && ok "frozen install with user:password and an empty cache" || bad "frozen install failed: $out"
ak update base; [ "$code" -eq 0 ] || bad "update failed: $out"
out="$(cat "$work/game/addonkit.lock")"; expect "update takes the newest version" "base-1.1.0.zip"

cp "$work/www/base/base-1.0.0.zip" "$work/www/hud/hud-2.0.0.zip"
wipe; ak install --frozen
expect "a replaced file is refused" "checksum mismatch"
rm -f "$work/game/addonkit.lock" "$work/game/addonkit.cfg"; wipe
ak add hud "registry:$base/hud"
[ "$code" -ne 0 ] && [ ! -d "$work/game/addons/hud" ] && ok "also on the first install, from the index" || bad "installed a file that does not match the index"

grep -q '^files .* none$' "$work/out/requests" && ! grep -q '^files .* auth$' "$work/out/requests" \
	&& ok "the file server never got the credential" || bad "credential sent across the redirect"
rm -rf "$HOME/Library/Application Support/$cache_name"
exit $fail
