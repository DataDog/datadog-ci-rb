## [Unreleased]

## [1.46.0] - 2026-12-15

### Added

* Allow installing the gem on stable Ruby 4.1 ([#744][])
* Add Ruby 4.1 preview1 ([#741][])

## [1.45.0] - 2026-12-07

### Added

* add DD_CIVISIBILITY_CODE_COVERAGE_ENABLED to turn off TIA code coverage ([#736][])
* add Cuprite 1.0 support ([#730][])

### Changed

* Optimize Git::Diff.parse_diff_output ([#722][])
* Optimize Codeowners::Rule and Codeowners::Matcher ([#717][])
* Optimize Utils::TestName.normalize ([#716][])

### Fixed

* fix: RSpec reporter compatibility with older RSpec versions ([#734][])
* fix: stop Auto Test Retries after a skipped execution ([#733][])
* fix: run each RSpec retry on a fresh example group instance ([#732][])
* fix: support Cuprite and Ferrum 0.22 ([#728][])
* fix: support Ferrum 0.21 in Cuprite instrumentation ([#714][])

## [1.44.1] - 2026-11-24

### Changed

* Enforce allowed prefixes for new environment variables ([#708][])
* Use DD_TEST_OPTIMIZATION_ for opened files coverage ([#709][])

## [1.44.0] - 2026-11-23

### Added

* Track non-code file dependencies for TIA ([#685][])

### Fixed

* Use tested checkout identity for Git metadata and uploads ([#683][])
* Fix Cuprite cookie APIs and preserve the current host ([#704][])
* Fix Minitest spec discovery for shared test methods ([#687][])

## [1.43.0] - 2026-11-09

### Added

* Add Ruby test automation exclusions ([#669][])
* Unix domain socket support for Datadog Agent transport ([#678][])
* knapsack_pro 11 support ([#671][])
* Cucumber 12 support ([#661][])

### Changed

* Protect SDK-owned tags and deduplicate CI ENV and git metadata on transport level ([#651][])

### Fixed

* Fix test retries: retry budgets, suppression reporting, and Cucumber failures ([#673][])
* Don't fail the test run when a request to the agent fails unexpectedly ([#679][])

## [1.42.0] - 2026-10-12

### Added

* Report Test Impact Analysis skip counts on test suites ([#653][])

### Fixed

* Fix Minitest tests discovery with Rails 8.1 deferred test loading for Test Parallelization feature ([#655][])
* Prevent reconfiguration from replacing live CI components ([#644][])

## [1.41.0] - 2026-10-05

### Fixed

* Stop retries when no test session is active ([#645][])
* Fix Minitest sessions with no executed tests ([#636][])

## [1.40.0] - 2026-09-28

### Changed

* Knapsack Pro: mark successful empty sessions as skipped ([#634][])
* RSpec: mark successful zero-example sessions as skipped ([#633][])

## [1.39.0] - 2026-09-21

### Added

* Dynamic retries for failed tests ([#615][])

### Changed

* Make setup and teardown tracing opt-in ([#617][])

### Fixed

* Finalize interrupted Knapsack test runs ([#619][])

### Removed

* Remove skippable percentage CLI commands ([#612][])
* Remove legacy Datadog Agent support (older than 7.40.0) ([#610][])

## [1.38.1] - 2026-09-07

### Fixed
* Fix: SimpleCov 1.2 compatibility for code coverage report uploads ([#606][])

## [1.38.0] - 2026-08-28

### Added
* Trace RSpec and Minitest lifecycle steps ([#595][])

### Changed
* Optimize TIA performance ([#589][])

### Fixed
* Isolate state between parallel_tests sessions ([#593][])
* Test Optimization telemetry shutdown order ([#586][])

### Removed
* Disable LiveDebugger's SymDB upload in CI mode ([#594][])

## [1.37.0] - 2026-08-19

## [1.36.1] - 2026-08-11

### Fixed

* Fix SimpleCov compatibility ([#570][])
* fix: Avoid killing commands after output closes ([#566][])

## [1.36.0] - 2026-08-03

### Added

* Support custom impacted files in Test Impact Analysis ([#554][])
* Add ci.pipeline.display_name tag for Buildkite ([#555][])
* Add code coverage report flags ([#542][])

## [1.35.0] - 2026-07-23

## [1.34.0] - 2026-06-25

### Added

* Add configurable TIA skipping mode ([#530][])

## [1.33.0] - 2026-06-19

### Added

* Allow overriding runtime tags ([#527][])

## [1.32.0] - 2026-06-08

### Changed

* Truncate CI Visibility meta tag values ([#515][])

### Fixed

* Fix Minitest TIA skipped hooks ([#516][])
* Fix: use Gem::Version for Ruby allocation tracing check ([#522][])
* Fix symbol collision with a debug gem ([#521][])

## [1.31.0] - 2026-05-20

### Added

* Add Test Optimization cache readers for Bazel support and DDTest (test parallelization) ([#511][])
* Add Jenkins custom parent id env var ([#509][])

## [1.30.0] - 2026-05-12

### Changed
* Propagate ITR test skipping enabled tag to all event levels for test parallelization ([#506][])

## [1.29.0] - 2026-05-04

### Added

* Add _dd.ci.library_configuration_error.* tags on backend errors ([#501][])
* Add cucumber 11 ([#499][])

### Changed

* Make attempt_to_fix take precedence over quarantine and disabled ([#498][])
* Log error when Datadog API rejects request due to API key ([#500][])
* Enable static dependency tracking by default ([#493][])

### Fixed

* Handle nil DDTest skippable tests data ([#491][])

### Removed

* Remove JRuby from the CI matrix ([#494][])

## [1.28.0] - 2026-02-16

### Added

* Early exit test retries when further retries no longer provide value ([#473][])

### Fixed

* Fix source location tags for specs created by rswag-specs ([#468][])

## [1.27.0] - 2026-01-22


### Added

* Add context-level code coverage tracking for RSpec to improve Test Impact Analysis correctness ([#460][])
* Add automatic uploading of code coverage reports to Datadog Code Coverage product ([#456][])

### Changed

* Use pagination for known tests API ([#455][]) ([#458][])
* GitHub Actions: extract numeric job ID for accurate job URLs ([#457][])

### Fixed

* RSpec: take into account Test Management disabled tests when deciding to skip context hooks ([#463][])
* Fix for attempt-to-fix flow: don't mask failures for flaky tests being fixed ([#464][])
* Pass -c safe.directory to all git commands to fix dubious ownership errors ([#454][])
* fix: rename DD_TRACE_CI_ENABLED to DD_CIVISIBILITY_ENABLED with backwards compatibility ([#453][])

## [1.26.0] - 2026-01-09

========== Changelog ==========
### Changed

* Track constants usage in each Ruby file as a static dependency to enrich Test Impact Analysis data ([#442][])

## [1.25.0] - 2025-12-19

### Added
* Minitest 6.0 support ([#446][])
* Support Ruby 4.0 ([#444][])

## [1.24.0] - 2025-12-15

### Added
* Create final status tag on test events ([#433][])

### Changed
* Add `branch` parameter to `/test-management/tests` request ([#436][])

### Fixed
* Fix an inheritance blind spot for Test Impact Analysis ([#440][])

## [1.23.3] - 2025-11-19

### Fixed

* Fix nil error for test discovery component by introducing NullObject pattern for all components of Datadog Test Optimization ([#430][])

## [1.23.2] - 2025-11-18

### Added
* Test discovery mode for minitest ([#418][])

### Changed
* DDTest integration, tests discovery: change format of tests.json file ([#416][])

### Fixed
* Fix: rename wrong test.retry_reason value for Auto Test Retries feature ([#425][])

## [1.23.1] - 2025-10-14

========== Changelog ==========
### Fixed
* Drop source end line when it is before start line ([#414][])

## [1.23.0] - 2025-10-08


### Changed
* In test discovery mode output suiteSourceFile for each test ([#400][])
* DDTest integration changes ([#407][])
* Support context propagation from Datadog test runner ([#399][])

### Fixed
* Fix issue when parallel_tests doesn't track test sessions when using manual instrumentation ([#410][])

## [1.22.1] - 2025-08-25

### Fixed

* Fix configuration race condition that caused undefined library behaviour (marking old tests as new as an example) ([#402][])

## [1.22.0] - 2025-08-12

### Added
* Add pr_number extraction to GitHub Actions provider ([#390][])
* Add ci.job.id tag to events ([#387][])
* Test discovery mode - internal, intended for usage with Datadog test runner ([#378][])

### Changed
* fetch exact head commit instead of unshallowing parent for impacted tests detection ([#393][])

### Fixed
* Fix: make test_suite_name parameter optional for Datadog::CI.active_test_suite method ([#396][])
* Fix handling of base branch commit SHA for Github Actions and Gitlab ([#394][])
* fix Minitest's test suite name when encountering relative source file paths ([#391][])

## [1.21.1] - 2025-07-22

### Fixed

* fix: RSpec's DocumentationFormatter might not be present at instrumentation time ([#384][])
* fix: do not crash when `Minitest.run` is called in a fork ([#383][])

## [1.21.0] - 2025-07-14

### Added

* Support automated flaky test fixing flow for Github Action jobs with pull_request trigger ([#370][])

## [1.20.2] - 2025-07-04

### Fixed

* Fix autoinstrumenting rspec ([#366][])

## [1.20.1] - 2025-07-04

### Fixed

* Fix autoinstrumenting rspec ([#366][])

## [1.20.0] - 2025-07-03

### Added

* Add Datadog output to RSpec documentation formatter ([#355][])
* Add Drone CI support and update CI envs handling ([#349][])

### Fixed

* FIX: send git.tag when requesting library settings if git.branch is not available ([#359][])

## [1.19.0] - 2025-06-16

### Changed

* Impacted tests detection works with line level granularity ([#335][])

### Fixed

* Fix stdin close in Command.popen_with_stdin ([#339][])

## [1.18.0] - 2025-06-06

### Added

* Report end lines for tests ([#327][])

### Changed

* Impacted tests detection: improve a script to determine the base branch sha ([#329][])

## [1.17.0] - 2025-05-19

### Added

* Impacted tests detection ([#318][])

### Changed

* flaky test management: add sha parameter to the tests_properties request ([#321][])
* Send `attempt_to_fix_passed:false` when attempt_to_fix_validation did not succeed ([#320][])

### Fixed

* fix CODEOWNERS parsing issue where "**" wasn't matching zero folders ([#323][])
* fix webmock compatibility of internal telemetry ([#309][])

## [1.16.0] - 2025-04-15


### Added

* agentless logs submission for tests ([#306][])
* lograge support for agentless logs feature ([#308][])
* semantic_logger instrumentation for agentless logs feature ([#311][])
* retry reason "external" ([#312][])

## [1.15.0] - 2025-03-25


### Added

* parallel tests gem support ([#299][])
* implemented attempt to fix flow V2 ([#298][])

### Fixed

* Fix: prevent test impact analysis from skipping flaky tests that are attempted to be fixed ([#301][])
* Fix git commit message extraction to extract multiline commit messages correctly ([#300][])

## [1.14.0] - 2025-03-11

### Added

* Test impact analysis: add rails parallel testing support ([#294][])
* Add parallel testing support to minitest framework ([#295][])

### Changed

* Test knapsack_pro v8 ([#292][])

## [1.13.0] - 2025-02-25

### Added

* Flaky test management support ([#289][])
* Always request the list of known tests and mark new tests ([#286][])

## [1.12.0] - 2025-01-23

### Added

* Add Datadog RUM integration support for browser tests with cuprite driver ([#283][])

## [1.11.0] - 2025-01-02

### Changed

* bump maximum Ruby version to 3.4 ([#275][])
* Use logical test session name as part of test session span's resource instead of test command ([#271][])

### Fixed

* set the max payload size for events to 4.5MB ([#272][])
* Fix inline comments handling when parsing CODEOWNERS files ([#267][])

## [1.10.0] - 2024-12-05

### Added

* Skip before(:all) context hooks when all examples are skipped ([#262][])

## [1.9.0] - 2024-11-26

### Added

* Auto instrumentation ([#259][])

## [1.8.1] - 2024-10-18


### Fixed
* Make --spec-path option available to skipped-tests-estimate cli command ([#250][])

## [1.8.0] - 2024-10-17

### Added
* Add command line tool to compute a percentage of skippable tests for RSpec ([#194][])

### Changed
* Bump gem datadog dependency to 2.4 and update test dependencies ([#248][])
* Optimise LocalRepository.relative_to_root helper to make test impact analysis faster ([#244][])
* Retry HTTP requests on 429 and 5xx responses ([#243][])
* Use correct monotonic clock time if Timecop.mock_process_clock is set ([#242][])

## [1.7.0] - 2024-09-25

### Added
* Report total lines coverage percentage to Datadog ([#240][])
* add source location info to test suites ([#239][])
* Add pull_request extra tags for GitHub Actions ([#238][])

## [1.6.0] - 2024-09-20


### Added
* support logical names for test sessions ([#235][])
* Send internal vCPU count metric ([#236][])

## [1.5.0] - 2024-09-18

### Added
* Retry new tests - parse remote configuration and fetch unique known tests ([#227][])
* early flake detection support for rspec and minitest ([#229][])
* Early flake detection support for Cucumber ([#231][])

### Fixed
* Minor telemetry fixes ([#226][])

## [1.4.1] - 2024-08-28

### Fixed

* fix datadog_cov crash when doing allocation profiling ([#224][])

## [1.4.0] - 2024-08-26

### Added

* Auto test retries for cucumber ([#212][])
* Auto test retries for RSpec ([#213][])
* Auto test retries for minitest ([#214][])
* implement auto test retries RFC ([#219][])

### Changed

* Skip Before/After hooks in cucumber when scenario is skipped by intelligent test runner ([#211][])
* gem datadog 2.3 is now minimal required version ([#220][])
* Enable agentless telemetry when library is running in agentless mode ([#221][])
* Add Ruby 3.4 to the testing matrix ([#217][])
* add different fallbacks for unshallowing remotes ([#218][])
* make itr_enabled config parameter true by default ([#216][])
* RSpec - don't report test errors if rspec process is quitting ([#215][])

## [1.3.0] - 2024-07-30

### Added

* Add test_session metric ([#207][])
* API metrics ([#206][])
* git commands telemetry ([#205][])
* implement ITR metrics for internal telemetry ([#204][])
* Implement code coverage metrics for internal telemetry ([#203][])
* Implement manual_api_events metric ([#202][])
* HTTP transport metrics and minor telemetry tweaks ([#201][])
* Send event_created and event_finished metrics for internal telemetry ([#200][])

## [1.2.0] - 2024-07-16

### Changed
* Expand test impact analysis with allocation tracing ([#197][])

## [1.1.0] - 2024-07-01

### Added
* Ignore Webmock automatically when making HTTP calls ([#193][])

## [1.0.1] - 2024-06-11

### Fixed
* multi threaded code coverage support for datadog_cov ([#189][])
* code coverage extension fixes and improvements ([#171][])

## [1.0.0] - 2024-06-06


### Changed
* automatically trace with correct time even when time is stubbed by timecop ([#185][])
* depend on gem datadog ~> 2.0 ([#190][])

## [1.0.0.beta6] - 2024-05-29

### Added

* Browser tests support via selenium integration ([#183][])

## [1.0.0.beta5] - 2024-05-23

### Changed

* accept gzipped responses from API ([#170][])

### Fixed

* Fix Knapsack Pro integration ([#180][])

## [1.0.0.beta4] - 2024-05-14

### Added

* Knapsack Pro 7/RSpec 3 support ([#172][])
* add settings option to ignore code coverage for bundled gems location ([#174][])
* log an error message if tracing is disabled but test visibility is enabled ([#175][])

### Removed

* remove deprecated use alias ([#173][])

## [1.0.0.beta3] - 2024-04-30

### Added

- "why this test was skipped" feature ([#165])
- custom configurations tags support for ITR ([#166])
- unskippable tests for ITR ([#167])

### Changed

- additional debug logging, do not skip tests when running in forked processes ([#168])

## [1.0.0.beta2] - 2024-04-23

### Added

- Code coverage events writer ([#150])
- Git tree upload - git command line integration ([#151])
- Add Git::SearchCommits api client ([#152])
- Upload packfiles API client ([#153])
- Git tree uploader ([#154])
- Git repository unshallowing logic ([#155])
- Git upload async worker ([#156])
- Reduce ITR-induced code coverage overhead for default branch ([#157])
- Skippable tests api client ([#158])
- Request skippable tests when configuring ITR ([#159])
- Test skipping implementation ([#160])

## [1.0.0.beta1] - 2024-03-25

### Added

- datadog-cov native extension for per test code coverage ([#137])
- citestcov transport to serialize and send code coverage events ([#148])

### Removed

- Ruby 2.1-2.6 support is dropped

## [0.8.3] - 2024-03-20

### Fixed

- fix: cucumber-ruby 9.2 includes breaking change for Cucumber::Core::Test::Result ([#145][])

### Changed

- remove temporary hack and use Core::Remote::Negotiation's new constructor param ([#142][])
- use filter_basic_auth method from Datadog::Core ([#141][])

## [0.8.2] - 2024-03-19

### Fixed

- assign the single running test suite for a test if none found by test suite name ([#139][])

## [0.8.1] - 2024-03-12

### Fixed

- fix minitest instrumentation with mixins ([#134][])

## [0.8.0] - 2024-03-08

### Added

- gzip agent payloads support via evp_proxy/v4 ([#123][])

### Changed

- Add note to README on using VCR ([#122][])

### Fixed

- use framework name as test module name to make test fingerprints stable ([#131][])

## [0.7.0] - 2024-01-26

### Added

- Source code integration ([#95][])
- CODEOWNERS support ([#98][])
- Cucumber scenarios with examples are treated as parametrized tests ([#100][])
- Deduplicate dynamically generated RSpec examples using test.parameters ([#101][])
- Repository name is used as default test service name ([#104][])
- Cucumber v9 support ([#99][])
- ci-queue runner support for minitest ([#110][])
- ci-queue support for rspec ([#112][])

### Fixed

- do not publish sig folder when publishing this gem to prevent steep errors in client applications ([#114][])
- minitest: fix rails parallel test runner ([#115][])
- Test suites and tests skipped by frameworks are correctly reported as skipped to Datadog ([#113][])

### Changed

- Enable test suite level visibility by default (with killswitch) ([#109][])
- Test suite names are more human-readable now ([#105][])
- Remove span_type method in tracer-related models ([#107][])
- Manual tracing API: convert type parameter to keyword in Datadog::CI.trace, remove internal-only methods from public API ([#108][])

## [0.6.0] - 2024-01-03

### Added

- Test suite level visibility instrumentation for RSpec ([#86][])
- Test suite level visibility instrumentation for Cucumber ([#90][])
- Test suite level visibility instrumentation for Minitest framework ([#92][])

### Fixed

- Do not instantiate TestVisibility::Recorder unless CI visibility is enabled ([#89][])

## [0.5.1] - 2023-12-11

### Fixed

- do not collect environment tags when CI is not enabled ([#87][])

### Changed

- Move private classes and modules deeper in module hierarchy ([#85][])
- update appraisal dependencies ([#84][])

## [0.5.0] - 2023-12-06

### Test suite level visibility

This release includes experimental manual API for [test suite level visibility](https://docs.datadoghq.com/continuous_integration/explorer/?tab=testruns#sessions) in Ruby.

Currently test suite level visibility is not used by our instrumentation: it will be released in v0.6.

### Added

- Test suite level visibility: add test session public API ([#72][])
- Test suite level visibility: test module support ([#76][])
- Test suite level visibility: test suites support ([#77][])
- add YARD documentation ([#82][])
- support validation errors for CI spans ([#78][])

### Changed

- Validate DD_SITE variable ([#79][])
- Document how to use WebMock with datadog-ci ([#80][])

### Fixed

- Datadog::CI.trace_test always starts a new trace ([#74][])
- Skip tracing when CI mode disabled and manual API is used ([#75][])

### Removed

- Deprecate operation name setting, change service_name to service in public API ([#81][])

## [0.4.1] - 2023-11-22

### Fixed

- disable 128-bit trace id generation in CI mode ([#70][])

## [0.4.0] - 2023-11-21

### Added

- Public API for manual test instrumentation ([#64][]) ([#61][])

### Changed

- fix tracing instrumentation example in readme ([#60][])

### Fixed

- Remove user credentials from ssh URLs and from GITHUB_REPO_URL environment variable ([#66][])

### Removed

- Remove _dd.measured tag from spans ([#65][])

## [0.3.0] - 2023-10-25

### Added

- Add AWS CodePipeline support for automatic CI tags extraction ([#54][])
- Support test visibility protocol via Datadog Agent with EVP proxy ([#51][])

### Changed

- Migrate to Net::HTTP adapter from Core module of ddtrace gem ([#49][])

## [0.2.0] - 2023-10-05

### Added

- [CIAPP-2959] Agentless mode ([#33][])

### Fixed

- [CIAPP-4278] Fix an issue with emojis in commit message breaking LocalGit tags provider ([#40][])

## [0.1.1] - 2023-09-14

### Fixed

- Fix circular dependencies warnings ([#31][])

## 0.1.0 - 2023-09-12

### Added

- Add cucumber 8.0.0 support ([#7][])
- Docs: contribution documentation ([#14][], [#28][])
- Dev process: issue templates ([#20][])

### Changed

- Validate customer-supplied git tags ([#15][])

### Fixed

- Fix Datadog::CI::Environment to support the new CI specs ([#11][])

### Removed

- Ruby versions < 2.7 no longer supported ([#8][])

[Unreleased]: https://github.com/DataDog/datadog-ci-rb/compare/v1.46.0...main
[1.46.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.45.0...v1.46.0
[1.45.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.44.1...v1.45.0
[1.44.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.44.0...v1.44.1
[1.44.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.43.0...v1.44.0
[1.43.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.42.0...v1.43.0
[1.42.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.41.0...v1.42.0
[1.41.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.40.0...v1.41.0
[1.40.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.39.0...v1.40.0
[1.39.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.38.1...v1.39.0
[1.38.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.38.0...v1.38.1
[1.38.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.37.0...v1.38.0
[1.37.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.36.1...v1.37.0
[1.36.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.36.0...v1.36.1
[1.36.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.35.0...v1.36.0
[1.35.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.34.0...v1.35.0
[1.34.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.33.0...v1.34.0
[1.33.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.32.0...v1.33.0
[1.32.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.31.0...v1.32.0
[1.31.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.30.0...v1.31.0
[1.30.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.29.0...v1.30.0
[1.29.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.28.0...v1.29.0
[1.28.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.27.0...v1.28.0
[1.27.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.26.0...v1.27.0
[1.26.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.25.0...v1.26.0
[1.25.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.24.0...v1.25.0
[1.24.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.23.3...v1.24.0
[1.23.3]: https://github.com/DataDog/datadog-ci-rb/compare/v1.23.2...v1.23.3
[1.23.2]: https://github.com/DataDog/datadog-ci-rb/compare/v1.23.1...v1.23.2
[1.23.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.23.0...v1.23.1
[1.23.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.22.1...v1.23.0
[1.22.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.22.0...v1.22.1
[1.22.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.21.1...v1.22.0
[1.21.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.21.0...v1.21.1
[1.21.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.20.2...v1.21.0
[1.20.2]: https://github.com/DataDog/datadog-ci-rb/compare/v1.20.1...v1.20.2
[1.20.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.20.0...v1.20.1
[1.20.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.19.0...v1.20.0
[1.19.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.18.0...v1.19.0
[1.18.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.17.0...v1.18.0
[1.17.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.16.0...v1.17.0
[1.16.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.15.0...v1.16.0
[1.15.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.14.0...v1.15.0
[1.14.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.13.0...v1.14.0
[1.13.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.12.0...v1.13.0
[1.12.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.11.0...v1.12.0
[1.11.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.10.0...v1.11.0
[1.10.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.9.0...v1.10.0
[1.9.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.8.1...v1.9.0
[1.8.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.8.0...v1.8.1
[1.8.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.7.0...v1.8.0
[1.7.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.6.0...v1.7.0
[1.6.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.5.0...v1.6.0
[1.5.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.4.1...v1.5.0
[1.4.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.4.0...v1.4.1
[1.4.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.0.1...v1.1.0
[1.0.1]: https://github.com/DataDog/datadog-ci-rb/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/DataDog/datadog-ci-rb/compare/v1.0.0.beta6...v1.0.0
[1.0.0.beta6]: https://github.com/DataDog/datadog-ci-rb/compare/v1.0.0.beta5...v1.0.0.beta6
[1.0.0.beta5]: https://github.com/DataDog/datadog-ci-rb/compare/v1.0.0.beta4...v1.0.0.beta5
[1.0.0.beta4]: https://github.com/DataDog/datadog-ci-rb/compare/v1.0.0.beta3...v1.0.0.beta4
[1.0.0.beta3]: https://github.com/DataDog/datadog-ci-rb/compare/v1.0.0.beta2...v1.0.0.beta3
[1.0.0.beta2]: https://github.com/DataDog/datadog-ci-rb/compare/v1.0.0.beta1...v1.0.0.beta2
[1.0.0.beta1]: https://github.com/DataDog/datadog-ci-rb/compare/v0.8.3...v1.0.0.beta1
[0.8.3]: https://github.com/DataDog/datadog-ci-rb/compare/v0.8.2...v0.8.3
[0.8.2]: https://github.com/DataDog/datadog-ci-rb/compare/v0.8.1...v0.8.2
[0.8.1]: https://github.com/DataDog/datadog-ci-rb/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/DataDog/datadog-ci-rb/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/DataDog/datadog-ci-rb/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/DataDog/datadog-ci-rb/compare/v0.5.1...v0.6.0
[0.5.1]: https://github.com/DataDog/datadog-ci-rb/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/DataDog/datadog-ci-rb/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/DataDog/datadog-ci-rb/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/DataDog/datadog-ci-rb/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/DataDog/datadog-ci-rb/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/DataDog/datadog-ci-rb/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/DataDog/datadog-ci-rb/compare/v0.1.0...v0.1.1

<!--- The following link definition list is generated by PimpMyChangelog --->
[#7]: https://github.com/DataDog/datadog-ci-rb/issues/7
[#8]: https://github.com/DataDog/datadog-ci-rb/issues/8
[#11]: https://github.com/DataDog/datadog-ci-rb/issues/11
[#14]: https://github.com/DataDog/datadog-ci-rb/issues/14
[#15]: https://github.com/DataDog/datadog-ci-rb/issues/15
[#20]: https://github.com/DataDog/datadog-ci-rb/issues/20
[#28]: https://github.com/DataDog/datadog-ci-rb/issues/28
[#31]: https://github.com/DataDog/datadog-ci-rb/issues/31
[#33]: https://github.com/DataDog/datadog-ci-rb/issues/33
[#40]: https://github.com/DataDog/datadog-ci-rb/issues/40
[#49]: https://github.com/DataDog/datadog-ci-rb/issues/49
[#51]: https://github.com/DataDog/datadog-ci-rb/issues/51
[#54]: https://github.com/DataDog/datadog-ci-rb/issues/54
[#60]: https://github.com/DataDog/datadog-ci-rb/issues/60
[#61]: https://github.com/DataDog/datadog-ci-rb/issues/61
[#64]: https://github.com/DataDog/datadog-ci-rb/issues/64
[#65]: https://github.com/DataDog/datadog-ci-rb/issues/65
[#66]: https://github.com/DataDog/datadog-ci-rb/issues/66
[#70]: https://github.com/DataDog/datadog-ci-rb/issues/70
[#72]: https://github.com/DataDog/datadog-ci-rb/issues/72
[#74]: https://github.com/DataDog/datadog-ci-rb/issues/74
[#75]: https://github.com/DataDog/datadog-ci-rb/issues/75
[#76]: https://github.com/DataDog/datadog-ci-rb/issues/76
[#77]: https://github.com/DataDog/datadog-ci-rb/issues/77
[#78]: https://github.com/DataDog/datadog-ci-rb/issues/78
[#79]: https://github.com/DataDog/datadog-ci-rb/issues/79
[#80]: https://github.com/DataDog/datadog-ci-rb/issues/80
[#81]: https://github.com/DataDog/datadog-ci-rb/issues/81
[#82]: https://github.com/DataDog/datadog-ci-rb/issues/82
[#84]: https://github.com/DataDog/datadog-ci-rb/issues/84
[#85]: https://github.com/DataDog/datadog-ci-rb/issues/85
[#86]: https://github.com/DataDog/datadog-ci-rb/issues/86
[#87]: https://github.com/DataDog/datadog-ci-rb/issues/87
[#89]: https://github.com/DataDog/datadog-ci-rb/issues/89
[#90]: https://github.com/DataDog/datadog-ci-rb/issues/90
[#92]: https://github.com/DataDog/datadog-ci-rb/issues/92
[#95]: https://github.com/DataDog/datadog-ci-rb/issues/95
[#98]: https://github.com/DataDog/datadog-ci-rb/issues/98
[#99]: https://github.com/DataDog/datadog-ci-rb/issues/99
[#100]: https://github.com/DataDog/datadog-ci-rb/issues/100
[#101]: https://github.com/DataDog/datadog-ci-rb/issues/101
[#104]: https://github.com/DataDog/datadog-ci-rb/issues/104
[#105]: https://github.com/DataDog/datadog-ci-rb/issues/105
[#107]: https://github.com/DataDog/datadog-ci-rb/issues/107
[#108]: https://github.com/DataDog/datadog-ci-rb/issues/108
[#109]: https://github.com/DataDog/datadog-ci-rb/issues/109
[#110]: https://github.com/DataDog/datadog-ci-rb/issues/110
[#112]: https://github.com/DataDog/datadog-ci-rb/issues/112
[#113]: https://github.com/DataDog/datadog-ci-rb/issues/113
[#114]: https://github.com/DataDog/datadog-ci-rb/issues/114
[#115]: https://github.com/DataDog/datadog-ci-rb/issues/115
[#122]: https://github.com/DataDog/datadog-ci-rb/issues/122
[#123]: https://github.com/DataDog/datadog-ci-rb/issues/123
[#131]: https://github.com/DataDog/datadog-ci-rb/issues/131
[#134]: https://github.com/DataDog/datadog-ci-rb/issues/134
[#137]: https://github.com/DataDog/datadog-ci-rb/issues/137
[#139]: https://github.com/DataDog/datadog-ci-rb/issues/139
[#141]: https://github.com/DataDog/datadog-ci-rb/issues/141
[#142]: https://github.com/DataDog/datadog-ci-rb/issues/142
[#145]: https://github.com/DataDog/datadog-ci-rb/issues/145
[#148]: https://github.com/DataDog/datadog-ci-rb/issues/148
[#150]: https://github.com/DataDog/datadog-ci-rb/issues/150
[#151]: https://github.com/DataDog/datadog-ci-rb/issues/151
[#152]: https://github.com/DataDog/datadog-ci-rb/issues/152
[#153]: https://github.com/DataDog/datadog-ci-rb/issues/153
[#154]: https://github.com/DataDog/datadog-ci-rb/issues/154
[#155]: https://github.com/DataDog/datadog-ci-rb/issues/155
[#156]: https://github.com/DataDog/datadog-ci-rb/issues/156
[#157]: https://github.com/DataDog/datadog-ci-rb/issues/157
[#158]: https://github.com/DataDog/datadog-ci-rb/issues/158
[#159]: https://github.com/DataDog/datadog-ci-rb/issues/159
[#160]: https://github.com/DataDog/datadog-ci-rb/issues/160
[#165]: https://github.com/DataDog/datadog-ci-rb/issues/165
[#166]: https://github.com/DataDog/datadog-ci-rb/issues/166
[#167]: https://github.com/DataDog/datadog-ci-rb/issues/167
[#168]: https://github.com/DataDog/datadog-ci-rb/issues/168
[#170]: https://github.com/DataDog/datadog-ci-rb/issues/170
[#171]: https://github.com/DataDog/datadog-ci-rb/issues/171
[#172]: https://github.com/DataDog/datadog-ci-rb/issues/172
[#173]: https://github.com/DataDog/datadog-ci-rb/issues/173
[#174]: https://github.com/DataDog/datadog-ci-rb/issues/174
[#175]: https://github.com/DataDog/datadog-ci-rb/issues/175
[#180]: https://github.com/DataDog/datadog-ci-rb/issues/180
[#183]: https://github.com/DataDog/datadog-ci-rb/issues/183
[#185]: https://github.com/DataDog/datadog-ci-rb/issues/185
[#189]: https://github.com/DataDog/datadog-ci-rb/issues/189
[#190]: https://github.com/DataDog/datadog-ci-rb/issues/190
[#193]: https://github.com/DataDog/datadog-ci-rb/issues/193
[#194]: https://github.com/DataDog/datadog-ci-rb/issues/194
[#197]: https://github.com/DataDog/datadog-ci-rb/issues/197
[#200]: https://github.com/DataDog/datadog-ci-rb/issues/200
[#201]: https://github.com/DataDog/datadog-ci-rb/issues/201
[#202]: https://github.com/DataDog/datadog-ci-rb/issues/202
[#203]: https://github.com/DataDog/datadog-ci-rb/issues/203
[#204]: https://github.com/DataDog/datadog-ci-rb/issues/204
[#205]: https://github.com/DataDog/datadog-ci-rb/issues/205
[#206]: https://github.com/DataDog/datadog-ci-rb/issues/206
[#207]: https://github.com/DataDog/datadog-ci-rb/issues/207
[#211]: https://github.com/DataDog/datadog-ci-rb/issues/211
[#212]: https://github.com/DataDog/datadog-ci-rb/issues/212
[#213]: https://github.com/DataDog/datadog-ci-rb/issues/213
[#214]: https://github.com/DataDog/datadog-ci-rb/issues/214
[#215]: https://github.com/DataDog/datadog-ci-rb/issues/215
[#216]: https://github.com/DataDog/datadog-ci-rb/issues/216
[#217]: https://github.com/DataDog/datadog-ci-rb/issues/217
[#218]: https://github.com/DataDog/datadog-ci-rb/issues/218
[#219]: https://github.com/DataDog/datadog-ci-rb/issues/219
[#220]: https://github.com/DataDog/datadog-ci-rb/issues/220
[#221]: https://github.com/DataDog/datadog-ci-rb/issues/221
[#224]: https://github.com/DataDog/datadog-ci-rb/issues/224
[#226]: https://github.com/DataDog/datadog-ci-rb/issues/226
[#227]: https://github.com/DataDog/datadog-ci-rb/issues/227
[#229]: https://github.com/DataDog/datadog-ci-rb/issues/229
[#231]: https://github.com/DataDog/datadog-ci-rb/issues/231
[#235]: https://github.com/DataDog/datadog-ci-rb/issues/235
[#236]: https://github.com/DataDog/datadog-ci-rb/issues/236
[#238]: https://github.com/DataDog/datadog-ci-rb/issues/238
[#239]: https://github.com/DataDog/datadog-ci-rb/issues/239
[#240]: https://github.com/DataDog/datadog-ci-rb/issues/240
[#242]: https://github.com/DataDog/datadog-ci-rb/issues/242
[#243]: https://github.com/DataDog/datadog-ci-rb/issues/243
[#244]: https://github.com/DataDog/datadog-ci-rb/issues/244
[#248]: https://github.com/DataDog/datadog-ci-rb/issues/248
[#250]: https://github.com/DataDog/datadog-ci-rb/issues/250
[#259]: https://github.com/DataDog/datadog-ci-rb/issues/259
[#262]: https://github.com/DataDog/datadog-ci-rb/issues/262
[#267]: https://github.com/DataDog/datadog-ci-rb/issues/267
[#271]: https://github.com/DataDog/datadog-ci-rb/issues/271
[#272]: https://github.com/DataDog/datadog-ci-rb/issues/272
[#275]: https://github.com/DataDog/datadog-ci-rb/issues/275
[#283]: https://github.com/DataDog/datadog-ci-rb/issues/283
[#286]: https://github.com/DataDog/datadog-ci-rb/issues/286
[#289]: https://github.com/DataDog/datadog-ci-rb/issues/289
[#292]: https://github.com/DataDog/datadog-ci-rb/issues/292
[#294]: https://github.com/DataDog/datadog-ci-rb/issues/294
[#295]: https://github.com/DataDog/datadog-ci-rb/issues/295
[#298]: https://github.com/DataDog/datadog-ci-rb/issues/298
[#299]: https://github.com/DataDog/datadog-ci-rb/issues/299
[#300]: https://github.com/DataDog/datadog-ci-rb/issues/300
[#301]: https://github.com/DataDog/datadog-ci-rb/issues/301
[#306]: https://github.com/DataDog/datadog-ci-rb/issues/306
[#308]: https://github.com/DataDog/datadog-ci-rb/issues/308
[#309]: https://github.com/DataDog/datadog-ci-rb/issues/309
[#311]: https://github.com/DataDog/datadog-ci-rb/issues/311
[#312]: https://github.com/DataDog/datadog-ci-rb/issues/312
[#318]: https://github.com/DataDog/datadog-ci-rb/issues/318
[#320]: https://github.com/DataDog/datadog-ci-rb/issues/320
[#321]: https://github.com/DataDog/datadog-ci-rb/issues/321
[#323]: https://github.com/DataDog/datadog-ci-rb/issues/323
[#327]: https://github.com/DataDog/datadog-ci-rb/issues/327
[#329]: https://github.com/DataDog/datadog-ci-rb/issues/329
[#335]: https://github.com/DataDog/datadog-ci-rb/issues/335
[#339]: https://github.com/DataDog/datadog-ci-rb/issues/339
[#349]: https://github.com/DataDog/datadog-ci-rb/issues/349
[#355]: https://github.com/DataDog/datadog-ci-rb/issues/355
[#359]: https://github.com/DataDog/datadog-ci-rb/issues/359
[#366]: https://github.com/DataDog/datadog-ci-rb/issues/366
[#370]: https://github.com/DataDog/datadog-ci-rb/issues/370
[#378]: https://github.com/DataDog/datadog-ci-rb/issues/378
[#383]: https://github.com/DataDog/datadog-ci-rb/issues/383
[#384]: https://github.com/DataDog/datadog-ci-rb/issues/384
[#387]: https://github.com/DataDog/datadog-ci-rb/issues/387
[#390]: https://github.com/DataDog/datadog-ci-rb/issues/390
[#391]: https://github.com/DataDog/datadog-ci-rb/issues/391
[#393]: https://github.com/DataDog/datadog-ci-rb/issues/393
[#394]: https://github.com/DataDog/datadog-ci-rb/issues/394
[#396]: https://github.com/DataDog/datadog-ci-rb/issues/396
[#399]: https://github.com/DataDog/datadog-ci-rb/issues/399
[#400]: https://github.com/DataDog/datadog-ci-rb/issues/400
[#402]: https://github.com/DataDog/datadog-ci-rb/issues/402
[#407]: https://github.com/DataDog/datadog-ci-rb/issues/407
[#410]: https://github.com/DataDog/datadog-ci-rb/issues/410
[#414]: https://github.com/DataDog/datadog-ci-rb/issues/414
[#416]: https://github.com/DataDog/datadog-ci-rb/issues/416
[#418]: https://github.com/DataDog/datadog-ci-rb/issues/418
[#425]: https://github.com/DataDog/datadog-ci-rb/issues/425
[#430]: https://github.com/DataDog/datadog-ci-rb/issues/430
[#433]: https://github.com/DataDog/datadog-ci-rb/issues/433
[#436]: https://github.com/DataDog/datadog-ci-rb/issues/436
[#440]: https://github.com/DataDog/datadog-ci-rb/issues/440
[#442]: https://github.com/DataDog/datadog-ci-rb/issues/442
[#444]: https://github.com/DataDog/datadog-ci-rb/issues/444
[#446]: https://github.com/DataDog/datadog-ci-rb/issues/446
[#453]: https://github.com/DataDog/datadog-ci-rb/issues/453
[#454]: https://github.com/DataDog/datadog-ci-rb/issues/454
[#455]: https://github.com/DataDog/datadog-ci-rb/issues/455
[#456]: https://github.com/DataDog/datadog-ci-rb/issues/456
[#457]: https://github.com/DataDog/datadog-ci-rb/issues/457
[#458]: https://github.com/DataDog/datadog-ci-rb/issues/458
[#460]: https://github.com/DataDog/datadog-ci-rb/issues/460
[#463]: https://github.com/DataDog/datadog-ci-rb/issues/463
[#464]: https://github.com/DataDog/datadog-ci-rb/issues/464
[#468]: https://github.com/DataDog/datadog-ci-rb/issues/468
[#473]: https://github.com/DataDog/datadog-ci-rb/issues/473
[#491]: https://github.com/DataDog/datadog-ci-rb/issues/491
[#493]: https://github.com/DataDog/datadog-ci-rb/issues/493
[#494]: https://github.com/DataDog/datadog-ci-rb/issues/494
[#498]: https://github.com/DataDog/datadog-ci-rb/issues/498
[#499]: https://github.com/DataDog/datadog-ci-rb/issues/499
[#500]: https://github.com/DataDog/datadog-ci-rb/issues/500
[#501]: https://github.com/DataDog/datadog-ci-rb/issues/501
[#506]: https://github.com/DataDog/datadog-ci-rb/issues/506
[#509]: https://github.com/DataDog/datadog-ci-rb/issues/509
[#511]: https://github.com/DataDog/datadog-ci-rb/issues/511
[#515]: https://github.com/DataDog/datadog-ci-rb/issues/515
[#516]: https://github.com/DataDog/datadog-ci-rb/issues/516
[#521]: https://github.com/DataDog/datadog-ci-rb/issues/521
[#522]: https://github.com/DataDog/datadog-ci-rb/issues/522
[#527]: https://github.com/DataDog/datadog-ci-rb/issues/527
[#530]: https://github.com/DataDog/datadog-ci-rb/issues/530
[#542]: https://github.com/DataDog/datadog-ci-rb/issues/542
[#554]: https://github.com/DataDog/datadog-ci-rb/issues/554
[#555]: https://github.com/DataDog/datadog-ci-rb/issues/555
[#566]: https://github.com/DataDog/datadog-ci-rb/issues/566
[#570]: https://github.com/DataDog/datadog-ci-rb/issues/570
[#586]: https://github.com/DataDog/datadog-ci-rb/issues/586
[#589]: https://github.com/DataDog/datadog-ci-rb/issues/589
[#593]: https://github.com/DataDog/datadog-ci-rb/issues/593
[#594]: https://github.com/DataDog/datadog-ci-rb/issues/594
[#595]: https://github.com/DataDog/datadog-ci-rb/issues/595
[#606]: https://github.com/DataDog/datadog-ci-rb/issues/606
[#610]: https://github.com/DataDog/datadog-ci-rb/issues/610
[#612]: https://github.com/DataDog/datadog-ci-rb/issues/612
[#615]: https://github.com/DataDog/datadog-ci-rb/issues/615
[#617]: https://github.com/DataDog/datadog-ci-rb/issues/617
[#619]: https://github.com/DataDog/datadog-ci-rb/issues/619
[#633]: https://github.com/DataDog/datadog-ci-rb/issues/633
[#634]: https://github.com/DataDog/datadog-ci-rb/issues/634
[#636]: https://github.com/DataDog/datadog-ci-rb/issues/636
[#644]: https://github.com/DataDog/datadog-ci-rb/issues/644
[#645]: https://github.com/DataDog/datadog-ci-rb/issues/645
[#651]: https://github.com/DataDog/datadog-ci-rb/issues/651
[#653]: https://github.com/DataDog/datadog-ci-rb/issues/653
[#655]: https://github.com/DataDog/datadog-ci-rb/issues/655
[#661]: https://github.com/DataDog/datadog-ci-rb/issues/661
[#669]: https://github.com/DataDog/datadog-ci-rb/issues/669
[#671]: https://github.com/DataDog/datadog-ci-rb/issues/671
[#673]: https://github.com/DataDog/datadog-ci-rb/issues/673
[#678]: https://github.com/DataDog/datadog-ci-rb/issues/678
[#679]: https://github.com/DataDog/datadog-ci-rb/issues/679
[#683]: https://github.com/DataDog/datadog-ci-rb/issues/683
[#685]: https://github.com/DataDog/datadog-ci-rb/issues/685
[#687]: https://github.com/DataDog/datadog-ci-rb/issues/687
[#704]: https://github.com/DataDog/datadog-ci-rb/issues/704
[#708]: https://github.com/DataDog/datadog-ci-rb/issues/708
[#709]: https://github.com/DataDog/datadog-ci-rb/issues/709
[#714]: https://github.com/DataDog/datadog-ci-rb/issues/714
[#716]: https://github.com/DataDog/datadog-ci-rb/issues/716
[#717]: https://github.com/DataDog/datadog-ci-rb/issues/717
[#722]: https://github.com/DataDog/datadog-ci-rb/issues/722
[#728]: https://github.com/DataDog/datadog-ci-rb/issues/728
[#730]: https://github.com/DataDog/datadog-ci-rb/issues/730
[#732]: https://github.com/DataDog/datadog-ci-rb/issues/732
[#733]: https://github.com/DataDog/datadog-ci-rb/issues/733
[#734]: https://github.com/DataDog/datadog-ci-rb/issues/734
[#736]: https://github.com/DataDog/datadog-ci-rb/issues/736
[#741]: https://github.com/DataDog/datadog-ci-rb/issues/741
[#744]: https://github.com/DataDog/datadog-ci-rb/issues/744