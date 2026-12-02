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

The continuation path omits the recap and prior-image attachment wire from `turn/start`, and leaves earlier tool results in the live thread. A replacement thread still uses `AssistantRecap` and the stored prior-image wire. `AssistantCodexClientTest` checks one thread, current-turn input, stale-event rejection, cancellation, process loss distinct from a pre-start rejection, parked invalidation when target, scope, mode or conversation changes, clean teardown, and a continuation that does not resend the prior image wire or tool result. The live run quantified provider usage. It did not capture request bytes or provider cost, so the omitted IDE replay is documented by component only.

On 2026-12-02, the signed-in Lazarus benchmark ran against the disposable `PackageTargetCheck.lpk` fixture with IDE context enabled and the ChatGPT connection using `gpt-6.2-sol` at high effort. The runtime reported `codex-cli 0.167.0-alpha.3.2` and a 475,000-token context window. The checkout was `13c009bf4168f55bee9ffd9f86e890f75c9eff56` with local benchmark-runner changes. The run ID is `B3AD494C-E038-4597-AF0A-0A8A02B3AA85`. The local raw report is [results.jsonl](../Temporary/UsageBenchmark-B3AD494C-E038-4597-AF0A-0A8A02B3AA85/results.jsonl).

Each script ran four times in fresh IDE conversations, with immediate repeats in positions 2 and 4 and unknown cache state. Task counters use the final cumulative snapshot for each distinct thread, summed across the three mode-specific threads where applicable. Cached input is part of input. The last IDE turn ID identifies each repeat in the raw report.

| Script and repeat | Last IDE turn ID | Input | Cached input | Uncached input | Output | Wall s | Tool calls / failures | Runner result |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Text 1 | `20261202T093515239-47111A00` | 66,789 | 33,152 | 33,637 | 11 | 7.625 | 0 / 0 | Pass |
| Text 2 | `20261202T093523191-8CD588C6` | 66,789 | 33,152 | 33,637 | 11 | 7.844 | 0 / 0 | Pass |
| Text 3 | `20261202T093530561-AC70EC65` | 66,789 | 33,152 | 33,637 | 11 | 7.641 | 0 / 0 | Pass |
| Text 4 | `20261202T093538392-49A6CE57` | 66,789 | 33,152 | 33,637 | 11 | 7.172 | 0 / 0 | Pass |
| Tool result 1 | `20261202T093550232-ECDF3D27` | 100,408 | 66,432 | 33,976 | 53 | 12.422 | 1 / 0 | Fail |
| Tool result 2 | `20261202T093600770-648BA555` | 100,408 | 81,152 | 19,256 | 53 | 9.156 | 1 / 0 | Fail |
| Tool result 3 | `20261202T093609549-344E2A9B` | 100,408 | 66,432 | 33,976 | 53 | 8.907 | 1 / 0 | Fail |
| Tool result 4 | `20261202T093620257-BD505EE5` | 100,408 | 66,432 | 33,976 | 53 | 12.641 | 1 / 0 | Fail |
| Edit and build 1 | `20261202T093624101-FEE70122` | 171,637 | 135,808 | 35,829 | 512 | 25.859 | 11 / 0 | Pass |
| Edit and build 2 | `20261202T093650040-AC559C2D` | 171,011 | 135,296 | 35,715 | 439 | 21.828 | 12 / 0 | Pass |
| Edit and build 3 | `20261202T093712041-4B612AA6` | 170,151 | 134,528 | 35,623 | 475 | 23.703 | 10 / 0 | Pass |
| Edit and build 4 | `20261202T093735854-B3D6F045` | 206,616 | 136,064 | 70,552 | 482 | 23.828 | 14 / 0 | Pass |
| Long 1 | `20261202T094004815-E7A0036E` | 2,417,946 | 2,317,184 | 100,762 | 1,328 | 163.156 | 20 / 1 | Fail |
| Long 2 | `20261202T094227740-AF5B9FD2` | 2,223,511 | 2,093,312 | 130,199 | 992 | 131.547 | 15 / 0 | Fail |
| Long 3 | `20261202T094438610-0D770D17` | 2,223,843 | 2,125,696 | 98,147 | 928 | 129.344 | 15 / 0 | Fail |
| Long 4 | `20261202T094659066-EE3526A8` | 2,222,727 | 2,093,056 | 129,671 | 1,004 | 146.922 | 14 / 0 | Fail |

