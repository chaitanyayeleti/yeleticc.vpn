#!/bin/bash

# Run Qt 6.12 qmllint with Omarchy's checks against this plugin.
#
#   tests/lint.sh
#
# Omarchy's shell is exposed under the `qs` import URI, the same way
# test/shell.d/qmllint-test.sh does it in the Omarchy repository.

set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
omarchy_path=${OMARCHY_PATH:-/usr/share/omarchy}

qmllint_bin=""
if [[ -x /usr/lib/qt6/bin/qmllint ]]; then
  qmllint_bin=/usr/lib/qt6/bin/qmllint
elif command -v qmllint >/dev/null 2>&1; then
  qmllint_bin=$(command -v qmllint)
elif command -v qmllint6 >/dev/null 2>&1; then
  qmllint_bin=$(command -v qmllint6)
fi

if [[ -z $qmllint_bin ]]; then
  echo "qmllint is not installed; install qt6-declarative or skip this check." >&2
  exit 2
fi
if [[ ! -d $omarchy_path/shell/Commons ]]; then
  echo "Omarchy's shell was not found at $omarchy_path (set OMARCHY_PATH)." >&2
  exit 2
fi

mapfile -t qml_files < <(find "$root" -name '*.qml' -type f | sort)
if (( ${#qml_files[@]} == 0 )); then
  echo "No QML files found." >&2
  exit 1
fi

import_root=$(mktemp -d)
trap 'rm -rf "$import_root"' EXIT
ln -s "$omarchy_path/shell" "$import_root/qs"

import_args=(-I "$import_root")
[[ -d /usr/lib/qt6/qml ]] && import_args+=(-I /usr/lib/qt6/qml)

json_out="$import_root/qmllint.json"
err_out="$import_root/qmllint.err"
(
  cd "$root"
  "$qmllint_bin" --json "$json_out" "${import_args[@]}" "${qml_files[@]}" 2>"$err_out"
) || true

if [[ ! -s $json_out ]]; then
  echo "qmllint produced no JSON report: $(cat "$err_out")" >&2
  exit 1
fi

python3 - "$root" "$json_out" <<'PY'
import json
import os
import sys

root = os.path.realpath(sys.argv[1])
data = json.load(open(sys.argv[2]))
issues = []
seen = 0

for entry in data.get("files", []):
    seen += 1
    rel = os.path.relpath(os.path.realpath(entry["filename"]), root)
    for warning in entry.get("warnings", []):
        issues.append(
            "{}:{}:{}: [{}] {}".format(
                rel,
                warning.get("line", 0),
                warning.get("column", 0),
                warning.get("id", ""),
                warning.get("message", ""),
            )
        )

if issues:
    print("\n".join(issues))
    sys.exit(1)

print("qmllint: {} QML file(s) clean".format(seen))
PY
