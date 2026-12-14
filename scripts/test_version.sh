#!/bin/zsh
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT_DIR/scripts/version.sh"
unset CLIPFLOW_BUILD_NUMBER CLIPFLOW_VERSION
[[ $(clipflow_version refs/tags/v0.5.2) == 0.5.2 ]] || exit 1
[[ $(clipflow_build_number 0.5.1) == 46 ]] || exit 1
[[ $(clipflow_build_number 0.5.2) == 47 ]] || exit 1
previous=45
for v in 0.5.1 0.5.2 0.5.99 0.6.0 0.99.99 1.0.0; do
  n=$(clipflow_build_number "$v")
  (( n > previous )) || exit 1
  [[ $(CLIPFLOW_BUILD_NUMBER=$n clipflow_build_number "$v") == "$n" ]] || exit 1
  previous=$n
done
for v in 0.5.0 0.05.1 0.5.100 0.100.0 0.5.2-beta; do
  if clipflow_build_number "$v" 2>/dev/null; then exit 1; fi
done
if CLIPFLOW_BUILD_NUMBER=41 clipflow_build_number 0.5.2 2>/dev/null; then exit 1; fi
print 'Build numbering tests passed'
