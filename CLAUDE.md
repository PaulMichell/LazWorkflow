# LazWorkflow

Lazarus IDE packages that add Git tooling (`LazRepositoryTools`) and an agentic project assistant
(`LazAssistantTools`, `LazAssistantMonitor`) to the IDE, on shared `LazWorkflowCommon` and `LazStyledText`.
Dictation is optional: `LazWorkflowSpeech` adds it, on `SpeechInput`. No other package may use a unit from those two;
the forms reach dictation only through `MemoDictation` in `LazWorkflowCommon`, which works when nothing is registered.
Sources are under `Source/`, packages under `Packages/`, tests under `Tests/`.

## House style

All Pascal, Lazarus form, and design work follows `Documents/free-pascal-engineer.md`. Read it before writing or
reviewing code; it overrides generic Pascal or Delphi advice. In particular:

- PascalCase reserved words, two-space indent, 150-character lines, the unit layout and header comment it shows.
- The `F` prefix is only for the private field behind a `Property`. Existing units still use `F` more widely; do not
  rename existing fields as part of unrelated work.
- Static UI lives in the `.lfm`; keep `.pas` streamed fields and the `.lfm` object tree in step.
- Units stay under 1000 lines unless the header carries a dated size note.

## Building and testing

The compiler is FPC 3.3.1 with the Lazarus checkout at `/home/paul/Projects/FreePascal/Lazarus`.

```sh
instantfpc Tests/RunAssistantTests.pas --lazarus-root /home/paul/Projects/FreePascal/Lazarus \
  --only AssistantClaudeClientTest --output-dir Temporary/<run name>
```

On Windows the compiler is `C:\Projects\FreePascalpcin_64-win64pc.exe` and the Lazarus checkout is
`C:\Projects\FreePascal\Lazarus`. The runner does not work there yet: it passes `--ws=gtk3` and looks for `fpc`
without `.exe`. Build a single test with `fpc.exe` and a response file that puts `Tests` and each `Source/*` folder on
the unit path, with the Lazarus `x86_64-win64` unit folders, and output under `Temporary/`. Build the packages with
`lazbuild.exe --pcp=Temporary/pcp --skip-dependencies`, so the IDE's own configuration and Lazarus are untouched.
Some tests are Unix-only (they use `cthreads` unconditionally).

`--only` may repeat. `--gui` adds the GUI tests (a display is required). Every run also builds the packages, so a
passing run means the package compiles. Without `--output-dir` the runner makes `Temporary/Tests-<pid>-<n>`.

Files made only for testing and not part of the project (test output directories, logs, generated inputs, screenshots,
scratch scripts) go in `Temporary/` at the project root. Create it when needed. Never use `/tmp` or the system
temporary directory, and never put them under `Source/` or `Tests/`. `Temporary/` is ignored by Git, and everything in
it must be safe to delete between sessions, so keep nothing there that is needed later. Test programs still make their
own scratch fixtures in the system temporary directory: a fixture inside this repository would find its `.git` and
`.assistant` when it searches upwards for a root. Screenshots that a test saves go to `LAZ_TEST_OUTPUT_DIR`, which the
runner sets to its output directory.

`--define NAME` passes `-dNAME` to every fpc build and to the monitor package build. `--heaptrc` and `--valgrind`
build and run only the named test programs, so each needs at least one `--only`. They cannot be combined, and
neither may be used with `--independent`, `--package-check` or `--gui`. Valgrind multiplies the run timeout by 20,
capped at 3600 seconds, and runs far slower than heaptrc. A valgrind build omits `-gl` and is then
stripped of debug sections, because Valgrind 3.24 aborts in its DWARF reader on these binaries.

Known failures that predate the Claude connector work are printed by the runner as `KNOWN` and do not fail the suite.
A `FAIL` line is a new regression. `AssistantSettingsTest` stops at the Codex check "missing saved executable recovered
without changing connection identity", and also fails "a new profile does not inherit image output" once that first
check is passed. `AssistantUsageTest` is not registered. `AssistantEditorEditsTest` fails "Plan Markdown edit still needs approval". The earlier
"Plan advertises Markdown edits and saves" check passes. Do not change the Plan write policy to make the later check pass. `AssistantMCPApprovalTest` fails "the held call completes": it still looks for `bufferUpdated`,
which commit `d8c7e5c` removed from the broker's edit replies. Do not put `bufferUpdated` back. The `ToolId` calls in
`AssistantWorkspaceTest` and `AssistantWorkTargetTest` are fixed; those programs are no longer known build breaks.

A change to a package needs the IDE rebuilt (Tools → Build Lazarus) before it can be seen in the running IDE.

## Git

Commit subjects take an area prefix and an imperative summary (`Claude: resume the Claude Code session …`); the
body explains the cause, the effect, and why the fix is right. Commit only the files you changed.

## The Claude connector

The plan, with progress, is `Documents/Plan-20261204-142011.md`. Fixtures captured from the real Claude Code program
are in `Tests/Fixtures/Claude/` (see its README). On Windows, never put free text on a command line: Claude Code
receives its system prompt through `--append-system-prompt-file`, and arguments go through
`ProcessSession.AssignProcessArguments`.

Constraints that hold throughout:

- Claude turns run on the user's Claude subscription, never per-use API billing. Never read or copy Claude sign-in
  files, and never add `--bare`, `--max-budget-usd`, or `--betas`.
- A Claude turn that has run a tool must not be replayed automatically.
