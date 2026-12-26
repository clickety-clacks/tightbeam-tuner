"""Fixture command for the desktop picker journey."""

import json
import sys

if sys.argv[1:] != ["list", "--as-user", "fixture"]:
    sys.exit("Unexpected roster command")

print(json.dumps({"sessions": [
    {"state": "active", "displayName": "Another Agent", "sessionKey": "fixture-other"},
    {"state": "active", "displayName": "Selected Agent", "sessionKey": "fixture-selected"},
]}))
