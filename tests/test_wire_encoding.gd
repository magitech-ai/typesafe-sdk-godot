extends SceneTree
## Headless tests for wire-encoding parity with the Python SDK (issue #5):
## non-finite floats encode as "NaN"/"Infinity"/"-Infinity" strings (Python
## `_core/json.py`, `inf_nan_mode="strings"`) instead of Godot's invalid
## `1e99999` token or silent NaN-to-null; over-deep/cyclic payloads fail
## loudly instead of producing an invalid body; packed float arrays are
## converted; zstd bodies default on; and the client's actual wire body
## (captured via a local TCP server) uses the encoded form.
## Run: Godot_v4.7.2 --headless --path <project> --script res://tests/test_wire_encoding.gd

var _fails: int = 0


func check(p_cond: bool, p_label: String) -> void:
	if p_cond:
		print("PASS: [Wire] ", p_label)
	else:
		_fails += 1
		printerr("FAIL: [Wire] ", p_label)


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	_test_non_finite_encoded_as_strings()
	_test_encoded_output_is_valid_json()
	_test_finite_values_untouched()
	_test_encoder_does_not_mutate_input()
	_test_packed_float_arrays_converted()
	_test_cyclic_payload_fails_loudly()
	_test_non_string_keys_survive()
	_test_deep_payload_fails_loudly()
	_test_no_bare_payload_stringify_in_clients()
	await _test_wire_body_via_local_server()
	_test_zstd_default_on()

	print("----")
	if _fails == 0:
		print("ALL WIRE ENCODING TESTS PASSED")
	else:
		printerr("FAILURES: %d" % _fails)

	await process_frame
	await process_frame
	quit(_fails)


func _sample_payload() -> Dictionary:
	return {
		"model": "jev-latest",
		"state": {"temperature": INF, "depth": -INF, "ratio": NAN, "text": "ok"},
		"questions": {
			"q": {
				"type": "score",
				"instructions": {"floor": INF},
				"criteria": [NAN, 1.5, -INF],
			},
		},
	}


func _test_non_finite_encoded_as_strings() -> void:
	print("\n--- Non-finite floats encode as strings ---")
	var res := TypeSafeJson.encode_request(_sample_payload())
	check(res.error_message == "", "mixed non-finite payload encodes without error")
	check(res.body.contains("\"Infinity\""), "INF encodes as the string Infinity")
	check(res.body.contains("\"-Infinity\""), "-INF encodes as the string -Infinity")
	check(res.body.contains("\"NaN\""), "NaN encodes as the string NaN")
	check(not res.body.contains("1e99999"), "no out-of-range 1e99999 token in output")
	check(res.body.contains("1.5"), "finite floats stay numbers")


func _test_encoded_output_is_valid_json() -> void:
	print("\n--- Encoded output round-trips as valid JSON ---")
	var parsed: Variant = JSON.parse_string(TypeSafeJson.encode_request(_sample_payload()).body)
	check(parsed is Dictionary, "encoded request parses back as JSON")
	if parsed is Dictionary:
		var state: Dictionary = parsed["state"]
		check(state["temperature"] == "Infinity", "INF survives as the string Infinity after round-trip")
		check(state["ratio"] == "NaN", "NaN survives as the string NaN after round-trip")
		var criteria: Array = parsed["questions"]["q"]["criteria"]
		check(criteria[0] == "NaN" and criteria[1] == 1.5 and criteria[2] == "-Infinity", "criteria array round-trips with mixed values")


func _test_finite_values_untouched() -> void:
	print("\n--- Finite payloads are byte-identical to plain JSON.stringify ---")
	var plain := {"a": 1.5, "b": -3, "c": "text", "d": [1, 2.25, {"e": null}], "f": true}
	check(TypeSafeJson.encode_request(plain).body == JSON.stringify(plain), "finite payload encoding matches JSON.stringify exactly")

	var zero := {"g": 0.0, "h": -0.0}
	check(TypeSafeJson.encode_request(zero).body == JSON.stringify(zero), "signed zeros stay numeric")


