"""Static import/type edges for the explicitly pure civilian RPG records (Python 3.11+)."""
from pathlib import Path
import posixpath
import re

PURE = {
    "scripts/rpg/company_state.gd", "scripts/rpg/funds_journal.gd",
    "scripts/rpg/account_ledger.gd", "scripts/rpg/station_market_state.gd",
    "scripts/rpg/regional_sale_quote.gd", "scripts/rpg/regional_state.gd",
    "scripts/rpg/industry_order.gd",
    "scripts/rpg/tablet/tablet_open_request.gd",
    "scripts/rpg/tablet/notification/tablet_notification_links.gd",
}
DOMAIN = "scripts/rpg/civil_domain"
PINNED_DOMAIN = {f"{DOMAIN}/provisioning_model.gd"}
SAVE = "scripts/rpg/save/civil_field_contract.gd"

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


SAVE_LAYER = "scripts/rpg/save"
UI_DIRS = ("scripts/ui", "scene/ui")
SCHEME = re.compile(r"^([A-Za-z][A-Za-z0-9+.-]*):")


def save_sources(root):
    folder = root / SAVE_LAYER
    return sorted(p.relative_to(root).as_posix() for p in folder.rglob("*.gd")) if folder.is_dir() else []


def save_target(source, literal):
    """Return (normalized project path, None) or (None, reason) for one save-layer resource literal."""
    body = literal[1:-1]
    if "\\" in body or not body:
        return None, "save layer unresolvable resource path"
    scheme = SCHEME.match(body)
    if scheme:
        if scheme.group(1) != "res" or not body.startswith("res://"):
            return None, f"save layer unresolvable resource: {body}"
        path = body[len("res://"):]
    else:
        path = posixpath.join(posixpath.dirname(source), body)
    norm = posixpath.normpath(path)
    if norm in {".", ""}:
        return None, f"save layer unresolvable resource: {body}"
    if norm == ".." or norm.startswith("../") or norm.startswith("/"):
        return None, f"save layer resource outside project: {body}"
    if any(norm == d or norm.startswith(d + "/") for d in UI_DIRS):
        return None, f"save layer UI dependency: {body}"
    return norm, None


def save_edges(source, ts):
    """Narrow resource-edge rule for the whole save layer; not a general purity audit."""
    errors = []
    for i, (kind, word, line) in enumerate(ts):
        prev = ts[i - 1][1] if i else ""
        tail = ts[i + 1:i + 4]
        next_word = tail[0][1] if tail else ""
        literal = None
        open_at = None
        if word == "extends" and tail and tail[0][0] == "string":
            literal = tail[0][1]
        elif word in {"load", "preload"} and next_word == "(" and prev != ".":
            open_at = i + 1
        elif word == "ResourceLoader" and len(tail) >= 3 and tail[0][1] == "." \
                and tail[1][1] == "load" and tail[2][1] == "(":
            open_at = i + 3
        else:
            continue
        if open_at is not None:
            after = ts[open_at + 1] if open_at + 1 < len(ts) else None
            closing = ts[open_at + 2] if open_at + 2 < len(ts) else None
            if after is None or after[0] != "string" or closing is None or closing[1] not in {")", ","}:
                errors.append(f"{source}:{line}: save layer dynamic resource path")
                continue
            literal = after[1]
        _, why = save_target(source, literal)
        if why:
            errors.append(f"{source}:{line}: {why}")
    return errors


# save_graph.SCHEMA / save_store._refs use these global class names; path edges cannot see them.
TYPE_OWNERS = {
    "TabletOpenRequest": "scripts/rpg/tablet/tablet_open_request.gd",
    "TabletSessionState": "scripts/rpg/tablet/tablet_session_state.gd",
    "TabletNotificationStore": "scripts/rpg/tablet/notification/tablet_notification_store.gd",
}


def type_ownership_errors(root):
    errors = []
    found = {name: [] for name in TYPE_OWNERS}
    for path in sorted((root / "scripts").rglob("*.gd")):
        source = path.relative_to(root).as_posix()
        ts = tokens(path.read_text(encoding="utf-8"))
        for i in range(len(ts) - 1):
            if ts[i][1] == "class_name" and ts[i + 1][0] == "id" and ts[i + 1][1] in found:
                found[ts[i + 1][1]].append(source)
    for name, owner in TYPE_OWNERS.items():
        hits = found[name]
        if not hits:
            errors.append(f"missing class owner: {name} expected at {owner}")
        elif hits != [owner]:
            errors.append(f"class {name} must be defined only by {owner}: {', '.join(hits)}")
    return errors


def inspect(source, ts, *, pure_paths, pure_types, autoloads):
    errors = []
    known = BUILTINS | pure_types | declarations(ts)
    if source == SAVE:
        known |= SAVE_BUILTINS
    for i, (kind, word, line) in enumerate(ts):
        prev = ts[i - 1][1] if i else ""
        tail = ts[i + 1:i + 4]
        next_word = tail[0][1] if tail else ""
        why = None
        if word == "extends" and tail and tail[0][0] == "string":
            if resource(source, next_word) not in pure_paths:
                why = f"base resource outside boundary: {next_word}"
        elif word in {"load", "preload"} and next_word == "(" and prev != ".":
            if len(tail) < 3 or tail[1][0] != "string" or tail[2][1] != ")":
                why = "dynamic resource path"
            else:
                target = resource(source, tail[1][1])
                if target not in pure_paths:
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
    names = {name for p in pure_paths if p in parsed and (name := class_name(parsed[p]))}
    config = root / "project.godot"
    if not config.is_file():
        return errors + ["missing project.godot: cannot check autoloads"]
    autoloads = autoload_names(config.read_text(encoding="utf-8"))
    for source, ts in parsed.items():
        errors.extend(inspect(source, ts, pure_paths=pure_paths,
                              pure_types=names, autoloads=autoloads))
    for source in save_sources(root):
        ts = parsed.get(source)
        if ts is None:
            ts = tokens((root / source).read_text(encoding="utf-8"))
        errors.extend(save_edges(source, ts))
    errors.extend(type_ownership_errors(root))
    return errors


if __name__ == "__main__":
    import sys
    problems = audit(Path(__file__).resolve().parents[2])
    print("\n".join(problems) if problems else "Civil dependency boundaries: OK")
    sys.exit(bool(problems))
