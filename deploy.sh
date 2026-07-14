#!/bin/bash
# ============================================================================
# . — Entry Point
# ============================================================================
# Thin wrapper: all logic lives in deployment-toolkit/deploy.sh.
# Project-specific config is in scripts/common.sh.
# ============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PROJECT_ROOT="$SCRIPT_DIR"
exec "$SCRIPT_DIR/../deployment-toolkit/deploy.sh" "$@"
