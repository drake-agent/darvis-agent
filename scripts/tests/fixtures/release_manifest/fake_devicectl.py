"""Stand-in for `xcrun devicectl` in tests: answers the two calls v2-baseline.py makes from the JSON fixtures here."""
from pathlib import Path
import shutil
import sys

here = Path(__file__).resolve().parent
args = sys.argv[1:]
output = Path(args[args.index("--json-output") + 1])
if args[:2] == ["list", "devices"]:
    shutil.copyfile(here / "devicectl-list-devices.json", output)
elif args[:3] == ["device", "info", "apps"] and args[args.index("--device") + 1] == "FAKE-CORE-DEVICE-ID-A001":
    shutil.copyfile(here / "devicectl-info-apps.json", output)
else:
    sys.exit(1)
