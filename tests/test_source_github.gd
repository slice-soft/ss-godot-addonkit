extends "res://tests/suite.gd"

const SourceGithub = preload("res://addons/addonkit/core/source_github.gd")
const FakeFetcher = preload("res://tests/fake_fetcher.gd")

const API := "https://api.github.com/repos/slice-soft/ss-gameforge/"
const SRC := "github:slice-soft/ss-gameforge"


func _tags_url(page: int = 1) -> String:
	return API + "tags?per_page=100&page=%d" % page


func _tags(names: Array) -> Dictionary:
	var arr := []
	for n in names:
		arr.append({"name": n})
	return {"status": 200, "data": arr}


func _mk(names: Array) -> Array:
	var f := FakeFetcher.new()
	f.routes[_tags_url()] = _tags(names)
	return [SourceGithub.new(f), f]


func _strs(res: Dictionary) -> Array:
	var out := []
	for e in res.versions:
		out.append("%d.%d.%d@%s" % [e.version.major, e.version.minor, e.version.patch, e.tag])
	return out


const MONO := ["ss-gameforge-dialogue-v1.4.0", "ss-gameforge-dialogue-v1.3.0", "ss-gameforge-wired-v2.1.0"]


func test_versions_monorepo_prefix() -> void:
	var m := _mk(MONO)
	var res: Dictionary = await m[0].list_versions("ss-gameforge-dialogue", {"source": SRC})
	check(res.ok, "ok")
	check_eq(_strs(res), ["1.3.0@ss-gameforge-dialogue-v1.3.0", "1.4.0@ss-gameforge-dialogue-v1.4.0"], "dialogue versions")


func test_versions_ignore_other_components_and_junk() -> void:
	var m := _mk(MONO + ["nightly", "v1", "ss-gameforge-dialogue-vv1.5.0"])
	var res: Dictionary = await m[0].list_versions("ss-gameforge-dialogue", {"source": SRC})
	check_eq(_strs(res), ["1.3.0@ss-gameforge-dialogue-v1.3.0", "1.4.0@ss-gameforge-dialogue-v1.4.0"], "unchanged")


func test_versions_v_prefix_fallback() -> void:
	var m := _mk(["v1.1.0", "v1.0.0", "junk"])
	var res: Dictionary = await m[0].list_versions("gut", {"source": SRC})
	check_eq(_strs(res), ["1.0.0@v1.0.0", "1.1.0@v1.1.0"], "two versions")


func test_empty_prefix_fallback_and_dedupe() -> void:
	var m := _mk(["1.0.0", "2.0.0-rc.1"])
	var res: Dictionary = await m[0].list_versions("gut", {"source": SRC})
	check_eq(_strs(res), ["1.0.0@1.0.0", "2.0.0@2.0.0-rc.1"], "bare tags incl prerelease")
	var m2 := _mk(["v1.0.0", "1.0.0"])
	var res2: Dictionary = await m2[0].list_versions("gut", {"source": SRC})
	check_eq(_strs(res2), ["1.0.0@v1.0.0"], "first prefix wins, dedupe")


func test_explicit_tag_prefix() -> void:
	var m := _mk(["rel-3.0.0", "v9.9.9", "ss-gameforge-dialogue-v1.0.0"])
	var res: Dictionary = await m[0].list_versions("ss-gameforge-dialogue", {"source": SRC, "tag_prefix": "rel-"})
	check_eq(_strs(res), ["3.0.0@rel-3.0.0"], "only explicit prefix")
	var res2: Dictionary = await m[0].list_versions("ss-gameforge-dialogue", {"source": SRC, "tag_prefix": "nope-"})
	check(res2.ok, "no match still ok")
	check_eq(res2.versions.size(), 0, "no versions")


func test_pagination() -> void:
	var f := FakeFetcher.new()
	var p1 := []
	for i in 100:
		p1.append("v0.0.%d" % i)
	f.routes[_tags_url(1)] = _tags(p1)
	f.routes[_tags_url(2)] = _tags(["v1.0.0", "v1.1.0", "x"])
	var src := SourceGithub.new(f)
	var res: Dictionary = await src.list_versions("gut", {"source": SRC})
	check(res.ok, "ok")
	check_eq(res.versions.size(), 102, "102 semver tags of 103")
	check_eq(f.calls.size(), 2, "two tag requests")
	await src.list_versions("gut", {"source": SRC})
	check_eq(f.calls.size(), 2, "cached")


func test_cache_shared_across_components() -> void:
	var m := _mk(MONO)
	await m[0].list_versions("ss-gameforge-dialogue", {"source": SRC})
	var res: Dictionary = await m[0].list_versions("ss-gameforge-wired", {"source": SRC})
	check_eq(_strs(res), ["2.1.0@ss-gameforge-wired-v2.1.0"], "wired")
	check_eq(m[1].calls.size(), 1, "one listing")


