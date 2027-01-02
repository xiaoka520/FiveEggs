#!/bin/bash
# Only run offline launch tests. Supply a connected device's UDID or "macOS".
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  macOS) destination=platform=macOS; platform=$(sysctl -n hw.model) ;;
  ?*) destination="platform=iOS,id=$1"
      platform=$(xcrun devicectl list devices | awk -v id="$1" 'index($0,id) && /physical/ {print $(NF-1)}' | tr -d '()')
      [[ -n "$platform" ]] || { echo "Physical device not found" >&2; exit 2; } ;;
  *) echo "Usage: $0 macOS|UDID [result.xcresult]" >&2; exit 2 ;;
esac
result=${2:-"/tmp/FiveEggs-launch-$(date +%Y%m%d-%H%M%S).xcresult"}
# The regular scheme also builds unit tests with @testable imports. Keep
# optimization and module visibility identical to Release for these UI tests.
scheme="OfflineLaunch-$$"
schemes=FiveEggs.xcodeproj/xcshareddata/xcschemes
temporary="$schemes/$scheme.xcscheme"
trap 'rm -f "$temporary"' EXIT
python3 - "$schemes/FiveEggs.xcscheme" "$temporary" <<'PY'
import sys
import xml.etree.ElementTree as ET
tree = ET.parse(sys.argv[1])
tests = tree.find("TestAction/Testables")
for item in list(tests):
    if item.find("BuildableReference").get("BuildableName") != "FiveEggsUITests.xctest":
        tests.remove(item)
if len(tests) != 1:
    sys.exit("Expected one UI test target")
tree.write(sys.argv[2], encoding="utf-8", xml_declaration=True)
PY
xcodebuild -scheme "$scheme" -configuration Release -disableAutomaticPackageResolution \
  -destination "$destination" -parallel-testing-enabled NO \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) FIVE_EGGS_BENCHMARK' \
  -only-testing:FiveEggsUITests/FiveEggsUITests/testLaunchPerformance \
  -only-testing:FiveEggsUITests/FiveEggsUITests/testLaunchToWeekSwitchPerformance \
  -resultBundlePath "$result" test
xcrun xcresulttool get test-results metrics --path "$result" | python3 Scripts/check-launch.py "$platform"
