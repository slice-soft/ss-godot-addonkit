# addonkit

addonkit is a dependency manager for Godot addons, written in pure GDScript. It installs addons from GitHub releases or tags, resolves the dependencies those addons declare, and records the exact result in a lockfile. It runs as an editor plugin or headless from the command line.

Status: early (v0). Interfaces may change. Requires Godot 4.3 or newer.

## Install

Get it from the Godot Asset Store: https://store.godotengine.org/asset/slice-soft/addonkit/ (or from Godot 4.7's built-in store). You can also download `addonkit-v<version>.zip` from [GitHub Releases](https://github.com/slice-soft/ss-godot-addonkit/releases) and copy its `addonkit` folder into your project's `addons/` folder. Then enable it under Project Settings > Plugins.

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

## Editor dock

Enable addonkit under Project Settings > Plugins and an **Addons** dock appears (top right). The table lists every addon in `addonkit.cfg` and `addonkit.lock` with its range, locked version and status; a dependency pulled in by another addon shows `via <requester>` as its range. addonkit itself is never listed and cannot be added, updated or removed from the dock.

| Button | What it does |
| --- | --- |
| Install | Install the versions in `addonkit.lock`, resolving whatever is missing (the CLI's `install`). |
| Update all | Move every addon to the newest version its range allows. |
| Outdated | Print the addons that have a newer version to the log. |
| Add | Add an addon from GitHub: name, `github:owner/repo`, a version range and "Adopt" to take over an existing `res://addons/<name>` folder. An empty range means the latest release (`^latest`). |
| Refresh | Reload the table from `addonkit.cfg` and `addonkit.lock`. |
| Update | Update the selected addon. |
| Remove | Remove the selected addon (after a confirmation) and any dependencies nothing else needs. Its plugin is disabled before its folder is deleted. |
| Why? | Show, as a tree, what requires the selected addon. |

Messages and errors go to the log at the bottom of the dock. While a command runs every button is disabled. After each change the editor rescans the filesystem, and the plugins of newly added addons are enabled through the editor.

**Restart bar.** When an update replaces the files of a plugin that is enabled, the running plugin still has the old code loaded. The dock then shows "Restart the editor to load the new version of: ..." with a **Restart editor** button, which saves and restarts the editor. addonkit never restarts the editor on its own.

## Updating addonkit

addonkit is not a dependency in `addonkit.cfg` or `addonkit.lock`; it updates itself separately. The footer of the dock shows the installed version and a **Check for addonkit updates** button. Nothing is fetched until you press it. When a newer release of `slice-soft/ss-godot-addonkit` exists (release candidates are skipped unless you opt in, see below), an **Update addonkit to <version>** button appears; after a confirmation it downloads that release (its `addonkit-v<version>.zip` release asset when there is one, else the tag's source archive) and swaps `res://addons/addonkit` for the new copy, never touching `addonkit.cfg`, `addonkit.lock` or `project.godot`. If the download or the archive is broken, the installed folder stays as it was. Then restart the editor (the restart bar offers it) to load the new code.

The self-update has no checksum to verify against: addonkit is never in `addonkit.lock`, so there is no recorded sha256 for its archive. It relies on downloading over HTTPS from GitHub, and it only installs the archive's `addons/addonkit` folder (a tag's source archive) or, when it has none, its `addonkit` folder (the release asset) when its `plugin.cfg` names `addonkit` at exactly the version you confirmed; anything else is refused and the installed folder is left as it was.

**Release candidates.** By default only stable releases are offered. Tick **Include release candidates** in the dock footer to be offered release candidates too (for example `2.2.0-rc.1` when the newest stable is `2.1.1`; once `2.2.0` itself is out, it outranks its release candidates). Turning it on asks for confirmation: release candidates are previews of the next addonkit version, tested less than stable releases, and may break the dock. Turning it off takes effect at once. The choice is stored in Editor Settings as `addonkit/self_update_include_rc` (default off), on this computer and never in the project.

You can also update by hand: replace the `addons/addonkit` folder with the one from a newer release (or, later, from the Asset Store) and restart the editor.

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

Unauthenticated GitHub API calls are limited to 60 requests per hour; with a token the limit is 5000. The token needs no permissions: [create a classic token with no scopes selected](https://github.com/settings/tokens/new?description=addonkit&scopes=). Then give it to addonkit:

- **Editor:** press the **GitHub token** button in the dock footer (it shows whether a token is set), paste the token and press **Save**; saving an empty field clears it. The dialog also links to GitHub's token page. The token is stored in Editor Settings as `addonkit/github_token` (a password field, also editable under Editor > Editor Settings), in the editor's own settings outside your project, so it is never committed.
- **CLI:** the `GITHUB_TOKEN` environment variable. The dock also falls back to it when the editor setting is empty.

The token is read fresh for every command. addonkit uses it only for GitHub API calls (listing tags and releases): it is only sent with requests whose url starts with `https://api.github.com/`, never with downloads, and is never written into your project. addonkit only fetches `https://` urls.

Private repositories are not supported yet: downloads never carry the token, so a private repo's archive cannot be fetched.

## Tests

```
GODOT=/path/to/godot bash tests/run_all.sh
```

## Releases

Release candidates are cut from the `release` branch (`addonkit-v<version>-rc.N`) and stable releases from `main` (`addonkit-v<version>`). Each release publishes `addonkit-v<version>.zip` on GitHub Releases: an `addonkit/` folder plus this README. Pull requests into `main` and `release` run the test suite on Godot 4.3 and 4.7.2.

## License

MIT, see [LICENSE](LICENSE). Keep the copyright notice and license text in copies of addonkit.
