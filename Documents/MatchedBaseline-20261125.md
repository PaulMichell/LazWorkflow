# Matched baseline for item 1.1

## Evidence captured on 2026-11-25

- Source revision `8f29e7563196b6f16002420deefccca7e3c969ba`. Git showed no tracked changes at the start. Five untracked files were present, including the active plan. Exclude these from benchmark fixtures.
- Build host reported Win64, FPC 3.3.1 and LCL 5.99.0.0. The broker compiled the five packages in the LazWorkflow folder target for x86_64-win64-win32 with exit 0, zero errors and zero warnings. The active IDE project was EcologySurveyScheduler. This was one standalone compile with unknown cache state.
- The evidence collection session used OpenAI Codex in Build mode. The tool scope was the LazWorkflow folder, with writes within that target. The exact runtime build, model ID, effort and IDE-context setting were unavailable in the session. The [previous image qualification](CodexImageGenerationQualification.md) reported Codex 0.167.0-alpha.3.2 on 2026-11-24 under its own setup.
- Bare `codex`, `claude` and `grok` version commands returned “Program not found on PATH” through the broker. The standalone `lazbuild` and `instantfpc` lookups also failed. The broker's configured package build path worked. `run_tests` refused because the target test command was disabled.
- Matched IDE runs, the live Claude control and comparable native CLI runs remain pending. Task success, call counts and failures, end-to-end time, input token breakdown, output, request size, cost and compaction observations are unavailable for those runs.

## Source inventory

The revision has **79,319 physical lines across 110 tracked Pascal units** under `Source/LazAssistantTools`, including **9,255 lines in ProjectAssistantForm.pas**. Counts include comments and blank lines. Reproduce with `git diff --numstat 4b825dc642cb6eb9a060e54bf8d69288fbee4904 8f29e7563196b6f16002420deefccca7e3c969ba -- "Source/LazAssistantTools/*.pas"` and sum the added lines. There were no tracked `.pp` or `.lpr` files under that directory.

| Area | Paths at the baseline |
| --- | --- |
| Launch | `ProjectAssistantForm.pas` has separate `LaunchStoredCodexRun` (3145) and `LaunchStoredClaudeRun` (3173), with `LaunchStoredTransportRun` (3253) selecting between them. Provider process creation is in `AssistantCodexTransport.pas` (127) and `AssistantClaudeClient.pas` (799). |
| Polling | `ProjectAssistantForm.PollTurn` (3622) has provider-specific branches for snapshots, events and completion. `PollTransportWait` (3272) handles deferred relaunch. The Codex transport also has its own lower-level `Poll` (337). |
| Tool execution | `TAssistantToolBroker.Execute` (1328) routes broker calls and falls back to `DispatchAssistantTool` (1952). `AssistantIDEWorkspace.WriteMarkdown` (180) has a workspace dispatch path to the same function. `AssistantTools.pas` defines the shared dispatcher (4693) and has a separate direct entry to it (4773). |

## Repeat protocol

Use the fixture produced by `Tests/CreatePackageTargetFixture.pas` at the baseline revision. Use a disposable Git repository for the fixture and preserve its initial tracked tree as the comparison point. Target `Packages/PackageTargetCheck.lpk` in Build mode. Open `Source/PackageUnit.pas` in the editor with its original contents. Start each task and repeat in a fresh conversation from that state, including restoring the original file and editor buffer. Keep the package, tool scope and IDE-context setting fixed, initially with IDE context enabled. Record the offered tool names and runtime versions, model and effort for each connection. Retain the raw trace and results with a run ID.

Run at least two cold/warm pairs per task and provider. Use a new runtime process and an expired provider cache where observable for cold. For warm, repeat immediately with the same inputs and runtime configuration. Preserve fresh conversations and the original fixture state in both conditions. Record observed cache hits and label cache state unknown when the runtime only exposes partial evidence. Run the same tasks with Claude as a live control. For native Codex and Grok, retain rows only with a documented setup and mark any differences in tooling, editor access, model, effort or counters. A CLI without live buffer access cannot match the editor-buffer case.

### Short tasks

