#!/usr/bin/env bash
# Runs the CabsKit tests. Works with full Xcode or with only the Command Line Tools installed.
# Extra arguments go to `swift test` (e.g. --filter APIClient).
set -euo pipefail
cd "$(dirname "$0")/../CabsKit"

args=()
developer_dir="$(xcode-select -p)"
if [[ "$developer_dir" == *CommandLineTools* ]]; then
  # The Command Line Tools ship Swift Testing but don't put it on the default search paths.
  frameworks="$developer_dir/Library/Developer/Frameworks"
  libs="$developer_dir/Library/Developer/usr/lib"
  args=(-Xswiftc -F -Xswiftc "$frameworks"
        -Xlinker -F -Xlinker "$frameworks"
        -Xlinker -rpath -Xlinker "$frameworks"
        -Xlinker -rpath -Xlinker "$libs")
fi

swift test ${args[@]+"${args[@]}"} "$@"
