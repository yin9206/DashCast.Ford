#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
work_dir="$(mktemp -d /private/tmp/tds-carkit-easyconn.XXXXXX)"
trap 'rm -rf "$work_dir"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library \
  "$project_root/App/EasyConnWire.swift" "$project_root/App/EasyConnSender.swift" "$project_root/App/RuntimeDiagnostics.swift" "$project_root/App/FrameDeliveryDiagnostics.swift" \
  "$project_root/App/InstrumentVideoTranscoder.swift" "$project_root/Sources/TDSCarKitCore/InstrumentVideoProfile.swift" \
  "$project_root/Sources/TDSCarKitCore/InstrumentWeather.swift" \
  "$project_root/App/PlaceholderVideoFrame.swift" \
  "$project_root/Tools/EasyConnSmoke.swift" -o "$work_dir/easyconn-probe"
python3 "$project_root/Tools/test_easyconn.py" "$work_dir/easyconn-probe" "$work_dir"
