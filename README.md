# ZigTempest

A colored, arcade-faithful clone of Atari's 1981 vector arcade game **Tempest**
by Dave Theurer, written in Zig on the
[zigvectorgames](https://github.com/rseward/zigvectorgames) (`vgame`) platform.

You steer a yellow **Claw** lane-to-lane around the rim of a *web*: a tube seen
in true perspective, drawn as a wireframe of concentric rings joined by radial
lanes. Enemies emerge from the far end and creep toward you. Clear the wave,
then dive down the tube — the *warp* — into the next level's web. The
**Superzapper** is your once-per-level panic button.

Design notes: [`tempest-design.md`](tempest-design.md).

## Controls

### Keyboard

| Key | Action |
| --- | --- |
| `←` `→` | Step Claw one lane (auto-repeat while held) |
| `Space` | Fire (hold to autofire) |
| `Z` | Superzapper |
| `P` or `H` | Pause / help |
| `Enter` | Start / confirm |
| `F` | Fullscreen |
| `Esc` | Quit |

### Mouse

| Input | Action |
| --- | --- |
| Horizontal move (spinner) | Rotate Claw |
| Left button | Fire |
| Right button | Superzapper |

### Gamepad

| Input | Action |
| --- | --- |
| Left stick / D-pad | Rotate Claw |
| A | Fire |
| B | Superzapper |
| Back | Pause / help |
| Start | Start / confirm |

## Build

Requires **Zig 0.15.2**. The `vgame` dependency is pinned by URL + hash in
`build.zig.zon`, so a fresh clone fetches it automatically — no sibling checkout
required.

On Linux the default display backend is X11 (raylib/GLFW), so install the system
X11 and OpenGL development headers. Fedora:

```sh
sudo dnf install libX11-devel libXext-devel libXcursor-devel libXfixes-devel \
  libXi-devel libXinerama-devel libXrandr-devel libXrender-devel \
  libXtst-devel mesa-libGL-devel
```

> Prefer these system `-devel` packages over copies from a user-space package
> manager (e.g. Linuxbrew) earlier on your `PATH`; brew's X11 libs can shadow the
> system ones and fail the link with `R_X86_64_JUMP_SLOT` relocation errors.

```sh
zig build        # build
zig build run    # build & run
zig build test   # unit tests
```

### Makefile targets

| Target | Purpose |
| --- | --- |
| `make build` | Debug build (default) |
| `make run` | Build & run |
| `make build-release` | Optimized (`--release=fast`) build |
| `make build-bazzite` | Build pinned to glibc 2.42 (Bazzite) |
| `make build-pi` | Cross-compile for Raspberry Pi — *deferred; needs a pi cross-sysroot* |
| `make flatpak` / `make flatpak-publish` | *Not implemented yet* |
| `make clean` | Remove `zig-out/` and `.zig-cache/` |

## Agentic playtest harness

`tools/harness.sh` drives the game headlessly under Xvfb for scripted playtests
and screenshots:

```sh
tools/harness.sh start [level]    # launch frozen at level (default 1)
tools/harness.sh key <name> [ms]  # inject a keypress
tools/harness.sh step [N]         # advance N simulation frames
tools/harness.sh slow <factor>    # realtime at factor× speed
tools/harness.sh realtime         # live loop, normal speed
tools/harness.sh stepmode         # back to frozen stepping
tools/harness.sh snap <file.png>  # capture the next rendered frame
tools/harness.sh log              # harness + game log tails
tools/harness.sh stop             # quit game and Xvfb
```

`ZIGTEMPEST_SEED` selects a deterministic run. Harness byproducts (`hiscores.txt`,
`*.png`) are gitignored.

## Layout

```
src/main.zig       state machine, rendering, input
src/proj.zig       3D → 2D projection
src/webs.zig       per-level web geometry & colors
src/hiscores.zig   high-score table (hiscores.txt)
src/harness.zig    harness command protocol
src/inject_key.zig XTEST key injection
tools/harness.sh   harness driver
tools/gen_wav.py   regenerates resources/*.wav
resources/         generated sound effects
```

## License

MIT — see [LICENSE](LICENSE). © 2026 Robert Seward.