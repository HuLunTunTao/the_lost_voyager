"""Fixed, reviewed cases from the RPG functional release gate. No ad hoc executables."""
from dataclasses import dataclass

@dataclass(frozen=True)
class Stage:
    script: str
    label: str
    env: tuple[tuple[str, str], ...] = ()
    fixtures: tuple[tuple[str, str], ...] = ()
    timeout: int = 400
    marker: str = "complete"

@dataclass(frozen=True)
class Group:
    id: str
    stages: tuple[Stage, ...]
    heavy: bool = False

@dataclass(frozen=True)
class Fixture:
    name: str
    version: int

FIXTURES = {
    **{f"v{n}": Fixture(f"fixture-v{n}.sav", n) for n in range(1, 10)},
    "v5_unoccupied": Fixture("fixture-v5-unoccupied.sav", 5),
    "v10": Fixture("fixture-v10-in-build.sav", 10),
    "v10_done": Fixture("fixture-v10-fulfilled.sav", 10),
    "v11": Fixture("fixture-v11-held.sav", 11),
    "v11_done": Fixture("fixture-v11-delivered.sav", 11),
    "v14_build": Fixture("fixture-v14-forge-processing.sav", 14),
    "v14_sold": Fixture("fixture-v14-forge-two-sales.sav", 14),
    "v15_reject": Fixture("fixture-v15-reject.sav", 15),
    "v16_person": Fixture("fixture-v16-person-prior.sav", 16),
}

def single(name, *, fixture=None, heavy=False, marker="complete"):
    bindings = ((f"VOYAGER_AUTHENTIC_V{FIXTURES[fixture].version}", fixture),) if fixture else ()
    return Group(name, (Stage(f"{name}_check", name, fixtures=bindings, marker=marker),), heavy)

def replay(group, script, flag, modes, *, fixtures=None, env=()):
    # Fixtures attach only to steps that need them; a guards-only group can run without old files.
    bindings = fixtures or {}
    return Group(group, tuple(Stage(
        f"{script}_check", mode, ((flag, mode), *env), bindings.get(mode, ())
    ) for mode in modes))

ROOT_CASES = """
jurisdiction_dispute civilian_provisioning rpg_flight_save rpg_company_registration
rpg_people_accounts rpg_company_trade coherent_economy rpg_founder rpg_enterprise_capacity
governance_world rpg_management governance_tax rpg_mvp governance_budget governance_office
governance_charter rpg_economy governance_ui enterprise_ui tablet funds shareholder_meeting
enterprise_merge enterprise_merge_ui civic_duty_plan company_activity shareholder_meeting_ui knowledge_content knowledge_index world_scene organization
developer_test_points civic_developer_bench knowledge_refresh notification_interaction space_net world_catalog
save_slot_catalog external_ui rpg_camera_zoom battlefield_ground_integration
world_runtime_save world_runtime_lifecycle world_convoy_runtime
gov_policy_book gov_policy_ui gov_policy_case_ui person_whereabouts_ui person_whereabouts_case_ui
defense_rules defense_orders defense_world defense_panel defense_integration defense_battlefield_e2e defense_tablet_entry
rpg_net_core rpg_net_enet rpg_net_defense_binding rpg_net_session_port rpg_net_room_ui rpg_net_guest_scene rpg_net_host_save
rpg_net_trade_policy rpg_net_host_panels battlefield_net_events
rpg_net_guest_ship_state rpg_net_guest_economy_snapshot
battlefield_all_wells_checkpoint battlefield_npc_checkpoint npc_native_lifetime
""".split()

