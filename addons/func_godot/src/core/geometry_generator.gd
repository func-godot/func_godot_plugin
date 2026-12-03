@icon("res://addons/func_godot/icons/icon_slipgate.svg")
class_name FuncGodotGeometryGenerator extends RefCounted
## Geometry generation class that is instantiated by a [FuncGodotMap] node.

const _SIGNATURE: String = "[GEO]"

# Namespacing
const _VERTEX_EPSILON 	:= FuncGodotUtil._VERTEX_EPSILON
const _VERTEX_EPSILON2 	:= _VERTEX_EPSILON * _VERTEX_EPSILON

const _OriginType 	:= FuncGodotFGDSolidClass.OriginType

const _GroupData		:= FuncGodotData.GroupData
const _EntityData 		:= FuncGodotData.EntityData
const _BrushData 		:= FuncGodotData.BrushData
const _PatchData 		:= FuncGodotData.PatchData
const _PatchVertex		:= FuncGodotData.PatchData.Vertex
const _FaceData 		:= FuncGodotData.FaceData
const _VertexGroupData	:= FuncGodotData.VertexGroupData
const _DisplacementData	:= FuncGodotData.DisplacementData

# Class members
var map_settings: FuncGodotMapSettings = null
var hyperplane_size: float = 512.0
var entity_data: Array[_EntityData]
var texture_materials: Dictionary[String, Material]
var texture_sizes: Dictionary[String, Vector2]

# Signals

## Emitted when beginning a new step of the generation process.
signal declare_step(step: String)

func _init(settings: FuncGodotMapSettings = null, hplane_size: float = 512.0) -> void:
	map_settings = settings
	hyperplane_size = hplane_size

#region TOOLS
func is_skip(face: _FaceData) -> bool:
	return FuncGodotUtil.is_skip(face.texture, map_settings)

func is_clip(face: _FaceData) -> bool:
	return FuncGodotUtil.is_clip(face.texture, map_settings)

func is_origin(face: _FaceData) -> bool:
	return FuncGodotUtil.is_origin(face.texture, map_settings)

#endregion

#region PATCHES
func sample_bezier_curve(controls: Array[Vector3], t: float) -> Vector3:
	var points: Array[Vector3] = controls.duplicate()
	for i in controls.size():
		for j in controls.size() - 1 - i:
			points[j] = points[j].lerp(points[j + 1], t)
	return points[0]

func sample_bezier_surface(controls: Array[Vector3], width: int, height: int, u: float, v: float) -> Vector3:
	var curve: Array[Vector3] = []
	for x in range(width):
		var col: Array[Vector3] = []
		for y in range(height):
			var idx := y * width + x
			col.append(controls[idx])
		curve.append(sample_bezier_curve(col, v))
	return sample_bezier_curve(curve, u)

# Generate patch triangle indices
func get_triangle_indices(width: int, height: int) -> Array[int]:
	var indices: Array[int] = []
	if width < 2 or height < 2:
		return indices
	
	for row in range(height - 1):
		for col in range(width - 1):
			## First triangle of the square; top left, top right, bottom left
			indices.append(col + row * width)             
			indices.append((col + 1) + row * width)       
			indices.append(col + (row + 1) * width)      
			 
			## Second triangle of the square; top right, bottom right, bottom left
			indices.append((col + 1) + row * width)       
			indices.append((col + 1) + (row + 1) * width) 
			indices.append(col + (row + 1) * width)      
	return indices

const MIN_PATCH_SIZE: int = 3
const MAX_PATCH_SIZE: int = 16

## Returns approximated points on a curve from a [FuncGodotData.PatchData].
func get_patch_mesh_curve(patch: _PatchData) -> PackedVector3Array:
	# Adaptation of PutMeshOnCurve in q3map/mesh.c
	# https://github.com/id-Software/Quake-III-Arena/blob/master/q3map/mesh.c#L257
	var width: int = patch.size.x
	var height: int = patch.size.y
	var vertices: PackedVector3Array
	vertices.resize(patch.vertices.size())
	for i in range(vertices.size()):
		vertices[i] = patch.vertices[i].xyz
	
	# Put all the approximating points on the vertices
	for i in range(width):
		for j in range(1, height, 2):
			for l in range(3):
				var prev: float = (vertices[j * width + i][l] + vertices[(j + 1) * width + i][l]) * 0.5
				var next: float = (vertices[j * width + i][l] + vertices[(j - 1) * width + i][l]) * 0.5
				vertices[j * width + 1][l] = (prev + next) * 0.5
	
	for j in range(height):
		for i in range(1, width, 2):
			for l in range(3):
				var prev: float = (vertices[j * width + i][l] + vertices[j * width + i + 1][l]) * 0.5
				var next: float = (vertices[j * width + i][l] + vertices[j * width + i - 1][l]) * 0.5
				vertices[j * width + i][l] = (prev + next) * 0.5
	
	return vertices

