extends RefCounted
## Sends each request to the source that its spec names (github: or registry:).

const ConfigIO = preload("res://addons/addonkit/core/config_io.gd")
const SourceGithub = preload("res://addons/addonkit/core/source_github.gd")
const SourceRegistry = preload("res://addons/addonkit/core/source_registry.gd")

var _github
var _registry


func _init(fetcher) -> void:
	_github = SourceGithub.new(fetcher)
	_registry = SourceRegistry.new(fetcher)


func list_versions(name: String, spec: Dictionary) -> Dictionary:
	return await _for(spec).list_versions(name, spec)


func download_url(name: String, spec: Dictionary, tag: String) -> Dictionary:
	return await _for(spec).download_url(name, spec, tag)


func _for(spec: Dictionary):
	return _registry if ConfigIO.parse_source(str(spec.get("source", ""))).get("kind", "") == "registry" else _github
