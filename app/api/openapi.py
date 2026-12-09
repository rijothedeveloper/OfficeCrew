"""Print the API's OpenAPI schema: `python -m app.api.openapi`.

`make client` writes this to web/lib/api/openapi.json and generates the TypeScript types
in `web/` from it, so no server has to be running (doc 03, Web front end).
"""

import json

from app.api.main import app


def schema_json() -> str:
    """The schema as stable text: sorted keys, so a diff shows only real changes."""
    return json.dumps(app.openapi(), indent=2, sort_keys=True) + "\n"


if __name__ == "__main__":
    print(schema_json(), end="")
