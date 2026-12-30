---
paths:
  - "firmware/**"
  - "packages/pedal_repository/**"
---

# Firmware and the pedal link

- Run `bash firmware/test/run_tests.sh` after any change under `firmware/` or
  `packages/pedal_repository/`. `firmware/ring_board/seal.py` is not part of it.
- A README example that shows a HELLO uses the sketch's `FW_MAJOR` and
  `FW_MINOR`.
- The version bump check ignores Markdown, and only diffs `firmware/`. A change
  to the Arduino core or the LED library pin in
  `.github/workflows/appliance-release.yml` rebuilds both images, so that PR
  raises both boards' versions by hand.
- A change to a board's pin map or to the link needs a PR in segno-hardware
  too, linked to this one.
