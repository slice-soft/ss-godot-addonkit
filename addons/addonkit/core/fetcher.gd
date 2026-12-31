extends RefCounted
## Network contract. All addonkit network access goes through this, so every
## other unit can be tested offline with a fake. Callers always `await` both
## methods; implementations may be coroutines or plain functions.


## True when requests to the GitHub API carry a token, so private repositories
## may be readable.
func has_token() -> bool:
	return false


## Returns {ok: bool, status: int, data: Variant, headers: Dictionary, error: String}.
func get_json(_url: String) -> Dictionary:
	return {"ok": false, "status": 0, "data": null, "headers": {}, "error": "not implemented"}


## Returns {ok: bool, status: int, bytes: PackedByteArray, error: String}.
func get_bytes(_url: String) -> Dictionary:
	return {"ok": false, "status": 0, "bytes": PackedByteArray(), "error": "not implemented"}