## Generates the [member FuncGodotData.PatchData.normals] array from a [PackedVector3Array].
func generate_patch_mesh_normals(patch: _PatchData, vertices: PackedVector3Array) -> void:
	# Adaptation of void MakeMeshNormals in q3map/mesh.c
	# https://github.com/id-Software/Quake-III-Arena/blob/master/q3map/mesh.c#L147
	var width: int = patch.size.x
	var height: int = patch.size.y
	
	var wrap_width: bool = false
	for i in range(height):
		if (vertices[i * width] - vertices[i * width + width - 1]).length() > 1.0:
			if i == height:
				wrap_width = true
			break
	
	var wrap_height: bool = false
	for i in range(width):
		if (vertices[i] - vertices[i + (height - 1) * width]).length() > 1.0:
			if (i == width):
				wrap_height = true
			break
	
	var around: PackedVector3Array
	around.resize(8)
	var good: Array[bool]
	good.resize(8)
	const neighbors: Array[Vector2i] = [Vector2i(0,1), Vector2i(1,1), Vector2i(1,0), Vector2i(1,-1), Vector2i(0,-1), Vector2i(-1,-1), Vector2i(-1,0), Vector2i(-1,1)]
	for i in range(width):
		for j in range(height):
			for k in range(8):
				around[k] = Vector3.ZERO
				good[k] = false
				
				for dist in range(1, 4):
					var x: int = i + neighbors[k].x * dist
					var y: int = j + neighbors[k].y * dist
					if wrap_width:
						if x < 0:
							x = width - 1 + x
						elif x >= width:
							x = 1 + x - width
					if wrap_height:
						if y < 0:
							y = height - 1 + y
						elif y >= height:
							y = 1 + y - height
					
					if x < 0 or x >= width or y < 0 or y >= height:
						break	# Edge of patch
					
					var temp: Vector3 = (vertices[y * width + x] - vertices[j * width + 1]).normalized()
					if temp.length_squared() == 0.0:
						continue	# Degenerate edge, get more distance
					else:
						good[k] = true
						around[k] = temp
						break
			
			var sum: Vector3 = Vector3.ZERO
			for k in range(8):
				if !good[k] or !good[(k + 1) & 7]:
					continue	# Didn't get two points
				var normal: Vector3 = around[(k + 1) & 7].cross(around[k]).normalized()
				if normal.length_squared() == 0.0:
					continue
				sum += normal
			
			patch.vertices[j * width + i].normal = sum.normalized()

const MAX_EXPANDED_AXIS: int = 128
func subdivide_patch_mesh(patch: _PatchData, max_error: float, min_length: float) -> _PatchData:
	var width: int = patch.size.x
	var height: int = patch.size.y
	
	var expand: Array[Array]
	expand.resize(MAX_EXPANDED_AXIS)
	for i in range(MAX_EXPANDED_AXIS):
		var verts: Array[_PatchVertex]
		verts.resize(MAX_EXPANDED_AXIS)
		expand[i] = verts
	
	for i in range(width):
		for j in range(height):
			expand[j][i] = patch.vertices[j * width + i].duplicate()
	
	var original_heights: PackedInt32Array
	original_heights.resize(MAX_EXPANDED_AXIS)
	for i in range(height):
		original_heights[i] = i
	
	var original_widths: PackedInt32Array
	original_widths.resize(MAX_EXPANDED_AXIS)
	for i in range(width):
		original_widths[i] = i
	
	var prev_xyz: Vector3
	var next_xyz: Vector3
	var mid_xyz: Vector3
	
	# Horizontal subdivisions
	for j in range(0, width - 2, 2):
		# Check subdivided midpoints against control points
		var i: int = 0
		while i < height:
			prev_xyz = (expand[i][j+1] as _PatchVertex).xyz - (expand[i][j] as _PatchVertex).xyz
			next_xyz = (expand[i][j+2] as _PatchVertex).xyz - (expand[i][j+1] as _PatchVertex).xyz
			mid_xyz = ((expand[i][j] as _PatchVertex).xyz + (expand[i][j+1] as _PatchVertex).xyz * 2.0 + (expand[i][j+2] as _PatchVertex).xyz) * 0.25
			
			# If the span length is too long, force a subdivision
			if prev_xyz.length() > min_length or next_xyz.length() > min_length:
				break
			
			# See if this midpoint is off far enough to subdivide
			if ((expand[i][j+1] as _PatchData).xyz - mid_xyz).length() > max_error:
				break
			
			i += 1
		
		if width + 2 >= MAX_EXPANDED_AXIS:
			break	# Can't subdivide anymore
		
		if i == height:
			continue	# Didn't need subdivision
		
		# Insert two columns and replace the peak
		width += 2
		
		for k in range(width - 1, j +3, -1):
			original_widths[k] = original_widths[k-2]
		original_widths[j+3] = original_widths[j+1]
		original_widths[j+2] = original_widths[j+1]
		original_widths[j+1] = original_widths[j]
		
		i = 0
		while i < height:
			var prev: _PatchVertex = (expand[i][j] as _PatchVertex).lerp_vertex((expand[i][j+1] as _PatchVertex), 0.5)
			var next: _PatchVertex = (expand[i][j+1] as _PatchVertex).lerp_vertex((expand[i][j+2] as _PatchVertex), 0.5)
			var mid: _PatchVertex = prev.lerp_vertex(next, 0.5)
			
			for k in range(width - 1, j + 3, -1):
				expand[i][k] = expand[i][k-2]
			expand[i][j+1] = prev
			expand[i][j+2] = mid
			expand[i][j+3] = next
			
			i += 1
		
		# Back up and recheck this set again, it may need more subdivision
		j -= 2
	
	# Vertical subdivisions
	for j in range(0, height - 2, 2):
		# Check subdivided midpoints against control points
		var i: int = 0
		while i < width:
			prev_xyz = (expand[j+1][i] as _PatchVertex).xyz - (expand[j][i] as _PatchVertex).xyz
			next_xyz = (expand[j+2][i] as _PatchVertex).xyz - (expand[j+1][i] as _PatchVertex).xyz
			mid_xyz = ((expand[j][i] as _PatchVertex).xyz + (expand[j+1][i] as _PatchVertex).xyz * 2.0 + (expand[j+2][i] as _PatchVertex).xyz) * 0.25
			
			# If the span length is too long, force a subdivision
			if prev_xyz.length() > min_length or next_xyz.length() > min_length:
				break
			
			# See if this midpoint is off far enough to subdivide
			if ((expand[i][j+1] as _PatchData).xyz - mid_xyz).length() > max_error:
				break
			
			i += 1
		
		if height + 2 >= MAX_EXPANDED_AXIS:
			break	# Can't subdivide anymore
		
		if i == width:
			continue	# Didn't need subdivision
		
		# Insert two columns and replace the peak
		height += 2
		
		for k in range(height - 1, j + 3, -1):
			original_heights[k] = original_heights[k-2]
		original_heights[j+3] = original_heights[j+1]
		original_heights[j+2] = original_heights[j+1]
		original_heights[j+1] = original_heights[j]
		
		i = 0
		while i < width:
			var prev: _PatchVertex = (expand[j][i] as _PatchVertex).lerp_vertex((expand[j+1][i] as _PatchVertex), 0.5)
			var next: _PatchVertex = (expand[j+1][i] as _PatchVertex).lerp_vertex((expand[j+2][i] as _PatchVertex), 0.5)
			var mid: _PatchVertex = prev.lerp_vertex(next, 0.5)
			
			for k in range(height - 1, j + 3, -1):
				expand[k][i] = expand[k-2][i]
			expand[j+1][i] = prev
			expand[j+2][i] = mid
			expand[j+3][i] = next
			
			i += 1
		
		# Back up and recheck this set again, it may need more subdivision
		j -= 2
	
	# Collapse the verts
	var out: _PatchData = _PatchData.new()
	out.size = Vector2i(width, height)
	out.vertices.resize(width * height)
	for i in range(width):
		for j in range(height):
			out.vertices[j * width + i] = (expand[j][i] as _PatchVertex)
	return out

