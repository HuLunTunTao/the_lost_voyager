#!/usr/bin/env python3
"""Run the pinned GUT suite in a disposable project, never the game project."""

import argparse
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from urllib.request import urlopen
import xml.etree.ElementTree as ET
import zipfile


SUITE = Path(__file__).resolve().parent
REPO = SUITE.parents[2]
GUT_VERSION = "9.7.1"
GUT_COMMIT = "aeb5d4f3f7f0a6c9b5e178876d6c99b791fda605"
GUT_URL = f"https://codeload.github.com/bitwes/Gut/zip/{GUT_COMMIT}"
GUT_SHA256 = "840382c1f3170ad9f039f4bbbcf94c922547792ea290227ec09c7b509e899d58"
MAX_ARCHIVE_BYTES = 16 * 1024 * 1024
# This allowlist is the complete production dependency graph of the unit project.
# No scene, singleton, plugin from the game, or native runtime is copied.
SOURCES = (
    "scripts/rpg/account_ledger.gd",
    "scripts/rpg/facility_title.gd",
    "scripts/rpg/knowledge/knowledge_bookmarks.gd",
    "scripts/test/civil_economic_invariants.gd",
    "scripts/rpg/civil_domain/provisioning_model.gd",
    "scripts/rpg/civil_domain/sale_settlement.gd",
    "scripts/rpg/civil_domain/dividend_split.gd",
    "scripts/rpg/regional_sale_quote.gd",
    "scripts/rpg/funds_journal.gd",
    "scripts/rpg/regional_state.gd",
    "scripts/rpg/industry_order.gd",
    "scripts/rpg/save/save_catalog_growth.gd",
    "scripts/rpg/save/civil_field_contract.gd",
    "scripts/rpg/station_market_state.gd",
    "scripts/rpg/rpg_quest_state.gd",
    "scripts/rpg/tablet/tablet_open_request.gd",
    "scripts/rpg/tablet/notification/tablet_notification_links.gd",
)


# Only contract-critical coverage belongs here; additional tests need no registry.
REQUIRED_CASES = {
    ("tests/test_civil_field_contract.gd", "test_bookmark_snapshot_is_detached_and_wire_compatible"),
    ("tests/test_civil_field_contract.gd", "test_bookmark_restore_validates_both_lists_before_publishing"),
    ("tests/test_civil_sale_settlement.gd", "test_quote_rounding_authority_split_and_invalid_well"),
    ("tests/test_civil_sale_settlement.gd", "test_ordered_payment_legs_use_actual_payer_context_and_atomic_batch"),
    ("tests/test_civil_economic_invariants.gd", "test_real_provisioning_reconciles_depot_market_inputs_output_and_duplicate_tick"),
    ("tests/test_civil_economic_invariants.gd", "test_cash_window_reconciles_split_settlement_external_flow_and_pruned_history"),
    ("tests/test_civil_economic_invariants.gd", "test_rejected_batch_is_atomic_and_balanced_replay_is_still_forbidden"),
    ("tests/test_civil_economic_invariants.gd", "test_recipe_consumption_and_single_handover_have_exact_per_good_deltas"),
    ("tests/test_civil_economic_invariants.gd", "test_title_identity_is_per_asset_not_per_owner"),
    ("tests/test_civil_field_contract.gd", "test_root_projections_never_shadow_their_persistent_authority"),
    ("tests/test_civil_field_contract.gd", "test_new_registry_tag_cannot_bypass_the_contract_by_omission"),
    ("tests/test_civil_field_contract.gd", "test_actual_civil_models_have_one_owner_per_instance_field"),
    ("tests/test_civil_field_contract.gd", "test_undeclared_or_removed_property_fails_without_changing_wire_format"),
    ("tests/test_regional_fiscal.gd", "test_public_payroll_and_investment_land_in_actual_paying_region"),
    ("tests/test_regional_fiscal.gd", "test_personal_or_corporate_money_is_not_local_treasury_spend"),
    ("tests/test_regional_fiscal.gd", "test_opening_matches_prior_close_and_new_payroll_uses_ledger_cycle"),
    ("tests/test_industry_order.gd", "test_no_partial_withdrawal_when_one_input_is_short"),
    ("tests/test_industry_order.gd", "test_inspection_and_handover_require_their_cycle_and_commit_once"),
    ("tests/test_station_market_state.gd", "test_paired_buy_sell_respects_spread_and_restores_quantity"),
}


def install_gut(project: Path, local_archive: Path | None) -> None:
    if local_archive is None:
        print(f"Downloading official GUT {GUT_VERSION} ({GUT_COMMIT})", flush=True)
        with urlopen(GUT_URL, timeout=60) as response:
            data = response.read(MAX_ARCHIVE_BYTES + 1)
    else:
        with local_archive.open("rb") as archive:
            data = archive.read(MAX_ARCHIVE_BYTES + 1)
    if len(data) > MAX_ARCHIVE_BYTES or hashlib.sha256(data).hexdigest() != GUT_SHA256:
        raise ValueError(f"GUT {GUT_VERSION} archive does not match the pinned SHA-256")

    prefix = f"Gut-{GUT_COMMIT}/addons/gut/"
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        for entry in archive.infolist():
            if not entry.filename.startswith(prefix) or entry.is_dir():
                continue
            name = PurePosixPath(entry.filename.removeprefix(prefix))
            if (name.is_absolute() or ".." in name.parts or "\\" in entry.filename
                    or stat.S_ISLNK(entry.external_attr >> 16)
                    or name.suffix in {".gdextension", ".so", ".dylib", ".dll", ".exe"}):
                raise ValueError(f"Unexpected file in GUT addon: {entry.filename}")
            target = project / "addons" / "gut" / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(archive.read(entry))