func _test_encoder_does_not_mutate_input() -> void:
	print("\n--- Encoding leaves the caller's payload untouched ---")
	var payload := _sample_payload()
	TypeSafeJson.encode_request(payload)
	var state: Dictionary = payload["state"]
	check(is_inf(state["temperature"]) and state["temperature"] > 0, "input INF still a float after encoding")
	check(is_nan(state["ratio"]), "input NaN still a float after encoding")

	var a := {}
	a["self"] = a
	TypeSafeJson.encode_request({"loop": a})
	check(a.size() == 1 and a.has("self"), "cyclic input left with no marker keys after failed encode")


func _test_packed_float_arrays_converted() -> void:
	print("\n--- Packed float arrays are converted (issue #5 review) ---")
	var payload := {
		"f32": PackedFloat32Array([1.5, INF, NAN, -INF]),
		"f64": PackedFloat64Array([2.25, -INF, NAN]),
		"ints": PackedInt32Array([1, 2, 3]),
	}
	var res := TypeSafeJson.encode_request(payload)
	check(res.error_message == "", "packed arrays encode without error")
	check(res.body.contains("\"Infinity\"") and res.body.contains("\"NaN\"") and res.body.contains("\"-Infinity\""), "packed floats convert to the string forms")
	check(not res.body.contains("1e99999") and not res.body.contains(":null,"), "no invalid tokens or silent nulls from packed floats")
	check(res.body.contains("1.5") and res.body.contains("2.25"), "finite packed floats stay numbers")
	check(res.body.contains("[1,2,3]") or res.body.contains("[1, 2, 3]"), "packed ints pass through as numbers")

	var parsed: Variant = JSON.parse_string(res.body)
	check(parsed is Dictionary and parsed["f32"] is Array and parsed["f64"] is Array, "packed arrays serialize as JSON arrays")


func _test_cyclic_payload_fails_loudly() -> void:
	print("\n--- Circular payloads fail loudly (issue #5 review blocker) ---")
	var a := {}
	a["self"] = a
	var res := TypeSafeJson.encode_request({"loop": a})
	check(res.error_message != "", "cyclic payload reports error_message")
	check(res.error_message.begins_with("Circular reference detected"), "marker detection reports the circular-reference message, not the depth cap")
	check(res.body == "", "no body is produced for a cyclic payload")

	# A branching cycle without marker detection would traverse exponentially
	# before the depth cap fired; pinning the circular message pins detection.
	var branch := {}
	for i in 6:
		branch["self_%d" % i] = branch
	var res_branch := TypeSafeJson.encode_request({"root": branch})
	check(res_branch.error_message.begins_with("Circular reference detected"), "branching self-referential dictionary is caught by marker detection")

	var mixed := {}
	mixed["inner"] = {"back": mixed}
	var res2 := TypeSafeJson.encode_request({"outer": mixed})
	check(res2.error_message != "" and res2.body == "", "indirect cycle caught")


func _test_non_string_keys_survive() -> void:
	print("\n--- Non-string dictionary keys encode as stringified keys ---")
	var payload := {"meta": {1: "a", true: "yes", 2.5: "mid"}, "after": "kept"}
	var res := TypeSafeJson.encode_request(payload)
	check(res.error_message == "", "non-string keys produce no error (no silent abort)")
	var parsed: Variant = JSON.parse_string(res.body)
	check(parsed is Dictionary, "body is valid JSON")
	if parsed is Dictionary:
		check(parsed["meta"] is Dictionary and parsed["meta"].get("1") == "a", "int key stringified on the wire")
		check(parsed["meta"].get("true") == "yes", "bool key stringified on the wire")
		check(parsed["meta"].get("2.5") == "mid", "float key stringified on the wire")
		check(parsed["after"] == "kept", "sibling values survive (no nulled subtree)")