const SUBDIVISION_LIMIT: float = 8.0
func filter_patch_surface(patch: _PatchData) -> void:
	var subdivided_patch: _PatchData = subdivide_patch_mesh(patch, SUBDIVISION_LIMIT, 32)
	
	var width: int = subdivided_patch.size.x
	var height: int = subdivided_patch.size.y
	var winding: Array[PackedVector3Array]
	for i in range(width -1):
		for j in range(height - 1):
			var w1: PackedVector3Array = PackedVector3Array()
			w1.append(subdivided_patch.vertices[j * width + i].xyz)
			w1.append(subdivided_patch.vertices[j * width + i + 1].xyz)
			w1.append(subdivided_patch.vertices[(j+1) * width + i].xyz)
			winding.append(w1)
			var w2: PackedVector3Array = PackedVector3Array()
			w2.append(subdivided_patch.vertices[j * width + i + 1].xyz)
			w2.append(subdivided_patch.vertices[(j+1) * width + i + 1].xyz)
			w2.append(subdivided_patch.vertices[(j+1) * width + i].xyz)
			winding.append(w2)

func generate_patch_mesh_geometry(entity: _EntityData) -> void:
	for patch in entity.patches:
		# To make valid normals for patches with degenerate edges, 
		# we need to make a copy of the mesh points and put the approximating points onto the curve.
		var curve: PackedVector3Array = get_patch_mesh_curve(patch)
		generate_patch_mesh_normals(patch, curve)
		filter_patch_surface(patch)

#endregion

#region BRUSHES
func generate_base_winding(plane: Plane) -> PackedVector3Array:
	var up := Vector3.UP
	if abs(plane.normal.dot(up)) > 0.9:
		up = Vector3.RIGHT

	var right: Vector3 = plane.normal.cross(up).normalized()
	var forward: Vector3 = right.cross(plane.normal).normalized()
	var centroid: Vector3 = plane.get_center()

	# Construct oversized square on the plane to clip against
	var winding := PackedVector3Array()
	var h: float = hyperplane_size
	winding.append(centroid + (right *  h) + (forward *  h))
	winding.append(centroid + (right * -h) + (forward *  h))
	winding.append(centroid + (right * -h) + (forward * -h))
	winding.append(centroid + (right *  h) + (forward * -h))
	return winding

