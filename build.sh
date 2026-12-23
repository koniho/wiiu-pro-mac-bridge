#!/bin/sh
# Needs Apple's Command Line Tools: xcode-select --install
set -e
cd "$(dirname "$0")"
swiftc -O -swift-version 5 bridge.swift -o bridge \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
echo "Built ./bridge"
