"""Static import/type edges for the explicitly pure civilian RPG records (Python 3.11+)."""
from pathlib import Path
import posixpath
import re

PURE = {
    "scripts/rpg/company_state.gd", "scripts/rpg/funds_journal.gd",
    "scripts/rpg/account_ledger.gd", "scripts/rpg/station_market_state.gd",
    "scripts/rpg/regional_sale_quote.gd", "scripts/rpg/regional_state.gd",
    "scripts/rpg/industry_order.gd",
}
DOMAIN = "scripts/rpg/civil_domain"
PINNED_DOMAIN = {f"{DOMAIN}/provisioning_model.gd"}
SAVE = "scripts/rpg/save/civil_field_contract.gd"
# Persistence currently shares this ID-index wire protocol with the tablet.
# This exact edge may remain until the protocol moves; never allow its directory.
LEGACY = {SAVE: {"scripts/ui/component/tablet/notification/tablet_notification_links.gd"}}

BUILTINS = set("""RefCounted Variant String StringName Array Dictionary Vector2 Vector2i
    Vector3 Vector3i Vector4 Vector4i Rect2 Rect2i Color Quaternion Basis AABB Plane
    Transform2D Transform3D Projection PackedColorArray PackedVector2Array PackedVector3Array
    PackedVector4Array PackedByteArray PackedInt32Array PackedInt64Array
    PackedFloat32Array PackedFloat64Array PackedStringArray INF NAN PI TAU""".split())
SAVE_BUILTINS = {"Script", "PROPERTY_USAGE_SCRIPT_VARIABLE"}
NODE_API = {"get_tree", "get_node", "get_node_or_null", "find_child", "find_children"}
TOKEN = re.compile(
    r'(?P<space>\s+|\\\n)|(?P<comment>\#[^\n]*)|'
    r'(?P<string>"""(?:\\.|(?!""")[^\\])*"""|'
    r"'''(?:\\.|(?!''')[^\\])*'''|"
    r'"(?:\\.|[^"\\\n])*"|'
    r"'(?:\\.|[^'\\\n])*')|"
    r"(?P<number>0[xX][\da-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?)|"
    r"(?P<id>[^\W\d]\w*)|(?P<other>.)", re.S,
)


def tokens(text):
    line = 1
    out = []
    for m in TOKEN.finditer(text):
        value = m.group()
        if m.lastgroup not in {"space", "comment"}:
            out.append((m.lastgroup, value, line))
        line += value.count("\n")
    return out


def autoload_names(config):
    section = ""
    names = set()
    for line in config.splitlines():
        line = line.strip()
        if line.startswith("["):
            section = line
        elif section == "[autoload]":
            m = re.match(r"(\w+)\s*=", line)
            if m:
                names.add(m[1])
    return names


def class_name(ts):
    for i in range(len(ts) - 1):
        if ts[i][1] == "class_name":
            return ts[i + 1][1]
    return None


def declarations(ts):
    """Declared identifiers, including enum members (but not their expressions)."""
    names = set()
    for i, (_, word, _) in enumerate(ts[:-1]):
        if word in {"class_name", "class", "const", "enum", "var", "func", "signal"}:
            if ts[i + 1][0] == "id":
                names.add(ts[i + 1][1])
        if word == "enum":
            j = i + 1 + (ts[i + 1][0] == "id")
            if j < len(ts) and ts[j][1] == "{":
                depth, member = 1, True
                for kind, val, _ in ts[j + 1:]:
                    if depth == 1 and member and kind == "id":
                        names.add(val)
                        member = False
                    if val in ("[", "{", "("):
                        depth += 1
                    elif val in ("]", "}", ")"):
                        depth -= 1
                    elif val == "," and depth == 1:
                        member = True
                    if depth == 0:
                        break
    return names


def resource(source, literal):
    n = 3 if literal.startswith(('"""', "'''")) else 1
    raw = literal[n:-n]
    if "\\" in raw or not raw or raw.startswith(("/", "user://")):
        return None
    if raw.startswith("res://"):
        return posixpath.normpath(raw[6:])
    return posixpath.normpath(posixpath.join(posixpath.dirname(source), raw))


def inspect(source, ts, *, pure_paths, pure_types, autoloads):
    errors = []
    known = BUILTINS | pure_types | declarations(ts)
    if source == SAVE:
        known |= SAVE_BUILTINS
    debt = LEGACY.get(source, set())
    allowed = pure_paths | debt
    seen = set()
    for i, (kind, word, line) in enumerate(ts):
        prev = ts[i - 1][1] if i else ""
        tail = ts[i + 1:i + 4]
        next_word = tail[0][1] if tail else ""
        why = None
        if word == "extends" and tail and tail[0][0] == "string":
            seen.add(resource(source, next_word))
            if resource(source, next_word) not in allowed:
                why = f"base resource outside boundary: {next_word}"
        elif word in {"load", "preload"} and next_word == "(" and prev != ".":
            if len(tail) < 3 or tail[1][0] != "string" or tail[2][1] != ")":
                why = "dynamic resource path"
            else:
                target = resource(source, tail[1][1])
                seen.add(target)
                if target not in allowed:
                    why = f"resource outside boundary: {tail[1][1]}"
        elif word == "$" or (word == "%" and (prev in {"=", "(", ":", ",", "return", "["} or not i or ts[i - 1][2] < line)):
            why = "scene node shorthand"
        elif word in NODE_API and next_word == "(":
            why = f"scene lookup: {word}"
        elif kind == "id" and prev != "." and word in autoloads:
            why = f"autoload: {word}"
        elif kind == "id" and prev != "." and word[0].isupper() and word not in known:
            why = f"undeclared external type/global: {word}"
        if why:
            errors.append(f"{source}:{line}: {why}")
    for target in sorted(debt - seen):
        errors.append(f"{source}: remove unused legacy exemption: {target}")
    return errors


def audit(root):
    root = Path(root)
    pure_paths = PURE | PINNED_DOMAIN | {p.relative_to(root).as_posix()
                         for p in (root / DOMAIN).rglob("*.gd")}
    errors, parsed = [], {}
    for source in sorted(pure_paths | {SAVE}):
        path = root / source
        if not path.is_file():
            errors.append(f"missing declared source: {source}")
            continue
        parsed[source] = tokens(path.read_text(encoding="utf-8"))
    for source, targets in LEGACY.items():
        for target in sorted(targets):
            if not (root / target).is_file():
                errors.append(f"{source}: missing allowed legacy dependency: {target}")
    names = {name for p in pure_paths if p in parsed and (name := class_name(parsed[p]))}
    config = root / "project.godot"
    if not config.is_file():
        return errors + ["missing project.godot: cannot check autoloads"]
    autoloads = autoload_names(config.read_text(encoding="utf-8"))
    for source, ts in parsed.items():
        errors.extend(inspect(source, ts, pure_paths=pure_paths,
                              pure_types=names, autoloads=autoloads))
    return errors


if __name__ == "__main__":
    import sys
    problems = audit(Path(__file__).resolve().parents[2])
    print("\n".join(problems) if problems else "Civil dependency boundaries: OK")
    sys.exit(bool(problems))
