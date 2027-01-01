#!/usr/bin/env python3
"""Vendors sizeup's /api/v1 OpenAPI spec at a pinned commit, as the one file the Swift generator reads.

    python3 Tools/vendor-spec.py <sizeup checkout> <commit> [what the commit is made of]

The last is for a commit made here by merging, which nobody else has: it goes into the file's header.

The spec is many files joined by relative $refs, which swift-openapi-generator does not follow. Every file under
schemas/ becomes #/components/schemas/<Name>, so a shape used twice is one Swift type; anything else is inlined.
Also vendored, from the same commit: the spec's example answers (the tests' fixtures) and the names of the codes the API
sends (sizeup's data/cad_lists.json), for a hub too old to send names itself.
Needs PyYAML: use sizeup's .venv/bin/python. Never edit the output by hand."""
import json
import posixpath
import subprocess
import sys
from pathlib import Path

import yaml

KIT = Path(__file__).resolve().parent.parent / "SizeUpKit"
OUT = KIT / "Sources" / "SizeUpAPI" / "openapi.yaml"
NAMES = KIT / "Sources" / "SizeUpKit" / "Resources" / "names.json"
EXAMPLES = KIT / "Tests" / "SizeUpKitTests" / "Fixtures"
ROOT = "api/openapi/v1"
# Designed and merged, but not served yet, so not in sizeup's openapi.yaml: the app is ready before the hub is.
PENDING = {"/api/v1/me/incidents/{id}/acknowledgement": "me-acknowledgement",
           "/api/v1/incidents/{id}/responders": "responders", "/api/v1/me/incidents/{id}/response": "me-response",
           "/api/v1/duty": "duty", "/api/v1/me/duty": "me-duty", "/api/v1/me/push": "me-push",
           "/api/v1/me/push-choices": "me-push-choices", "/api/v1/me/push-tests/{key}": "me-push-test",
           "/api/v1/area": "area", "/api/v1/me/area": "me-area", "/api/v1/me/area/sharing": "me-area-sharing",
           "/api/v1/rigs": "rig-places",
           "/api/v1/me/rig/position": "me-rig-position", "/api/v1/me/rig/phone": "me-rig-phone",
           "/api/v1/clips/{id}/audio": "clip-audio",
           # (the listen itself is a stream of lines, read by hand: ListenLine)
           "/api/v1/listen/{listen_id}/keep": "listen-keep", "/api/v1/listen/{listen_id}/end": "listen-end",
           "/api/v1/me/profile": "me-profile", "/api/v1/me/rig/sharing": "me-rig-sharing",
           "/api/v1/me/alert-times": "me-alert-times"}
# The same for one more method of a path that has others: skipped once sizeup has moved it into that path's own file.
MORE = [("/api/v1/me/rig/phone", "me-rig-phone-remove")]
# The hub may add a value to these later: read as plain text, or one new word would make the whole answer unreadable.
OPEN = [("Me", "role"), ("Me", "tier"), ("Response", "status"), ("ResponseResult", "result"), ("DutyResult", "result"),
        ("AreaResult", "result"), ("AreaMine", "sharing"),
        ("PushState", "environment"), ("PushTest", "state"),
        ("IncomingPage", "status"), ("IncomingPage", "sources.kind"), ("Delivery", "state"),
        ("IncomingPageResult", "result"), ("IncomingPageCancelResult", "result"),
        ("IncomingPageDetailsResult", "result"),
        ("MyUnit", "state"),
        ("MyRig", "by"), ("MyRig", "phase"), ("RigFixResult", "phase"), ("RigPerson", "state"),
        ("MyRig", "own_car"), ("RigFixResult", "own_car"),
        ("Snapshot", "rig_sharing"), ("RigSharingResult", "rig_sharing"),
        *(("PushChoices", kind) for kind in ("dispatch", "prealert", "emergency", "aircraft", "radio"))]
# Read by the app one at a time (a list: each row of it), so that one it can't read never takes the calls, or the page,
# with it: any value here. Readable without the whole answer: what may also be left out altogether.
LOOSE = [*(("Snapshot", p) for p in ("incidents", "units", "alarms", "prealerts", "my_rig", "dispatching", "rig_sharing",
                                     "epoch", "rev")),
         *(("PrealertDetail", p) for p in ("facts", "aircraft_words", "transmissions")),
         *(("Incident", p) for p in ("place_notices", "route_notices"))]
SPARE = {("Snapshot", "epoch"), ("Snapshot", "rev")}
# Prose the generator would copy into the client, and examples it does not use.
DROP = {"example", "examples"}


def dump(path: Path, obj) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, indent=1, ensure_ascii=False) + "\n")


