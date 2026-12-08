# Contributing to inkan

Contributions are welcome — bug fixes, security hardening, accessibility improvements, and tests.

## Before you submit

1. **Contributor License Agreement:** By opening a pull request, you agree to the terms in [CLA.md](CLA.md), which allows Navist to distribute contributions under both the [PolyForm Noncommercial License 1.0.0](LICENSE) and commercial licences.
2. **Run the test suite:**
   ```sh
   make test          # unit tests, e2e tests, and release-binary verification
   make fuzz FUZZ=15  # quick seeded fuzzing pass
   ```
3. **UI changes:** Run `make render` and inspect `build/render/` (both light and dark modes, plus Increase Contrast variants) to verify layout and legibility.

## Code of Conduct

All participants are expected to follow [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md). Report conduct issues to **foss+conduct@navist.com.au**.
