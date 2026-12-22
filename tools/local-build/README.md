# Local build files (copies)

Copies of files that live outside this repository, under `Reynard-cellular/`. The working copies are the ones there; the scripts find their paths from that layout.

- `reynard-bitwarden/` → `build-support/reynard-bitwarden/`: the Bitwarden bridge (GPL-3.0). Needs `bitwarden/sdk-internal` at `06eae67` in `build-support/sdk-internal`, then `build.sh`.
- `build-reynard.sh` → the project root: `sim` or `dev` build. `NOSTUB=1` with `Reynard-device.xcconfig` for a phone build.
- `package.sh`, `sim-install.sh` → `build-support/scripts/`
- `*.xcconfig` → `build-support/`
