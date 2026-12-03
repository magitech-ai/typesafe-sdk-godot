extends SceneTree
## Headless regression tests for AssetExtractor error handling (issue #1).
## Covers: loud failure on over-deep payloads (in state AND in questions),
## circular reference detection, no sentinel strings leaking into payloads,
## and no marker mutation left in the user's data.
## Run: Godot_v4.7.2 --headless --path <project> --script res://tests/test_asset_extractor.gd

var _fails: int = 0


func check(p_cond: bool, p_label: String) -> void:
	if p_cond:
		print("PASS: [Extractor] ", p_label)
	else:
		_fails += 1
		printerr("FAIL: [Extractor] ", p_label)


func _init() -> void:
	_run.call_deferred()


func _run() -> void:
	_test_happy_path_unchanged()
	_test_deep_state_fails_loudly()
	_test_deep_value_inside_state_fails_loudly()
	_test_deep_question_fails_loudly()
	_test_circular_dict_detected()
	_test_circular_array_terminates_with_error()
	_test_shared_reference_no_false_positive()
	_test_no_marker_left_behind()
	_test_legal_depth_thirty()
	_test_sentinel_like_string_passes_through()

	print("----")
	if _fails == 0:
		print("ALL ASSET EXTRACTOR TESTS PASSED")
	else:
		printerr("FAILURES: %d" % _fails)

	await process_frame
	await process_frame
	quit(_fails)


func _make_deep(p_wraps: int) -> Dictionary:
	## A dictionary nested p_wraps levels deep around a leaf dict.
	var d := {"leaf": "ok"}
	for i in p_wraps:
		d = {"wrap": d}
	return d


func _test_happy_path_unchanged() -> void:
	print("\n--- Happy path (existing behavior preserved) ---")
	var png := PackedByteArray([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00])
	var img := TypeSafeImage.from_buffer(png)
	var orig := {"player": {"avatar": img, "hp": 100}}
	var questions := {"mug": Box.new("Find the mug")}
	var res := AssetExtractor.extract(orig, questions)
	check(res.error_message == "", "normal payload produces no error")
	check(orig["player"]["avatar"] == img, "user dictionary not mutated")
	check(res.cloned_state["player"]["avatar"] == img.reference, "reference substituted in clone")
	check(res.assets.has(img.reference), "image registered in assets map")
	check(res.has_images, "has_images flagged")
	check(res.cloned_questions["mug"]["type"] == "box", "question dict cloned")


func _test_deep_state_fails_loudly() -> void:
	print("\n--- Over-deep top-level state ---")
	var res := AssetExtractor.extract(_make_deep(40), {})
	check(res.error_message != "", "over-deep state reports error_message")
	check(res.error_message.find("nesting depth") != -1, "error mentions nesting depth")
	check(res.cloned_state == null, "no cloned_state returned on failure")


func _test_deep_value_inside_state_fails_loudly() -> void:
	print("\n--- Over-deep value nested INSIDE state (issue #1 leak) ---")
	var res := AssetExtractor.extract({"meta": "fine", "payload": _make_deep(40)}, {})
	check(res.error_message != "", "nested over-deep value reports error_message instead of leaking")
	check(res.cloned_state == null, "no payload leaked out of a failed extraction")


func _test_deep_question_fails_loudly() -> void:
	print("\n--- Over-deep value inside a question (issue #1 leak) ---")
	var questions := {"q": {"type": "noul", "instructions": _make_deep(40)}}
	var res := AssetExtractor.extract({"ok": true}, questions)
	check(res.error_message != "", "over-deep question reports error_message instead of leaking")
	check(res.cloned_questions.is_empty(), "no question payload leaked out of a failed extraction")


func _test_circular_dict_detected() -> void:
	print("\n--- Circular Dictionary reference ---")
	var a := {}
	a["self"] = a
	var res := AssetExtractor.extract({"start": a}, {})
	check(res.error_message != "", "self-referencing dictionary reports error_message")
	check(res.error_message.find("ircular") != -1, "error names the circular reference")


func _test_circular_array_terminates_with_error() -> void:
	print("\n--- Circular Array reference (depth-cap backstop) ---")
	var arr := []
	arr.append(arr)
	var res := AssetExtractor.extract({"start": arr}, {})
	check(res.error_message != "", "self-referencing array terminates and reports error_message")


func _test_shared_reference_no_false_positive() -> void:
	print("\n--- Shared (non-circular) references ---")
	var shared := {"x": 1}
	var res := AssetExtractor.extract({"a": shared, "b": shared}, {})
	check(res.error_message == "", "same dictionary referenced twice does not false-positive")
	check(res.cloned_state["a"]["x"] == 1 and res.cloned_state["b"]["x"] == 1, "both clones carry the value")


func _test_no_marker_left_behind() -> void:
	print("\n--- User payload untouched after failure ---")
	var a := {}
	a["self"] = a
	AssetExtractor.extract({"start": a}, {})
	check(a.size() == 1 and a.has("self"), "cyclic dictionary left with no marker keys after failed extract")

	var inner := {"n": 1}
	var state := {"outer": {"inner": inner}}
	AssetExtractor.extract(state, {})
	check(inner.size() == 1 and inner.has("n"), "successful extract leaves nested dictionaries untouched")


func _test_legal_depth_thirty() -> void:
	print("\n--- Deep but legal payload (30 levels) ---")
	var root := {}
	var cursor: Variant = root
	for i in 29:
		cursor["next"] = {}
		cursor = cursor["next"]
	cursor["end"] = "reachable"
	var res := AssetExtractor.extract(root, {})
	check(res.error_message == "", "30-level payload extracts without error")
	var node: Variant = res.cloned_state
	for i in 29:
		node = node["next"]
	check(node["end"] == "reachable", "deep value survives cloning")


func _test_sentinel_like_string_passes_through() -> void:
	print("\n--- Strings that resemble the old error sentinel ---")
	var sneaky := "__ERROR__:not a real error, just user data"
	var res := AssetExtractor.extract({"s": sneaky}, {})
	check(res.error_message == "", "sentinel-like user string raises no error")
	check(res.cloned_state["s"] == sneaky, "sentinel-like user string passes through unchanged")
