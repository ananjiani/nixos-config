"""Set top-level string keys in Lightforge's config.toml, leaving the rest as written."""

import json
import pathlib
import re
import sys
import tomllib


def set_keys(text, pairs):
    lines = text.splitlines(keepends=True)
    # Top-level keys end at the first table header.
    end = next((i for i, line in enumerate(lines) if line.lstrip().startswith("[")), len(lines))
    for key, value in pairs.items():
        line = f"{key} = {json.dumps(value)}\n"
        at = next((i for i in range(end) if re.match(rf"\s*{re.escape(key)}\s*=", lines[i])), None)
        if at is None:
            lines.insert(0, line)
            end += 1
        else:
            lines[at] = line
    out = "".join(lines)
    parsed = tomllib.loads(out)
    assert all(parsed[k] == v for k, v in pairs.items()), "config did not round-trip"
    return out


if __name__ == "__main__":
    path = pathlib.Path(sys.argv[1])
    pairs = dict(arg.split("=", 1) for arg in sys.argv[2:])
    if "--self-test" in pairs or sys.argv[1] == "--self-test":
        sample = 'region = "us"\nprefix_dir = "/old"\n\n[[libraries]]\nprefix_dir = "keep"\n'
        got = tomllib.loads(set_keys(sample, {"prefix_dir": "/new", "default_proton": "GE-Proton11-15"}))
        assert got["prefix_dir"] == "/new" and got["default_proton"] == "GE-Proton11-15"
        assert got["libraries"][0]["prefix_dir"] == "keep" and got["region"] == "us"
        print("ok")
        sys.exit()
    if not path.is_file():
        sys.exit()  # Lightforge has not run yet; its first run writes the file.
    text = path.read_text()
    new = set_keys(text, pairs)
    if new != text:
        tmp = path.with_suffix(".toml.nix-tmp")
        tmp.write_text(new)
        tmp.replace(path)
