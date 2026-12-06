# Changelog

All notable changes are recorded here using [Keep a Changelog 2.0.0](https://keepachangelog.com/en/2.0.0/).
Version numbers follow [Semantic Versioning 2.0.0](https://semver.org/spec/v2.0.0.html) as defined in the [versioning policy](VERSIONING.md).

## [Unreleased]

## [0.2.5] - 2026-12-06

### Added

- Show method declaration locations, scan counts, the coverage source, and reasons for exceptional coverage results in the terminal report.
- Export versioned JSON reports for exact revisions and compare them in Markdown. An optional regression gate fails on material CRAP increases, new high scores, or uncertainty.
- Add `--exclude PATTERN`, `--since REF`, `--min-crap NUMBER`, `--top N`, and `-o`/`--output PATH` CLI options.
- Warn on stderr when existing coverage is older than analyzed files, when no analyzed files match coverage paths, or when a positional filter matches no files.

### Changed

- Sort the terminal report by descending cyclomatic complexity when using `--no-coverage`, and omit CRAP limit counts from the summary while coverage is disabled.
- Make `--json-report` read-only so exporting JSON does not replace `.metrics/crap.edn`.
- Group `--help` options by section, span the terminal table divider across all columns, add a `--verbose` hint when all methods are below the limit, format singleton methods with `.` and locations in threshold diagnostics, and prioritize Markdown comparison findings by risk with violation and uncertainty counts.
- Optimize coverage lookups, multi-suite coverage merges, directory discovery, `--changed` Git selection, terminal path formatting, AST leaf traversal, parallel worker load balancing and pipe draining, and lazy CLI startup.
- Document SimpleCov setup, all CLI options, and revision comparison commands for RSpec and Minitest.

### Fixed

- Exclude internal audit markdown files from the packaged gem.
- Format terminating decimal `--limit` and `--min-increase` values as decimals rather than fractions in Markdown comparison headers.

## [0.2.4] - 2026-11-13

### Fixed

- Preserve parsing of the newest supported Ruby syntax with Prism 2.x, independently of the Ruby version running crap4ruby.

## [0.2.3] - 2026-11-06

### Added

- Add `--verbose` to show the complete method table. The `-v` option continues to print the version.

### Changed

- Limit normal terminal output to CRAP scores strictly above 30 and unknown scores. An explicit `--threshold` overrides the display limit and retains its enforcement behavior. Snapshots retain all analyzed methods.

## [0.2.2] - 2026-10-29

### Added

- Automatically analyze large selections with bounded worker processes. Add `--jobs N` to set the worker count or use `--jobs 1` for serial analysis, with serial fallback on unsupported or multithreaded hosts.

### Changed

- Reduce analyzer, coverage-loading, discovery, scoring, and table-formatting overhead while preserving analysis results and report output. See [PERFORMANCE.md](PERFORMANCE.md) for real-project measurements.

## [0.2.1] - 2026-10-29

### Added

- Add `--no-save` to print results and check thresholds without creating or replacing `.metrics/crap.edn`.

## [0.2.0] - 2026-10-28

### Changed

- Use RuboCop 1.92.1 complexity rules, including iteration blocks, safe-navigation discounts, rescue groups, and nested bodies, while excluding a method's own parameter defaults.
- Discover bare `define_method` calls with literal symbol or string names and blocks.
- Reject literal `define_method` names that cannot be represented in UTF-8, preserving the previous snapshot.
- Report N/A for coverage and CRAP when a body shares its declaration line. Unknown scores pass a requested threshold only when their maximum possible score fits it; otherwise the check returns exit 1. These scoring and exit-code changes require a minor release. Regenerate coverage and snapshots and review thresholds when upgrading.

### Fixed

- Include executable interpolation lines when a method ends with a heredoc.
- Discover explicit method definitions inside parameter defaults and superclass expressions.
- Compare exact CRAP scores with decimal thresholds without floating-point rounding errors.
- Avoid attributing trailing code on a method's closing line to the method, and escape control characters in displayed method names.

## [0.1.1] - 2026-10-28

### Changed

- Document single-file analysis, contribution and private reporting policies, and the public compatibility policy.
- Add a YARD maintainer reference and link to gem documentation from RubyGems metadata.

## [0.1.0] - 2026-10-28

### Added

- Static Ruby method complexity analysis with Prism.
- SimpleCov line coverage, merged test suites, and CRAP scores.
- Source filters, Git change selection, explicit coverage commands, and optional score thresholds.
- Terminal reports and atomic snapshots compatible with crapper's EDN format.
- Permanent SimpleCov collection and a default Rake check enforcing a maximum method CRAP score of 10.

### Changed

- Split CLI execution, AST discovery, and coverage loading into smaller methods without changing their behavior or scoring rules.

[Unreleased]: https://github.com/svyatov/crap4ruby/compare/v0.2.5...HEAD
[0.2.5]: https://github.com/svyatov/crap4ruby/compare/v0.2.4...v0.2.5
[0.2.4]: https://github.com/svyatov/crap4ruby/compare/v0.2.3...v0.2.4
[0.2.3]: https://github.com/svyatov/crap4ruby/compare/v0.2.2...v0.2.3
[0.2.2]: https://github.com/svyatov/crap4ruby/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/svyatov/crap4ruby/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/svyatov/crap4ruby/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/svyatov/crap4ruby/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/svyatov/crap4ruby/releases/tag/v0.1.0
