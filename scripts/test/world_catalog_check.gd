extends "res://scripts/test/enterprise_checks.gd"

const Builder = preload("res://addons/world_catalog/builder.gd")
const IDS := ["qiming_hub", "red_iron_belt", "shattered_rim", "twin_tide", "amber_forge", "mirror_sea", "ever_summer", "ember_gate", "glass_shoal", "silt_haven"]
const SCENES := "res://scene/world/wells/"
const INDEX := "res://resource/rpg/knowledge/world_catalog.json"

func _hashes(index_path: String) -> Dictionary:
	var paths: Dictionary = {"index": FileAccess.get_sha256(index_path)}
	var index := JSON.parse_string(FileAccess.get_file_as_string(index_path)) as Dictionary
	if not index: return paths
	for w: Dictionary in index.get("wells",[]):
		var path: String = w.definition_path
		paths[path] = FileAccess.get_sha256(path)
	return paths

func _write(path: String, content: String) -> void:
	var file := FileAccess.open(path,FileAccess.WRITE)
	if file:
		file.store_string(content)
		file.close()

func _check_rejected(builder: Variant, path: String, content: String, source: String, output: String, index: String, initial: Dictionary, label: String) -> void:
	var original := FileAccess.get_file_as_string(path)
	if content == original:
		check(false,"无法注入夹具改动: "+label)
		return
	_write(path,content)
	check(not builder.run(false,source,output,index) and not builder.errors.is_empty(),"拒绝 "+label)
	check(_hashes(index)==initial,"无效夹具不部分替换 "+label)
	_write(path,original)

func _dependency_checks(builder: Variant, base: String, source: String, output: String, index: String, initial: Dictionary) -> void:
	var template := base+"template.tscn"
	var notes := base+"notes.tres"
	var authored_planet := 'path="res://scene/vfx/planet.tscn"'
	var qiming := source+"qiming_hub.tscn"
	var red := source+"red_iron_belt.tscn"
	var q_original := FileAccess.get_file_as_string(qiming)
	var r_original := FileAccess.get_file_as_string(red)
	var t := '[gd_scene format=3]~[ext_resource type="PackedScene" path="res://scene/vfx/planet.tscn" id="Body"]~[node name="TemplateBody" instance=ExtResource("Body")]~body_diameter = 1450.0~'.replace("~","\n")
	var n := '[gd_resource type="Resource" script_class="KnowledgeNotes" format=3]~[ext_resource type="Script" path="res://scripts/rpg/knowledge/knowledge_notes.gd" id="N"]~[resource]~script = ExtResource("N")~summary = "外部文案甲"~'.replace("~","\n")
	_write(template,t)
	_write(notes,n)
	_write(qiming,q_original.replace(authored_planet,'path="%s"' % template))
	var r_edited := r_original.replace(authored_planet,'path="%s"' % template)
	r_edited = r_edited.replace("body_diameter = 1900.0\n","")
	r_edited = r_edited.insert(r_edited.find('[sub_resource'),'[ext_resource type="Resource" path="%s" id="ExternalNotes"]\n\n' % notes)
	r_edited = r_edited.replace('codex_notes = SubResource("NotesPlanet")','codex_notes = ExtResource("ExternalNotes")')
	_write(red,r_edited)
	check(builder.run(false,source,output,index), "真实继承行星模板与外部文案可生成："+str(builder.errors))
	var first := ResourceLoader.load(output+"red_iron_belt.tres","",ResourceLoader.CACHE_MODE_IGNORE_DEEP) as GravityWellDef
	check(first!=null and first.planets[0].diameter==1450.0 and first.planets[0].codex_notes.summary=="外部文案甲","实例省略值继承且读取外部文案")
	_write(template,t.replace("1450.0","1680.0"))
	_write(notes,n.replace("外部文案甲","外部文案乙"))
	check(FileAccess.get_file_as_string(red)==r_edited and not builder.run(true,source,output,index),"只改模板/外部资源，不改外层场景也检出过期")
	check(builder.run(false,source,output,index),"外部依赖改变后重建")
	var next := ResourceLoader.load(output+"red_iron_belt.tres","",ResourceLoader.CACHE_MODE_IGNORE_DEEP) as GravityWellDef
	var fixed := ResourceLoader.load(output+"qiming_hub.tres","",ResourceLoader.CACHE_MODE_IGNORE_DEEP) as GravityWellDef
	check(next!=null and next.planets[0].diameter==1680.0 and next.planets[0].codex_notes.summary=="外部文案乙","继承默认与外部资源刷新")
	check(fixed!=null and fixed.planets[0].diameter==2600.0,"另一井的实例属性覆盖不被模板默认覆盖")
	_write(qiming,q_original)
	_write(red,r_original)
	check(builder.run(false,source,output,index) and _hashes(index)==initial,"复原外部依赖夹具不影响正式基准")
	check(not builder.run(false,base+"missing/",output,index) and _hashes(index)==initial,"缺失源目录拒绝发布且不碰旧产物")
	var extra := source+"isolated.tscn"
	var scene_text := '[gd_scene format=3]~[ext_resource type="PackedScene" path="res://scene/ground/gravity_well_ground.tscn" id="G"]~[ext_resource type="Script" path="res://scripts/rpg/well_initial_config.gd" id="C"]~[ext_resource type="PackedScene" path="res://scene/entity/world/jump_gate.tscn" id="Gate"]~[sub_resource type="Resource" id="Config"]~script = ExtResource("C")~well_id = &"isolated_candidate"~display_name = "隔离井样本"~[node name="Isolated" instance=ExtResource("G")]~initial_config = SubResource("Config")~[node name="Gate" parent="WorldObjects" instance=ExtResource("Gate")]~entity_id = &"main_gate"~display_name = "样本星门"~'.replace("~","\n")
	_write(extra,scene_text)
	check(builder.run(false,source,output,index) and FileAccess.file_exists(output+"isolated_candidate.tres"),"新增井场景自动发现，不修改清单")
	var author_file := output+"author.txt"
	_write(author_file,"旁边的非生成文件")
	DirAccess.remove_absolute(extra)
	check(not builder.run(true,source,output,index),"移除井场景使旧清单失效")
	check(builder.run(false,source,output,index) and not FileAccess.file_exists(output+"isolated_candidate.tres") and FileAccess.file_exists(author_file) and _hashes(index)==initial,"删井只清理旧清单所记录的生成物")


