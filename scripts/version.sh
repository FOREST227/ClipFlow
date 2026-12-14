#!/bin/zsh
# One deterministic build per version, independent of the runner or architecture.
clipflow_version() {
  local value="${1:-${CLIPFLOW_VERSION:-}}"
  if [[ -z "$value" ]]; then
    value=$(git -C "$ROOT_DIR" tag --merged HEAD --sort=-version:refname 2>/dev/null |
      awk '/^v[0-9]+[.][0-9]+[.][0-9]+$/ && !seen++ {print}') || value=''
    if [[ -z "$value" ]]; then
      print -u2 'No release tag available. Set CLIPFLOW_VERSION or fetch tags.'
      return 2
    fi
  fi
  value=${value#refs/tags/}
  print -r -- "${value#v}"
}

clipflow_build_number() {
  local version=$1
  if [[ ! "$version" =~ '^(0|[1-9][0-9]{0,3})[.](0|[1-9][0-9]?)[.](0|[1-9][0-9]?)$' ]]; then
    print -u2 "Invalid version: $version (minor and patch must be 0-99)"
    return 2
  fi
  local -a parts
  parts=(${(s:.:)version})
  local number=$((45 + parts[1] * 10000 + (parts[2] - 5) * 100 + parts[3]))
  if (( number < 46 )); then
    print -u2 'Use the original release tag for versions before v0.5.1'
    return 2
  fi
  if [[ -n "${CLIPFLOW_BUILD_NUMBER:-}" && "$CLIPFLOW_BUILD_NUMBER" != "$number" ]]; then
    print -u2 "Expected build $number for $version, got $CLIPFLOW_BUILD_NUMBER"
    return 2
  fi
  print -r -- "$number"
}
