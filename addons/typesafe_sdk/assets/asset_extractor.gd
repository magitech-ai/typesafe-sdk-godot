class_name AssetExtractor
extends RefCounted
## Performs non-destructive copy-on-write traversal of request payloads,
## extracting TypeSafeImage assets and substituting them with reference strings.
##
## Structural failures — nesting deeper than MAX_DEPTH, circular references —
## are reported through Result.error_message. They are never embedded in the
## cloned payload, so a bad payload fails loudly before any request is sent.

const MAX_DEPTH: int = 32

## Prefix of the per-extract key used to detect circular Dictionary references.
## A random suffix is appended on every extract() call, so a user payload can
## never legitimately collide with the marker.
const CYCLE_MARKER_PREFIX := "__typesafe_visit_marker_"


class Result:
	var cloned_state: Variant
	var cloned_questions: Dictionary = {}
	var assets: Dictionary = {} # reference_str -> TypeSafeImage
	var has_images: bool = false
	var error_message: String = ""


static func extract(p_state: Variant, p_questions: Dictionary, p_explicit_assets: Variant = null) -> Result:
	var result := Result.new()
	var known_assets: Dictionary = {} # ref_str -> TypeSafeImage
	var cycle_marker := "%s%d" % [CYCLE_MARKER_PREFIX, randi()]
	var errors: Array = []

	# 1. Register explicit assets if provided
	if p_explicit_assets != null:
		if typeof(p_explicit_assets) == TYPE_DICTIONARY:
			for k in p_explicit_assets:
				var asset = p_explicit_assets[k]
				if asset is TypeSafeImage:
					known_assets[str(k)] = asset
					result.assets[str(k)] = asset
		elif typeof(p_explicit_assets) == TYPE_ARRAY:
			for asset in p_explicit_assets:
				if asset is TypeSafeImage:
					known_assets[(asset as TypeSafeImage).reference] = asset
					result.assets[(asset as TypeSafeImage).reference] = asset
		elif p_explicit_assets is TypeSafeImage:
			known_assets[(p_explicit_assets as TypeSafeImage).reference] = p_explicit_assets
			result.assets[(p_explicit_assets as TypeSafeImage).reference] = p_explicit_assets

	# 2. Extract and clone state
	var state_res: Variant = _clone_and_extract(p_state, result.assets, known_assets, errors, cycle_marker, 0)
	if errors.size() > 0:
		result.error_message = errors[0]
		return result
	result.cloned_state = state_res

	# 3. Extract and clone questions
	for q_key in p_questions:
		var q: Variant = p_questions[q_key]
		var q_source: Variant = q
		if q is Question:
			q_source = (q as Question).to_dict()
		if typeof(q_source) != TYPE_DICTIONARY:
			result.cloned_questions[q_key] = q
			continue
		var cloned_q: Variant = _clone_and_extract(q_source, result.assets, known_assets, errors, cycle_marker, 0)
		if errors.size() > 0:
			result.error_message = errors[0]
			return result
		result.cloned_questions[q_key] = cloned_q

	result.has_images = result.assets.size() > 0
	return result


static func _clone_and_extract(p_val: Variant, out_assets: Dictionary, known_assets: Dictionary, errors: Array, cycle_marker: String, depth: int) -> Variant:
	if depth > MAX_DEPTH:
		errors.append("Payload exceeds maximum nesting depth (%d). The payload may contain a circular reference." % MAX_DEPTH)
		return p_val

	if p_val is TypeSafeImage:
		var img: TypeSafeImage = p_val
		out_assets[img.reference] = img
		return img.reference

	match typeof(p_val):
		TYPE_DICTIONARY:
			var dict_val: Dictionary = p_val
			# Cycles are detected with a marker key held only while this
			# dictionary is on the active traversal path; it is erased on every
			# exit, so the user's payload is never observably modified.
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
			var cloned_dict := {}
			for k in dict_val:
				# Keys may be any Variant; only compare String keys against the
				# marker (a non-string == String comparison aborts the frame in
				# GDScript, which would silently null the subtree).
				if marker_set and typeof(k) == TYPE_STRING and k == cycle_marker:
					continue
				cloned_dict[str(k)] = _clone_and_extract(dict_val[k], out_assets, known_assets, errors, cycle_marker, depth + 1)
				if errors.size() > 0:
					break
			if marker_set:
				dict_val.erase(cycle_marker)
			return cloned_dict

		TYPE_ARRAY:
			# Arrays carry no cycle marker; a cycle looping only through arrays
			# is caught by the MAX_DEPTH cap above.
			var arr_val: Array = p_val
			var cloned_arr := []
			cloned_arr.resize(arr_val.size())
			for i in arr_val.size():
				cloned_arr[i] = _clone_and_extract(arr_val[i], out_assets, known_assets, errors, cycle_marker, depth + 1)
				if errors.size() > 0:
					break
			return cloned_arr

		TYPE_STRING:
			var str_val: String = p_val
			# Check if any known asset reference is inside this string
			for ref_key in known_assets:
				if ref_key in str_val:
					out_assets[ref_key] = known_assets[ref_key]
			return str_val

		_:
			return p_val
