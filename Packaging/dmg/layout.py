"""Prints what a Finder .DS_Store saved for the window: "<icon size> background" or "<icon size> none"."""
import plistlib
import sys

data = open(sys.argv[1], "rb").read()
start = data.find(b"bplist")
while start != -1:
    for end in range(start + 40, min(len(data), start + 6000)):
        try:
            options = plistlib.loads(data[start:end])
            break
        except Exception:
            options = None
    if isinstance(options, dict) and "iconSize" in options:
        has_background = options.get("backgroundType") == 2 and options.get("backgroundImageAlias")
        print(int(options["iconSize"]), "background" if has_background else "none")
        sys.exit(0)
    start = data.find(b"bplist", start + 1)
sys.exit(1)