def invented(node, key=""):
    """An example with invented words in place of the real data's credit: fixtures hold nothing of anywhere."""
    if isinstance(node, dict):
        return {k: invented(v, k) for k, v in node.items()}
    if isinstance(node, list):
        return [invented(v, key) for v in node]
    # (by pattern: whose data it is is not to be named here)
    is_credit = key in ("credit", "source") and isinstance(node, str) and node.endswith("GIS")
    return "Sample GIS" if is_credit else node


def main() -> None:
    repo, commit = sys.argv[1:3]
    made_of = f"# A local merge: {' '.join(sys.argv[3:])}.\n" if sys.argv[3:] else ""
    git = lambda *a: subprocess.check_output(["git", "-C", repo, *a], text=True)
    sha = git("rev-parse", f"{commit}^{{commit}}").strip()
    load = lambda path: yaml.safe_load(git("show", f"{sha}:{path}"))
    schemas: dict = {}

    def walk(node, path):
        if isinstance(node, list):
            return [walk(v, path) for v in node]
        if not isinstance(node, dict):
            return node
        ref = node.get("$ref")
        if isinstance(ref, str) and not ref.startswith("#"):
            target = posixpath.normpath(posixpath.join(posixpath.dirname(path), ref))
            if not target.startswith(f"{ROOT}/schemas/"):
                return walk(load(target), target)
            name = Path(target).stem
            if name not in schemas:
                schemas[name] = None                     # taken first: a shape may refer to itself
                schemas[name] = walk(load(target), target)
            return {"$ref": f"#/components/schemas/{name}"}
        return optional({k: walk(v, path) for k, v in node.items() if k not in DROP})

    # The generator drops "a shape or null" and then insists on the shape: an optional shape reads both.
    def optional(node):
        for name, prop in (node.get("properties") or {}).items():
            options = prop.get("oneOf") if isinstance(prop, dict) else None
            if options and {"type": "null"} in options and len(options) == 2:
                node["properties"][name] = next(o for o in options if o != {"type": "null"})
                node["required"] = [r for r in node.get("required", []) if r != name]
        return node

    doc = walk(load(f"{ROOT}/openapi.yaml"), f"{ROOT}/openapi.yaml")
    for path, name in PENDING.items():
        doc["paths"].setdefault(path, walk(load(f"{ROOT}/paths/{name}.yaml"), f"{ROOT}/paths/{name}.yaml"))
    for path, name in MORE:
        file = f"{ROOT}/paths/{name}.yaml"
        if git("ls-tree", "--name-only", sha, file):
            for method, operation in walk(load(file), file).items():
                doc["paths"][path].setdefault(method, operation)
    for schema, prop in OPEN:
        at = schemas[schema]
        for step in prop.split("."):                                  # (a list: what each of it has)
            at = at.get("items", at)["properties"][step]
        at.pop("enum")
        schemas[schema].pop("additionalProperties", None)            # (a kind of alert added later)
    for schema, prop in LOOSE:
        at = schemas[schema]
        at = next((part for part in at.get("allOf", []) if prop in part.get("properties", {})), at)
        value = at["properties"][prop]
        if value.get("type") == "array":
            value["items"] = {}
        else:
            at["properties"][prop] = {}
        if (schema, prop) in SPARE:
            at["required"].remove(prop)
    # A rule between two fields, which the generator takes for the whole shape.
    schemas["RigPerson"].pop("allOf", None)
    # "None" is said as null, and the generator leaves a nil out of what it sends: any value, so that null is written.
    anything = [(schemas["ProfileWrite"], "company")]
    anything += [(schemas["AlertTimesWrite"]["properties"]["items"]["items"], name) for name in ("received_at", "delivered_at")]
    for schema, name in anything:
        schema["properties"][name] = {"description": schema["properties"][name]["description"]}
    doc.setdefault("components", {})["schemas"] = dict(sorted(schemas.items()))
    head = f"# sizeup {sha} {ROOT}: made by Tools/vendor-spec.py, never edited by hand.\n" + made_of
    OUT.write_text(head + yaml.safe_dump(doc, sort_keys=False, allow_unicode=True, width=110))
    lists = json.loads(git("show", f"{sha}:data/cad_lists.json"))
    names = {k: {x["code"]: x["name"] for x in lists[f"event_{k}"]} for k in ("types", "subtypes")}
    names["dispositions"] = {x["code"]: x["name"] for x in lists["dispositions"]}
    names["statuses"] = {x["code"]: {"name": x["name"], "role": x.get("role", "")} for x in lists["unit_statuses"]}
    dump(NAMES, names)
    for f in git("ls-tree", "--name-only", sha, f"{ROOT}/examples/").split():
        dump(EXAMPLES / f"{Path(f).stem}.json", invented(load(f)))
    print(f"{OUT.name}: {len(doc['paths'])} paths, {len(schemas)} schemas, sizeup {sha[:12]}")


if __name__ == "__main__":
    main()
