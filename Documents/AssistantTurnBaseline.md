# Interactive turn baseline · 13 December 2026

Item 3.1 records the Win64 working tree at 15c70ff4 with existing local edits to AssistantCodexProfile, AssistantCodexQualification and AssistantCodexSchema. Source references below are relative to Source/LazAssistantTools. The dispatch trace comes from code inspection. The protocol results come from offline fixtures.

## Entry points and prompt ownership

* ProjectAssistantForm.SendActionExecute (7045) routes idle input through SubmitUserText to SubmitUserTextEx (6095). The latter separates the visible label from API text, handles staging versus sending and selects Claude, Codex or the local stream. Fix requests and remote sends can enter here too. A later idle send repeats this choice.
* During a send, steering belongs to the current turn. Follow SendActionExecute, SteerQueuedText and RemoteSteer (9300). Check availability and transport wait first. Codex uses run.Steer and NoteDirectSteer, Claude uses ClaudeSteer, Grok queues input through AssistantClient.EnqueueSteer. Rejected input must not appear as a successful new turn.
* SubmitReviewRequest (around 7300) has a second dispatch. Managed clients reuse their start methods. The local path adds the review API text directly and starts StreamToken. Preserve the distinction between the review label and compiler output.
* AssistantPlanRunHost.Seam_ContinueRunPlan (386) handles item selection and context rollover. Seam_BuildWorkOnSelectedPackage (846) passes plan path, parent, title, status, section body and continuation flag to BuildWorkPrompt, then calls SubmitUserText. RemoteWorkOnPlan (9483) also submits the work prompt. The form owns tracking and the stall timer. Finish saves the resume index on error, checks Build completion, clears tracking and releases sending before scheduling ContinueRunPlan. Transient network errors with open work arm the reconnect wait. Other errors can end the run with a report. Git completion requires a committed plan update.
* AssistantHarness.BuildSystemPrompt (473) owns the Chat restriction or mode overlay, image availability, skill bodies including tagged skills and project rules. AssistantService installs the Grok system prompt. CodexDeveloperInstructions supplies the thread instructions. ClaudeHarnessPrompt supplies the Claude system prompt via file with delivery tracked by session. Tool definitions come from AssistantToolSpecs and AssistantToolWire.
* The form applies AssistantImageModelText to ordinary submissions. BuildSubmitApiText (6009) prepends Plan or Document directives with the destination and image offer. It appends optional non-Chat IDE context, choosing full or light using stored conversation count. AssistantRecap supplies transport history separately. BeginSubmittedTurn (3443) sets visible user text and estimated context. RevealSubmittedPrompt exposes the pending turn.

## Runtime boundaries

| Path | First send and subsequent input | Recovery before settlement |
| --- | --- | --- |
| Grok | AssistantClient.AddUserMessage stores text and image references. AssistantService.StartStream runs AssistantActor. Local history, SSE parsing, tool execution and result rounds remain local. | AssistantActor.DoHttpRound handles rate and credit waits and classified retries. Tool faults have their own last-action decision. There is no unconditional whole-turn replay after a read failure. |
| Codex | StartCodexReply (3476) builds a recap with available prior images for a new thread. A matching binding uses BeginNextTurn with current input and images only. AssistantClient history is a local copy. The app-server owns the thread and requests dynamic tools. | PollTurn checks identity and replaces a rejected continuation only through CodexReplaceRejectedContinuation with pre-start, replay safety and cancellation facts. Finish can queue ContinueCodexAfterFinish within the cap for unfinished work. Use the retained thread or rebuild with tool recap and continuation instructions before recording a final row. |
| Claude | StartClaudeReply (3613) loads a keyed session. Matching sessions resume with current input. New sessions get a bounded recap. ApplyClaudePlanItemSession can override both for one work item. Claude Code owns history and calls the MCP bridge and broker. | PollTurn checks replay safety and the fresh-retry flag for missing sessions. A replacement plan session uses the item submission, ordinary recovery rebuilds the recap. Transport retries are capped. Successful sessions save their key and ID. Release the item session when its scope ends. |

