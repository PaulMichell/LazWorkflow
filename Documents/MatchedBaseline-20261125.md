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

Codex app-server notifications carry the latest request counters in `last` and cumulative thread counters in `total`. Repeated notifications replace the previous snapshot. The context display uses the latest request footprint, not the thread total. A reused-thread check on 2026-12-01 confirmed the boundary. Do not add `total` snapshots together. Use `last` for each request, or keep only the newest `total` for the thread.

Item 1.2 has one instrumented Grok pass and a completed Codex counter-boundary check. The Grok session used `grok-4.7`, Build mode, IDE context and the disposable fixture. Cold and warm repeats remain with item 5.1. Keep Grok request construction fixed until those comparison rows are recorded. The Codex check is not a matched IDE task: it used one native app-server process, no Project Assistant tools, and two text turns on one thread.

| Turn | Thread | Turn id | Scope | Input | Cached input | Output | Total tokens |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | `01a2340d-0aa5-7952-8ec1-93c5165cc6a0` | `01a2340d-0bef-7f22-8030-df12c32c8deb` | `last` and `total` | 19,474 | 0 | 5 | 19,479 |
| 2 | Same thread | `01a2340d-1be0-7fd3-8fcc-e985d0b41c29` | `last` | 19,495 | 19,328 | 6 | 19,501 |
| 2 | Same thread | Same turn | `total` | 38,969 | 19,328 | 11 | 38,980 |

Turn 2 `total` equals turn 1 `total` plus turn 2 `last` for input, output and total tokens. Adding the two `total` snapshots would count turn 1 twice. The context window was 475,000 tokens, separate from both figures. Cached input is included in input. This pair cannot show whether `total` cached input accumulates, because turn 1 reported zero. Each turn emitted one usage notification, so replacement of repeated notifications was not observed live.

| Trace | Script | Requests | Reported input | Reported cached input | Derived uncached input | Reported output |
| --- | --- | --- | --- | --- | --- | --- |
| `20261201T171234087` | Text, turn 1 | 1 | 21,537 | 1,152 | 20,385 | 32 |
| `20261201T171258959` | Text, turn 2 | 1 | 21,746 | 21,504 | 242 | 53 |
| `20261201T174523416` | Read, turn 1 | 2 | 21,541 then 21,681 | 1,152 then 21,504 | 20,389 then 177 | 45 then 19 |
| `20261201T174545206` | Read, turn 2 | 1 | 21,902 | 21,632 | 270 | 35 |
| `20261201T175004352` | Edit and compile | 6 | 21,552; 22,071; 22,337; 22,919; 23,756; 23,910 | 1,152; 21,504; 22,016; 22,272; 22,912; 23,680 | 20,400; 567; 321; 647; 844; 230 | 301; 181; 545; 357; 109; 63 |
| `20261201T175345120` | Long, turn 1 | 1 | 21,558 | 1,152 | 20,406 | 54 |
| `20261201T175632849` | Long, turn 2 | 2 | 21,776 then 21,933 | 21,504 then 21,760 | 272 then 173 | 59 then 20 |
| `20261201T224809337` | Long, turn 3 | 1 | 22,156 | 1,152 | 21,004 | 31 |
| `20261201T225002658` | Long, turn 4 | 1 | 22,374 | 22,144 | 230 | 118 |
| `20261201T225404663` to `20261201T225703391` | Long, catalogue reads | 41 traces | 22,617 then 24,626 on the first trace; 120,005 then 122,005 on the last | 22,272 then 22,528; 119,680 then 119,936 | 345 then 2,098; 325 then 2,069 | 60 then 25; 51 then 1 |
| `20261201T230426414` | Long, unsaved buffer | 2 | 118,774 then 119,019 | 1,152 then 118,656 | 117,622 then 363 | 141 then 26 |
| `20261201T230904075` | Long, apply and compile | 5 | 122,746; 123,283; 123,538; 123,792; 124,321 | 121,984; 122,624; 123,264; 123,520; 123,776 | 762; 659; 274; 272; 545 | 338; 71; 214; 102; 145 |

The read script made one successful `read_file` call and did not reread on the follow-up. The operator confirmed the follow-up answer was 42. The edit script changed only `Result := 42;` to `Result := 43;` and the targeted package compile exited 0. Long turn 1 made no tool call. Long turn 2 read `Source/PackageUnit.pas` once and left it at 42. Long turn 3 made no tool call. The operator reported the reply `noted`. Its cache hit fell to 1,152 after the gap before that prompt, so that turn is not a warm continuation of turn 2. Long turn 4 made no tool call. The operator reported `Source/PackageUnit.pas`, intended Answer 47 and current Answer 42. The catalogue-read step produced 41 event files. The operator reported 40 sends and no compaction note. The first and last traces each read `Tests/Fixtures/ChatGPT/build.txt` once. Two intermediate traces, `20261201T225418267` and `20261201T225600761`, reread that file within the turn. No compaction event was observed, so the compaction comparison is unavailable and later comparisons should replay 41 catalogue reads.

