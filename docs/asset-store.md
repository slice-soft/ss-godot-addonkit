# Publishing addonkit on the Godot Asset Store

Checklist for the author. Researched 2026-11-30 and used for the first submission the same day. Listing: https://store.godotengine.org/asset/slice-soft/addonkit/ (publisher **Slice Soft**). Items marked **[UNVERIFIED]** are still open.

## Context

- The new Godot Asset Store (https://store.godotengine.org, in the docs "Asset Store") replaces the classic Asset Library. The launch post says it is live and "will be fully integrated in Godot 4.7"; the Asset Library "should be considered deprecated" and will become read-only. Source: https://godotengine.org/article/introducing-the-godot-asset-store/
- Assets were **not** migrated automatically. Every author has to upload again. Sources: same blog post; https://docs.godotengine.org/en/4.7/community/asset_store/what_is_asset_store.html
- The store's own pages still say "beta" (https://store.godotengine.org/help/). Bugs and questions go to the godot-asset-store-tracker repository on GitHub.
- Unlike the classic Asset Library, the store **hosts the zip you upload**. There is no repository link plus commit, and no documented GitHub Release integration. The release zip from CI is uploaded by hand.

Official sources used:

- Submitting guide: https://docs.godotengine.org/en/stable/community/asset_store/submitting_to_asset_store.html
- Guidelines: https://store.godotengine.org/guidelines/
- Help and beta limits: https://store.godotengine.org/help/
- Classic flow: https://docs.godotengine.org/en/stable/community/asset_library/submitting_to_assetlib.html

## Verified in the store UI (2026-11-30)

- Thumbnail, featured image and every media image: **16:9**, min 1280x720, max **600 KB**, `.webp` recommended (1920x1080). The featured image falls back to the thumbnail.
- Media takes several images; the video field accepts YouTube or PeerTube only.
- Settings has a documentation URL (we use the README) and an "uses AI generated assets and/or code" checkbox with an explanation field.
- Tags: enter one tag per entry; a comma-separated string becomes a single tag.
- Pricing: free only during the beta; reviews can be disabled; optional donation text and URL.
- After Submit the asset is *Pending* until a moderator reviews it; it can be reverted to draft.
- The media used for 0.1.0 (1920x1080 webp) were generated from a real editor session.

## Store zip (handled by the release workflow)

- **License:** MIT (`LICENSE` at the repo root, copyright Slice Soft). MIT lets anyone use, change and sell the code as long as the copyright notice and license text stay in every copy, which is the attribution requirement. Pick **MIT** on the listing.
- **Layout:** the guidelines say plugin assets "must use the `addons/asset_name/` layout", while the GitHub release zip has `addonkit/` at its root (that is what ss-pipeline's shared `release-godot-addons.yml` produces for every Godot repo, so it is not changed). On every **stable** release, `release.yml` calls ss-pipeline's `publish-godot-asset-store.yml`, which attaches a second asset, `addonkit-v<version>-asset-store.zip`, laid out as `addons/addonkit/...` with `LICENSE` and `README.md` inside and without `.DS_Store`, `__MACOSX`, `.gitignore`, `.gitattributes`. Upload that one. Self-update accepts both layouts.

## Step by step (first publication)

1. Log in on https://store.godotengine.org (GitHub login works).
2. Click **Upload Asset** (top right). Fill in:
   - Publisher: create a new publisher, for example name `Slice Soft`, URL slug `slice-soft`. The publisher is the public name and the slug is part of the URL.
   - Asset Name: `addonkit` (must be unique).
   - Asset URL slug: `addonkit`.
   - Accept the terms of service and press **Continue**.
3. **Settings** tab:
   - Summary and detailed description: adapt from `README.md`. Full English sentences, proper capitalization. It must not be just a link to the repo.
   - Tags: must not equal the asset name, and avoid adding both singular and plural of an existing tag. Suggested: `tool`, `editor`, `plugin`, `dependency manager` (check which tags already exist).
   - Asset type: **Addon** (not Full Project).
   - License: **MIT**, matching the repo's LICENSE.
   - Source code link: https://github.com/slice-soft/ss-godot-addonkit
   - AI usage disclosure: mandatory if AI was used. Check the Godot AI policy decision recorded for this project and disclose accordingly.
4. **Media** tab:
   - Thumbnail: required, **16:9**. Use a cropped screenshot of the dock or a simple recognizable icon. No text-heavy banners, no collages, nothing that implies features addonkit lacks.
   - Screenshots: the dock listing dependencies, the install/update flow, the token setting. Crop to the relevant UI instead of the whole editor.
   - Optional: featured image, YouTube or PeerTube video.
   - If screenshots live in the repo, put them in their own folder with an empty `.gdignore` and keep that folder out of the zip.
5. **Versions** tab: upload `addonkit-v<version>.zip` from the GitHub Release. For each version enter:
   - Version name: `v<version>`, for example `v0.2.0` (the store versions so far use the `v` prefix; keep it consistent).
   - Changelog: paste the release notes for that version from `CHANGELOG.md`. If that section is a single line, expand it into user-facing bullets (what changed for the person installing addons) before pasting.
   - Minimum Godot version: **Godot 4.3** (dropdown). Maximum: **None**.
   - **Stable** checkbox: tick it for stable releases. Versions without it show a warning before download (usable for release candidates later).
   - Additional information: free text, 200 characters max.
   - Max size per version is 1 GB (addonkit is far below).
6. **Pricing** tab: free. Optionally add a donation link. Decide whether to allow reviews (see open questions).
7. **Overview** tab: press **Submit**. The asset enters the review queue and you are notified. If rejected, the reasons are shown and you can fix and resubmit. Most submissions are accepted.
8. Test before submitting: the reviewers reject assets that do not work in the stated Godot version. Install the exact zip into a clean Godot 4.3 project and enable the plugin.

## Publishing an update after each stable release

Only stable releases (not release candidates) go to the store.

1. Merging the stable release-please PR on `main` creates the release `addonkit-v<version>`. The release workflow attaches `addonkit-v<version>-asset-store.zip` and opens an issue "Publish addonkit <version> on the Godot Asset Store" with this checklist and the changelog.
2. Download the `-asset-store.zip` asset; optionally check it opens in a clean Godot 4.3 project.
3. Store, asset management page, **Versions** tab: upload the zip, set the version name, paste the changelog from the issue, set the minimum Godot version (4.3). Close the issue.
4. **Updates are reviewed again** (verified with v0.2.0 on 2026-12-05): after upload the version shows **Pending Approval** while the previous version stays **Published** and keeps being served. Nothing else to do; the new version goes live once approved. Close the issue after uploading, not after approval.
5. The store has no upload API today (its public API v1 is read-only). When one exists, only ss-pipeline's `publish-godot-asset-store.yml` changes (an upload mode instead of the manual issue); this repo's `release.yml` stays the same.

## Classic Asset Library (fallback only)

Deprecated, going read-only, and the new store is where Godot 4.7 will integrate. Not recommended for a new asset. If it is ever needed: account, then submit a form with name, category Addons, Godot version, version, repository host and URL, download commit hash, a square icon of at least 128x128 (for GitHub a `raw.githubusercontent.com` URL), license and description. The download is computed from the commit, so it would give a GitHub source archive with `addons/addonkit/` at its path, not our release zip. Review is manual and takes a few days.

## Open questions for the author

1. Publisher identity: `Slice Soft` organization or a personal account?
2. Allow user reviews and ratings on the listing?
3. AI usage disclosure wording.
4. Should the thumbnail be the dock screenshot or a logo? Need a 16:9 image and 2 to 4 screenshots.
