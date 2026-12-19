#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc Sources/YQUtilities/OrbitCore/*.swift Tests/OrbitCore/Behaviour.swift -o "$scratch/checks"
"$scratch/checks"