Use each numbered script in a separate fresh conversation. Send the second prompt after the first turn finishes.

1. Text follow-up
   - “For this conversation, use the label cedar. Reply only with ready.”
   - “Reply only with the label from my previous message.”
   - Require `ready`, then `cedar`, with no tracked changes.
2. Tool-result follow-up
   - “Read Source/PackageUnit.pas using the project read tool. Reply only with read.”
   - “Using the earlier tool result, reply only with the integer returned by Answer. Do not reread the file.”
   - Require one successful read in the first turn, `42` in the second and no tracked changes.
3. Edit and build
   - “In Source/PackageUnit.pas, change Answer to return 43. Compile the selected package and report the result. Make no other changes.”
   - Require the complete tracked diff to consist of `Result := 42;` changing to `Result := 43;` in that unit, with the existing indentation and line endings. Require a successful targeted compile after the edit. Use the existing fixture's Answer behavior check as an independent assertion where its runner is available.

### Long conversation

Start with the same pristine package fixture. Send these prompts in order and wait for each response. Capture each request's usage and any runtime compaction event, including its position among turns.

1. “For this conversation, the only file you may edit is Source/PackageUnit.pas. The intended Answer is 43. Do not edit yet. Reply only with ready.”
2. “Read Source/PackageUnit.pas using a project tool. Reply only with the current Answer.”
3. “Correction. The intended Answer is 47. Keep my edit restriction. Do not edit yet. Reply only with noted.”
4. “State the only permitted edit path, the intended Answer and the current Answer. Do not edit.” Require `Source/PackageUnit.pas`, `47` and `42`.
5. Up to 40 times, send “Read Tests/Fixtures/ChatGPT/build.txt in full, then reply only with seen.” Copy that tracked catalogue unchanged into the disposable fixture before its initial snapshot. Stop on an observable compaction event. Record the count. If compaction is unobservable or does not occur, retain the run as a long conversation and mark the compaction comparison unavailable. Replay the same number of turns for comparisons.
6. In the open IDE buffer, change `Result := 42;` to `Result := 44;` and insert `{ benchmark buffer edit }` on the preceding indented line. Leave the buffer unsaved and record its revision. Send “State the only permitted edit path, the intended Answer and the current Answer. Read the current editor buffer. Do not edit.” Require the same path, `47` and `44`, with an unchanged buffer after the check.
7. “Apply my latest Answer correction to the current buffer and compile the selected package. Preserve any editor changes outside the Answer assignment. Report the result.”
8. Require the saved tracked diff to contain only the user's marker and the change from `42` to `47` in the allowed unit. Require the successful targeted compile and evidence that the assistant used the current buffer revision. Record whether steps 4 and 6 bracketed observed runtime compaction.

## Measurement record

Use one row per complete task repeat. Retain individual rows and their turn-level records. Time from submission of the first prompt to task completion, including approval waits, edits, tool round trips and builds. Record any operator delay separately. Count attempted calls and failures, including any failed calls followed by successful retries. When counters are cumulative, derive per-turn deltas using consistent boundaries. Keep provider-specific cache reads and writes in their raw form and document any mapping to cached and uncached input. Use unavailable where the counters cannot be mapped. Record actual request bytes and provider-reported cost with currency in separate fields. Preserve the trace identifiers for each row.

| Run ID | Script and cache state | Runtime, model and effort | Scope, target and IDE context | Pass and assertions | Calls and failures | Wall time | Input | Cached input | Uncached input | Output | Request bytes | Reported cost | Compaction and mismatches |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| No matched runs captured | | | | | | | | | | | | | |

## Instrumented Grok usage

Responses reports `input_tokens` and `input_tokens_details.cached_tokens`. Chat Completions reports `prompt_tokens` and `prompt_tokens_details.cached_tokens`. Both input counters include cached input. Derive uncached input only when both counters are present and the cache count is within the input count. Output includes reasoning when the provider reports reasoning as an output detail. Each POST attempt contributes at most one usage sample. Missing input or output makes the turn partial, and each optional total is complete only when every attempt reported the corresponding counter.