func generate_face_geometry(brush: _BrushData, face_index: int, vertex_merge_distance: float = 0.0) -> void:
	var face: _FaceData = brush.faces[face_index]
	var plane: Plane = face.plane
	
	# Generate initial square polygon to clip other planes against
	var winding: PackedVector3Array = generate_base_winding(plane)
	for other_face_index in brush.faces.size():
		if other_face_index == face_index:
			continue
		
		# NOTE: This may need to be recentered to the origin, then moved back to the correct face position
		# This problem may arise from floating point inaccuracy, given a large enough initial brush
		winding = Geometry3D.clip_polygon(winding, brush.faces[other_face_index].plane)
		if winding.is_empty():
			break
	
	var default_vertex_color: Color = ProjectSettings.get_setting("func_godot/default_vertex_color", Color.WHITE)
	
	if face.displacement:
		var disp_info: _DisplacementData = face.displacement
		var start_point: int = 0
		var closest: float = INT32_MAX
		for i in range(len(winding)):
			var dst: float = disp_info.start_position.distance_squared_to(winding[i])
			if dst < closest:
				start_point = i
				closest = dst
		
		var p1: Vector3 = winding[start_point]
		var p2: Vector3 = winding[(start_point + 1) % len(winding)]
		var p3: Vector3 = winding[(start_point + 3) % len(winding)]
		var p4: Vector3 = winding[(start_point + 2) % len(winding)]
		
		var texture_blend_channel: int = ProjectSettings.get_setting("func_godot/vmf_displacement_texture_blend_channel", 3)
		
		var edge_length: int = disp_info.edge_length
		var disp_size: int = edge_length * edge_length
		
		face.normals.resize(disp_size)
		face.vertices.resize(disp_size)
		face.tangents.resize(disp_size * 4)
		face.colors.resize(disp_size)
		
		for r in range(edge_length):
			for c in range(edge_length):
				var h: Vector3 = p1.lerp(p2, inverse_lerp(0, edge_length - 1, r))
				var v: Vector3 = p3.lerp(p4, inverse_lerp(0, edge_length - 1, r))
				var position: Vector3 = h.lerp(v, inverse_lerp(0, edge_length - 1, c))
				var index: int = (r * edge_length) + c
				
				var field_normal: Vector3 = disp_info.normals[index]
				var height: Vector3 = field_normal * disp_info.distances[index]
				var offset: Vector3 = disp_info.offsets[index]
				
				# CHECKME: Source adds elevation along the plane normal, and never actually reads offset_normals (?)
				#var height_offset: Vector3 = disp_info.offset_normals[index] * disp_info.elevation
				var height_offset: Vector3 = face.plane.normal * disp_info.elevation
				
				# Final actual vertex position: true position + field normal + offset + plane normal * elevation
				var vertex: Vector3 = position + height + offset + height_offset
				face.vertices[index] = vertex
				
				var vertex_color: Color = default_vertex_color
				vertex_color[texture_blend_channel] = disp_info.alphas[index]
				face.colors[index] = vertex_color
		
		# Compute actual vertex normals with the vertex information
		# See CCoreDispInfo::CalcNormalFromEdges in the Source SDK builddisp.cpp
		# https://github.com/ValveSoftware/source-sdk-2013/blob/master/src/public/builddisp.cpp#L1732
		
		var get_vertex := func(row: int, col: int) -> Vector3: return face.vertices[col * edge_length + row]
		var op_cross_norm := func(a: Vector3, b: Vector3) -> Vector3: return b.cross(a).normalized()
		
		var is_edge: Array[bool] = [false, false, false, false]
		
		for col in edge_length:
			for row in edge_length:
				is_edge[0] = row - 1 >= 0
				is_edge[1] = col + 1 <= edge_length - 1
				is_edge[2] = row + 1 <= edge_length - 1
				is_edge[3] = col - 1 >= 0
				
				var p: Vector3 = get_vertex.call(row, col)
				var accum := Vector3.ZERO
				var count: int = 0
				
				if is_edge[1] and is_edge[2]:
					var b: Vector3 = get_vertex.call(row + 1, col)
					accum += op_cross_norm.call(get_vertex.call(row, col + 1) - p, b - p)
					accum += op_cross_norm.call(get_vertex.call(row, col + 1) - b, get_vertex.call(row + 1, col + 1) - b)
					count += 2
				
				if is_edge[0] and is_edge[1]:
					var b: Vector3 = get_vertex.call(row - 1, col)
					accum += op_cross_norm.call(get_vertex.call(row - 1, col + 1) - b, p - b)
					accum += op_cross_norm.call(get_vertex.call(row - 1, col + 1) - p, get_vertex.call(row, col + 1) - p)
					count += 2
				
				if is_edge[0] and is_edge[3]:
					var b1: Vector3 = get_vertex.call(row - 1, col - 1)
					var b2: Vector3 = get_vertex.call(row, col - 1)
					accum += op_cross_norm.call(get_vertex.call(row - 1, col) - b1, b2 - b1)
					accum += op_cross_norm.call(get_vertex.call(row - 1, col) - b2, p - b2)
					count += 2
				
				if is_edge[2] and is_edge[3]:
					var b1: Vector3 = get_vertex.call(row, col - 1)
					var b2: Vector3 = get_vertex.call(row + 1, col - 1)
					accum += op_cross_norm.call(p - b1, b2 - b1)
					accum += op_cross_norm.call(p - b2, get_vertex.call(row + 1, col) - b2)
					count += 2
				
				face.normals[col * edge_length + row] = accum / float(count)
		
		# Tangents rely on corrected normal generation and must be performed after that is populated 
		for i in disp_size:
			var tangent: PackedFloat32Array = FuncGodotUtil.get_displacement_tangent(
				face.uv_axes[0],
				face.uv_axes[1],
				face.normals[i],
			 	face.plane.normal
			)
			
			var tangent_index: int = i * 4
			face.tangents[tangent_index] 	 = tangent[1] # Y
			face.tangents[tangent_index + 1] = tangent[2] # Z
			face.tangents[tangent_index + 2] = tangent[0] # X
			face.tangents[tangent_index + 3] = tangent[3] # W
		
		return
	
	# Standard brush face
	# Perform rounding and merge adjacent vertices that are equivalent
	if vertex_merge_distance > 0:
		var merged_winding : PackedVector3Array = PackedVector3Array()
		var prev_vtx : Vector3 = winding[0].snappedf(vertex_merge_distance)
		merged_winding.append(prev_vtx)
		for i in range(1, winding.size()):
			var cur_vtx : Vector3 = winding[i].snappedf(vertex_merge_distance)
			if prev_vtx != cur_vtx:
				merged_winding.append(cur_vtx)
			prev_vtx = cur_vtx
		winding = merged_winding
		
	face.vertices = winding
	face.normals.resize(face.vertices.size())
	face.normals.fill(face.plane.normal)
	
	var tangent: PackedFloat32Array = FuncGodotUtil.get_face_tangent(face, face.plane.normal)
	face.tangents.resize(face.vertices.size() * 4)
	# Convert into OpenGL coordinates
	for i in face.vertices.size():
		var tangent_index = i * 4
		face.tangents[tangent_index] = tangent[1] # Y
		face.tangents[tangent_index + 1] = tangent[2] # Z
		face.tangents[tangent_index + 2] = tangent[0] # X
		face.tangents[tangent_index + 3] = tangent[3] # Binormal direction
	
	face.colors.resize(face.vertices.size())
	face.colors.fill(default_vertex_color)

