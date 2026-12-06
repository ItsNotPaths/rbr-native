#!/bin/sh
# Builds the vendored libraries and gravlparty's world, then rbr-import, rbr-levelgen and the demo into build/. Run
# download-deps.sh first (copy-gravlparty.sh for a gravlparty not yet pushed).
set -eu
cd "$(dirname "$0")"
vendor/forms/libforms/build.sh
cmake -S vendor/unicorn -B vendor/unicorn/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DUNICORN_ARCH=x86 \
	-DUNICORN_BUILD_TESTS=OFF -DUNICORN_INSTALL=OFF -DBUILD_SHARED_LIBS=OFF >/dev/null
ninja -C vendor/unicorn/build >/dev/null
(cd vendor/gravlparty/sim && zig build -Drelease)
mkdir -p build
odin build import -out:build/rbr-import -vet -strict-style
odin build levelgen -out:build/rbr-levelgen -vet -strict-style
odin build demo -out:build/demo -vet -strict-style
odin build behave -out:build/behave-run -vet -strict-style
odin check host -no-entry-point -vet -strict-style
echo build/rbr-import build/rbr-levelgen build/demo build/behave-run
