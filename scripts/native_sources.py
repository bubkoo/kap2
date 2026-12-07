"""Find native Swift inputs for the standalone verification tools."""

from pathlib import Path


NATIVE = Path(__file__).resolve().parents[1] / "src-tauri" / "native"


def native_sources(*names):
    paths = sorted(NATIVE.rglob("*.swift"))
    if not names:
        return paths

    selected = []
    for name in names:
        matches = [path for path in paths if path.stem == name]
        if len(matches) != 1:
            detail = ", ".join(str(path.relative_to(NATIVE)) for path in matches)
            raise ValueError(f"Expected one native Swift file named {name}.swift. Found {len(matches)}: {detail}")
        selected.append(matches[0])
    return selected