func generate_brush_geometry(entity: _EntityData) -> void:
	var vertex_merge_distance: float = entity.properties.get(map_settings.vertex_merge_distance_property, 0.0) as float
	for brush in entity.brushes:
		for face_index in brush.faces.size():
			generate_face_geometry(brush, face_index, vertex_merge_distance)

#endregion

func generate_entity_geometry(entity_index: int) -> void:
	var entity: _EntityData = entity_data[entity_index]
	generate_brush_geometry(entity)
	generate_patch_mesh_geometry(entity)

func determine_entity_origins(entity_index: int) -> void:
	var entity: _EntityData = entity_data[entity_index]
	var origin_type := _OriginType.BRUSH
		
	if entity.definition is not FuncGodotFGDSolidClass:
		if entity.brushes.is_empty():
			return
	else:
		origin_type = entity.definition.origin_type
	
	if entity_index == 0:
		entity.origin = Vector3.ZERO
		return
	
	var entity_mins: Vector3 = Vector3.INF
	var entity_maxs: Vector3 = Vector3.INF
	var origin_mins: Vector3 = Vector3.INF
	var origin_maxs: Vector3 = -Vector3.INF
	
	for brush in entity.brushes:
		for face in brush.faces:
			for vertex in face.vertices:
				if entity_mins != Vector3.INF:
					entity_mins = entity_mins.min(vertex)
				else:
					entity_mins = vertex
				if entity_maxs != Vector3.INF:
					entity_maxs = entity_maxs.max(vertex)
				else:
					entity_maxs = vertex
				
				if brush.origin:
					if origin_mins != Vector3.INF:
						origin_mins = origin_mins.min(vertex)
					else:
						origin_mins = vertex
					if origin_maxs != Vector3.INF:
						origin_maxs = origin_maxs.max(vertex)
					else:
						origin_maxs = vertex
	
	# Default origin type is BOUNDS_CENTER
	if entity_maxs != Vector3.INF and entity_mins != Vector3.INF:
		entity.origin = entity_maxs - ((entity_maxs - entity_mins) * 0.5)
	
	if origin_type != _OriginType.BOUNDS_CENTER and entity.brushes.size() > 0:
		match origin_type:
			_OriginType.ABSOLUTE, _OriginType.RELATIVE:
				if "origin" in entity.properties:
					var origin_prop = entity.properties["origin"]
					match typeof(origin_prop):
						TYPE_VECTOR3, TYPE_VECTOR3I:
							origin_prop = FuncGodotUtil.id_to_opengl(Vector3(origin_prop)) * map_settings.scale_factor
						TYPE_STRING:
							var origin_comps: PackedFloat64Array = entity.properties["origin"].split_floats(" ")
							if origin_comps.size() > 2:
								origin_prop = Vector3(origin_comps[0], origin_comps[1], origin_comps[2]) * map_settings.scale_factor
					if typeof(origin_prop) == TYPE_VECTOR3:
						if origin_type == _OriginType.ABSOLUTE:
							entity.origin = origin_prop
						else: # _OriginType.RELATIVE
							entity.origin += origin_prop
				
			_OriginType.BRUSH:
				if origin_mins != Vector3.INF:
					entity.origin = origin_maxs - ((origin_maxs - origin_mins) * 0.5)
			
			_OriginType.BOUNDS_MINS:
				entity.origin = entity_mins
			
			_OriginType.BOUNDS_MAXS:
				entity.origin = entity_maxs
			
			_OriginType.AVERAGED:
				entity.origin = Vector3.ZERO
				var vertices: PackedVector3Array
				for brush in entity.brushes:
					for face in brush.faces:
						vertices.append_array(face.vertices)
				entity.origin = FuncGodotUtil.op_vec3_avg(vertices)

func wind_entity_faces(entity_index: int) -> void:
	var entity: _EntityData = entity_data[entity_index]
	for brush in entity.brushes:
		for face in brush.faces:
			# Faces should already be wound from the new generation process, but this should be tested further first.
			face.wind()
			face.index_vertices()

