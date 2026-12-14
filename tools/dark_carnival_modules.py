"""Edit Dark Carnival in parts and ship one Lua file. Requires Python 3.9+."""
from pathlib import Path
import argparse
import hashlib
import json
import re
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = ROOT / "dark_carnival" / "dark_carnival.lua"
if not BUNDLE.exists():
    BUNDLE = ROOT / "scripts" / "dark_carnivalv2.1.lua"
SOURCE = ROOT / "src" / "dark_carnival"
MARKER = re.compile(rb"^-- @dc-part ([a-z0-9_]+(?:/[a-z0-9_]+)*)\r?$", re.M)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as handle:
        temp = Path(handle.name)
        handle.write(data)
    try:
        temp.replace(path)
    finally:
        temp.unlink(missing_ok=True)


def sections(data):
    starts = list(MARKER.finditer(data))
    if not starts or starts[0].start() != 0:
        raise ValueError("Missing Dark Carnival section headers")
    parts = {}
    for i, marker in enumerate(starts):
        key = marker[1].decode("ascii")
        if key in parts:
            raise ValueError(f"Duplicate module {key}")
        end = starts[i + 1].start() if i + 1 < len(starts) else len(data)
        parts[key] = data[marker.start():end]
    return parts


def assemble(folder, names):
    chunks = []
    for key in names:
        if not re.fullmatch(r"[a-z0-9_]+(?:/[a-z0-9_]+)*", key):
            raise ValueError(f"Invalid module {key}")
        part = (folder / (key + ".lua.inc")).read_bytes()
        if list(sections(part)) != [key]:
            raise ValueError(f"Unexpected section in {key}")
        chunks.append(part)
    data = b"".join(chunks)
    if list(sections(data)) != names or not data.rstrip().endswith(b"return suite"):
        raise ValueError("Incomplete bundle or missing newline at module boundary")
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["split", "build", "check"])
    parser.add_argument("--source", type=Path, default=SOURCE)
    parser.add_argument("--bundle", type=Path, default=BUNDLE)
    args = parser.parse_args()
    folder = args.source
    manifest = folder / "modules.json"
    data = args.bundle.read_bytes() if args.bundle.exists() else None
    if args.command == "split":
        if data is None:
            parser.error("Bundle not found")
        parts = sections(data)
        names = list(parts)
        if folder.exists() and any(folder.iterdir()):
            if not manifest.exists():
                parser.error("Source directory is not empty. Use --source for another directory.")
            old = json.loads(manifest.read_text(encoding="utf-8"))
            if digest(assemble(folder, old["order"])) != old["sha256"]:
                parser.error("Unbuilt changes in the modules. Run build or choose another --source.")
        for name, body in parts.items():
            write(folder / (name + ".lua.inc"), body)
    else:
        info = json.loads(manifest.read_text(encoding="utf-8"))
        names = info["order"]
        result = assemble(folder, names)
        if args.command == "check":
            if result != data:
                parser.error("The assembled script differs from the bundle")
        else:
            if data is not None and digest(data) != info["sha256"] and data != result:
                parser.error("Bundle changed independently. Split it before rebuilding.")
            data = result
            write(args.bundle, data)
    if args.command != "check":
        info = {"order": names, "sha256": digest(data)}
        write(manifest, (json.dumps(info, indent=2) + "\n").encode())
    print(f"{len(names)} modules, {len(data)} bytes, SHA256 {digest(data)}")


if __name__ == "__main__":
    main()
