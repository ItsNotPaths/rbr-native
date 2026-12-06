#!/bin/sh
# Copies gravlparty's world, RBR's step, its libm and its tests' made-up car into vendor/gravlparty from its repo beside this one, at its last commit.
# A change to it is made in gravlparty, then this runs again.
set -eu
cd "$(dirname "$0")"
from=${GRAVLPARTY:-../gravlparty}
rm -rf vendor/gravlparty
mkdir -p vendor/gravlparty
git -C "$from" archive HEAD sim/build.zig sim/src sim/data sim/rbr sim/libm sim/tests/rbr | tar -x -f - -C vendor/gravlparty
echo "vendor/gravlparty  $(git -C "$from" rev-parse HEAD)"
