extends RefCounted
## Test helper: builds a zip from {in-zip path: text}.


static func build(path: String, files: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path).get_base_dir())
	var zp := ZIPPacker.new()
	zp.open(path)
	for entry in files:
		zp.start_file(entry)
		zp.write_file(String(files[entry]).to_utf8_buffer())
		zp.close_file()
	zp.close()
