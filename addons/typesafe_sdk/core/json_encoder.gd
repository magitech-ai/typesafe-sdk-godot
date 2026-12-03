class_name TypeSafeJson
extends RefCounted
## JSON encoding for outgoing request payloads, mirroring the Python SDK's
## `serialize()` (`_core/json.py`, `inf_nan_mode="strings"`): JSON has no
## NaN/Infinity tokens, so non-finite floats are emitted as the strings
## "NaN", "Infinity", and "-Infinity" everywhere in the request instead of
## invalid tokens (`1e99999`) or silently-nullified values.
##
## Structural failures — nesting deeper than MAX_DEPTH, circular references
## (reachable through user-supplied extra_body) — are reported through
## Result.error_message so the request fails loudly before anything is sent;
## they are never embedded in the encoded body.

const MAX_DEPTH: int = 32

## Prefix of the per-encode key used to detect circular Dictionary references.
## A random suffix is appended on every encode_request() call, so a user
## payload can never legitimately collide with the marker.
const CYCLE_MARKER_PREFIX := "__typesafe_json_visit_marker_"

const NAN_STRING := "NaN"
const INF_STRING := "Infinity"
const NEG_INF_STRING := "-Infinity"


class Result:
	var body: String = ""
	var error_message: String = ""


static func encode_request(p_payload: Variant) -> Result:
	var result := Result.new()
	var cycle_marker := "%s%d" % [CYCLE_MARKER_PREFIX, randi()]
	var errors: Array = []
	var encoded: Variant = _encode_value(p_payload, errors, cycle_marker, 0)
	if errors.size() > 0:
		result.error_message = errors[0]
		return result
	result.body = JSON.stringify(encoded)
	return result


static func _encode_value(p_val: Variant, errors: Array, cycle_marker: String, depth: int) -> Variant:
	if depth > MAX_DEPTH:
		errors.append("Payload exceeds maximum nesting depth (%d). The payload may contain a circular reference." % MAX_DEPTH)
		return p_val

	match typeof(p_val):
		TYPE_FLOAT:
			if is_nan(p_val):
				return NAN_STRING
			if is_inf(p_val):
				return NEG_INF_STRING if p_val < 0.0 else INF_STRING
			return p_val
		TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY:
			# Packed float arrays would otherwise reach JSON.stringify raw and
			# reintroduce the invalid-token/silent-null defect.
			var out_arr := []
			out_arr.resize(p_val.size())
			for i in p_val.size():
				out_arr[i] = _encode_value(p_val[i], errors, cycle_marker, depth + 1)
				if errors.size() > 0:
					break
			return out_arr
		TYPE_DICTIONARY:
			var dict_val: Dictionary = p_val
			# Cycles are detected with a marker key held only while this
			# dictionary is on the active traversal path; it is erased on every
			# exit, so the caller's payload is never observably modified.
			# Typed and read-only dictionaries cannot carry the marker; for
			# those the MAX_DEPTH cap above remains the guard.
			var trackable: bool = not dict_val.is_typed() and not dict_val.is_read_only()
			if trackable and dict_val.has(cycle_marker):
				errors.append("Circular reference detected in payload: a Dictionary contains itself at nesting depth %d." % depth)
				return p_val
			var marker_set := false
			if trackable:
				dict_val[cycle_marker] = true
				marker_set = true
			var out_dict := {}
			for k in dict_val:
				# Keys may be any Variant; only compare String keys against the
				# marker (a non-string == String comparison aborts the frame in
				# GDScript, which would silently null the subtree).
				if marker_set and typeof(k) == TYPE_STRING and k == cycle_marker:
					continue
				out_dict[k] = _encode_value(dict_val[k], errors, cycle_marker, depth + 1)
				if errors.size() > 0:
					break
			if marker_set:
				dict_val.erase(cycle_marker)
			return out_dict
		TYPE_ARRAY:
			# Arrays carry no cycle marker; a cycle looping only through arrays
			# is caught by the MAX_DEPTH cap above.
			var arr_val: Array = p_val
			var out_arr := []
			out_arr.resize(arr_val.size())
			for i in arr_val.size():
				out_arr[i] = _encode_value(arr_val[i], errors, cycle_marker, depth + 1)
				if errors.size() > 0:
					break
			return out_arr
		_:
			return p_val
