#!/bin/bash
# Builds a Release Disciplina.app for everyday use on this Mac.
# With Config/Signing.local.xcconfig present it is signed with your team, which Shortcuts
# and Siri actions and the MCP server need; without it the build is ad-hoc and those actions cannot run.
set -euo pipefail
cd "$(dirname "$0")/.."
output="build/local"
if [[ ! -f Config/Signing.local.xcconfig ]]; then
  echo "warning: Config/Signing.local.xcconfig is missing; building ad-hoc (Shortcuts actions will not run)." >&2
fi
xcodebuild build -project Disciplina.xcodeproj -scheme Disciplina -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$output/DerivedData" \
  -allowProvisioningUpdates -quiet
app="$output/DerivedData/Build/Products/Release/Disciplina.app"
codesign --verify --deep --strict "$app"
team=$(codesign -dvv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
echo "Built $app (team: ${team:-ad-hoc})"
echo "MCP server for AI assistants: $app/Contents/MacOS/disciplina-mcp"
