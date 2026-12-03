extends SceneTree
## Headless regression tests for AssetExtractor error handling (issue #1).
## Covers: loud failure on over-deep payloads (in state AND in questions),
## circular reference detection, no sentinel strings or cycle-marker keys
## leaking into payloads or lingering in user data, the MAX_DEPTH boundary,
## and the typed/read-only dictionary fallback paths.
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
	_test_clone_never_carries_marker()
	_test_non_string_keys_survive()
	_test_typed_and_read_only_dictionaries()
	_test_depth_boundary()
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
	## A dictionary nested p_wraps levels deep around a leaf dict
	## (p_wraps + 1 Dictionary containers in total).
	var d := {"leaf": "ok"}
	for i in p_wraps:
		d = {"wrap": d}
	return d


func _clone_is_clean(p_val: Variant, p_depth: int = 0) -> bool:
	## True when no key within p_depth levels carries the internal cycle-marker
	## prefix. Used on successful clones (acyclic) and on user containers after
	## extraction (possibly cyclic, hence the depth cap instead of recursion).
	if p_depth > 64:
		return true
	if p_val is Dictionary:
		for k in p_val:
			if typeof(k) == TYPE_STRING and String(k).begins_with(AssetExtractor.CYCLE_MARKER_PREFIX):
				return false
			if not _clone_is_clean(p_val[k], p_depth + 1):
				return false
	elif p_val is Array:
		for v in p_val:
			if not _clone_is_clean(v, p_depth + 1):
				return false
	return true


func _user_keys_clean(p_val: Variant) -> bool:
	## Same scan, for user-owned containers after extraction (marker cleanup).
	return _clone_is_clean(p_val)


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
	check(res.cloned_state.size() == 1, "clone carries exactly the user's top-level keys")
	check(_clone_is_clean(res.cloned_state) and _clone_is_clean(res.cloned_questions), "clone carries no cycle-marker keys")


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
	check(res.error_message.begins_with("Circular reference detected"), "marker detection reports the circular-reference message, not the depth cap")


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
	check(res.cloned_state.size() == 2 and _clone_is_clean(res.cloned_state), "shared-ref clone is complete and marker-free")


func _test_no_marker_left_behind() -> void:
	print("\n--- User payload untouched after failure ---")
	var a := {}
	a["self"] = a
	var root := {"start": a, "other": 1}
	AssetExtractor.extract(root, {})
	check(a.size() == 1 and a.has("self"), "cyclic dictionary left with no marker keys after failed extract")
	check(root.size() == 2 and root.has("start") and root.has("other"), "named root untouched after cycle error")
	check(_user_keys_clean(root) and _user_keys_clean(a), "no marker-prefixed keys left in user data after cycle error")

	var root2 := {"payload": _make_deep(40)}
	AssetExtractor.extract(root2, {})
	check(root2.size() == 1 and root2.has("payload"), "named root untouched after depth error")
	check(_user_keys_clean(root2), "no marker-prefixed keys left in user data after depth error")

	var inner := {"n": 1}
	var outer := {"inner": inner}
	AssetExtractor.extract(outer, {})
	check(inner.size() == 1 and inner.has("n"), "successful extract leaves nested dictionaries untouched")
	check(outer.size() == 1 and outer.has("inner"), "successful extract leaves ancestor dictionaries untouched")
	check(_user_keys_clean(outer), "successful extract leaves no marker keys anywhere")


func _test_clone_never_carries_marker() -> void:
	print("\n--- Marker exclusion from cloned payloads (issue #1 class) ---")
	var a := {}
	a["self"] = a
	var res := AssetExtractor.extract({"start": a, "note": "x"}, {})
	check(res.error_message != "", "cyclic extract fails (setup sanity)")
	check(res.cloned_state == null, "failed cyclic extract leaks no clone at all")

	var nested := {"deep": {"deeper": {"deepest": 1}}}
	var ok := AssetExtractor.extract(nested, {"q": {"type": "noul", "instructions": {"nested": {"data": 1}}}})
	check(ok.error_message == "", "nested dict+question extract succeeds (setup sanity)")
	check(_clone_is_clean(ok.cloned_state) and _clone_is_clean(ok.cloned_questions), "no marker keys in state or question clones")