func smooth_entity_vertices(entity_index: int) -> void:
	var entity: _EntityData = entity_data[entity_index]
	if not entity.is_smooth_shaded(map_settings.entity_smoothing_property):
		return
	
	var smoothing_angle: float = deg_to_rad(entity.get_smoothing_angle(map_settings.entity_smoothing_angle_property))
	var vertex_map: Dictionary[Vector3, _VertexGroupData] = {}
	
	# Group vertices by position and build map. NOTE: Vector3 keys can suffer from floating point precision.
	# However, the vertex position should have already been snapped to _VERTEX_EPSILON. 
	for brush in entity.brushes:
		for face in brush.faces:
			for i in face.vertices.size():
				var pos := face.vertices[i].snappedf(_VERTEX_EPSILON)
				
				if not vertex_map.has(pos):
					vertex_map[pos] = _VertexGroupData.new()
				
				var data := vertex_map[pos]
				data.faces.append(face)
				data.face_indices.append(i)
	
	var smoothed_normals: PackedVector3Array
	
	for vertex_group in vertex_map.values():
		if vertex_group.faces.size() <= 1:
			continue
		
		# Collect final normals in a temporary arrays
		# These cannot be applied until all original normals have been checked.
		smoothed_normals = []
		
		for i in vertex_group.faces.size():
			var this_face: _FaceData = vertex_group.faces[i]
			var this_index: int = vertex_group.face_indices[i]
			var this_normal: Vector3 = this_face.normals[this_index] 
			var average_normal: Vector3 = this_normal
			
			for j in vertex_group.faces.size():
				# Skip this face
				if i == j:
					continue
				
				var other_face: _FaceData = vertex_group.faces[j]
				var other_index: int = vertex_group.face_indices[j]
				var other_normal: Vector3 = other_face.normals[other_index]
				
				if this_normal.angle_to(other_normal) <= smoothing_angle:
					average_normal += other_normal
			
			# Store the averaged normal
			smoothed_normals.append(average_normal.normalized())
			
		# Apply smoothed normals back to face data
		for i in vertex_group.faces.size():
			var face: _FaceData = vertex_group.faces[i]
			var index: int = vertex_group.face_indices[i]
			face.normals[index] = smoothed_normals[i]
	return

func get_plane_lookup_key(plane: Plane) -> Vector4i:
	# I don't think this constant needs to be exposed, but it avoids floating point errors
	const OCCLUSION_PRECISION := 100.0;

	return Vector4i(
		int(round(plane.normal.x*OCCLUSION_PRECISION)),
		int(round(plane.normal.y*OCCLUSION_PRECISION)),
		int(round(plane.normal.z*OCCLUSION_PRECISION)),
		int(round(plane.d*OCCLUSION_PRECISION))
	)

