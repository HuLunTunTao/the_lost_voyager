"""Verify checked-in artifacts; Godot's builder remains the authoritative extractor."""
import json
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parents[2]
ids = {"qiming_hub": "qiming_station", "red_iron_belt": "red_iron_station",
       "shattered_rim": "shattered_outpost", "twin_tide": "tide_port", "amber_forge": "forge_station",
       "mirror_sea": "mirror_center", "ever_summer": "summer_port", "ember_gate": "ember_fort"}

def path_present(path):
    assert path.startswith("res://") and (root / path[6:]).is_file(), path

def run():
    catalog = json.loads((root / "resource/rpg/knowledge/world_catalog.json").read_text())
    assert isinstance(catalog["schema"], int)
    wells = catalog["wells"]
    assert len(wells) == len({w["well_id"].casefold() for w in wells})
    found = {w["well_id"] for w in wells}
    assert set(ids) <= found
    keys = catalog["keys"]
    assert len(keys) == len(set(keys))
    for w in wells:
        for field in ("scene_path", "definition_path"):
            path = w[field]
            path_present(path)
            contents = (root / path[6:]).read_text()
            # Store logical paths, not imported texture cache. This only verifies
            # that serialized direct inputs exist, not inherited scene semantics.
            for line in contents.splitlines():
                if line.startswith("[ext_resource "):
                    matcher = re.search(' path="([^"]+)"',line)
                elif line.startswith(("still_path ", "scene_path ", "artwork_path ")):
                    matcher = re.search('= "([^"]+)"',line)
                else:
                    continue
                if matcher:
                    path_present(matcher.group(1))
        assert re.fullmatch(r"[0-9a-f]{64}", w["dependency_digest"]), w["well_id"]
    for key, station in ids.items():
        for actual in (f"well/{key}", f"planet/{key}/planet", f"star/{key}/star",
                       f"station/{station}", f"gate/{key}/main_gate"):
            assert actual in keys, actual
    assert not list((root / "scene/world/catalog").rglob("*.tscn")), "Old proxy scenes still present"
    for rel in ("resource/rpg/knowledge/world_sources.json",
                "tools/knowledge/build_catalog.py", "scripts/rpg/knowledge/world_placement.gd"):
        assert not (root / rel).exists(), f"Old source still present: {rel}"
    for name in ("world_catalog", "world_scene", "world_gate"):
        assert (root / f"scripts/test/{name}_check.gd").is_file(), name
    print(f"World delivery OK: {len(wells)} wells, {len(keys)} unique keys")

if __name__ == "__main__":
    try:
        run()
    except (OSError, ValueError, TypeError, KeyError, AssertionError) as err:
        print(f"World delivery failed: {err}", file=sys.stderr)
        sys.exit(1)
