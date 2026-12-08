"""Keep API tests bound to this package, independent of the caller's working directory."""

import os
import sys
from pathlib import Path

API_ROOT = str(Path(__file__).resolve().parents[1])
if not sys.path or sys.path[0] != API_ROOT:
    sys.path.insert(0, API_ROOT)

# The repository also has a top-level app package for the LocalStack demo.
# Remove it so imports resolve to platform/api/app during this test session.
for _name in [name for name in sys.modules if name == "app" or name.startswith("app.")]:
    del sys.modules[_name]

for variable in ("OPENBAO_ADDR", "OPENBAO_ROLE_ID", "OPENBAO_SECRET_ID"):
    os.environ.pop(variable, None)