Wall time, cost and cold/warm repeats are not yet recorded. The unsaved-buffer prompt was sent in Inspect because Build asks to save all edits before a turn. That trace read revision `native:69`, containing the marker and `Result := 44`, and made no edit. The operator reported the required path, intended Answer 47 and current Answer 44, and the buffer remained unsaved. Its first request cached only 1,152 tokens after the mode change. The compile prompt ran in Build after the IDE saved the buffer. It read revision `native:71`, changed only `Result := 44;` to `Result := 47;`, preserved the marker, and compiled `Packages/PackageTargetCheck.lpk` with exit 0. It did not edit the unsaved revision `native:69`. Turns 4 and 6 did not bracket a compaction event. The saved unit now contains the marker and `Result := 47;`.

The Win64 package build passed. The Codex client suite and the added Grok counter assertions passed. The standalone sampler suite exited with two image-fixture failures and the standalone usage suite exited with five account-usage failures. Those suite failures remain open for manual review.

## Unmatched native Codex check

The Windows desktop distribution ran by absolute path and reported `codex-cli 0.167.0-alpha.3.2`. This identifies the CLI tested here. The IDE connection's runtime version, model and effort remain unavailable. The commands ran the two text prompts from the live LazWorkflow working directory using `exec --json --sandbox read-only` followed by `exec resume --json` with the returned thread ID. This run had no Lazarus tool scope, selected package fixture or IDE context. Cache hits were reported and the initial cache conditions were unknown.

| Trace | Turn | Response | Broker elapsed | Reported input | Reported cached input | Derived uncached input | Reported output |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `01a21377-0cb1-7d90-9dbf-a7d9fb152d7d` | 1 | `ready` | 9.816 s | 17,559 | 13,568 | 3,991 | 5 |
| Same thread | 2 | `cedar` | 5.816 s | 35,489 | 30,976 | 4,513 | 11 |

Both commands exited zero and emitted successful turn completion with no tool-call events. The two invocations took 15.632 s excluding the operator gap. The table preserves the counters as emitted at each turn boundary, so the rows should not be summed without confirming counter semantics. Wire request size and provider cost were unavailable. This check is excluded from the matched measurements.

A repeat on 2026-12-02 used the same executable and the two text prompts, with the working directory set to `Temporary/UsageBaseline` and `--sandbox read-only`. Turn 1 was `exec --json`. Turn 2 was `exec resume --json` on the returned thread. Both exited zero. The replies were `ready` and `cedar`. No tool-call events were emitted. Elapsed time, wire size and cost were not captured. This repeat is also excluded from the matched measurements.

| Trace | Turn | Response | Reported input | Reported cached input | Derived uncached input | Reported output |
| --- | --- | --- | --- | --- | --- | --- |
| `01a23475-539f-7720-883b-4586e2a8a705` | 1 | `ready` | 17,721 | 13,824 | 3,897 | 5 |
| Same thread | 2 | `cedar` | 35,839 | 31,360 | 4,479 | 11 |

## Codex thread reuse comparison

The continuation path omits the recap and prior images from `turn/start`. A replacement thread still uses `AssistantRecap` and the stored prior-image wire. The fixture in `AssistantCodexClientTest` checks one thread, current-turn input, a dropped stale event, cancellation, process loss distinct from a pre-start rejection, parked invalidation when target, scope, mode or conversation changes, clean teardown, and a second turn that does not resend the prior image wire or tool result. Removed IDE replay is that omitted recap, image wire and tool result. The signed-in native repeat above reports input and cache totals for a resumed CLI thread, not for an IDE `turn/start`. It has no Project Assistant tools, package target or IDE context, and it does not measure the recap the IDE no longer sends. Actual input and cache totals for a reused IDE thread remain unavailable. This session cannot open a matched IDE conversation, so the live benchmark comparison against the Grok baseline is not recorded.

## Live measurements for item 5.1

This Build conversation can edit and compile the target through the broker, but the offered tools cannot open and drive fresh IDE conversations across Codex, Grok and Claude, select their connection settings, or pilot the unsaved editor-buffer and compaction checks between their turns. A standalone Codex command cannot supply those observations. Windows executable lookup found Codex outside PATH, while PATH lookup found neither Claude nor Grok. The checked Claude native and desktop paths also yielded no executable. Runtime availability through a separately configured IDE connection remains unverified.

For item 5.1, a signed-in Lazarus operator runs the protocol above and records the provider traces and counters. The live acceptance evidence includes the matched IDE repeats, Claude control and long-conversation assertions. Include native Codex and Grok comparisons where the CLI, setup and counters are comparable. Item 1.1 records the source baseline and this protocol.

## Comparing completed runs

Compare short and long runs separately. For long runs retain per-turn continuation measurements before and after any observed compaction. Use `AssistantUsageTest`, `AssistantProviderTest`, `AssistantClaudeClientTest` and `AssistantAcceptanceTest` for fixture-level checks of usage, provider handling and build evidence. Their results are independent of live task measurements.

The Win64 folder compile passed for all five LazWorkflow packages with zero errors and warnings. Direct builds and runs with FPC 3.3.1 passed for `AssistantAcceptanceTest`, `AssistantProviderTest` and `AssistantClaudeClientTest`. The provider fixture build emitted one unreachable-code warning in `AssistantService.pas`. `AssistantUsageTest` did not run. The standalone build failed to link LCL widgetset registration symbols, and both retries with `-FaInterfaces` timed out (60 s and 180 s). No usage fixture result was captured. The broker test command is disabled for the folder target.
