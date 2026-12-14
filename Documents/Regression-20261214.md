# Win64 regression report, 14 December 2026

Plan item 4.2. **Six of seven programs passed. RepositorySafetyTest exited 1.** Only test harnesses changed during this run. No production fixes or golden updates were made.

## Build and commands

FPC 3.3.1, LCL 5.99, x86_64-win64, Win32 widgetset. The IDE folder rebuild (`run_compile(kind="build")`, quiet lazbuild, two processes) compiled LazAssistantMonitor, LazAssistantTools, LazRepositoryTools, LazStyledText, LazWorkflowCommon and SpellingControls. Result was 0 errors, 19 warnings and 723 hints/notes. These totals match the final item 4.1 rebuild. The earlier pre-cleanup build had 19 warnings and 736 hints/notes. Counts are aggregate, not a line-by-line comparison. See [declaration audit](PackageDeclarationAudit.md) for the Debug and Release breakdown. The final incremental compile had 0 errors and 0 warnings.

Programs were compiled directly from the repository root. Each had a separate output directory under `Temporary/Regression-20261214`. Each directory has command.txt, build.txt and run.txt. Use AssistantOnlyInstall-linked and RepositorySafetyTest-full for the final runs. The earlier folders preserve initial failures. The package log is packages.txt. These outputs are disposable.

```text
fpc -B -gl -Cr -Co -MObjFPC -FU<out> -FE<out> <source paths> <Lazarus paths> Tests/<name>.lpr
<out>/<name>.exe
RepositorySafetyTest.exe --timeout-only
RepositorySafetyTest.exe --preview-only
AssistantMonitorPulseTest.exe --measure-tail 65536
AssistantMonitorPulseTest.exe --measure-tail 1048576
AssistantMonitorPulseTest.exe --measure-tail 16777216
AssistantMonitorPulseTest.exe --measure-quotes
```

Each source path is `-FuSource/<directory>`. The first five programs used all six package directories plus Tools. The install checks followed the restricted lists in Tests/RunAssistantTests.pas. AssistantOnlyInstall used SpellingControls, LazAssistantTools, LazWorkflowCommon and LazStyledText. RepositoryOnlyInstall used SpellingControls, LazRepositoryTools and LazWorkflowCommon.

For Lazarus paths append `/x86_64-win64` to each directory below and pass it with `-Fu` relative to the Lazarus installation. Include the win32 subdirectory for lcl/units and use only the win32 subdirectory for ideintf, synedit and lazcontrols.

```text
lcl/units  components/lazutils/lib  packager/units  components/lazedit/lib
components/lazedit/units  components/debuggerintf/lib  components/lazdebuggers/lazdebuggerintf/lib
components/ideintf/units  components/buildintf/units  components/codetools/units
components/synedit/units  components/lazcontrols/lib  components/lazdebuggergdbmi/units
```

## Items 1, 2 and 4.2

| Program | Passed checks | Result |
| --- | ---: | --- |
| AssistantMonitorPulseTest | 136 | Passed including UTF-8 boundary reconstruction and quote parity |
| AssistantMonitorFixtureTest | 124 | Passed including control characters and pulse offsets |
| AssistantMonitorSnapshotTest | 20 | Passed |
| RepositorySafetyTest | 412 | Failed with 30 failure records |
| GitStatusParseTest | 38 | Passed |
| AssistantOnlyInstall | 8 | Passed after linking Interfaces in df9be92c |
| RepositoryOnlyInstall | 29 | Passed |

The first assistant-only link lacked WSRegister symbols. Loading the LCL widgetset fixed the test without widening its source list. The initial safety run stopped after the known file union failure. Commit 94cf4377 counts fixture exceptions as failures and allows later fixtures to run. Both focused runs passed again, with 7 timeout and 12 preview checks. These are subsets of the full run.

| Failure group | Records | Evidence |
| --- | ---: | --- |
| File union | 2 | Wrong merged count followed by ERangeError accessing the expected clean entry |
| Partial patches | 25 | Selected lines, separated hunks, new files and deletions, including a spaced path. Git reported no changes to commit and interrupted this fixture |
| Untracked diff | 1 | DiffPath did not produce the expected new-file result |
| Literal paths | 2 | Reverted content differed from the expected bytes |

The remaining checks inside the two interrupted fixtures were not verified. Later failures were previously masked by the first exception. Their origin has not been established. Unix-only detach coverage, Linux, macOS, 32-bit and other widgetsets were not run on this Win64 host.

## Item 3.1 — 1,000 pulses per tail, 16 KiB budget

| Tail | Corrected baseline ms | Bounded copy ms | Current checked build ms | Baseline peak bytes above input | Current peak bytes above input |
| --- | ---: | ---: | ---: | ---: | ---: |
| 64 KiB | 234 | 235 | 31 | 84,000 | 50,272 |
| 1 MiB | 312 | 219 | 31 | 1,131,008 | 50,272 |
| 16 MiB | 2,000 | 234 | 32 | 16,859,648 | 50,272 |

The first two timings are the original paired item 3.1 measurements. The current build also includes item 3.2 and range and overflow checks. All three decoded suffix checks passed and the response checksums matched the baseline (3493896788, 4230932832, 2311928138 respectively).

## Item 3.2 — JSON quoting, 64 MiB per case

| Input | Original comparison ms, reference / optimized | Current checked comparison ms, reference / optimized |
| --- | ---: | ---: |
| Plain 1 KiB | 828 / 63 | 875 / 94 |
| Multilingual 1 KiB | 828 / 62 | 875 / 109 |
| Escaped 1 KiB | 1,063 / 328 | 1,062 / 672 |
| Plain 16 KiB | 906 / 78 | 985 / 109 |
| Multilingual 16 KiB | 907 / 78 | 1,016 / 109 |
| Escaped 16 KiB | 1,000 / 344 | 1,063 / 656 |

The checked run used 65,536 iterations at 1 KiB and 4,096 at 16 KiB. All six byte comparisons passed, along with empty input and all byte values. Compare timings within a build. These are observations on one host.
