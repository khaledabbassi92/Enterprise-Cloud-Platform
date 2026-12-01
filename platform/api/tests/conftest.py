"""Keep unit tests isolated from a developer's live OpenBao environment."""

import os

for variable in ("OPENBAO_ADDR", "OPENBAO_ROLE_ID", "OPENBAO_SECRET_ID"):
    os.environ.pop(variable, None)