func generate_entity_surfaces(entity_index: int) -> void:
	var entity: _EntityData = entity_data[entity_index]
	
	# Don't build for non-solid classes or solids without any brushes.
	if not entity or entity.brushes.is_empty():
		return
	
	var def: FuncGodotFGDSolidClass
	if entity.definition is not FuncGodotFGDSolidClass:
		def = FuncGodotFGDSolidClass.new()
	else:
		def = entity.definition
	
	var op_entity_ogl_xf: Callable = func(v: Vector3) -> Vector3:
		return (FuncGodotUtil.id_to_opengl(v - entity.origin))
	
	# Surface groupings <texture_name, Array[Face]>
	var surfaces: Dictionary[String, Array] = {}

	# Metadata
	var current_metadata_index: int = 0
	var texture_names_metadata: Array[StringName] = []
	var textures_metadata: PackedInt32Array = []
	var vertices_metadata: PackedVector3Array = []
	var normals_metadata: PackedVector3Array = []
	var positions_metadata: PackedVector3Array = []
	var shape_to_face_metadata: Array[PackedInt32Array] = []
	var face_index_metadata_map: Dictionary[_FaceData, PackedInt32Array] = {}
	
	# Arrange faces by surface texture
	for brush in entity.brushes:
		for face in brush.faces:
			if is_skip(face) or is_origin(face):
				continue
			
			if not surfaces.has(face.texture):
				surfaces[face.texture] = []
			surfaces[face.texture].append(face)
	
	# Cache order for consistency when rebuilding 
	var textures: Array[String] = surfaces.keys()
	
	# Output mesh data
	var mesh := ArrayMesh.new()
	var mesh_arrays: Array[Array] = []
	var build_concave: bool = entity.is_collision_concave()
	var concave_vertices: PackedVector3Array

	# Iteration variables
	var arrays: Array
	var faces: Array
	
	# MULTISURFACE SCOPE BEGIN
	for texture_name in textures:
		# SURFACE SCOPE BEGIN
		faces = surfaces[texture_name]
		
		# Get texture index for metadata
		var tex_index: int = texture_names_metadata.size()
		if def.add_textures_metadata:
			texture_names_metadata.append(texture_name)

		# Prepare new array
		arrays = Array()
		arrays.resize(ArrayMesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] 	= PackedVector3Array()
		arrays[Mesh.ARRAY_NORMAL] 	= PackedVector3Array()
		arrays[Mesh.ARRAY_TANGENT] 	= PackedFloat32Array()
		arrays[Mesh.ARRAY_TEX_UV] 	= PackedVector2Array()
		arrays[Mesh.ARRAY_INDEX] 	= PackedInt32Array()
		arrays[Mesh.ARRAY_COLOR]	= PackedColorArray()
		
		# Begin fresh index offset for this subarray
		var index_offset: int = 0
		# build lookup table if we're doing cull interior faces
		var interior_faces_lookup_dict : Dictionary; # [Vector4i, Array[_FaceData]]
		if entity.properties.get(map_settings.cull_interior_faces_property, false):
			for face: _FaceData in faces:
				var vec := get_plane_lookup_key(face.plane)
				if interior_faces_lookup_dict.has(vec):
					(interior_faces_lookup_dict[vec] as Array[_FaceData]).push_back(face)
				else:
					interior_faces_lookup_dict[vec] = [face]
		
		for face: _FaceData in faces:
			# FACE SCOPE BEGIN
			
			# Reject invalid faces
			if face.vertices.size() < 3 or is_skip(face) or is_origin(face):
				continue
			
			#region Reject interior faces only if desired
			if entity.properties.get(map_settings.cull_interior_faces_property, false):
				var remove_face := false
				# We want to lookup opposite planes
				var opposite_plane = Plane(face.plane)
				opposite_plane.d *= -1;
				opposite_plane.normal *= -1;
				var vec := get_plane_lookup_key(opposite_plane)
				var faces_from_lookup = ((interior_faces_lookup_dict.get(vec, [])) as Array[_FaceData]);
				
				for face2: _FaceData in faces_from_lookup:
					if face == face2:
						continue
					# Are the planes aligned?
					if !face2.plane.has_point(face.plane.get_center(), 0.0001):
						continue
					# Opposite planes
					if !(face.plane.normal*-1.0).is_equal_approx(face2.plane.normal):
						continue;
					
					# Check for faces that share all their vertices.
					var all_verts_in_face := true
					for vert in face.vertices:
						if !face2.vertices.has(vert):
							all_verts_in_face = false
							break;
					if all_verts_in_face:
						remove_face = true
						break
					
					# Check if all vertices of Face1 intersect with any triangle of face 2
					# If they do, then Face 1 is entirely overlapped on Face 2 and we can remove Face 1
					var all_verts_in_face2 := true
					for vert in face.vertices:
						var vert_in_any_tri := false
						var from := vert - face2.plane.normal*0.001
						var to := face2.plane.normal*0.001
						
						# Loop over all triangles in face 2 and see if the vert intersects any of them
						for i in ((face2.indices.size()/3)):
							var intersect = Geometry3D.ray_intersects_triangle(
								from,
								to,
								face2.vertices[face2.indices[i*3]],
								face2.vertices[face2.indices[i*3 + 1]],
								face2.vertices[face2.indices[i*3 + 2]]
							)
							if !intersect:
								continue
							if intersect:
								vert_in_any_tri = true
								break;
						# This vert didn't show up any triangle, can't remove this face
						if !vert_in_any_tri:
							all_verts_in_face2 = false
							break
					# All verts of face 1 are in face 2, so we can safely remove that face
					if all_verts_in_face2:
						remove_face = true
						break;
				if remove_face:
					continue;
			#endregion
			
			# Create trimesh points regardless of texture
			if build_concave:
				var tris: PackedVector3Array
				tris.resize(face.indices.size())
				
				# Add triangles from face indices directly
				# TODO: This can possibly be merged with the below loop in a clever way
				for i in face.indices.size():
					tris[i] = op_entity_ogl_xf.call(face.vertices[face.indices[i]])
				
				concave_vertices.append_array(tris)
				
			# Do not generate visuals for clip textures
			if is_clip(face):
				continue
			
			# Handle metadata for this face
			# Add metadata per triangle rather than per face to keep consistent metadata
			var num_tris = face.indices.size() / 3
			if def.add_textures_metadata:
				var tex_array: Array[int] = []
				tex_array.resize(num_tris)
				tex_array.fill(tex_index)
				textures_metadata.append_array(tex_array)
			if def.add_face_normal_metadata:
				var normal_array: Array[Vector3] = []
				normal_array.resize(num_tris)
				normal_array.fill(FuncGodotUtil.id_to_opengl(face.plane.normal))
				normals_metadata.append_array(normal_array)
			if def.add_face_position_metadata:
				for i in num_tris:
					var triangle_indices: Array[int] = []
					var triangle_vertices: Array[Vector3] = []
					triangle_indices.assign(face.indices.slice(i * 3, i * 3 + 3))
					triangle_vertices.assign(triangle_indices.map(func(idx : int) -> Vector3: return face.vertices[idx]))
					var position := FuncGodotUtil.op_vec3_avg(triangle_vertices)
					positions_metadata.append(op_entity_ogl_xf.call(position))
			if def.add_vertex_metadata:
				for i in face.indices:
					vertices_metadata.append(op_entity_ogl_xf.call(face.vertices[i]))
			if def.add_collision_shape_to_face_indices_metadata:
				face_index_metadata_map[face] = PackedInt32Array(range(current_metadata_index, current_metadata_index + num_tris))
			current_metadata_index += num_tris
			
			# Append face data to surface array
			for i in face.vertices.size():
				# TODO: Mesh metadata may be generated here.
				var v: Vector3 = face.vertices[i]
				arrays[ArrayMesh.ARRAY_VERTEX].append(op_entity_ogl_xf.call(v))
				arrays[ArrayMesh.ARRAY_NORMAL].append(FuncGodotUtil.id_to_opengl(face.normals[i]))
				var tx_sz: Vector2 = texture_sizes.get(face.texture, Vector2.ONE * map_settings.inverse_scale_factor)
				arrays[ArrayMesh.ARRAY_TEX_UV].append(FuncGodotUtil.get_face_vertex_uv(v, face, tx_sz))
				
				for j in 4:
					arrays[ArrayMesh.ARRAY_TANGENT].append(face.tangents[(i * 4) + j])
				
				arrays[ArrayMesh.ARRAY_COLOR].append(face.colors[i])
			
			# Create offset indices for the visual mesh
			var op_shift_index: Callable = (func(a: int) -> int: return a + index_offset)
			arrays[ArrayMesh.ARRAY_INDEX].append_array(Array(face.indices).map(op_shift_index))
			
			index_offset += face.vertices.size()
			
			# FACE SCOPE END
		
		if FuncGodotUtil.filter_face(texture_name, map_settings):
			continue
		
		mesh_arrays.append(arrays)
		
		# SURFACE SCOPE END
	
	# MULTISURFACE SCOPE END
	textures.erase(map_settings.clip_texture)
	
	if def.build_visuals:
		# Build mesh
		for array_index in mesh_arrays.size():
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, mesh_arrays[array_index])
			mesh.surface_set_name(array_index, textures[array_index])
			mesh.surface_set_material(array_index, texture_materials[textures[array_index]])
		
		# Apply mesh metadata	
		if def.add_textures_metadata:
			entity.mesh_metadata["texture_names"] = texture_names_metadata
			entity.mesh_metadata["textures"] = textures_metadata
		if def.add_vertex_metadata:
			entity.mesh_metadata["vertices"] = vertices_metadata
		if def.add_face_normal_metadata:
			entity.mesh_metadata["normals"] = normals_metadata
		if def.add_face_position_metadata:
			entity.mesh_metadata["positions"] = positions_metadata
		
		entity.mesh = mesh
	
	# Clear up unusued memory
	arrays = []
	surfaces = {}
	
	if entity.is_collision_convex():
		var sh: ConvexPolygonShape3D
		for b in entity.brushes:
			if b.planes.is_empty() or b.origin:
				continue
			
			var points := Array(Geometry3D.compute_convex_mesh_points(b.planes)).map(op_entity_ogl_xf)
			if points.is_empty():
				continue
			
			sh = ConvexPolygonShape3D.new()
			sh.points = points
			entity.shapes.append(sh)
	
			if def.add_collision_shape_to_face_indices_metadata:
				# convex collision has one shape per brush, so collect the
				# indices for this brush's faces
				var face_indices_array : PackedInt32Array = []
				for face in b.faces:
					if face_index_metadata_map.has(face):
						face_indices_array.append_array(face_index_metadata_map[face])
				shape_to_face_metadata.append(face_indices_array)

	elif build_concave and concave_vertices.size():
		var sh := ConcavePolygonShape3D.new()
		sh.set_faces(concave_vertices)
		entity.shapes.append(sh)
		
		if def.add_collision_shape_to_face_indices_metadata:
			# for concave collision the shape will always represent every face
			# in the entity, so just add every face here
			var face_indices_array : PackedInt32Array = []
			for fm in face_index_metadata_map.values():
				face_indices_array.append_array(fm)
			shape_to_face_metadata.append(face_indices_array)
			
	if def.add_collision_shape_to_face_indices_metadata:
		# this metadata will be mapped to the actual shape node names during entity assembly
		entity.mesh_metadata["shape_to_face_array"] = shape_to_face_metadata

