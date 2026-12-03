class_name TypeSafeJson
extends RefCounted
## JSON encoding for outgoing request payloads, mirroring the Python SDK's
## `serialize()` (`_core/json.py`, `inf_nan_mode="strings"`): JSON has no
## NaN/Infinity tokens, so non-finite floats are emitted as the strings
## "NaN", "Infinity", and "-Infinity" everywhere in the request instead of
## invalid tokens (`1e99999`) or silently-nullified values.

const NAN_STRING := "NaN"
const INF_STRING := "Infinity"
const NEG_INF_STRING := "-Infinity"


static func encode_request(p_payload: Variant) -> String:
	return JSON.stringify(_encode_value(p_payload))


static func _encode_value(p_val: Variant) -> Variant:
	match typeof(p_val):
		TYPE_FLOAT:
			if is_nan(p_val):
				return NAN_STRING
			if is_inf(p_val):
				return NEG_INF_STRING if p_val < 0.0 else INF_STRING
			return p_val
		TYPE_DICTIONARY:
			var dict_val: Dictionary = p_val
			var out := {}
			for k in dict_val:
				out[k] = _encode_value(dict_val[k])
			return out
		TYPE_ARRAY:
			var arr_val: Array = p_val
			var out := []
			out.resize(arr_val.size())
			for i in arr_val.size():
				out[i] = _encode_value(arr_val[i])
			return out
		_:
			return p_val
