#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../WebSDK"
npm run check:template
npm ci --ignore-scripts --no-audit --no-fund
npm test
npm run typecheck
