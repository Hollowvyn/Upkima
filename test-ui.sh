#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c debug
exec "$(swift build -c debug --show-bin-path)/FolderRules" --ui-test
