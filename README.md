<p align="center">
  <a href="https://gameforge.abeki.studio/en/#addonkit"><img src="https://raw.githubusercontent.com/slice-soft/ss-godot-addonkit/main/.github/assets/banner.png" alt="addonkit, a dependency manager for Godot addons" width="100%"></a>
</p>

<p align="center">
  <a href="https://github.com/slice-soft/ss-godot-addonkit/actions/workflows/ci.yml"><img src="https://github.com/slice-soft/ss-godot-addonkit/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <img src="https://img.shields.io/badge/Godot-4.3%2B-478cbf?logo=godotengine&logoColor=white" alt="Godot 4.3+">
  <img src="https://img.shields.io/badge/pure-GDScript-355570" alt="Pure GDScript">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/slice-soft/ss-godot-addonkit" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://store.godotengine.org/asset/slice-soft/addonkit/">Asset Store</a> ·
  <a href="https://github.com/slice-soft/ss-godot-addonkit/releases/latest">Download</a> ·
  <a href="https://gameforge.abeki.studio/en/#addonkit">GameForge</a> ·
  <a href="https://discord.gg/fBY3phPJzV">Discord</a>
</p>

# addonkit

addonkit is a dependency manager for Godot addons, written in pure GDScript. It installs addons from GitHub releases or tags, or from your own [registry](#registries), resolves the dependencies those addons declare, and records the exact result in a lockfile. It runs as an editor plugin or headless from the command line.

Status: early (v0). Interfaces may change. Requires Godot 4.3 or newer.

<p align="center">
  <img src="https://raw.githubusercontent.com/slice-soft/ss-godot-addonkit/main/.github/assets/dock.gif" alt="The addonkit dock installs ss-gameforge-toast from GitHub and pulls in its dependency ss-gameforge-singleton" width="800">
</p>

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

`source` is required: `github:<owner>/<repo>`, or `registry:https://<host>/<folder>` (see [Registries](#registries)). `version` is a range (default `*`): `^1.4.0` (or plain `1.4.0`), `~1.4.0`, `=1.4.0`, `*`. Optional keys: `tag_prefix`, `path` (folder inside the zip), `asset` (release asset name to prefer).

An addon can declare its own dependencies in the same format, in a `[dependencies]` section of its `plugin.cfg`. addonkit installs those too, picking the lowest version that satisfies every requester.

### Autoloads and extra paths

Some addons need more than their folder: a global (autoload) registered in `project.godot`, or folders outside `addons/`. Declare them per dependency in `addonkit.cfg`:

```ini
[dependencies]

savekit={
"source": "github:x/savekit",
"version": "^1.2.0",
"autoloads": {"SaveManager": "res://addons/savekit/save_manager.gd"}
}
ggs={
"source": "github:zijcht/godot-game-settings",
"version": "^3.3.0",
"autoloads": {"GGS": "res://addons/ggs/core/global_manager/global_manager.tscn"},
"extra_paths": {
"ggs/components": "managed",
"ggs/scripts": "managed",
"ggs/game_settings": "seed",
"ggs/plugin_settings.tres": "seed"
}
}
```

- `autoloads` maps a name to a script or scene (`.gd`, `.tscn`, `.scn`) inside the addon. addonkit writes it to `[autoload]` in `project.godot` as a singleton and removes it with the addon. A name already registered for something else, or claimed by another addon, is rejected before anything changes.
- `extra_paths` maps a path relative to the archive root (a file or folder, also its destination under `res://`) to a mode. `managed` belongs to the addon: replaced on every install and update, removed with it. `seed` is a template: copied only when it does not exist yet, then it is yours and addonkit never overwrites or removes it. Paths under `addons/`, `.godot/` and the like, and `..` or absolute paths, are rejected.
- A `managed` path whose destination already exists and that addonkit does not manage yet is rejected, so nothing of yours is overwritten. This is likely when you copied `ggs/` into your project by hand before using addonkit: move it away, or take it over with `add <name> <source> --adopt` (its contents are then replaced by the addon's).
- Priority: consumer (`addonkit.cfg`) over author (`plugin.cfg`), per key. If you set `autoloads` or `extra_paths` for an addon, the author's value for that key is ignored completely; `{}` turns it off.
- These keys are only read on entries of your own `addonkit.cfg`, not on transitive dependencies. List a transitive dependency in your manifest to set them.
- Detection: when an addon seems to register an autoload (`add_autoload_singleton` in its plugin script) or uses top-level folders it does not declare, and nothing is declared, the result prints a ready-to-paste `addonkit.cfg` value. Detected items are only suggestions; addonkit never applies them.

### For addon authors

Addons can declare the same things in their `plugin.cfg`, next to `[dependencies]`:

```ini
[autoloads]
SaveManager="save_manager.gd"

[extra_paths]
ggs/components="managed"
ggs/game_settings="seed"
```

An autoload path may be relative to the addon folder (`save_manager.gd` means `res://addons/<name>/save_manager.gd`) or a full `res://` path. Consumers can override or disable either section in their `addonkit.cfg`.

## Editor dock

Enable addonkit under Project Settings > Plugins and an **Addons** dock appears (top right). The table lists every addon in `addonkit.cfg` and `addonkit.lock` with its range, locked version and status; a dependency pulled in by another addon shows `via <requester>` as its range. addonkit itself is never listed and cannot be added, updated or removed from the dock.

| Button | What it does |
| --- | --- |
| Install | Install the versions in `addonkit.lock`, resolving whatever is missing (the CLI's `install`). |
| Update all | Move every addon to the newest version its range allows. |
| Outdated | Print the addons that have a newer version to the log. |
| Add | Add an addon: name, source, a version range and "Adopt" to take over an existing `res://addons/<name>` folder. An empty range means the latest release (`^latest`). |
| Refresh | Reload the table from `addonkit.cfg` and `addonkit.lock`. |
| Update | Update the selected addon. |
| Remove | Remove the selected addon (after a confirmation) and any dependencies nothing else needs. Its plugin is disabled before its folder is deleted. |
| Why? | Show, as a tree, what requires the selected addon. |

Messages and errors go to the log at the bottom of the dock. While a command runs every button is disabled. After each change the editor rescans the filesystem, and the plugins of newly added addons are enabled through the editor.

Declared autoloads are applied through the editor too (not by editing `project.godot` behind its back), in the same order as the CLI, and the log shows each change as `autoload added <name> (<addon>)` or `autoload removed <name> (<addon>)`. Enabling or disabling a plugin runs its code, which may register or remove autoloads of its own; afterwards the dock puts the planned autoloads back and logs each correction (for example `ggs registered autoload GGS on enable; restored ggs.`).

**Restart bar.** When an update replaces the files of a plugin that is enabled, the running plugin still has the old code loaded. The dock then shows "Restart the editor to load the new version of: ..." with a **Restart editor** button, which saves and restarts the editor. addonkit never restarts the editor on its own.

## Updating addonkit

addonkit is not a dependency in `addonkit.cfg` or `addonkit.lock`; it updates itself separately. The footer of the dock shows the installed version and a **Check updates** button. Nothing is fetched until you press it. When a newer release of `slice-soft/ss-godot-addonkit` exists (release candidates are skipped unless you opt in, see below), an **Update to <version>** button appears; after a confirmation it downloads that release (its `addonkit-v<version>.zip` release asset when there is one, else the tag's source archive) and swaps `res://addons/addonkit` for the new copy, never touching `addonkit.cfg`, `addonkit.lock` or `project.godot`. If the download or the archive is broken, the installed folder stays as it was. Then restart the editor (the restart bar offers it) to load the new code.

The self-update has no checksum to verify against: addonkit is never in `addonkit.lock`, so there is no recorded sha256 for its archive. It relies on downloading over HTTPS from GitHub, and it only installs the archive's `addons/addonkit` folder (a tag's source archive) or, when it has none, its `addonkit` folder (the release asset) when its `plugin.cfg` names `addonkit` at exactly the version you confirmed; anything else is refused and the installed folder is left as it was.

**Release candidates.** By default only stable releases are offered. Tick **Include RCs** in the dock footer to be offered release candidates too (for example `2.2.0-rc.1` when the newest stable is `2.1.1`; once `2.2.0` itself is out, it outranks its release candidates). Turning it on asks for confirmation: release candidates are previews of the next addonkit version, tested less than stable releases, and may break the dock. Turning it off takes effect at once. The choice is stored in Editor Settings as `addonkit/self_update_include_rc` (default off), on this computer and never in the project.

You can also update by hand: replace the `addons/addonkit` folder with the one from a newer release (or, later, from the Asset Store) and restart the editor.

## CLI

```
godot --headless -s res://addons/addonkit/cli.gd -- <command>
```

| Command | What it does |
| --- | --- |
| `install [--frozen]` | Install everything in `addonkit.cfg`, following `addonkit.lock` when it is up to date. |
| `add <name> <source> [range] [--adopt]` | Add a dependency (range defaults to `^latest`: the newest release). `--adopt` takes over an addon folder that already exists. |
| `update [name]` | Move one addon, or all, to the newest version their ranges allow. |
| `remove <name>` | Remove an addon and any dependencies nothing else needs. |
| `why <name>` | Show what requires an addon. |
| `outdated` | List locked addons with a newer version: `name current -> wanted` (highest version the range allows), plus `(latest X, outside range R)` when a newer one is out of range. Reads GitHub tags and registry indexes only; downloads no archive. |
| `index <folder> [name]` | Write the `index.json` of a registry folder from its `.zip` files. |
| `help` | Print usage. |

Plugins: addonkit enables the editor plugin of an addon the first time it enters `addonkit.lock` (for example after `add`, or a new dependency). Addons already in the lock, and a folder taken over with `--adopt`, keep whatever enabled state `project.godot` has when they are (re)installed or updated, so a plugin you disabled stays disabled and a fresh clone's `project.godot` is left as committed. Removed addons are dropped from the enabled list. Only the `enabled=` line of `[editor_plugins]` is ever edited.

Exit code is 0 on success and 1 on any error; errors go to stderr as `addonkit: error: ...`.

## Lockfile and CI

`addonkit.lock` records the version, tag, download url, sha256 and requesters of every installed addon. Commit it. `install --frozen` fails instead of changing the lock, so CI gets exactly what you locked:

```
godot --headless -s res://addons/addonkit/cli.gd -- install --frozen
```

A lock entry can also carry `autoloads` (what addonkit registered), `files` (its managed extra paths) and `declared` (the author's metadata). A project that uses autoloads or extra paths needs addonkit 0.2.0 or newer on every machine and in CI: older versions ignore these keys and drop them when they rewrite the lock. `--frozen` fails when the declared effects no longer match the lock.

Upgrading from 0.1.0: consumer metadata in `addonkit.cfg` applies on the next `install`. The author metadata of an addon locked under 0.1.0 is picked up on the next `update <name>`.

## Sharing installs

Off by default. After your first install from the dock, addonkit asks once whether you want to share your installs, so that we know which addons people use. If you do not answer, or say no, nothing is sent. Turn it on or off at any time with **Share installs** in the dock footer (`addonkit/share_installs` in Editor Settings).

When it is on, each install or update made from the dock sends this and nothing else, and the dock log shows it:

```json
{
	"addonkit": "0.3.0",
	"godot": "4.7.2",
	"installs": [{"addon": "my-addon", "source": "github:owner/repo", "version": "1.2.0"}]
}
```

- Only addons from public GitHub repositories. Private repositories and registries are never included.
- No project name, path, user or device identifier.
- The service, `telemetry.abeki.studio`, keeps totals per day: how many installs each version had, not who made them. Your address is used only for a one-minute limit against abuse, and is not stored. The totals are [public](https://telemetry.abeki.studio/stats).
- If the service is slow or down, your install is not affected.
- The CLI never sends anything, so neither does your CI.

## Download cache

Downloaded archives are cached in `user://addonkit/cache` (Godot's per-project user data folder, keyed by the project name), so each version is downloaded once. A cached zip that is corrupt is downloaded again. After every `install`, `add`, `update` or `remove` that writes the lock, the cache is pruned to the archives `addonkit.lock` references. `outdated` downloads no archive.

## GitHub token

Unauthenticated GitHub API calls are limited to 60 requests per hour; with a token the limit is 5000. For public repositories the token needs no permissions: [create a classic token with no scopes selected](https://github.com/settings/tokens/new?description=addonkit&scopes=). Then give it to addonkit:

- **Editor:** press the **Token** button in the dock footer (it shows whether a token is set), paste the token and press **Save**; saving an empty field clears it. The dialog also links to GitHub's token page. The token is stored in Editor Settings as `addonkit/github_token` (a password field, also editable under Editor > Editor Settings), in the editor's own settings outside your project, so it is never committed.
- **CLI:** the `GITHUB_TOKEN` environment variable. The dock also falls back to it when the editor setting is empty.

The token is read fresh for every command. It is only sent with requests whose url starts with `https://api.github.com/`, and is never written into your project. addonkit only fetches `https://` urls.

### Private repositories

A private GitHub repository is declared like any other (`github:<owner>/<repo>`). addonkit needs a token that can read it:

- **Fine-grained token (recommended):** give it access to that repository with the **Contents: read** permission.
- **Classic token:** the `repo` scope. It opens every private repository you can reach, for writing too.

A private archive is downloaded through the GitHub API. GitHub answers with a redirect to a signed address on another host, and addonkit follows it without the token. `addonkit.lock` records the API address and the sha256, never the token or the signed address.

Everyone who installs the project, CI included, needs a token of their own with access. In GitHub Actions the automatic `GITHUB_TOKEN` only reads the repository of the workflow, so store another token as a secret for the rest. Older versions of addonkit cannot install a lock that has private repositories.

## Registries

A registry is a folder on any https server, such as Artifactory, Nexus, Cloudflare R2 or your own. Each addon has its own folder, with its `.zip` files and an `index.json`:

```ini
my-addon={
"source": "registry:https://example.com/godot/my-addon",
"version": "^1.2.0"
}
```

Ranges, dependencies, the lockfile and `--frozen` work as with GitHub. An addon in a registry can depend on addons from GitHub, and the other way around.

### Publish

Put the `.zip` files in a folder named after the addon and run `index`, with an absolute path:

```
godot --headless -s res://addons/addonkit/cli.gd -- index /path/to/my-addon
```

It reads each version from the addon's `plugin.cfg` and writes:

```json
{
	"format": 1,
	"name": "my-addon",
	"versions": {
		"1.2.0": {"file": "my-addon-1.2.0.zip", "sha256": "..."}
	}
}
```

Then upload the folder. For the next release you only need the current `index.json` and the new `.zip`: versions already listed stay. A listed version cannot change, because its sha256 is in other people's lockfiles; publish a new version instead. Upload the `.zip` before the index.

### Credentials

A credential is a token, sent as `Bearer`, or `user:password`, sent as `Basic`. addonkit sends it only to its own host, matched whole and with its port. If the server redirects a download to another host, the credential is left out.

- **Editor:** the **Registries** button in the dock footer. They are stored in Editor Settings as `addonkit/registry_tokens`, never in the project.
- **CLI and CI:** the `ADDONKIT_REGISTRY_TOKENS` environment variable, with `;` between hosts:

```
ADDONKIT_REGISTRY_TOKENS="example.com=my-token;other.example:8443=user:password"
```

The dock reads both; Editor Settings win for the same host. The first install of a version is checked against the sha256 in the index, and later ones against `addonkit.lock`.

This is tested with a local https server, not yet with Artifactory or Nexus themselves. Older versions of addonkit cannot read a project that uses registries.

## Tests

```
GODOT=/path/to/godot bash tests/run_all.sh
```

This also runs `tests/headless_boot.sh`, which installs a fixture with an autoload and extra paths into a throwaway project and boots it headless, and `tests/registry.sh`, which installs from a local https registry (it needs `openssl` and `python3`).

## Releases

Release candidates are cut from the `release` branch (`addonkit-v<version>-rc.N`) and stable releases from `main` (`addonkit-v<version>`). Each release publishes `addonkit-v<version>.zip` on GitHub Releases: an `addonkit/` folder plus this README. Pull requests into `main` and `release` run the test suite on Godot 4.3 and 4.7.2.

## Community

- 💬 **Questions and chat:** [Abeki Studio Discord](https://discord.gg/fBY3phPJzV), channel `#support`
- 🐛 **Bugs, ideas and proposals:** [open an issue](https://github.com/slice-soft/ss-godot-addonkit/issues/new/choose)
- 📜 **Governance:** the rules for every SliceSoft project live in [ss-community](https://github.com/slice-soft/ss-community)

## License

MIT, see [LICENSE](LICENSE). Keep the copyright notice and license text in copies of addonkit.

*Part of [GameForge](https://gameforge.abeki.studio), open source Godot tools by [Abeki Studio](https://abeki.studio). Built by [SliceSoft](https://slicesoft.dev).*
