#!/bin/bash
set -euo pipefail
exec "$(dirname "$0")/verify.sh" consumer
