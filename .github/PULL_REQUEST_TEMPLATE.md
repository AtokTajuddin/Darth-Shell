## Summary

<!-- What changed and why. Link the issue or decision record (e.g. Closes #12, see ADR-0009). -->

## Type of change

- [ ] feat
- [ ] fix
- [ ] refactor / perf
- [ ] test / build / ci
- [ ] docs

## Verification

- [ ] `zig build test` passes
- [ ] `zig build` succeeds
- [ ] Live checks ran only via `tests/virtual_session.sh` (never on the primary session)
- [ ] `tests/clean_exit.sh` / `tests/idle_check.sh` results recorded (if the loop or surfaces changed)

## Constraints checklist

- [ ] No new heap allocations on the render path
- [ ] No blocking calls on the main loop
- [ ] Premultiplied ARGB8888 and existing visual tokens preserved
- [ ] Compositor-specific code only under `src/adapters/`
- [ ] Docs updated (PRD/TRD/ADR/CHANGELOG) when behaviour or architecture changed

## Notes for reviewers

<!-- Anything risky, open questions, or follow-ups. -->
