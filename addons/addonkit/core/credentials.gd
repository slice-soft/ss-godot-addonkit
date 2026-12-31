extends RefCounted
## Credentials for registries, each tied to one exact host. All functions are
## static. Stored as text, one "host=credential" per line.
##
## A host is matched whole ("example.com" is not "example.com:8443" nor
## "eu.example.com"), so an addon that declares a look-alike registry never
## receives the credential of another one.

## Same format, with ";" also allowed between entries.
const ENV := "ADDONKIT_REGISTRY_TOKENS"


## Lower-case "host" or "host:port" of an https url; "" for anything else, user
## info ("user@host") included. The default port is dropped.
static func host_of(url: String) -> String:
	var re := RegEx.create_from_string("^https://([A-Za-z0-9.-]+(:[0-9]+)?)(/|$)")
	var m := re.search(url)
	return m.get_string(1).to_lower().trim_suffix(":443") if m != null else ""


## host -> credential. Lines without a valid host or a value are ignored.
static func parse(text: String) -> Dictionary:
	var out := {}
	for line in text.split("\n", false):
		var i := line.find("=")
		if i <= 0:
			continue
		var host := host_of("https://" + line.substr(0, i).strip_edges())
		var value := line.substr(i + 1).strip_edges()
		if host != "" and value != "":
			out[host] = value
	return out


static func to_text(tokens: Dictionary) -> String:
	var lines := PackedStringArray()
	for host in tokens:
		lines.append("%s=%s" % [host, tokens[host]])
	lines.sort()
	return "\n".join(lines)


static func from_env() -> Dictionary:
	return parse(OS.get_environment(ENV).replace(";", "\n"))


## "user:password" is sent as Basic, anything else as a Bearer token.
static func header(credential: String) -> String:
	if credential.contains(":"):
		return "Authorization: Basic " + Marshalls.utf8_to_base64(credential)
	return "Authorization: Bearer " + credential
