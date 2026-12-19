#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
if [[ "$(uname -s)" == Darwin ]]; then export MACOSX_DEPLOYMENT_TARGET=14.0; fi
swiftc -swift-version 6 -O -whole-module-optimization \
    Sources/Brim/Core/*.swift \
    scripts/Benchmarks.swift -o .build/benchmark
.build/benchmark
