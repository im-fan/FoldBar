#!/bin/bash
# 仅装 Command Line Tools 时显式指定 Swift Testing 的框架目录。
set -euo pipefail
cd "$(dirname "$0")/.."
frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
swift test --build-system native -Xswiftc "-F$frameworks" -Xlinker "-F$frameworks" \
    -Xlinker -rpath -Xlinker "$frameworks" "$@"
