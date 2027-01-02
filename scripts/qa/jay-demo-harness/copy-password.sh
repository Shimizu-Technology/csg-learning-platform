#!/bin/bash
set -euo pipefail
python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["password"], end="")' \
  "$(dirname "$0")/../../wt-jay-harness/.qa-local/jay/clerk.json" | pbcopy
