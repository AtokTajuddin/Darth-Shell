# Contributing to Darth Shell

Thanks for taking the time to contribute. This project is a memory- and latency-sensitive Wayland shell written in Zig; the rules below keep it that way.

## Development setup

- **Zig 0.17.1** pinned (no toolchain upgrades without an ADR).
- Build libraries: `wayland` (libwayland-client + `wayland-scanner`) and `pixman-1`.
- Target session for manual runs: `mango 0.19.23` (Wayland, `zwlr_layer_shell_v1`).

```sh
zig build
zig build test
```

## Testing rules

- **Never run live tests on the primary desktop session.** Use the isolated headless harness:

```sh
./tests/virtual_session.sh ./zig-out/bin/darth --probe
./tests/idle_check.sh ./zig-out/bin/darth
./tests/clean_exit.sh ./zig-out/bin/darth
```

- `tests/virtual_session.sh` starts a private `mango` with `WLR_BACKENDS=headless`, its own `XDG_RUNTIME_DIR`, and an isolated `MANGO_INSTANCE_SIGNATURE`. It cleans up its compositor, child processes, and runtime directory on exit.
- Every behaviour change needs a unit test (`zig build test`) and, where it touches the compositor path, a check through the harness above.
- Review changes against the acceptance criteria in `docs/PRD.md`, the performance and architecture constraints in `docs/TRD.md`, and the accepted decisions in `docs/adr/`.

## Engineering constraints

- One process, one thread. Event loop is `epoll`-based; **no semaphores or mutexes** on the data path.
- No blocking calls on the main loop. D-Bus calls are asynchronous; adapter children are drained to `EAGAIN`.
- No heap allocation on the render path. Buffers and caches are bounded (LRU + hot-pin lists) so RSS stays flat.
- Rendering is `wl_shm` + pixman only: **no EGL/GLES, Qt/QML, GTK, or GLib**.
- Premultiplied `ARGB8888` throughout. Visual tokens (glass, hairline, radius, margins) are defined in `docs/PRD.md` and `src/shell/bar.zig`.
- Compositor-specific code lives only under `src/adapters/`; the core uses standard Wayland protocols.

## Commit conventions

Commits follow [Conventional Commits](https://www.conventionalcommits.org/):

```
<type>(optional-scope)[!]: <description>
```

- Allowed types: `feat`, `fix`, `docs`, `style`, `refactor`, `perf`, `test`, `build`, `ci`, `chore`, `revert`.
- Scope is optional and lowercase: `feat(bar): render glass islands on layer-shell surface`.
- Header must be at most **72 characters**; use the body to explain *what* and *why*, not *how*.
- Use `!` or a `BREAKING CHANGE:` footer for incompatible changes.

**No AI attribution.** Do not add `Co-Authored-By:` or any AI/tool co-author trailer. Commits are authored by the contributor only. A local `commit-msg` hook enforces both the header format and the trailer ban:

```sh
git config core.hooksPath .githooks
```

This is already configured in the repository's local git config; new clones should run the command once.

## Pull requests

1. Keep changes focused and reviewable; update docs (`PRD`/`TRD`/`ADR`) when behaviour or architecture changes.
2. Ensure `zig build test` passes and add or update tests.
3. Fill in `.github/PULL_REQUEST_TEMPLATE.md` and link the relevant issue or decision record.
4. By contributing you agree that your contributions are licensed under the MIT License and that you follow the Code of Conduct.

## Reporting bugs and requesting features

Use the GitHub issue templates in `.github/ISSUE_TEMPLATE/`. For security issues see [SECURITY.md](SECURITY.md).