func _run() -> void:
	var builder := Builder.new()
	check(builder.run(true), "跟踪目录和可玩场景重算一致: "+str(builder.errors))
	var base := "user://world_catalog_check_%d/" % Time.get_ticks_usec()
	var source := base+"source/"
	var output := base+"output/"
	var index := base+"world_catalog.json"
	DirAccess.make_dir_recursive_absolute(source)
	DirAccess.make_dir_recursive_absolute(output)
	for id: String in IDS:
		var file := FileAccess.open(source+id+".tscn",FileAccess.WRITE)
		if file:
			file.store_string(FileAccess.get_file_as_string(SCENES+id+".tscn"))
			file.close()
	var built: bool = builder.run(false,source,output,index)
	check(built,"空输出可生成: "+str(builder.errors))
	if built:
		var initial := _hashes(index)
		check(initial.size()==IDS.size()+1,"空输出生成各井定义和目录")
		var data := JSON.parse_string(FileAccess.get_file_as_string(index)) as Dictionary
		var keys: Array = data.get("keys",[])
		check(keys.size()==57 and keys.has("gate/glass_shoal/main_gate") and keys.has("star/glass_shoal/star")
			and keys.has("well/glass_shoal") and keys.has("well/silt_haven") and keys.has("gate/silt_haven/main_gate")
			and not keys.any(func(key: String) -> bool: return key.begins_with("station/glass_shoal/") or key.begins_with("station/silt_haven/")),
			"十井正式目录含两个无站井和真实航门，不合成假站")
		check(builder.run(false,source,output,index) and _hashes(index)==initial,"同源第二次逐字节一致")
		check(builder.run(true,source,output,index) and _hashes(index)==initial,"检查无需改写")
		var duplicated := FileAccess.open(source+"duplicate.tscn",FileAccess.WRITE)
		if duplicated:
			duplicated.store_string(FileAccess.get_file_as_string(source+IDS[0]+".tscn"))
			duplicated.close()
		check(not builder.run(false,source,output,index) and not builder.errors.is_empty(),"重复空间源有明确错误")
		check(_hashes(index)==initial,"失败保留上一批有效产物")
		DirAccess.remove_absolute(source+"duplicate.tscn")
		var path := source+"qiming_hub.tscn"
		var original := FileAccess.get_file_as_string(path)
		_check_rejected(builder,path,original.replace('entity_id = &"main_gate"','entity_id = &""'),source,output,index,initial,"空星门 ID")
		var gate_start := original.find('[node name="MainGate"')
		check(gate_start>=0,"定位可玩井的星门真实实例")
		if gate_start>=0:
			_check_rejected(builder,path,original.left(gate_start),source,output,index,initial,"无星门")
			var second := original.substr(gate_start).replace('name="MainGate"','name="DuplicateGate"')
			_check_rejected(builder,path,original+"\n"+second,source,output,index,initial,"同井重门")
		_check_rejected(builder,path,original.replace('codex_notes = SubResource("NotesStar")','codex_notes = SubResource("NotesPlanet")'),source,output,index,initial,"共享专属文案")
		_check_rejected(builder,path,original.replace('primary_station_id = &"qiming_station"','primary_station_id = &"unknown_station"'),source,output,index,initial,"主站悬空")
		_check_rejected(builder,path,original.replace('&"red_iron_belt",','&"unknown_well",'),source,output,index,initial,"航道目的地悬空")
		_check_rejected(builder,path,'[gd_scene format=3]\n\n[node name="WrongRoot" type="Node2D"]\n',source,output,index,initial,"正式井类型错误")
		var modified := original.replace('entity_id = &"planet"','entity_id = &"planet/fixture %"')
		check(modified!=original,"能定位实际行星实例")
		_write(path,modified)
		check(not builder.run(true,source,output,index) and _hashes(index)==initial,"场景实例变更后判过期且不改目录")
		# A stable published reference may prohibit changing the old key.
		# Both routes must remain atomic and identify the missing reference.
		if builder.run(false,source,output,index):
			var edited := JSON.parse_string(FileAccess.get_file_as_string(index)) as Dictionary
			var new_key := KnowledgeRef.key("planet","planet/fixture %","qiming_hub")
			check(edited.get("keys",[]).has(new_key) and not edited.get("keys",[]).has("planet/qiming_hub/planet"),"编辑实例触发新规范键，旧键不留幽灵")
		else:
			check(not builder.errors.is_empty() and _hashes(index)==initial,"仍有引用时拒绝删除实体并保留输出")
		_write(path,original)
		check(builder.run(false,source,output,index) and _hashes(index)==initial,"复原实例重建旧基线")
		var moved := source+"renamed_qiming.tscn"
		check(DirAccess.rename_absolute(path,moved)==OK,"移动可玩井场景")
		check(not builder.run(true,source,output,index) and _hashes(index)==initial,"只移动场景路径仍能检出过期")
		check(builder.run(false,source,output,index),"无需手工登记移动场景")
		var moved_index := JSON.parse_string(FileAccess.get_file_as_string(index)) as Dictionary
		check(moved_index.get("wells",[]).any(func(w: Dictionary) -> bool: return w.well_id=="qiming_hub" and w.scene_path==moved),"轻量映射改用新的物理路径，井键未变")
		check(DirAccess.rename_absolute(moved,path)==OK and builder.run(false,source,output,index) and _hashes(index)==initial,"移回源路径可复现原批次")
		_dependency_checks(builder,base,source,output,index,initial)
		var file := FileAccess.open(index,FileAccess.WRITE)
		if file:
			file.store_string("{}")
			file.close()
		check(not builder.run(true,source,output,index),"目录损坏返回失败")
		check(FileAccess.get_file_as_string(index)=="{}","只读模式不偷偷修复")
		check(builder.run(false,source,output,index) and _hashes(index)==initial,"修复后确定性重建")
	for directory in [source,output,base]:
		for filename in DirAccess.get_files_at(directory):
			DirAccess.remove_absolute(directory+filename)
		DirAccess.remove_absolute(directory)
	done("world_catalog")
