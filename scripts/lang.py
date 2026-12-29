#!/usr/bin/env python3
"""Languages: nanocode's web app translations (../nanocode/nanokit/web/lang/*.json, English → the language) as
iOS's Localizable.strings, one folder per language in Resources. SwiftUI then shows a translated string wherever
the app's text is the same English, in the language picked for nanolocal in iOS Settings. Run it again when
nanocode's translations change; what it writes is committed, so a build doesn't need nanocode."""
import json
import pathlib
import sys

here = pathlib.Path(__file__).resolve().parent.parent
src = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else here.parent / "nanocode" / "nanokit" / "web" / "lang"
out = here / "Resources" / "Localized"


def q(s):
    return json.dumps(s, ensure_ascii=False)


for f in sorted(src.glob("*.json")):
    data = json.loads(f.read_text(encoding="utf-8"))
    strings = data.get("strings", {})
    d = out / (f.stem + ".lproj")
    d.mkdir(parents=True, exist_ok=True)
    lines = [f"/* {data.get('name', f.stem)}: from nanocode's {f.name} (scripts/lang.py writes this) */"]
    lines += [f"{q(k)} = {q(v)};" for k, v in sorted(strings.items()) if isinstance(v, str) and v]
    (d / "Localizable.strings").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f.stem, len(strings))
en = out / "en.lproj"
en.mkdir(parents=True, exist_ok=True)
(en / "Localizable.strings").write_text("/* English: the app's own text */\n", encoding="utf-8")