func test_list_errors() -> void:
	var f := FakeFetcher.new()
	var src := SourceGithub.new(f)
	var res: Dictionary = await src.list_versions("ss-gameforge-dialogue", {"source": SRC})
	check(not res.ok, "404 fails")
	check(res.error.begins_with("ss-gameforge-dialogue: "), "error names addon")
	var bad: Dictionary = await src.list_versions("foo", {"source": "gitlab:a/b"})
	check(not bad.ok, "invalid source")
	check(bad.error.contains("foo"), "names addon")


func test_download_prefers_release_asset() -> void:
	var f := FakeFetcher.new()
	var url := "https://github.com/slice-soft/ss-gameforge/releases/download/ss-gameforge-dialogue-v1.4.0/ss-gameforge-dialogue-v1.4.0.zip"
	f.routes[API + "releases/tags/ss-gameforge-dialogue-v1.4.0"] = {"status": 200, "data": {"assets": [
		{"name": "notes.txt", "browser_download_url": "https://x/notes.txt"},
		{"name": "other.zip", "browser_download_url": "https://x/other.zip"},
		{"name": "ss-gameforge-dialogue-v1.4.0.zip", "browser_download_url": url}]}}
	var src := SourceGithub.new(f)
	var res: Dictionary = await src.download_url("ss-gameforge-dialogue", {"source": SRC}, "ss-gameforge-dialogue-v1.4.0")
	check(res.ok, "ok")
	check_eq(res.url, url, "asset url")
	var res2: Dictionary = await src.download_url("ss-gameforge-dialogue", {"source": SRC, "asset": "other.*"}, "ss-gameforge-dialogue-v1.4.0")
	check_eq(res2.url, "https://x/other.zip", "spec.asset pattern")


func test_download_falls_back_to_codeload() -> void:
	var f := FakeFetcher.new()
	var src := SourceGithub.new(f)
	var want := "https://codeload.github.com/slice-soft/ss-gameforge/zip/refs/tags/v1.0.0"
	var res: Dictionary = await src.download_url("gut", {"source": SRC}, "v1.0.0")
	check(res.ok, "ok on 404")
	check_eq(res.url, want, "codeload")
	f.routes[API + "releases/tags/v1.0.0"] = {"status": 200, "data": {"assets": [{"name": "a.txt", "browser_download_url": "https://x/a.txt"}]}}
	var res2: Dictionary = await src.download_url("gut", {"source": SRC}, "v1.0.0")
	check_eq(res2.url, want, "no matching asset -> codeload")


func test_download_non_404_error_not_masked() -> void:
	var f := FakeFetcher.new()
	f.routes[API + "releases/tags/v1.0.0"] = {"status": 403}
	var src := SourceGithub.new(f)
	var res: Dictionary = await src.download_url("gut", {"source": SRC}, "v1.0.0")
	check(not res.ok, "403 is error")
	check(res.error.begins_with("gut: "), "names addon")


func test_download_private_repo_uses_api_urls() -> void:
	var f := FakeFetcher.new()
	f.token = true
	var repo := API.trim_suffix("/")
	f.routes[repo] = {"status": 200, "data": {"private": true}}
	f.routes[API + "releases/tags/v1.0.0"] = {"status": 200, "data": {"assets": [
		{"name": "gut.zip", "url": API + "releases/assets/7", "browser_download_url": "https://x/gut.zip"}]}}
	var src := SourceGithub.new(f)
	var res: Dictionary = await src.download_url("gut", {"source": SRC}, "v1.0.0")
	check_eq(res.url, API + "releases/assets/7", "asset through the api")
	var res2: Dictionary = await src.download_url("gut", {"source": SRC}, "v2.0.0")
	check_eq(res2.url, API + "zipball/refs/tags/v2.0.0", "archive through the api")
	check_eq(f.calls.count(repo), 1, "visibility asked once per repo")


func test_download_public_repo_same_url_with_token() -> void:
	var f := FakeFetcher.new()
	var src := SourceGithub.new(f)
	var plain: Dictionary = await src.download_url("gut", {"source": SRC}, "v1.0.0")
	check_eq(f.calls.size(), 1, "no visibility call without a token")
	f.token = true
	f.routes[API.trim_suffix("/")] = {"status": 200, "data": {"private": false}}
	var with_token: Dictionary = await SourceGithub.new(f).download_url("gut", {"source": SRC}, "v1.0.0")
	check_eq(with_token.url, plain.url, "a token does not change the lock of a public repo")


func test_download_visibility_error_not_masked() -> void:
	var f := FakeFetcher.new()
	f.token = true
	f.routes[API.trim_suffix("/")] = {"status": 403}
	var res: Dictionary = await SourceGithub.new(f).download_url("gut", {"source": SRC}, "v1.0.0")
	check(not res.ok and res.error.begins_with("gut: "), "error names addon")
