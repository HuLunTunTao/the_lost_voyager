"""Independent recipe/depot reference for civilian trace auditors; not a production configuration."""
FOOD, CELL, TEA = "culture_base", "fusion_cell", "synth_milk_tea"
SOURCE, BUYER = "green_ear", "buyer_depot"
# An independent oracle for the shipped single-line scenarios; never learn a recipe
# from the allegedly correct output events. Extend deliberately when the designs change.
LINES = {
    **{name: (site, TEA, {FOOD: 2, CELL: 1}, 4) for name, site in (
        ("green_drink", SOURCE), ("summer_drink", "summer_port"),
        ("tide_drink", "tide_port"), ("qiming_drink", "qiming_station"))},
    **{name: (site, "compute_chip", {"recovered_substrate": 2, CELL: 1}, 3) for name, site in (
        ("pier_chip", "pier_seven"), ("qiming_chip", "qiming_station"))},
    "shepherd_cell": ("shepherd", CELL, {"fusion_feedstock": 2, "red_iron_ore": 1}, 3),
}
DEPOTS = {SOURCE: (FOOD, 900), "summer_port": (FOOD, 360), "pier_seven": ("recovered_substrate", 410)}

DEPOT_RATES = {"green_ear": 5, "summer_port": 3, "pier_seven": 4}