def run_godot(command: list[str], project: Path, env: dict[str, str]) -> None:
    result = subprocess.run(command, cwd=project, env=env, timeout=120,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, errors="replace", check=False)
    print(result.stdout, end="", flush=True)
    diagnostics = re.sub(r"\x1b\[[0-9;]*m", "", result.stdout)
    if result.returncode or re.search(r"^\s*(?:SCRIPT |SHADER )?ERROR:", diagnostics, re.M):
        raise ValueError(f"Godot step failed (exit {result.returncode})")


def verified_results(report: Path, expected: set[str]) -> tuple[int, int]:
    root = ET.parse(report).getroot()
    suites = root.findall("./testsuite")
    cases = root.findall("./testsuite/testcase")
    if ({suite.get("name") for suite in suites} != expected
            or any(not suite.findall("testcase") for suite in suites)
            or not cases or len(cases) != int(root.get("tests", "0"))
            or int(root.get("failures", "0")) != 0
            or any(case.get("status") != "pass" or int(case.get("assertions", "0")) <= 0
                   or any(case.find(tag) is not None for tag in ("failure", "error", "skipped"))
                   for case in cases)):
        raise ValueError("GUT did not report a nonempty, fully passing unit suite")
    ids = [(suite.get("name"), case.get("name"))
           for suite in suites for case in suite.findall("testcase")]
    if any(not name for _, name in ids) or len(ids) != len(set(ids)):
        raise ValueError("GUT reported missing or duplicate case IDs")
    missing = REQUIRED_CASES.difference(ids)
    if missing:
        raise ValueError("GUT missing critical cases: "
                         + ", ".join(f"{suite}::{name}" for suite, name in sorted(missing)))
    return len(cases), sum(int(case.attrib["assertions"]) for case in cases)


def root_field_names():
    """Read declarations only. Never load or copy the mixed game root into the unit process."""
    root = (REPO / "scripts/rpg/universe_state.gd").read_text(encoding="utf-8")
    codec = (REPO / "scripts/rpg/save/save_graph.gd").read_text(encoding="utf-8")
    declared = re.findall(r"^var\s+(\w+)\b", root, re.MULTILINE)
    rows = re.findall(r'^\s*"universe"\s*:\s*\[\s*UniverseState\s*,\s*"([^"]+)"\s*\]', codec, re.MULTILINE)
    if not declared or len(rows) != 1:
        raise ValueError("Cannot read universe declarations or its unique save registry entry")
    return {"declared": declared, "persisted": rows[0].split()}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default="godot", help="Godot 4.8 executable (default: godot)")
    parser.add_argument("--gut-archive", type=Path, help="use the identical pinned ZIP offline")
    parser.add_argument("--junit", type=Path, help="copy passing JUnit XML to this path")
    args = parser.parse_args()
    try:
        executable = shutil.which(args.godot)
        if executable is None:
            raise ValueError(f"Godot not found: {args.godot}")
        executable = str(Path(executable).resolve())

        with tempfile.TemporaryDirectory(prefix="voyager-gut-") as directory:
            scratch = Path(directory)
            project = scratch / "project"
            project.mkdir()
            install_gut(project, args.gut_archive)
            shutil.copyfile(SUITE / "project.template.godot", project / "project.godot")
            (project / "tests").mkdir()
            (project / "tests" / "root_fields.json").write_text(json.dumps(root_field_names()), encoding="utf-8")
            tests = sorted((SUITE / "tests").glob("test_*.gd"))
            for test in tests:
                shutil.copyfile(test, project / "tests" / test.name)
            for name in SOURCES:
                dest = project / name
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(REPO / name, dest)

            env = os.environ.copy()
            if sys.platform == "darwin":
                # Godot resolves user:// below HOME/Library on macOS, not XDG.
                home = scratch / "home"
                home.mkdir(mode=0o700)
                env["HOME"] = str(home)
            for name in ("XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME"):
                target = scratch / name.lower()
                target.mkdir(mode=0o700)
                env[name] = str(target)
            godot = [executable, "--headless", "--path", str(project)]
            run_godot(godot + ["--editor", "--import"], project, env)
            report = project / "gut-results.xml"
            run_godot(godot + ["-s", "addons/gut/gut_cmdln.gd", "-gconfig=",
                              "-gdir=res://tests", "-gexit", "-gdisable_colors",
                              "-gjunit_xml_file=res://gut-results.xml"], project, env)
            count, assertions = verified_results(report, {f"tests/{test.name}" for test in tests})
            if args.junit:
                shutil.copyfile(report, args.junit)
            print(f"R66 GUT OK: {count} tests, {assertions} assertions")
            return 0
    except (OSError, ValueError, ET.ParseError, zipfile.BadZipFile,
            subprocess.TimeoutExpired) as error:
        print(f"R66 GUT FAILED: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