The text and tool-result follow-ups kept their first turn's thread ID in all four repeats. Each text continuation used 33,554 input tokens, including 33,152 cached. Each tool-result continuation used 33,750 input tokens, including 33,280 cached, and returned `42` without making a tool call. The first read turn failed the runner's exact reply assertion because the recorded answer included a progress message before `read`. All four long repeats recalled the allowed path, intended `47` and current `42` before the stress prompts. Each kept one thread through the first 45 Build turns, then started new threads for Inspect and the return to Build. Input and cached input for the first thread were 2,024,572 / 1,995,008, 1,980,046 / 1,919,360, 1,979,803 / 1,919,360 and 1,979,814 / 1,919,360, respectively. All four verified the unsaved `44` buffer and then passed the marker-preserving edit and targeted compile.

The long script's first file read failed exact reply scoring because the recorded answer included progress text before `42`. The first catalogue prompt in each repeat made a successful tool call and recorded progress text before `seen`. The remaining 40 prompts in each repeat returned `seen` without a fresh read. No compaction was observed. The existing image continuity evidence comes from the fixture test. This live run did not exercise an image follow-up.

The instrumented Grok pass above reported 43,283 input and 22,656 cached tokens for the text script, and 65,124 input and 44,288 cached for tool-result recall. The Codex rows show how the candidate behaves under the same short prompts with a different provider, runtime and cache history. A matched pre-reuse Codex IDE run and comparable catalogue stress runs remain part of item 5.1. These observations do not isolate a token saving from thread reuse.

## Live measurements for item 5.1

This Build conversation can edit and compile the target through the broker, but the offered tools cannot open and drive fresh IDE conversations across Codex, Grok and Claude, select their connection settings, or pilot the unsaved editor-buffer and compaction checks between their turns. A standalone Codex command cannot supply those observations. Windows executable lookup found Codex outside PATH, while PATH lookup found neither Claude nor Grok. The checked Claude native and desktop paths also yielded no executable. Runtime availability through a separately configured IDE connection remains unverified.

For item 5.1, a signed-in Lazarus operator runs the protocol above and records the provider traces and counters. The live acceptance evidence includes the matched IDE repeats, Claude control and long-conversation assertions. Include native Codex and Grok comparisons where the CLI, setup and counters are comparable. Item 1.1 records the source baseline and this protocol.

## Comparing completed runs

Compare short and long runs separately. For long runs retain per-turn continuation measurements before and after any observed compaction. Use `AssistantUsageTest`, `AssistantProviderTest`, `AssistantClaudeClientTest` and `AssistantAcceptanceTest` for fixture-level checks of usage, provider handling and build evidence. Their results are independent of live task measurements.

The Win64 folder compile passed for all five LazWorkflow packages with zero errors and warnings. Direct builds and runs with FPC 3.3.1 passed for `AssistantAcceptanceTest`, `AssistantProviderTest` and `AssistantClaudeClientTest`. The provider fixture build emitted one unreachable-code warning in `AssistantService.pas`. `AssistantUsageTest` did not run. The standalone build failed to link LCL widgetset registration symbols, and both retries with `-FaInterfaces` timed out (60 s and 180 s). No usage fixture result was captured. The broker test command is disabled for the folder target.

## Repeated tool results (item 3.2)

The largest repeated tool result in the instrumented Grok pass is `read_file` of `Tests/Fixtures/ChatGPT/build.txt`. The first catalogue trace returned lines 1–110 with revision `native:19`. That text was then replayed on later turns. Two of the 41 catalogue traces, `20261201T225418267` and `20261201T225600761`, reread the file within the turn. The other follow-ups that only needed `seen` did not. A `read_file` in those traces took 31 ms. Replaying the file on every later request costs more than one recovery read.

