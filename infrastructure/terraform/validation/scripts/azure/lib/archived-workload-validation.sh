#!/usr/bin/env bash

refuse_archived_azure_workload() {
  local target="$1"
  shift
  local source_url="https://github.com/honua-io/honua-terraform/tree/0bf1c290ff9854cb5dc6487e930e4c8a84d4eb88"
  local message="$target workload validation is archived on this revision. Use the pinned Terraform v0.6.4 source and its original Server image digest. See docs/devops/terraform-validation.md."

  case "${1:-}" in
    -h|--help)
      printf 'Usage: %s [--help|-h]\n\n%s\n%s\n' "${0##*/}" "$message" "$source_url"
      exit 0
      ;;
  esac
  printf '[ERROR] %s\n%s\n' "$message" "$source_url" >&2
  exit 1
}
