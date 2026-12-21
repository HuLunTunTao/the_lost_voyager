class_name RegionalState
extends RefCounted

enum Authority { GOVERNMENT, ENTERPRISE }

var well: StringName
var treasury: String
var holder: StringName
var kind := Authority.GOVERNMENT
## government / authorized / conquest，区分授权企业治权与企业强制接管。
var authority_source := &"government"
var recognized := true
var issuer := &"isa"
var start := 0
var deadline := -1
var term := 1
var tax_bps := 0
var share_bps := 0
var service := 1
var version := 1
var pending: Dictionary = {}
var reservation: Dictionary = {}
var administrator: StringName
var assigning_manager: StringName
var mandate := 1
var strategy := 1
var strong := 0
var weak := 0
var improvement := 0
## 实物采购验收改善的独立港务服务指标，不改安全或军事实体。
var procurement_deliveries := 0
var handover_service_remaining := 0
var handover_service_periods := 0
var handover_service_reference := ""
var note := ""
var periods: Array[Dictionary] = []
var terms: Array[Dictionary] = []
var activity: Dictionary

func _init(id: StringName, control: StringName, bps: int) -> void:
	well = id
	holder = control
	treasury = "treasury:" + String(id)
	tax_bps = bps
	open_period(0,0)

func open_period(cycle: int, balance: int) -> void:
	activity = {"cycle":cycle,"opening":balance,"sales":0,"units":0,"arrivals":0,"gross":0,
		"tax":0,"share":0,"retained":0,"cost":0,"procurement_reserved":0,"procurement_refund":0,
		"handover_service_cost":0,"handover_paid":0,"handover_received":0,"peer_paid":0,"peer_received":0,
		"facility_paid":0,"facility_received":0,"aid_paid":0,"aid_refunded":0,
		"rack_refit_reserved":0,"rack_refit_refunded":0,"closing":balance,"actual":-1,"planned":service,
		"rate":tax_bps,"version":version,"term":term}
