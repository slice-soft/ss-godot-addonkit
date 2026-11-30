# Publishing addonkit on the Godot Asset Store

Checklist for the author. Researched 2026-11-30. Items marked **[UNVERIFIED]** could not be confirmed from official pages and must be checked in the store UI.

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

## Blocking issues before the first upload

1. **No LICENSE file in the repo.** The guidelines require a license file with the license text and a copyright statement (year(s) and holder), shipped inside the downloaded asset, and the license chosen on the listing must match it. Decide the license, add `LICENSE` (or `LICENSE.md`), and include it in the zip. Recommended: also copy it inside `addons/addonkit/`, as the docs suggest for plugins.
2. **Zip layout.** The guidelines say plugin assets "must use the `addons/asset_name/` layout". Our release zip has `addonkit/` at the root plus `README.md`, so it does not match literally. Options:
   - Repack the release zip for the store only: `addons/addonkit/...` with LICENSE and README inside `addons/addonkit/`. Do **not** change `release-godot-addons.yml` in ss-pipeline for this: every Godot repo calls it through `@v0`. Self-update accepts both layouts (`addonkit/` and `addons/addonkit/`), so the store zip does not affect it.
   - Or ask in the tracker whether a root `addonkit/` folder is acceptable. **[UNVERIFIED]** How the editor integration extracts the zip (into `res://` or `res://addons/`) is not documented. The `addons/<name>/` layout is the safe choice.
3. **Clean zip.** Remove `.gitignore`, `.gitattributes`, `.github`, `.DS_Store`, `__MACOSX`, `Thumbs.db`. Tests and `docs/` are not needed in the zip.

## Step by step (first publication)

1. Create an account on https://store.godotengine.org and log in. **[UNVERIFIED]** Which login providers are offered, and whether email verification is required.
2. Click **Upload Asset** (top right). Fill in:
   - Publisher: create a new publisher, for example name `Slice Soft`, URL slug `slice-soft`. The publisher is the public name and the slug is part of the URL.
   - Asset Name: `addonkit` (must be unique).
   - Asset URL slug: `addonkit`.
   - Accept the terms of service and press **Continue**.
3. **Settings** tab:
   - Summary and detailed description: adapt from `README.md`. Full English sentences, proper capitalization. It must not be just a link to the repo.
   - Tags: must not equal the asset name, and avoid adding both singular and plural of an existing tag. Suggested: `tool`, `editor`, `plugin`, `dependency manager` (check which tags already exist).
   - Asset type: **Addon** (not Full Project).
   - License: must match the repo's LICENSE (see blocking issue 1).
   - Source code link: https://github.com/slice-soft/ss-godot-addonkit
   - AI usage disclosure: mandatory if AI was used. Check the Godot AI policy decision recorded for this project and disclose accordingly.
4. **Media** tab:
   - Thumbnail: required, **16:9**. Use a cropped screenshot of the dock or a simple recognizable icon. No text-heavy banners, no collages, nothing that implies features addonkit lacks.
   - Screenshots: the dock listing dependencies, the install/update flow, the token setting. Crop to the relevant UI instead of the whole editor.
   - Optional: featured image, YouTube or PeerTube video.
   - If screenshots live in the repo, put them in their own folder with an empty `.gdignore` and keep that folder out of the zip.
5. **Versions** tab: upload `addonkit-v<version>.zip` from the GitHub Release. For each version enter:
   - Version name, for example `0.1.0`.
   - Changelog: paste the release notes for that version from `CHANGELOG.md`.
   - Minimum Godot version: **4.3**. Maximum: leave empty. **[UNVERIFIED]** whether the field is a free-text or a dropdown, and how 4.x patch values are handled.
   - Max size per version is 1 GB (addonkit is far below).
6. **Pricing** tab: free. Optionally add a donation link. Decide whether to allow reviews (see open questions).
7. **Overview** tab: press **Submit**. The asset enters the review queue and you are notified. If rejected, the reasons are shown and you can fix and resubmit. Most submissions are accepted.
8. Test before submitting: the reviewers reject assets that do not work in the stated Godot version. Install the exact zip into a clean Godot 4.3 project and enable the plugin.

## Publishing an update after each stable release

Only stable releases (not release candidates) go to the store.

1. Wait for the release workflow to attach `addonkit-v<version>.zip` to the GitHub Release `addonkit-v<version>`.
2. Download that zip, verify the layout and that it opens in Godot 4.3.
3. Store, asset management page, **Versions** tab: upload the zip, set version name, paste the changelog, set the minimum Godot version.
4. **[UNVERIFIED]** The docs do not say whether a new version is reviewed again or published immediately. Check on the first update and record the answer here.
5. There is no documented API or token for uploading from CI. **[UNVERIFIED]** Ask in https://github.com/godotengine/godot-asset-store-tracker whether an upload API is planned. Until then the upload is a manual step; consider adding it to the release checklist.

## Classic Asset Library (fallback only)

Deprecated, going read-only, and the new store is where Godot 4.7 will integrate. Not recommended for a new asset. If it is ever needed: account, then submit a form with name, category Addons, Godot version, version, repository host and URL, download commit hash, a square icon of at least 128x128 (for GitHub a `raw.githubusercontent.com` URL), license and description. The download is computed from the commit, so it would give a GitHub source archive with `addons/addonkit/` at its path, not our release zip. Review is manual and takes a few days.

## Open questions for the author

1. Which license, and which copyright holder and year? (Blocks the upload.)
2. Zip layout: switch the release zip to `addons/addonkit/` plus LICENSE and README inside, or keep `addonkit/` and ask the store maintainers? Does self-update stay compatible?
3. Publisher identity: `Slice Soft` organization or a personal account?
4. Allow user reviews and ratings on the listing?
5. AI usage disclosure wording.
6. Should the thumbnail be the dock screenshot or a logo? Need a 16:9 image and 2 to 4 screenshots.
7. Is a manual upload per release acceptable, or should we ask for an upload API?