SHORT = (
    replay("rpg_save_restart", "rpg_save_restart", "VOYAGER_SAVE_STAGE", ("write", "resume")),
    replay("rpg_fast_forward", "rpg_fast_forward", "VOYAGER_TIME_PROBE", ("layer", "reopen")),
    single("game_clock"),
    replay("parts_delivery_intent", "parts_delivery_intent", "VOYAGER_PARTS_DELIVERY", ("race", "complete", "reopen")),
    replay("person_identity", "person_identity", "VOYAGER_IDENTITY_STAGE", ("write", "resume")),
    replay("person_identity_guards", "person_identity", "VOYAGER_IDENTITY_STAGE", ("guards",)),
    replay("person_identity_legacy", "person_identity", "VOYAGER_IDENTITY_STAGE", ("legacy",),
           fixtures={"legacy": (("VOYAGER_IDENTITY_LEGACY", "v16_person"),)}),
    replay("person_posting", "person_posting", "VOYAGER_PERSON_POSTING", ("write", "reopen")),
    replay("frontier_arrival", "frontier_arrival", "VOYAGER_FRONTIER_STAGE", ("rim", "silt", "reopen")),
    replay("person_posting_office", "person_posting", "VOYAGER_PERSON_POSTING", ("office",)),
    replay("person_posting_legacy", "person_posting", "VOYAGER_PERSON_POSTING", ("legacy",),
           fixtures={"legacy": (("VOYAGER_PERSON_POSTING_LEGACY", "v16_person"),)}),
    replay("civilian_fabrication", "civilian_fabrication", "VOYAGER_FAB_STAGE", ("write", "resume")),
    replay("public_forge_refit", "public_forge_refit", "VOYAGER_PUBLIC_FORGE_STAGE",
           ("write", "control", "deliver", "build", "reopen")),
    replay("public_forge_refit_guards", "public_forge_refit", "VOYAGER_PUBLIC_FORGE_STAGE", ("guards",)),
    replay("refit_handoff", "refit_handoff", "VOYAGER_REFIT_HANDOFF_STAGE", ("write", "resume", "reopen")),
    replay("rack_liaison", "rack_liaison", "VOYAGER_RACK_LIAISON", ("write", "apply", "hear", "refer", "reopen")),
    replay("managed_dividend", "managed_dividend", "VOYAGER_MANAGED_DIVIDEND_STAGE", ("write", "resume", "reopen")),
    replay("managed_dividend_split", "managed_dividend", "VOYAGER_MANAGED_DIVIDEND_STAGE", ("split",)),
    replay("market_fact", "market_fact", "VOYAGER_MARKET_FACT_STAGE", ("write", "resume", "reopen")),
    replay("private_batch_shipyard", "private_batch_shipyard", "VOYAGER_PRIVATE_YARD_STAGE",
           ("inputs", "yard", "handover", "reopen")),
    replay("private_batch_early", "private_batch_shipyard", "VOYAGER_PRIVATE_YARD_STAGE", ("early",)),
    replay("stationless_civilian", "stationless_civilian", "VOYAGER_FIELD_STAGE", ("write", "resume"),
           fixtures={"write": (("VOYAGER_AUTHENTIC_V4", "v4"),)}),
    replay("civic_aid_occupied", "civic_aid_accord", "VOYAGER_AID_STAGE", ("write", "resume"),
           fixtures={"write": (("VOYAGER_AUTHENTIC_V5", "v5"),)}, env=(("VOYAGER_AID_EXPECT_OCCUPIED", "1"),)),
    replay("civic_aid_unoccupied", "civic_aid_accord", "VOYAGER_AID_STAGE", ("write", "resume"),
           fixtures={"write": (("VOYAGER_AUTHENTIC_V5", "v5_unoccupied"),)}),
    replay("civic_aid_price", "civic_aid_accord", "VOYAGER_AID_STAGE", ("price_guards",)),
    replay("public_security_scope", "public_security_scope", "VOYAGER_SECURITY_STAGE",
           ("write", "resume", "politics"),
           fixtures={"write": (("VOYAGER_AUTHENTIC_V6", "v6"),)}),
    replay("enclave_encounter", "enclave_encounter", "VOYAGER_ENCLAVE_STAGE", ("write", "resume", "done"),
           fixtures={"write": (("VOYAGER_AUTHENTIC_V7", "v7"),)}),
    replay("facility_relief", "facility_relief", "VOYAGER_FACILITY_STAGE", ("write", "resume", "done"),
           fixtures={"write": (("VOYAGER_AUTHENTIC_V8", "v8"),)}),
    replay("supply_route_playthrough", "supply_route_playthrough", "VOYAGER_ROUTE_STAGE", ("write", "resume", "done"),
           fixtures={"write": (("VOYAGER_AUTHENTIC_V9", "v9"),)}),
    replay("civilian_ore_lift", "civilian_ore_lift", "VOYAGER_ORE_LIFT_STAGE",
           ("write", "resume", "done"), fixtures={"write": (("VOYAGER_AUTHENTIC_V10", "v10"),)}),
    replay("civilian_ore_lift_natural", "civilian_ore_lift", "VOYAGER_ORE_LIFT_STAGE", ("natural",)),
    replay("civilian_ore_lift_guards", "civilian_ore_lift", "VOYAGER_ORE_LIFT_STAGE", ("guards",)),
    replay("forge_commerce", "forge_commerce", "VOYAGER_FORGE_COMMERCE_STAGE",
           ("write", "resume", "done"), fixtures={"write": (("VOYAGER_AUTHENTIC_V11", "v11"),)}),
    replay("forge_commerce_natural", "forge_commerce", "VOYAGER_FORGE_COMMERCE_STAGE", ("natural",)),
    replay("forge_commerce_guards", "forge_commerce", "VOYAGER_FORGE_COMMERCE_STAGE", ("guards",)),
    *tuple(single(n, heavy=n == "world_catalog",
                  marker={"rpg_mvp": "mvp", "space_net": "space_net"}.get(n, "complete"))
           for n in ROOT_CASES),
    single("civilian_closure", fixture="v1"),
    single("government_peer_claims", fixture="v2"),
    replay("civic_dispute_access", "civic_dispute_access", "VOYAGER_R41_STEP", ("refuse", "counter", "resolve", "old-term")),
    single("save_corrupt_preservation"),
    single("company_berth"),
    replay("silver_ring_orders", "silver_ring_orders", "VOYAGER_SILVER_ORDER_STAGE", ("write", "resume")),
    single("peer_authority"),
    single("peer_invitation"),
    single("governance_edges"),
    single("governance_archive"),
    replay("governance_consent", "governance_consent", "VOYAGER_CONSENT_STAGE", ("write", "resume")),
    replay("governance_read_only", "governance_read_only", "VOYAGER_GOV_READONLY_STAGE", ("write", "resume")),
    replay("facility_title_stock_guard", "facility_title_stock_guard", "VOYAGER_STOCK_GUARD_STAGE", ("write", "resume")),
    single("facility_title", fixture="v3"),
)

