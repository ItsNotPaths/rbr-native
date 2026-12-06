#!/bin/sh
# Builds the vendored libraries and gravlparty's world, then rbr-import, rbr-levelgen, the game, drive-compare and drive-hash into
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
# One CPU for the world and the Odin code alike, the release's floor (odin's default, named so it cannot drift)
world_flags="-Drelease $world_target -Dcpu=x86_64_v2"
odin_flags="-microarch:x86-64-v2 -vet -strict-style $linker"
vendor/forms/libforms/build.sh
# shellcheck disable=SC2086 # each flag its own argument
cmake -S vendor/unicorn -B vendor/unicorn/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DUNICORN_ARCH=x86 \
	-DUNICORN_BUILD_TESTS=OFF -DUNICORN_INSTALL=OFF -DBUILD_SHARED_LIBS=OFF $compilers >/dev/null
ninja -C vendor/unicorn/build >/dev/null
# shellcheck disable=SC2086
(cd vendor/gravlparty/sim && zig build $world_flags)
mkdir -p build
odin build src/import_command -out:build/rbr-import$executable $odin_flags
odin build src/test_ground -out:build/rbr-levelgen$executable $odin_flags
odin build src/front_end -out:build/rbr$executable $odin_flags $windowed
odin build src/drive_compare -out:build/drive-compare$executable $odin_flags
odin build tests/drive_hash -out:build/drive-hash$executable $odin_flags
odin check src/host -no-entry-point -vet -strict-style
echo build/rbr-import build/rbr-levelgen build/rbr build/drive-compare build/drive-hash
