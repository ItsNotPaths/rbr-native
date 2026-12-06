#!/bin/sh
# Builds the vendored libraries and gravlparty's world, then rbr-import, rbr-levelgen, the game and drive-compare into build/. Run
# download-deps.sh first (copy-gravlparty.sh for a gravlparty not yet pushed).
set -eu
cd "$(dirname "$0")"
vendor/forms/libforms/build.sh
cmake -S vendor/unicorn -B vendor/unicorn/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DUNICORN_ARCH=x86 \
	-DUNICORN_BUILD_TESTS=OFF -DUNICORN_INSTALL=OFF -DBUILD_SHARED_LIBS=OFF >/dev/null
ninja -C vendor/unicorn/build >/dev/null
(cd vendor/gravlparty/sim && zig build -Drelease)
mkdir -p build
odin build src/import_command -out:build/rbr-import -vet -strict-style
odin build src/test_ground -out:build/rbr-levelgen -vet -strict-style
odin build src/front_end -out:build/rbr -vet -strict-style
odin build src/drive_compare -out:build/drive-compare -vet -strict-style
odin check src/host -no-entry-point -vet -strict-style
echo build/rbr-import build/rbr-levelgen build/rbr build/drive-compare
