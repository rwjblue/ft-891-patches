# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Initial repository scaffold, offline CI (`mise run check`), public-file guard, and patch-idea issue template.
- Self-contained `patch.toml` → `891flash` JSON compiler (`mise run build-patch`), upstream flash-cave/RAM/FRAM collision checker (`tools/check_allocations.py`), host C unit test runner (`mise run test-c`), and H8SX CPU simulator harness (`mise -E h8 -E sim run test-sim`) ([#7](https://github.com/rwjblue/ft-891-patches/pull/7)).
