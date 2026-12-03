extends SceneTree
## Headless tests for wire-encoding parity with the Python SDK (issue #5):
## non-finite floats encode as "NaN"/"Infinity"/"-Infinity" strings (Python
## `_core/json.py`, `inf_nan_mode="strings"`) instead of Godot's invalid
## `1e99999` token or silent NaN-to-null, and zstd bodies default on.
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
	var encoded := TypeSafeJson.encode_request(_sample_payload())
	check(encoded.contains("\"Infinity\""), "INF encodes as the string Infinity")
	check(encoded.contains("\"-Infinity\""), "-INF encodes as the string -Infinity")
	check(encoded.contains("\"NaN\""), "NaN encodes as the string NaN")
	check(not encoded.contains("1e99999"), "no out-of-range 1e99999 token in output")
	check(encoded.contains("1.5"), "finite floats stay numbers")


func _test_encoded_output_is_valid_json() -> void:
	print("\n--- Encoded output round-trips as valid JSON ---")
	var parsed: Variant = JSON.parse_string(TypeSafeJson.encode_request(_sample_payload()))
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
	check(TypeSafeJson.encode_request(plain) == JSON.stringify(plain), "finite payload encoding matches JSON.stringify exactly")

	var zero := {"g": 0.0, "h": -0.0}
	check(TypeSafeJson.encode_request(zero) == JSON.stringify(zero), "signed zeros stay numeric")


func _test_encoder_does_not_mutate_input() -> void:
	print("\n--- Encoding leaves the caller's payload untouched ---")
	var payload := _sample_payload()
	TypeSafeJson.encode_request(payload)
	var state: Dictionary = payload["state"]
	check(is_inf(state["temperature"]) and state["temperature"] > 0, "input INF still a float after encoding")
	check(is_nan(state["ratio"]), "input NaN still a float after encoding")


func _test_zstd_default_on() -> void:
	print("\n--- Config defaults mirror Python 0.7.5+ ---")
	var config := TypeSafeConfig.new()
	check(config.enable_zstd, "enable_zstd defaults to true")
	check(config.default_model == "jev-latest", "default model stays the jev-latest alias")
