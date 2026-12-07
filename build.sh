#!/bin/sh
# Builds the vendored libraries, the shaders and gravlparty's world, then rbr-import, rbr-levelgen, the game, drive-compare and drive-hash into
# build/. Run download-deps.sh first (copy-gravlparty.sh for a gravlparty not yet pushed). On Windows it runs in Git Bash
# with MSVC's environment set (vcvars64) and clang on the path.
set -eu
cd "$(dirname "$0")"

usage() {
	cat <<EOF
usage: $(basename "$0") [--version <tag>] [--public --version <tag> [--notes "text"] [--prerelease]]

  (no flag)             build into build/, stamped dev
  --version <tag>       stamp the tag into rbr --version
  --public              run release.yml on GitHub through gh, which builds both OSes and makes the release
  --notes <text>        release notes
  --prerelease          mark the release as a pre-release
EOF
}

public=0
version=""
notes=""
prerelease=false
while [ $# -gt 0 ]; do
	case "$1" in
	--public) public=1; shift ;;
	--version) version="${2:-}"; shift 2 ;;
	--notes) notes="${2:-}"; shift 2 ;;
	--prerelease) prerelease=true; shift ;;
	-h | --help) usage; exit 0 ;;
	*) echo "unknown flag: $1" >&2; usage; exit 1 ;;
	esac
done

# Builds nothing here: the workflow builds the commit GitHub has, so a release never carries an unpushed change.
if [ "$public" = 1 ]; then
	[ -n "$version" ] || { echo "error: --public needs --version <tag>" >&2; exit 1; }
	command -v gh >/dev/null 2>&1 || { echo "error: no gh CLI" >&2; exit 1; }
	old_id=$(gh run list --workflow=release.yml --limit 1 --json databaseId -q '.[0].databaseId' 2>/dev/null || echo "")
	gh workflow run release.yml --field version="$version" --field notes="$notes" --field prerelease="$prerelease"
	echo "==> waiting for the run to appear"
	new_id=""
	tries=0
	while [ -z "$new_id" ] && [ "$tries" -lt 30 ]; do
		tries=$((tries + 1))
		sleep 2
		latest=$(gh run list --workflow=release.yml --limit 1 --json databaseId -q '.[0].databaseId' 2>/dev/null || echo "")
		[ "$latest" != "$old_id" ] && new_id=$latest
	done
	[ -n "$new_id" ] || { echo "error: no new workflow run appeared" >&2; exit 1; }
	echo "==> watching run $new_id"
	exec gh run watch "$new_id" --exit-status
fi

case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*)
	executable=.exe
	compilers="-DCMAKE_C_COMPILER=cl -DCMAKE_CXX_COMPILER=cl"
	world_target=-Dtarget=x86_64-windows-msvc
	linker=-linker:lld # the world's compiler_rt has weak memset and kin, which lld leaves to the C runtime
	windowed=-subsystem:windows # no console beside the game; it logs to rbr.log
	sdl_link= # its system libraries: src/front_end/sdl_windows.odin
	;;
*)
	executable= compilers= world_target= linker= windowed=
	sdl_link=-extra-linker-flags:-L$PWD/vendor/sdl3/build # vendor:sdl3 links system:SDL3, found here first
	;;
esac
# One CPU for the world and the Odin code alike, the release's floor (odin's default, named so it cannot drift)
world_flags="-Drelease $world_target -Dcpu=x86_64_v2"
odin_flags="-microarch:x86-64-v2 -vet -strict-style $linker -define:RBR_VERSION=${version:-dev}"
vendor/forms/libforms/build.sh
# shellcheck disable=SC2086 # each flag its own argument
cmake -S vendor/unicorn -B vendor/unicorn/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DUNICORN_ARCH=x86 \
	-DUNICORN_BUILD_TESTS=OFF -DUNICORN_INSTALL=OFF -DBUILD_SHARED_LIBS=OFF $compilers >/dev/null
ninja -C vendor/unicorn/build >/dev/null
# SDL_GPU on Vulkan alone: no OpenGL, GLES or Direct3D in it
# shellcheck disable=SC2086
cmake -S vendor/sdl3 -B vendor/sdl3/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DSDL_SHARED=OFF -DSDL_STATIC=ON -DSDL_TEST_LIBRARY=OFF \
	-DSDL_EXAMPLES=OFF -DSDL_OPENGL=OFF -DSDL_OPENGLES=OFF -DSDL_DIRECTX=OFF $compilers >/dev/null
ninja -C vendor/sdl3/build >/dev/null
# vendor:sdl3 links SDL3.lib from Odin's own folder on Windows, the DLL's import library: the static one goes over it
[ -z "$executable" ] || cp vendor/sdl3/build/SDL3-static.lib "$(cygpath -u "$(odin root)")/vendor/sdl3/SDL3.lib"
# shellcheck disable=SC2086
cmake -S vendor/glslang -B vendor/glslang/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DENABLE_OPT=OFF -DGLSLANG_TESTS=OFF \
	-DENABLE_HLSL=OFF -DBUILD_SHARED_LIBS=OFF $compilers >/dev/null
ninja -C vendor/glslang/build glslang-standalone >/dev/null
# shellcheck disable=SC2086
(cd vendor/gravlparty/sim/world && zig build $world_flags)
mkdir -p build/shaders
# stb_vorbis for the speech and music: Odin's tree has its source and the Windows library, not always the Unix archive
stb_library="$(odin root)/vendor/stb/lib/stb_vorbis.a"
if [ -z "$executable" ] && [ ! -f "$stb_library" ]; then
	cc -c -O2 -fPIC "$(odin root)/vendor/stb/src/stb_vorbis.c" -o build/stb_vorbis.o
	ar rcs "$stb_library" build/stb_vorbis.o
fi
# the front end's shaders, SPIR-V, which it embeds
for shader in src/front_end/shaders/*.vert src/front_end/shaders/*.frag; do
	vendor/glslang/build/StandAlone/glslang$executable -V --quiet -o "build/shaders/$(basename "$shader").spv" "$shader"
done
odin build src/import_command -out:build/rbr-import$executable $odin_flags
odin build src/test_ground -out:build/rbr-levelgen$executable $odin_flags
odin build src/front_end -out:build/rbr$executable $odin_flags $windowed $sdl_link
odin build src/drive_compare -out:build/drive-compare$executable $odin_flags
odin build tests/drive_hash -out:build/drive-hash$executable $odin_flags
odin check src/host -no-entry-point -vet -strict-style
echo build/rbr-import build/rbr-levelgen build/rbr build/drive-compare build/drive-hash
