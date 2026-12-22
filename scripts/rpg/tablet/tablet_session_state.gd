class_name TabletSessionState
extends RefCounted

var running: Array[StringName] = []
var recent: Array[StringName] = []
var desktop: Array[StringName] = []
var service_station: StringName
var pages: Dictionary = {}
var wallpaper := 0
var widgets := {"Ship": true, "Messages": true, "Company": false}
var messages := TabletNotificationStore.new()


func activate(id: StringName) -> void:
	if not running.has(id):
		running.append(id)
	recent.erase(id)
	recent.push_front(id)


func close(id: StringName) -> void:
	running.erase(id)
	recent.erase(id)
	pages.erase(id)
