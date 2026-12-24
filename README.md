# sizeup for iPhone

Gives a responder the critical information about a call before they get on scene.

**Private repo.** It will hold the hub's address, the app's IDs and its push setup. The API it reads, and that API's design, are in the public [sizeup](https://github.com/actualsecurity/sizeup) repo (`docs/mobile-api.md`). Nothing real goes in tests or fixtures here either: invented addresses only.

## What's here

| Path | What |
|---|---|
| `SizeUpKit/Sources/SizeUpAPI` | The hub's API client, generated from the spec when the package builds |
| `SizeUpKit/Sources/SizeUpKit` | `HubClient` (reads the hub) and `SizeUp` (a call, in the order a responder needs it) |
| `Tools/vendor-spec.py` | Brings in the spec, its examples and the code names from one sizeup commit |
| `Tools/test.sh` | Runs the tests, with or without Xcode |

## Rules the code keeps

- **Nothing the hub sends is left out.** A kind of note this version doesn't know is shown under Other, and a code it has no word for is shown as the code.
- **The app only reads.** `HubClient` has no call that changes anything on the hub.
- **Nothing about a call is written to disk.**

## Run it against a hub on this Mac

In a sizeup checkout, in two shells:

```sh
.venv/bin/python tools/mobile_hub.py
.venv/bin/python tools/dev_seed.py --building
```

Then here:

```sh
SIZEUP_HUB=http://127.0.0.1:8090 Tools/test.sh
```

## Update the API

After a spec change is merged in sizeup:

```sh
<sizeup>/.venv/bin/python Tools/vendor-spec.py <sizeup> <merged commit>
```