func _test_deep_payload_fails_loudly() -> void:
	print("\n--- Over-deep payloads fail loudly ---")
	var deep := {"leaf": 1}
	for i in 40:
		deep = {"wrap": deep}
	var res := TypeSafeJson.encode_request(deep)
	check(res.error_message != "", "over-deep payload reports error_message")
	check(res.body == "", "no body is produced for an over-deep payload")

	var legal := {"leaf": 1}
	for i in 30:
		legal = {"wrap": legal}
	var res2 := TypeSafeJson.encode_request(legal)
	check(res2.error_message == "" and res2.body != "", "30-level payload still encodes")


func _test_no_bare_payload_stringify_in_clients() -> void:
	print("\n--- Source guard: request bodies only leave via TypeSafeJson ---")
	var dir := DirAccess.open("res://addons/typesafe_sdk/clients")
	check(dir != null, "clients directory readable")
	if dir == null:
		return
	for f in dir.get_files():
		if not f.ends_with(".gd"):
			continue
		var file := FileAccess.open("res://addons/typesafe_sdk/clients/" + f, FileAccess.READ)
		var source := file.get_as_text()
		if f == "TypeSafeClient.gd":
			check(source.contains("TypeSafeJson.encode_request"), "TypeSafeClient.gd encodes request bodies via TypeSafeJson")
		check(not source.contains("JSON.stringify(payload"), "%s contains no raw JSON.stringify(payload" % f)
		check(not source.contains("JSON.stringify(pending"), "%s contains no raw JSON.stringify(pending" % f)


func _test_wire_body_via_local_server() -> void:
	print("\n--- Integration: the body actually sent over the wire ---")
	var server := TCPServer.new()
	var listen_err := server.listen(0, "127.0.0.1")
	check(listen_err == OK, "local TCP server listens")
	if listen_err != OK:
		return
	var client := TypeSafeClient.new("test-key-123", null, "http://127.0.0.1:%d" % server.get_local_port())
	get_root().add_child(client)
	await process_frame

	client.system_one({"probe": INF, "note": NAN}, {"q": Noul.new("Non-finite state?")})

	# Wait for the connection and read until the full body (per Content-Length) arrives.
	var conn: StreamPeerTCP = null
	var frames := 0
	while conn == null and frames < 600:
		await process_frame
		frames += 1
		if server.is_connection_available():
			conn = server.take_connection()
	check(conn != null, "client connected to the local server")
	if conn == null:
		client.close()
		server.stop()
		return

	var data := PackedByteArray()
	var body := ""
	frames = 0
	while frames < 600:
		await process_frame
		frames += 1
		conn.poll()
		var available := conn.get_available_bytes()
		if available > 0:
			var chunk: PackedByteArray = conn.get_data(available)[1]
			data.append_array(chunk)
		var text := data.get_string_from_utf8()
		var sep := text.find("\r\n\r\n")
		if sep != -1:
			var headers := text.substr(0, sep)
			var content_length := -1
			for line in headers.split("\r\n"):
				var lower := line.to_lower()
				if lower.begins_with("content-length:"):
					content_length = int(line.substr(line.find(":") + 1).strip_edges())
			body = text.substr(sep + 4)
			if content_length >= 0 and body.to_utf8_buffer().size() >= content_length:
				break
	check(body != "", "captured a request body")
	var parsed: Variant = JSON.parse_string(body)
	check(parsed is Dictionary, "wire body is valid JSON (no truncated/invalid tokens)")
	if parsed is Dictionary:
		check(parsed["state"]["probe"] == "Infinity" and parsed["state"]["note"] == "NaN", "wire body carries Infinity/NaN as strings")
		check(not body.contains("1e99999"), "wire body has no out-of-range tokens")

	client.close()
	server.stop()


func _test_zstd_default_on() -> void:
	print("\n--- Config defaults mirror Python 0.7.5+ ---")
	var config := TypeSafeConfig.new()
	check(config.enable_zstd, "enable_zstd defaults to true")
	check(config.default_model == "jev-latest", "default model stays the jev-latest alias")