LONG = (
    *(Group(f"enterprise_long_{seed}", (Stage(
        "rpg_enterprise_partition_check", str(seed), (("VOYAGER_LONG_PARTITION", str(seed)),), timeout=950
    ),), True) for seed in (47, 9, 131, "fixed")),
    Group("governance_long", (Stage("governance_long_check", "governance", timeout=950),), True),
)

COMPAT_KEYS = (*[f"v{i}" for i in range(1, 12)], "v10_done", "v11_done", "v14_build", "v14_sold", "v15_reject")
COMPAT = Group("historical_saves", (Stage("rpg_saved_versions_gate", "compatibility",
    fixtures=tuple((f"VOYAGER_GATE_{key.upper()}", key) for key in COMPAT_KEYS), timeout=240),))

ALL = {g.id: g for g in (*SHORT, COMPAT, *LONG)}
PROFILES = {
    "smoke": tuple("funds tablet coherent_economy knowledge_index enterprise_ui governance_tax".split()),
    "economy": tuple(("coherent_economy rpg_economy rpg_company_trade rpg_enterprise_capacity governance_tax "
                      "civilian_provisioning private_batch_shipyard private_batch_early public_forge_refit public_forge_refit_guards refit_handoff managed_dividend managed_dividend_split market_fact").split()),
    "ui": tuple("tablet external_ui funds enterprise_ui governance_ui knowledge_content knowledge_refresh notification_interaction".split()),
    "story": tuple("person_identity person_identity_guards person_posting person_posting_office frontier_arrival rpg_people_accounts public_security_scope enclave_encounter".split()),
    "world": tuple("world_scene world_catalog knowledge_index".split()),
}
