extends RefCounted
## Tells telemetry.abeki.studio which public addons were installed, only when
## the user turned it on in the dock. The CLI never uses this file.

const URL := "https://telemetry.abeki.studio/installs"
const TIMEOUT := 10.0
const MAX_INSTALLS := 100
## The download urls of public repositories. A private one is installed through
## api.github.com, and a registry from its own host.
const PUBLIC_URLS := ["https://github.com/", "https://codeload.github.com/"]


## The whole body of a report, or {} when there is nothing to tell. installed:
## the facade's result list of {name, source, version, url}.
static func report(installed: Array, addonkit_version: String) -> Dictionary:
	var installs := []
	for i in installed:
		if str(i.source).begins_with("github:") and PUBLIC_URLS.any(func(p): return str(i.url).begins_with(p)):
			installs.append({"addon": i.name, "source": i.source, "version": i.version})
	if installs.is_empty() or addonkit_version == "":
		return {}
	var g := Engine.get_version_info()
	return {"addonkit": addonkit_version, "godot": "%d.%d.%d" % [g.major, g.minor, g.patch], "installs": installs.slice(0, MAX_INSTALLS)}


## Posts body and forgets it: the answer, or the lack of one, changes nothing.
static func send(parent: Node, body: Dictionary, url: String = URL) -> void:
	var http := HTTPRequest.new()
	http.timeout = TIMEOUT
	http.max_redirects = 0
	parent.add_child(http)
	http.request_completed.connect(func(_r, _c, _h, _b): http.queue_free())
	if http.request(url, PackedStringArray(["Content-Type: application/json", "User-Agent: addonkit"]), HTTPClient.METHOD_POST, JSON.stringify(body)) != OK:
		http.queue_free()
