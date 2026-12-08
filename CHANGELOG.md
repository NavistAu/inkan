# Changelog

All notable changes to `inkan` will be documented in this file.

## [0.1.0] - Unreleased

### Added
- Secure Enclave sealing and Touch ID unsealing (`inkan key`, `inkan seal`, `inkan open`) with zero third-party dependencies.
- Purpose-built agent approval window showing full process ancestry, agent identity & workspace, speaker-coloured reason banner, service/vault/item cards, batched write previews, and high-visibility `DENY` bar.
- Queue-first LaunchAgent (`inkan agent`) and menu bar status/settings app (`inkan menu`) supporting sandboxed callers via `agent.sock`.
- Three-tier scrutiny model (`Narrow`, `Broad`, `Full`) with 1.5 s Touch ID cooldown on elevated/rapid requests and interpreter/shell detection.
- Automated layout renderer (`make render`), 103 unit tests + e2e suite (`make test`), seeded fuzzer (`make fuzz`), and mutation tester (`make mutate`).
