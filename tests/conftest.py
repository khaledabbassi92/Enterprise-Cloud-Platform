"""Pytest setup for the platform API.

The repository root also contains an `app` package (the LocalStack demo). Put
platform/api first on sys.path and drop any already-imported `app` modules so
`app.security` resolves to the API package wherever pytest is started from.
"""

import os
import sys
from pathlib import Path

API_ROOT = str(Path(__file__).resolve().parents[1])
if sys.path[0] != API_ROOT:
    sys.path.insert(0, API_ROOT)
for _name in [m for m in sys.modules if m == "app" or m.startswith("app.")]:
    del sys.modules[_name]

# Keep unit tests isolated from a developer's live OpenBao environment.
for variable in ("OPENBAO_ADDR", "OPENBAO_ROLE_ID", "OPENBAO_SECRET_ID"):
    os.environ.pop(variable, None)