## Transcript and terminal ownership

1. Grok queues cumulative content and thinking to StreamToken on the main thread. Progress strings change phase or recovery text. The final active snapshot precedes FinishAssistantReply. Managed runs expose snapshots, usage and event batches to PollTurn (3833). ApplyAssistantSnapshots replaces live text. ApplyTurnEvents feeds the trace. A provider completion can still trigger recovery.
2. FinishAssistantReply (5643) can defer a dropped transport and retain or release managed runs. AssistantFinishIsLate guards duplicate completion. AssistantTurnFinish classifies finish facts. After continuation decisions the form settles content, thinking, usage and trace, calls RecordCurrentTurn, handles plan persistence, refreshes history and persists the session. AssistantSessionObserve updates the mirror and error/status observers. Provider terminal packets alone do not insert conversation rows.
3. StopActionExecute routes to StopStream (5936). Request tool stop, flag cancellation, cancel managed runs and broker, request local cancellation and drain queued callbacks. The form keeps partial snapshots, closes the trace, records cancellation, unlocks input, persists, ends an active plan with preUserStop and signals transcript, error and status. Late callbacks must not commit again.
4. Destroy (1029) disables timers, releases the stall watch and usage refresh, removes async callbacks and event listeners, detaches stream callbacks, releases Codex and Claude before freeing broker and workspace, cancels the local stream and persists state. Teardown owns resource release without requiring another visible terminal message.

## Sanitised replay baseline

Reuse the checked-in synthetic messages and recorded test requests below. No account, project prompt or live provider capture is needed. Build each Tests program from the repository root with FPC 3.3.1, -gl -Cr -Co, the source paths in RunAssistantTests.AddUnitFlags, matching Lazarus Win32 widgetset units and a fresh output directory under Temporary for -FU and -FE. Run each executable from the root. The configured test command was disabled and InstantFPC could not resolve FPC on PATH, so these runs used the compiler directly. An initial shared Temporary build encountered stale LazClasses units. Isolated output resolved that conflict.

| Fixture and replay target | Observed outcome |
| --- | --- |
| AssistantSamplerTest.lpr, SSE lines 137–139 | Deltas “The ” and “answer.” followed by response.completed. Content, reasoning, fragmented tool calls and snapshot replacement passed. Program exited 1 with the two failures below. |
| AssistantCodexClientTest.lpr, fake JSON-RPC peer around 182–199 | Synthetic thread-1 and turn IDs, turn/start body comparisons with and without effort, turn/completed and isolation checks passed. Exit 0. |
| AssistantClaudeClientTest.lpr, stream result records around 200 and 363 | Synthetic success result, usage present and absent, retained answer and subsequent session resume passed. Exit 0. |
| AssistantMCPProtocolTest.lpr, recorded exchange around 176–229 | Initialisation, catalogue and tools/call passed. Request ID preserved, tool_use ID and arguments reached one executor call and text returned. Invalid requests produced protocol errors. Exit 0. |
| AssistantCapabilityTest.lpr, expectations 39–75 | Registry checks passed. Exit 0. |

Existing sampler failures were “tool output does not grow an image part” (721, literal tool message substring) and “completed fixture has no image part type” (613, observed text check). These assertions alone do not establish that an image was emitted. Keep both checks intact.

The registry marks harness, skills, todos, image input, steering and effort native across all three. Grok also marks subagents, image output, search, phone approval, compaction and JSONL events native. Grok and Codex mark account usage native. Claude marks revision edits and async work native. Runtime offers still depend on the connection and mode. The registry alone cannot establish Codex image availability.

Packages/LazAssistantTools.lpk compiled with zero errors and warnings. Live account behaviour, IDE rendering, cancellation races and plan progression were not exercised interactively.