func _test_typed_and_read_only_dictionaries() -> void:
	print("\n--- Typed and read-only dictionaries (depth-cap fallback) ---")
	var td: Dictionary[String, Variant] = {"x": 1}
	var res := AssetExtractor.extract({"td": td}, {})
	check(res.error_message == "", "typed dictionary extracts without error")
	check(res.cloned_state["td"]["x"] == 1, "typed dictionary values cloned")

	var tc: Dictionary[String, Variant] = {}
	tc["self"] = tc
	var res2 := AssetExtractor.extract({"t": tc}, {})
	check(res2.error_message != "", "cyclic typed dictionary terminates with an error")
	check(res2.error_message.begins_with("Payload exceeds maximum nesting depth"), "cyclic typed dictionary falls back to the depth cap (not marker detection)")
	check(tc.size() == 1 and tc.has("self"), "cyclic typed dictionary left unmutated")

	var ro := {"x": 1}
	ro.make_read_only()
	var res3 := AssetExtractor.extract({"ro": ro}, {})
	check(res3.error_message == "", "read-only dictionary extracts without error")
	check(res3.cloned_state is Dictionary and res3.cloned_state["ro"] is Dictionary, "read-only dictionary cloned to a real dict, not a null hole")
	check(res3.cloned_state["ro"]["x"] == 1, "read-only dictionary values cloned")

	var rc := {}
	rc["self"] = rc
	rc.make_read_only()
	var res4 := AssetExtractor.extract({"r": rc}, {})
	check(res4.error_message != "", "cyclic read-only dictionary terminates with an error")
	check(rc.size() == 1 and rc.has("self"), "cyclic read-only dictionary left unmutated")


func _test_depth_boundary() -> void:
	print("\n--- MAX_DEPTH boundary ---")
	# Depth counts every value: the innermost string of _make_deep(n) sits at
	# depth n + 1, so n = 31 puts a value exactly at depth 32 (the cap).
	var legal := AssetExtractor.extract(_make_deep(31), {})
	check(legal.error_message == "", "value at exactly MAX_DEPTH extracts without error")
	var over := AssetExtractor.extract(_make_deep(32), {})
	check(over.error_message != "", "value one level past MAX_DEPTH reports an error")


func _test_non_string_keys_survive() -> void:
	print("\n--- Non-string dictionary keys survive extraction ---")
	var res := AssetExtractor.extract({"meta": {1: "a", true: "yes"}, "after": "kept"}, {})
	check(res.error_message == "", "non-string keys produce no error (no silent abort)")
	check(res.cloned_state is Dictionary and res.cloned_state["meta"] is Dictionary, "subtree not nulled by a non-string key")
	if res.cloned_state is Dictionary and res.cloned_state["meta"] is Dictionary:
		check(res.cloned_state["meta"].get("1") == "a", "int key stringified in the clone")
		check(res.cloned_state["meta"].get("true") == "yes", "bool key stringified in the clone")
		check(res.cloned_state["after"] == "kept", "sibling values survive")


func _test_sentinel_like_string_passes_through() -> void:
	print("\n--- Strings that resemble the old error sentinel ---")
	var sneaky := "__ERROR__:not a real error, just user data"
	var res := AssetExtractor.extract({"s": sneaky}, {})
	check(res.error_message == "", "sentinel-like user string raises no error")
	check(res.cloned_state["s"] == sneaky, "sentinel-like user string passes through unchanged")

	var top := AssetExtractor.extract(sneaky, {})
	check(top.error_message == "", "top-level sentinel-like string state raises no error (old false positive)")
	check(top.cloned_state == sneaky, "top-level sentinel-like string state passes through unchanged")
