#!/bin/sh
# Builds the vendored libraries and gravlparty's world, then rbr-import, rbr-levelgen, the game and drive-compare into
# build/. Run download-deps.sh first (copy-gravlparty.sh for a gravlparty not yet pushed). On Windows it runs in Git Bash
# with MSVC's environment set (vcvars64) and clang on the path.
set -eu
cd "$(dirname "$0")"
case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*)
	executable=.exe
	compilers=-DCMAKE_C_COMPILER=cl
	world_target=-Dtarget=x86_64-windows-msvc
	linker=-linker:lld # the world's compiler_rt has weak memset and kin, which lld leaves to the C runtime
	windowed=-subsystem:windows # no console beside the game; it logs to rbr.log
	;;
*) executable= compilers= world_target= linker= windowed= ;;
esac
vendor/forms/libforms/build.sh
# shellcheck disable=SC2086 # each flag its own argument
cmake -S vendor/unicorn -B vendor/unicorn/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DUNICORN_ARCH=x86 \
	-DUNICORN_BUILD_TESTS=OFF -DUNICORN_INSTALL=OFF -DBUILD_SHARED_LIBS=OFF $compilers >/dev/null
ninja -C vendor/unicorn/build >/dev/null
# shellcheck disable=SC2086
(cd vendor/gravlparty/sim && zig build -Drelease $world_target)
mkdir -p build
odin build src/import_command -out:build/rbr-import$executable -vet -strict-style $linker
odin build src/test_ground -out:build/rbr-levelgen$executable -vet -strict-style $linker
odin build src/front_end -out:build/rbr$executable -vet -strict-style $linker $windowed
odin build src/drive_compare -out:build/drive-compare$executable -vet -strict-style $linker
odin check src/host -no-entry-point -vet -strict-style
echo build/rbr-import build/rbr-levelgen build/rbr build/drive-compare
