#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Reject the archived workload before reading inputs or initializing cloud tools.
source "$SCRIPT_DIR/lib/archived-workload-validation.sh"
refuse_archived_azure_workload "Azure ACA and Functions" "$@"