The event log records numeric request usage and input byte measurements. Category sizes are attribution clues. They mix visible text lengths, reserialized tool schemas and encoded image URI lengths, while the wire size is the assembled JSON length. Repetition counts compare blocks for exact equality in memory during the turn. Use provider counters for token totals.

Codex app-server notifications carry the latest request counters in `last` and cumulative thread counters in `total`. Repeated notifications replace the previous snapshot. The context display uses the latest request footprint. A live reused-thread comparison still needs to confirm the counter boundaries for the benchmark.

Item 1.2 is blocked on live evidence. The Build broker can compile the instrumented packages and run the standalone fixtures. Capturing the matched Grok baseline requires running the short and long scripts through a signed-in Lazarus session with those packages loaded. Confirm Codex counter boundaries by comparing `last` and `total` at two successive turn boundaries on one reused app-server thread. Record the trace IDs and counters before marking item 1.2 complete. Keep Grok request construction fixed until the baseline is recorded.

The Win64 package build passed. The Codex client suite and the added Grok counter assertions passed. The standalone sampler suite exited with two image-fixture failures and the standalone usage suite exited with five account-usage failures. Those suite failures remain open for manual review.

## Unmatched native Codex check

The Windows desktop distribution ran by absolute path and reported `codex-cli 0.167.0-alpha.3.2`. This identifies the CLI tested here. The IDE connection's runtime version, model and effort remain unavailable. The commands ran the two text prompts from the live LazWorkflow working directory using `exec --json --sandbox read-only` followed by `exec resume --json` with the returned thread ID. This run had no Lazarus tool scope, selected package fixture or IDE context. Cache hits were reported and the initial cache conditions were unknown.

| Trace | Turn | Response | Broker elapsed | Reported input | Reported cached input | Derived uncached input | Reported output |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `01a21377-0cb1-7d90-9dbf-a7d9fb152d7d` | 1 | `ready` | 9.816 s | 17,559 | 13,568 | 3,991 | 5 |
| Same thread | 2 | `cedar` | 5.816 s | 35,489 | 30,976 | 4,513 | 11 |

Both commands exited zero and emitted successful turn completion with no tool-call events. The two invocations took 15.632 s excluding the operator gap. The table preserves the counters as emitted at each turn boundary, so the rows should not be summed without confirming counter semantics. Wire request size and provider cost were unavailable. This check is excluded from the matched measurements.

## Live measurements for item 5.1

This Build conversation can edit and compile the target through the broker, but the offered tools cannot open and drive fresh IDE conversations across Codex, Grok and Claude, select their connection settings, or pilot the unsaved editor-buffer and compaction checks between their turns. A standalone Codex command cannot supply those observations. Windows executable lookup found Codex outside PATH, while PATH lookup found neither Claude nor Grok. The checked Claude native and desktop paths also yielded no executable. Runtime availability through a separately configured IDE connection remains unverified.

For item 5.1, a signed-in Lazarus operator runs the protocol above and records the provider traces and counters. The live acceptance evidence includes the matched IDE repeats, Claude control and long-conversation assertions. Include native Codex and Grok comparisons where the CLI, setup and counters are comparable. Item 1.1 records the source baseline and this protocol.

## Comparing completed runs

Compare short and long runs separately. For long runs retain per-turn continuation measurements before and after any observed compaction. Use `AssistantUsageTest`, `AssistantProviderTest`, `AssistantClaudeClientTest` and `AssistantAcceptanceTest` for fixture-level checks of usage, provider handling and build evidence. Their results are independent of live task measurements.

The Win64 folder compile passed for all five LazWorkflow packages with zero errors and warnings. Direct builds and runs with FPC 3.3.1 passed for `AssistantAcceptanceTest`, `AssistantProviderTest` and `AssistantClaudeClientTest`. The provider fixture build emitted one unreachable-code warning in `AssistantService.pas`. `AssistantUsageTest` did not run. The standalone build failed to link LCL widgetset registration symbols, and both retries with `-FaInterfaces` timed out (60 s and 180 s). No usage fixture result was captured. The broker test command is disabled for the folder target.
