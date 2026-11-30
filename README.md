# addonkit

addonkit is a dependency manager for Godot addons, written in pure GDScript. It installs addons from GitHub releases or tags, resolves the dependencies those addons declare, and records the exact result in a lockfile. It runs as an editor plugin or headless from the command line.

Status: early (v0). Interfaces may change. Requires Godot 4.3 or newer.

## Install

Asset Library / Asset Store listing will come later. For now, copy `addons/addonkit` into your project's `addons/` folder.

## Manifest

List what your project needs in `res://addonkit.cfg`:

```ini
[dependencies]

ss-gameforge-dialogue={
"source": "github:slice-soft/ss-gameforge-godot",
"version": "^1.4.0"
}
```

`source` is required (`github:<owner>/<repo>`). `version` is a range (default `*`): `^1.4.0` (or plain `1.4.0`), `~1.4.0`, `=1.4.0`, `*`. Optional keys: `tag_prefix`, `path` (folder inside the zip), `asset` (release asset name to prefer).

An addon can declare its own dependencies in the same format, in a `[dependencies]` section of its `plugin.cfg`. addonkit installs those too, picking the lowest version that satisfies every requester.

## CLI

```
godot --headless -s res://addons/addonkit/cli.gd -- <command>
```

| Command | What it does |
| --- | --- |
| `install [--frozen]` | Install everything in `addonkit.cfg`, following `addonkit.lock` when it is up to date. |
| `add <name> <github:owner/repo> [range] [--adopt]` | Add a dependency (range defaults to `^latest`: the newest release). `--adopt` takes over an addon folder that already exists. |
| `update [name]` | Move one addon, or all, to the newest version their ranges allow. |
| `remove <name>` | Remove an addon and any dependencies nothing else needs. |
| `why <name>` | Show what requires an addon. |
| `outdated` | List locked addons with a newer version: `name current -> wanted` (highest version the range allows), plus `(latest X, outside range R)` when a newer one is out of range. Reads GitHub tags only; downloads nothing. |
| `help` | Print usage. |

Plugins: addonkit enables the editor plugin of an addon the first time it enters `addonkit.lock` (for example after `add`, or a new dependency). Addons already in the lock, and a folder taken over with `--adopt`, keep whatever enabled state `project.godot` has when they are (re)installed or updated, so a plugin you disabled stays disabled and a fresh clone's `project.godot` is left as committed. Removed addons are dropped from the enabled list. Only the `enabled=` line of `[editor_plugins]` is ever edited.

Exit code is 0 on success and 1 on any error; errors go to stderr as `addonkit: error: ...`.

## Lockfile and CI

`addonkit.lock` records the version, tag, download url, sha256 and requesters of every installed addon. Commit it. `install --frozen` fails instead of changing the lock, so CI gets exactly what you locked:

```
godot --headless -s res://addons/addonkit/cli.gd -- install --frozen
```

## Download cache

Downloaded archives are cached in `user://addonkit/cache` (Godot's per-project user data folder, keyed by the project name), so each version is downloaded once. A cached zip that is corrupt is downloaded again. After every `install`, `add`, `update` or `remove` that writes the lock, the cache is pruned to the archives `addonkit.lock` references. `outdated` only reads GitHub tag lists and downloads nothing.

## GitHub token

Unauthenticated GitHub API calls are rate limited. Set the `GITHUB_TOKEN` environment variable to raise the limit. addonkit uses it only for GitHub API calls (listing tags and releases); the token is only sent with requests whose url starts with `https://api.github.com/`, never with downloads, and is never stored in your project. addonkit only fetches `https://` urls. An editor setting for the token is coming with the editor dock.

Private repositories are not supported yet: downloads never carry the token, so a private repo's archive cannot be fetched.

## Tests

```
GODOT=/path/to/godot bash tests/run_all.sh
```
