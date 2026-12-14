#!/usr/bin/env python3
"""Resources/server-themes.json: the themes nanocode's server adds (nanocode.py THEMES and nanokit/themes.py), as
/v1/workspace lists them. The nanocode app gets them from its server; this app has none, so it ships them.
Run after a theme changes in nanocode:  python3 Tools/gen_server_themes.py
"""
import ast, json, pathlib, sys, types

HERE = pathlib.Path(__file__).resolve().parents[1]
NANOCODE = HERE.parent / "nanocode"


def base_themes():
    src = (NANOCODE / "nanocode.py").read_text()
    i = src.index("{", src.index("THEMES = {"))
    depth = 0
    for j in range(i, len(src)):
        depth += src[j] == "{"
        depth -= src[j] == "}"
        if depth == 0:
            return ast.literal_eval(src[i:j + 1])


def more_themes():
    stub = types.ModuleType("nanocode")
    stub.THEMES = {}
    sys.modules["nanocode"] = stub                       # nanokit/themes.py registers into nanocode.THEMES
    scope = {"__name__": "nanokit.themes"}
    exec(compile((NANOCODE / "nanokit/themes.py").read_text(), "themes.py", "exec"), scope)
    return scope["THEMES"]


themes = {**base_themes(), **more_themes()}
out = HERE / "Resources/server-themes.json"
out.write_text(json.dumps(themes, indent=1, sort_keys=True) + "\n")
print(len(themes), "themes →", out.relative_to(HERE))