`run_compile` logs are smaller and are not retained as a job. `GLastCompileLog` keeps only the latest compile, so a second build replaces the earlier diagnostics. Those results stay in full. A path and line range is not used as a substitute: an edit can change the file, and a later read retires the edit gate. Recovery uses the retained snapshot for that revision. When the snapshot was not kept, the original result stays in the request.

History limits are unchanged. Live fetch counts and latency for a candidate run remain with item 5.1. No further prompts were sent in the instrumented conversation.

## Server-side continuation (item 3.3)

Checked against the current docs at `docs.grok.com` on this turn: [Generate text](https://docs.grok.com/developers/model-capabilities/text/generate-text.md), [Responses](https://docs.grok.com/developers/rest-api-reference/inference/responses.md), [Reasoning](https://docs.grok.com/developers/model-capabilities/text/reasoning.md), [What breaks caching](https://docs.grok.com/developers/advanced-api-usage/prompt-caching/multi-turn.md), and [Usage and pricing](https://docs.grok.com/developers/advanced-api-usage/prompt-caching/usage-and-pricing.md). `docs.x.ai/docs/guides/responses-api` returned 404 and redirected the index to `docs.grok.com`. No live continuation request was sent. `store:false` stays in `BuildResponsesRequestJson`.

Stateful continuation is the documented default. A Responses request that omits `store` keeps the input, reasoning, and model response on the server for 30 days. `previous_response_id` then continues that response by sending only the new input, not the earlier conversation. `instructions` cannot be sent with `previous_response_id`; the previous system prompt is reused. After 30 days the stored response is deleted. The cookbook example fails the run when that happens, and says to continue after 30 days by sending the local history and the encrypted thinking content. A stored response can also be deleted explicitly.

`store:false` is the documented way to keep that history local. The Responses builder already sends it. Chat Completions has no `store` field and no `previous_response_id`. The sampler sees `response.created` and does not keep `response.id`, so this runtime cannot continue a stored response even if one existed.

Reasoning continuity has two documented paths. With `store` left on, `previous_response_id` rehydrates the server copy, including reasoning. With local history, send every output item back, including reasoning items, and set `include: ["reasoning.encrypted_content"]`. `grok-4.7` returns that ciphertext on every Responses result whether or not `include` lists it. `store` decides whether the response can be continued by id; the ciphertext does not. Ciphertext from another team may be ignored with HTTP 200 and no field naming what was dropped. Altered ciphertext fails with HTTP 400. Chat Completions has no ciphertext field. This client already replays encrypted reasoning and function-call items in `input`, which is the local path.

Tool continuity on the stored path is the cookbook pattern: save the response id and the call id, then send only that call's output with `previous_response_id`. A crash after the tool runs but before the output is saved can repeat the tool unless the call id is an idempotency key. This client stores the tool result locally before the next round, so that gap is already closed without a server copy. A mode, skill, or plan change cannot ride `previous_response_id`, because the previous system prompt is locked in.

Usage accounting is not given a separate formula for `previous_response_id`. The published counters are unchanged: `input_tokens` includes `input_tokens_details.cached_tokens`, and cached tokens are billed at the reduced rate. The cache guide's multi-turn example is for resent messages, not for an id continuation, and shows `input_tokens` growing while `cached_tokens` covers the previous turn. The cookbook still adds each request's reported `usage.cost_usd`, including a continuation. The instrumented `store:false` runs already report those same counters. They are not evidence for an id-continuation saving.

A smaller body from id continuation would be a wire-size improvement only. It is also a retention change: prompts, tool results, and reasoning would be stored for 30 days, and a missing or expired id would fail until the client resent the local transcript. That is not adopted. Items 3.1 and 3.2 already reduce replay without storing the conversation. Any switch to `store:true` or `previous_response_id` needs a separate explicit decision before live testing or implementation.

## Grok prefix stability (item 3.1)

The instrumented pass in item 1.2 is the pre-change measurement. No further prompts were sent. Wall time and provider cost were not recorded for that pass, so those fields stay unavailable. Cached input is included in input. Uncached input is input minus cached input, and only where both counters were present.

Cold means the first request of a turn whose cache hit was 1,152 tokens. Warm means a later request in the same conversation that reused that prefix. A gap or a mode change returned the hit to 1,152, which is cache expiry or a configuration change, not a reshuffled tool list.

| Script | Round | Cache state | Input | Cached | Uncached | Output |
| --- | --- | --- | --- | --- | --- | --- |
| Text, turn 1 | 1 | Cold | 21,537 | 1,152 | 20,385 | 32 |
| Text, turn 2 | 1 | Warm | 21,746 | 21,504 | 242 | 53 |
| Read, turn 1 | 1 | Cold | 21,541 | 1,152 | 20,389 | 45 |
| Read, turn 1 | 2 | Warm | 21,681 | 21,504 | 177 | 19 |
| Read, turn 2 | 1 | Warm | 21,902 | 21,632 | 270 | 35 |
| Edit and compile | 1 | Cold | 21,552 | 1,152 | 20,400 | 301 |
| Edit and compile | 2–6 | Warm | 22,071 to 23,910 | 21,504 to 23,680 | 230 to 844 | 63 to 545 |
| Long, turn 3 after a gap | 1 | Cold again | 22,156 | 1,152 | 21,004 | 31 |
| Unsaved buffer after a mode change | 1 | Cold again | 118,774 | 1,152 | 117,622 | 141 |
| Unsaved buffer | 2 | Warm | 119,019 | 118,656 | 363 | 26 |

The two captured byte rows attribute the repeated wire. Skills are 57,959 bytes, tool schemas 22,968, instructions 8,697, and IDE context 810 on the first text request and 1,620 on the second. The second row's repeated count is 810, the earlier IDE block kept in order. History outside those blocks is 70 then 130 bytes. IDE context does not dominate, so a changed-fields continuation was not trialled. A full snapshot is still sent after trim or compaction, with the existing trim notice standing for the dropped turns.

The cold uncached cost is the stable prefix: the tagged skill body, then the tool schemas, then the instructions. Warm rounds cache that prefix and pay only the new tail. The inline skill is the authoritative tagged copy. `read_skill` remains the path for a catalogued skill that is not attached. It is available on a fresh turn, a continued turn and a recovered turn, because recovery rebuilds the same system prompt. The inline body was not removed. The catalog no longer invites a second load of a body that is already attached.

Live editor state and the current document path were in the system prefix. An editor or document switch could invalidate the cache without a mode, scope, skill or plan change. Those fields now stay on the current turn. The document path remains in that turn's directive. Retained messages, including the IDE snapshot they were sent with, keep their order.

## Final comparison for item 5.1

Candidate revision `725d3579561832a618dce8f93bcd67fda13818be`. The baseline revision `8f29e7563196b6f16002420deefccca7e3c969ba` still resolves. This comparison does not claim a token, cost, or latency saving. The live repeats the protocol requires were not run.

### Build and focused suite

The folder target compiled the five LazWorkflow packages for x86_64-win64-win32 with exit 0, zero errors and zero warnings. Cache state is unknown. The host is Win64, FPC 3.3.1, LCL 5.99.0.0. The active IDE project was not the compile target.

The focused checks run against that build:

| Check | Result |
| --- | --- |
| Offer snapshots, every mode, Grok, ChatGPT and Claude | Passed. `write_image` stays off without a drawing profile. Offers were not changed. |
| Capability registry, continuity and turn ownership | Passed. |
| Event order, late finish after cancel, and snapshot usage | Passed. |
| Shared dispatcher gates: out-of-scope write, denied approval, stale revision, fixture build cancel | Passed inside the offer-snapshot program. |
| Sampler request and usage fixtures | Two checks failed. `tool output does not grow an image part` and `completed fixture has no image part type`. These are fixture shape checks, not a matched task. They are not token evidence. |

Claude client resume and image-recall checks passed earlier in this work, before the shared dispatcher landed. They were not repeated against `725d3579`, so that pass is not a final-package result.

### Scoring held for a later operator session

The protocol still requires at least two cold/warm pairs per task and provider, interleaved where the cache can be compared, with failed calls and follow-up reads included in spend per successful task. Total input and output stay separate from cache discounts. The recorded baseline is one Grok pass plus one Codex thread-boundary check. It has no paired repeats, so variability is unknown and no tolerance was invented. A difference that cannot be separated from that unknown variation is inconclusive.

### Unavailable live evidence

A signed-in Lazarus operator did not run the cold and warm IDE repeats for Codex, Grok or Claude in this turn. The long-conversation compaction check and the unsaved-buffer check were not repeated. Comparable native Codex and Grok runs were not captured. The baseline already recorded that bare `codex`, `claude` and `grok` were not on PATH. Provider-reported cost, candidate wall time, and candidate usage counters are unavailable. The item 1.2 Grok rows remain the only request comparison, and they are pre-change measurements, not a candidate result.

Codex thread reuse is implemented and covered by the continuity checks. It has no matched IDE task row, so it is not a measured uncached-input improvement. Grok prefix stability is implemented. Its wire-size and cache effect were not re-measured after the change. Replay reduction and wire-size reduction are therefore recorded separately and are not a token-efficiency claim. `store:false` remains. Response-id continuation was assessed and not adopted.

### Line counts

Same method as the baseline: `git diff --numstat 4b825dc642cb6eb9a060e54bf8d69288fbee4904 725d3579561832a618dce8f93bcd67fda13818be -- "Source/LazAssistantTools/*.pas"`, summing added lines. Counts include comments and blank lines. There are still no tracked `.pp` or `.lpr` files under that directory.

| Count | Baseline `8f29e756` | Candidate `725d3579` | Change |
| --- | --- | --- | --- |
| Tracked Pascal units | 110 | 110 | 0 |
| Physical lines | 79,319 | 80,596 | +1,277 |
| `ProjectAssistantForm.pas` | 9,255 | 9,432 | +177 |

`git diff --shortstat 8f29e7563196b6f16002420deefccca7e3c969ba 725d3579561832a618dce8f93bcd67fda13818be -- "Source/LazAssistantTools/*.pas"` reports 21 files changed, 1,467 insertions and 190 deletions. The net +1,277 matches the inventory delta.

The growth is not a unification saving. Instrumentation and request accounting account for a large part of it: `AssistantActor.pas` +183, `AssistantEvents.pas` +94, `AssistantSampler.pas` +43, `AssistantService.pas` +31, `AssistantUsage.pas` +31, `AssistantTurnFinish.pas` +148, `AssistantExactReplace.pas` +100. Shared behaviour is smaller and still net positive: `ProjectAssistantForm.pas` +177, `AssistantToolBroker.pas` +91, `AssistantCodexRun.pas` +261, `AssistantCapabilities.pas` +57, `AssistantIDEWorkspace.pas` +14.

### Duplicate paths

Provider process creation remains in the adapters. `LaunchStoredCodexRun` and `LaunchStoredClaudeRun` still start those processes. What moved is the decision, not the native handle.

- Submission chrome for Grok, Codex and Claude now goes through `BeginSubmittedTurn`. The three copies of the display, lock and append sequence are gone.
- Continuity is `AssistantTurnContinuity`. Grok exports local history. Codex and Claude keep a runtime handle and recover with the bounded recap. Codex replacement still re-attaches stored pictures. Claude resume does not.
- Polling still has provider branches for native recovery. Ownership, a finish after cancel, and usage publication use one snapshot rule.
- On the IDE workspace, common broker tools call `DispatchAssistantTool` after the scope, approval, revision and cancel gates. `run_compile` and `run_tests` still own the asynchronous job. A test double does not use that dispatcher.

No candidate run regressed a matched task, because no candidate run was captured. Nothing was reverted. Unverified savings stay out of the conclusion. The token, cost and latency comparison is inconclusive until the operator records the cold and warm pairs.
