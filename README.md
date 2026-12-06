# rbr-native

Richard Burns Rally (PC, 2004) as a native game, on gravlparty's RBR step and world. Bring your own copy of the
game. Today `rbr` imports it on first run, then drives one car on a stage or a test ground.

This repo is the host: the importer, files and loading, drawing, input, cameras and the rules. The step lives in
gravlparty (`sim/rbr/`), which is vendored and never edited here. The line between them is in gravlparty's
`ws.md`, "Lines".

## Layout

Every package is under `src/`:

- `importer/`: the game's files to glb, dds, levels and the car dataset, one export at a time.
- `import_command/`: `rbr-import <game> <out>`, every export of importer/.
- `gltf/`: glb reading and writing.
- `dataset/`: the files rbr-import writes and the dataset loader reads.
- `exe_emulator/`: the player's exe in Unicorn, to run its functions and find its data by byte pattern.
- `unicorn/`: the Unicorn binding.
- `dataset_loader/`: those files into step values (libforms); a level as one standard glb too.
- `test_ground/`: `rbr-levelgen <out.glb>`, a test ground as one standard glb level.
- `scene/`: the frame scene types of `docs/scene.md`, the standard for assets, levels and drawing.
- `host/`: the session, the fixed tick loop and the rules that answer the step; no window.
- `install/`: the data folder, and the player's RBR folder imported into it on a worker thread, whole or not at all.
- `front_end/`: `rbr`, the game: the install screen, a debug menu for the car, stage and tyres, then driving, on host/
  and SDL3's GPU API over Vulkan, SDL linked in.
- `drive_compare/`: `drive-compare record|compare <out>`, scripted drives recorded and compared after a change to
  the step.

## Build

Tools from `mise.toml` (Odin, Zig, cmake, ninja), plus git and a C compiler.

```
./download-deps.sh     # vendor/: forms, Unicorn 2.1.4 trimmed to x86, SDL 3.4.2, glslang, the Arimo font, and gravlparty's world and RBR's step at their pins
./copy-gravlparty.sh   # or vendor/gravlparty from ../gravlparty at its last commit, between pushes
./build.sh [--version <tag>]   # the vendored libraries and shaders, then build/rbr-import, build/rbr-levelgen, build/rbr, build/drive-compare
                       # and build/drive-hash, all for one CPU (x86-64-v2)
odin test tests -vet -strict-style -out:build/tests.bin   # some tests read the game from game/
build/drive-hash       # a scripted drive of gravlparty's made-up cars, its hash a second; CI compares Linux and Windows
build/rbr-import <game> <out>
build/rbr [car] [stage, a level .glb, or gravel|tarmac|snow]  # imports into the data folder first if it must
build/rbr --assets <out> [car] [stage, a level .glb, or gravel|tarmac|snow]
build/rbr --import <RBR folder>                                # imports into the data folder, no window
build/rbr --replay <drive file>
build/rbr --version|--license|--readme
./build.sh --public --version <tag> [--notes "text"]   # release.yml builds both OSes and makes the release
```

The data folder is `%LOCALAPPDATA%\rbr-native` on Windows, `$XDG_DATA_HOME/rbr-native` (or
`~/.local/share/rbr-native`) on Linux. It holds `assets/` (stamped with the dataset version; another stamp imports
again), `game_folder`, `import.log`, `rbr.log` and the recorded drives in `drives/`. drive-compare's records go in
`build/drive_records`. On Windows `rbr.exe` opens no console, so `rbr.log` is where its errors go.

## Data

- `physics.rbz`: plain zip. Per car `Physics/<car>/common.lsp`, surface `gravel|tarmac|snow.lsp`,
  `r_*.lsp` setup ranges and torque curve, `setups/d_*.lsp` default setups. S-expression text.

## License

GPLv3, see `LICENSE`. The binaries link Unicorn, which is GPLv2 only, so strictly the two licenses do not combine.
We know. `rbr` embeds the Arimo font, under the SIL Open Font License 1.1 (`vendor/arimo/OFL.txt`).
