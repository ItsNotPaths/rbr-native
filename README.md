# rbr-native

Richard Burns Rally (PC, 2004) as a native game, on gravlparty's RBR step and world. Bring your own copy of the
game. Today it is the raylib demo: one car on a stage or a test ground.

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
- `demo/`: the raylib demo, on host/.
- `drive_compare/`: `drive-compare record|compare <out>`, scripted drives recorded and compared after a change to
  the step.

## Build

Tools from `mise.toml` (Odin, Zig, cmake, ninja), plus git and a C compiler.

```
./download-deps.sh     # vendor/: forms, Unicorn 2.1.4 trimmed to x86, and gravlparty's world and RBR's step at their pins
./copy-gravlparty.sh   # or vendor/gravlparty from ../gravlparty at its last commit, between pushes
./build.sh             # the vendored libraries, then build/rbr-import, build/rbr-levelgen and build/demo
odin test tests -vet -strict-style -out:build/tests.bin   # some tests read the game from game/
build/rbr-import <game> <out>
build/demo <out> [car] [surface] [stage, or a level .glb]
build/demo --replay <drive file>
```

Recorded demo drives go in `build/drives`, drive-compare's records in `build/drive_records`.

## Data

- `physics.rbz`: plain zip. Per car `Physics/<car>/common.lsp`, surface `gravel|tarmac|snow.lsp`,
  `r_*.lsp` setup ranges and torque curve, `setups/d_*.lsp` default setups. S-expression text.
