# addonkit — design

Date: 2026-11-30
Status: approved

## Intent

Godot has no dependency manager. To use an addon, people copy its folder by hand into
`res://addons/`, and nothing records which version they have or which other addons it
needs. The Asset Library and the new Asset Store cannot declare dependencies, and the
engine proposals about this ([#142], [#1205], [#8780]) have been open for years.

addonkit is a dependency manager for Godot addons that lives **inside the editor**.
Install it once from the Asset Store. From then on it installs, updates and removes the
project's addons from GitHub, resolves dependencies and subdependencies, and writes a
lockfile so every machine and every CI run gets the same files.

The long-term goal is for the dependency format to become **standard in Godot**. The
path there: use it in real projects (starting with gameforge), then bring the format and
the evidence to proposals #142 and #1205. The engine work and those conversations are
done by the author personally. Godot's contribution policy forbids AI-authored code and
AI-written discussion text, so this repository is the place where AI help is fine.

### Why not the existing tools

| Tool | Gap addonkit fills |
|---|---|
| GodotEnv (C#, ★588) | Requires the .NET SDK and runs only in the terminal. Its flat-graph dependency resolution is good, so study it. |
| gd-plug (GDScript, ★304) | Requires git. No subdependencies, no semver ranges, no checksummed lockfile. |
| ggg, godam, gdt, gpm… | Small or abandoned CLIs in Rust, Python or Go. |

No existing tool combines:
1. all of it inside the editor
2. no external requirements (no git, .NET or Python)
3. subdependencies with semver and a sha256 lockfile
4. a format designed to be proposed upstream

## Goals

- Pure GDScript editor plugin with no external binaries. It runs anywhere Godot runs.
- Packages come from **GitHub**: release assets first, tag archives as the fallback.
- **Any existing GitHub addon** can be installed. **Subdependencies** are resolved only
  for addons that declare them in the addonkit format (see "Decisions").
- Flat resolution: exactly one version of each addon, because everything lives at
  `res://addons/<name>/`. Conflicts produce a clear error and never a silent pick.
- `addonkit.lock` stores the exact version, the download URL and a sha256 for each addon.
- A headless entry point for CI that does the same as the dock.
- Monorepos work. Several addons in one repo with per-component tags, the way
  gameforge does it (`ss-gameforge-dialogue-v1.4.0`).
- Turns enabled addons on in `project.godot` (`editor_plugins/enabled`).

## Non-goals (v1)

- The Asset Store or the Asset Library **as a package source**. addonkit itself is
  published there, but it installs only from GitHub in v1.
- Managing Godot versions (GodotEnv already does this).
- Any special handling for GDExtension binaries or C# addons beyond copying their files.
- Private registries or a hosted index.
- Nested or side-by-side versions of the same addon.

## Anti-goals (a failure even if it "works")

- Touching anything outside `res://addons/<managed>/`, `res://addonkit.cfg`,
  `res://addonkit.lock` and the plugin list in `project.godot`.
- Silently overwriting an addon folder that addonkit does not manage.
- Needing a terminal, git or any tool the user has to install.
- An install that leaves a half-written addon after a failed download.
- Storing a GitHub token anywhere inside the project.

## Decisions

### Manifest: `res://addonkit.cfg`

The manifest uses Godot's `ConfigFile` format, the same INI style as `plugin.cfg` and
`project.godot`. Godot users already read it, and the engine parses it with no extra code.

```ini
[dependencies]
ss-gameforge-dialogue={"source": "github:slice-soft/ss-gameforge-godot", "version": "^1.4.0"}
gut={"source": "github:bitwes/Gut", "version": "^9.3.0"}
```

- The key is the addon name, which is also the folder name under `res://addons/`.
- `source` is `github:<owner>/<repo>`. The prefix leaves room for other sources later.
- `version` is a semver range. It supports `^1.4.0` (the default when written as plain
  `1.4.0`), `~1.4.0` and the exact `=1.4.0`.
- Optional keys:
  - `tag_prefix` (default: auto, see Tags)
  - `path`: where the addon sits inside the archive (default: auto, see Locate)
  - `asset`: a glob for the release asset (default: auto)

### Declaring dependencies: a `[dependencies]` section in `plugin.cfg`

An addon declares its own dependencies in its `plugin.cfg`, using the same syntax as the
manifest:

```ini
[plugin]
name="GameForge Dialogue"
...

[dependencies]
ss-gameforge-event-bus={"source": "github:slice-soft/ss-gameforge-godot", "version": "^0.1.0"}
```

`plugin.cfg` is the file Godot already reads for every addon, so this is the most
natural thing to propose upstream. A comment on #142 from August 2026 suggests the same
idea. Addons without the section install fine and simply bring no subdependencies.

### Lockfile: `res://addonkit.lock`

The lockfile is a `ConfigFile` with one section per addon:

```ini
[ss-gameforge-dialogue]
version="1.4.0"
source="github:slice-soft/ss-gameforge-godot"
tag="ss-gameforge-dialogue-v1.4.0"
url="https://github.com/slice-soft/ss-gameforge-godot/releases/download/ss-gameforge-dialogue-v1.4.0/ss-gameforge-dialogue-v1.4.0.zip"
sha256="…"
path="ss-gameforge-dialogue"
requested_by=["<root>"]
```

The lockfile is committed. `install` follows it exactly. `install --frozen` (for CI)
fails if the manifest and the lockfile disagree, or if a checksum differs.

### Resolution: minimal version selection (as in Go modules)

- Each requirement is a range. Every addon gets **the highest of the minimums**
  that are asked of it, and that version must satisfy every range. If it does not
  (for example, `^1.x` and `^2.x` of the same addon), resolution fails and the message
  names both requesters.
- Choosing a version does not depend on what is newest on GitHub today, so
  `install` with no lockfile gives the same result tomorrow. Only `update` moves to
  newer versions, and it picks the highest version inside the range.
- Resolution walks the graph breadth-first. Fetching an addon's `plugin.cfg` reveals its
  dependencies. Cycles are allowed and handled with a visited set.

### Tags and versions

- addonkit lists the repository's tags through the GitHub API, using the `/tags`
  endpoint with pagination.
- **Tag prefix, auto mode:** it first tries `<name>-v` (the monorepo convention used
  by gameforge and release-please), then `v`, then a bare version. An explicit
  `tag_prefix` overrides auto mode.
- Prerelease tags (`-rc.1`) are ignored unless the range names a prerelease itself.

### Download and locate

1. If the tag has a GitHub release, use a `.zip` asset that matches `asset`, or else
   an asset named `<name>*.zip`.
2. Otherwise use the tag archive from `codeload.github.com/<owner>/<repo>/zip/refs/tags/<tag>`.
3. **Locate** the addon inside the zip: use `path` if it is set. Otherwise look for
   `plugin.cfg` in `addons/<name>/`, then `<name>/`, then the archive root, whose
   top-level folder is usually `<repo>-<tag>/`. If more than one candidate matches, or
   none does, fail with an error that lists what was found.
4. Extract into a staging folder (`user://addonkit/staging/`). Verify the sha256 of the
   downloaded zip, reject entries that would escape the target folder (zip-slip), then
   swap the result into `res://addons/<name>/`. Keep the old folder until the swap
   succeeds.

### Ownership and safety

- addonkit only manages folders listed in the lockfile. If `res://addons/<name>/`
  already exists and is not in the lockfile, `add` stops with an error unless `--adopt`
  is passed. With `--adopt`, the existing files are replaced by the downloaded version.
- Removing an addon deletes its folder only when no remaining addon still needs it.

### GitHub API limits and tokens

Unauthenticated requests are limited to 60 per hour. The token comes from
`EditorSettings` (`addonkit/github_token`) or from the `GITHUB_TOKEN` environment
variable in headless mode. It is never written into the project. To save requests,
tag lists are cached per run.

### Surfaces

- **Editor dock "Addons"** shows the dependency table (name, requested range, locked
  version, status). It has Add (source and range), Update, Update all, Remove, a
  "Why is this installed?" tree, and an error view for conflicts. After changes it
  enables the new plugins and asks the user to reload when needed.
- **Headless**: `godot --headless -s res://addons/addonkit/cli.gd -- <cmd>`. The
  commands are `install [--frozen]`, `add <name> <source> [range]`, `update [name]`,
  `remove <name>`, `why <name>` and `outdated`. Exit code is 0 on success and not 0
  on any error, so CI can rely on it.
- The dock and the CLI call the same core. The core never touches the editor UI.

### Architecture (core is UI-free and testable offline)

| Unit | Responsibility |
|---|---|
| `semver.gd` | Parse versions and ranges, compare, check whether a version satisfies a range. |
| `manifest.gd` / `lockfile.gd` | Read and write `addonkit.cfg`, `addonkit.lock` and `plugin.cfg` `[dependencies]`. |
| `source_github.gd` | List tags, find the release asset, build download URLs. The HTTP layer goes through a `Fetcher` interface. |
| `fetcher.gd` | Real HTTP fetcher (HTTPRequest/HTTPClient) and a fake one that serves fixtures in tests. |
| `archive.gd` | Read the zip (`ZIPReader`), locate the addon, extract safely, compute sha256 (`HashingContext`). |
| `resolver.gd` | Minimal version selection over the graph, with conflict reports. |
| `installer.gd` | Staging, swap, remove, ownership checks, enabling plugins. |
| `cli.gd` | Headless entry point. |
| `dock/` | The editor UI. |

### Godot version

Minimum Godot **4.3**, where `ZIPReader` and `HashingContext` are stable. CI tests
4.3 and the latest stable release. *(Builder's call: can be raised if a needed API
turns out to be newer.)*

### Repository and release

- The repository is `slice-soft/ss-godot-addonkit`. It is public and uses the rc flow:
  feature PR → `release` (rc prereleases) → `main` (stable).
- The repo layout matches gameforge: the addon lives at
  `addons/addonkit/`, with `plugin.cfg` versioned by release-please, and the tests run
  headless on SceneTree scripts. The release zip is built with ss-pipeline's
  `release-godot-addons.yml`.
- The Asset Store listing is published by hand after each stable release, until the
  store's upload process is clear. Working out that process is a v1 deliverable,
  because the author has not managed to publish there yet.

## Approaches considered

1. **Go CLI.** Fastest to build, and the author knows Go. It can never ship inside
   Godot, and many CLIs already exist without catching on. Rejected.
2. **Fork the engine and write it in C++ right away.** This is the only way to end up
   "inside Godot". But it needs maintainer consensus first. New contributors cannot
   submit features without permission, AI-written code is banned, and the author does
   not want to work in C++ now. Deferred: it is the long-term step once the format is
   proven.
3. **GDScript editor plugin + an open format (chosen).** It is useful to Godot users
   from day one, needs no tools, and creates the real-world evidence the upstream
   proposal needs. It costs more than Go at first.

Within the chosen approach, two v1 scopes were weighed:
- install only addons that adopt the format
- install any GitHub addon

The chosen middle ground: **install any GitHub addon, resolve subdependencies only for
those that declare them.** It is useful from day one and gives authors a reason to
adopt the format.

## First real use case

gameforge:
1. Add a `[dependencies]` section to the gameforge addons that need it, after checking
   which of them actually use another one.
2. Install `ss-gameforge-dialogue` into an empty project and confirm everything it
   depends on comes along.

This is a separate PR in ss-gameforge-godot.

## Left to the builder

- Internal names, file layout inside `addons/addonkit/`, and the dock's look. Keep it
  consistent with the Godot editor.
- Exact error message wording. Each message names the addon, the requesters and the
  next step.
- Which GitHub endpoints to use (`/tags` vs `/git/matching-refs`), as long as the
  number of requests stays small.

[#142]: https://github.com/godotengine/godot-proposals/issues/142
[#1205]: https://github.com/godotengine/godot-proposals/issues/1205
[#8780]: https://github.com/godotengine/godot-proposals/issues/8780
