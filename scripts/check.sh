#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift scripts/check-ui.swift src/ui/*.js
./scripts/build.sh
CARGO_TARGET_DIR="$PWD/.build/rust" cargo test --locked --manifest-path src/metrics/Cargo.toml
/usr/bin/python3 -B -m unittest discover -s tests -v
swiftc -parse-as-library src/launcher/AppLanguage.swift src/launcher/UsageSnapshot.swift src/launcher/UsageMonitor.swift \
    tests/QuotaAlerts.swift -o .build/QuotaAlerts
.build/QuotaAlerts
swiftc -parse-as-library src/launcher/AppLanguage.swift src/launcher/UsageSnapshot.swift src/launcher/TrendPlot.swift \
    tests/TrendPlotTests.swift -o .build/TrendPlotTests
.build/TrendPlotTests
swiftc -parse-as-library src/launcher/AppLanguage.swift src/launcher/SoftwareUpdate.swift tests/SoftwareUpdateTests.swift -o .build/SoftwareUpdateTests
.build/SoftwareUpdateTests
swiftc -parse-as-library src/launcher/AnalysisTypes.swift tests/AnalysisTests.swift -o .build/AnalysisTests
.build/AnalysisTests
