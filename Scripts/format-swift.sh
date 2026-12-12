#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  --check|--write) ;;
  *) echo "用法：$0 --check | --write" >&2; exit 2 ;;
esac
actual=$(xcodebuild -version)
formatter=$(xcrun swift-format --version)
if [[ $actual != $'Xcode 26.6\nBuild version 17F113' || $formatter != 6.3.0 ]]; then
  echo "需要 Xcode 26.6 (17F113) / swift-format 6.3.0，实际为 ${actual} / ${formatter}。请设置 DEVELOPER_DIR。" >&2
  exit 1
fi
printf '%s\nswift-format %s\n' "$actual" "$formatter"
format_sources() {
  find Package.swift Sources Tests Examples/BridgeDemo/{App,Tests,UITests} \
    \( -type d \( -name .build -o -name .artifacts -o -name .swiftpm -o -name DerivedData \
       -o -name SourcePackages -o -name node_modules -o -name '*.xcodeproj' -o -name '*.xcresult' \
       -o -name '*.doccarchive' \) -prune \) -o \
    \( -type f -name '*.swift' -exec xcrun swift-format "$@" --configuration .swift-format {} + \)
}
if [[ $1 == --write ]]; then
  format_sources format --in-place
fi
format_sources lint --strict