func unwrap_uv2s(entity_index: int, texel_size: float) -> void:
	var entity: _EntityData = entity_data[entity_index]
	# NOTE: This skips smoothed meshes as they need to be unwrapped after smoothing.
	# Ideally smoothing will be performed here in GeoGen before this process.
	# For now, since it occurs in EntityAssembler, skip it.
	if entity.mesh and entity.is_gi_enabled() and not entity.is_smooth_shaded(map_settings.entity_smoothing_property):
		entity.mesh.lightmap_unwrap(Transform3D.IDENTITY, texel_size)

# Main build process
func build(build_flags: int, entities: Array[_EntityData]) -> Error:
	var entity_count: int = entities.size()
	declare_step.emit("Preparing %s %s" % [entity_count, "entity" if entity_count == 1 else "entities"])
	entity_data = entities
	
	declare_step.emit("Gathering materials")
	var texture_map: Array[Dictionary] = FuncGodotUtil.build_texture_map(entity_data, map_settings)
	texture_materials = texture_map[0]
	texture_sizes = texture_map[1]
	
	var task_id: int
	declare_step.emit("Generating brush geometry")
	task_id = WorkerThreadPool.add_group_task(generate_entity_geometry, entity_count, -1, false, "Generate Brush Geometry")
	WorkerThreadPool.wait_for_group_task_completion(task_id)
	
	declare_step.emit("Determining solid entity origins")
	task_id = WorkerThreadPool.add_group_task(determine_entity_origins, entity_count, -1, false, "Determine Entity Origins")
	WorkerThreadPool.wait_for_group_task_completion(task_id)
	
	declare_step.emit("Winding faces")
	task_id = WorkerThreadPool.add_group_task(wind_entity_faces, entity_count, -1, false, "Wind Brush Faces")
	WorkerThreadPool.wait_for_group_task_completion(task_id)
	
	# TODO: Reimplement after solving issues
	#if not (build_flags & FuncGodotMap.BuildFlags.DISABLE_SMOOTHING):
	#	declare_step.emit("Smoothing entity faces")
	#	task_id = WorkerThreadPool.add_group_task(smooth_entity_vertices, entity_count, -1, false, "Smooth Entities")
	#	WorkerThreadPool.wait_for_group_task_completion(task_id)
	
	declare_step.emit("Generating surfaces")
	task_id = WorkerThreadPool.add_group_task(generate_entity_surfaces, entity_count, -1, false, "Generate Surfaces")
	WorkerThreadPool.wait_for_group_task_completion(task_id)
	
	if build_flags & FuncGodotMap.BuildFlags.UNWRAP_UV2:
		declare_step.emit("Unwrapping UV2s")
		var texel_size: float = map_settings.uv_unwrap_texel_size * map_settings.scale_factor
		for entity_index in entity_count:
			unwrap_uv2s(entity_index, texel_size)
	
	declare_step.emit("Geometry generation complete")
	return OK
