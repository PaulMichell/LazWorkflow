# Interactive turn adapters and Win64 acceptance

## Contract

Register backend metadata with RegisterAssistantBackend and the matching factory with RegisterAssistantTurnFactory. The form selects a backend ID. The coordinator creates a fresh adapter per attempt with an event sink and a run-scoped tool channel. Use TAssistantTurnRequest.Snapshot to retain the prepared input, including its run ID, model, mode, instructions, attachments and allowed tools. Keep display text separate from model input. Send the current prompt once. Use fresh input or a recap only when the continuity policy calls for it.

Publish ordered events with the original run ID. Route tool requests through the supplied channel with their call IDs and return text and media to the matching request. Provider schemas belong in AssistantToolWire. The IDE gateway owns authorization. See [tool policy](AssistantToolPolicy.md). Chat has no IDE tools. Inspect permits reads. Document and Plan limit writes to Markdown. Build permits project operations subject to the target, offered tools and approval.

Gate resume and steering on capabilities. Share the retry budget with the coordinator. Mark uncertain transport outcomes and dispatched tools unsafe for replay. Finish once with content, usage and fault state. The coordinator rejects stale callbacks, revokes access and cancels approvals. The IDE host records the turn with trace and plan metadata when HostRecordsTurn is set. Standalone coordinators write their own row. On shutdown detach the observer and close the coordinator before releasing the host.

## Provider differences

| Backend | Prompt and continuity | Tools and attachments |
| --- | --- | --- |
| Grok | Responses stream with local history and compaction | Function results continue the exchange. User images use data URIs. Supports subagents and web search. |
| ChatGPT (codex) | Codex app-server handshake and compatible thread reuse | Dynamic calls correlate by call ID. Images use localImage. Disconnect after a tool prevents replay. |
| Claude | Prompt file for a fresh process, streamed input and saved session resume | Tool turns get a fresh MCP listener and credentials. Compatible tool-free turns may reuse a process. Image input uses content blocks. |

All three advertise image input and steering. Check AssistantCapabilityDelivered for the active backend before offering optional features. Runtime availability and connection settings can further restrict an offer.

## Win64 results, 13 December 2026

All six folder packages rebuilt successfully with FPC 3.3.1. The following tests under Tests were compiled directly with the installed FPC and Lazarus units and run from the repository root. Binaries and compiler outputs were kept in Temporary/Middleware31.

| Fixture | Chat | Inspect | Document | Plan | Build |
| --- | --- | --- | --- | --- | --- |
| AssistantGrokTurnTest | Pass | Pass | Pass | Pass | Pass |
| AssistantCodexClientTest | Pass | Pass | Pass | Pass | Pass |
| AssistantClaudeTurnTest | Pass | Pass | Pass | Pass | Pass |

Each cell exercises a successful adapter turn, single current prompt and single completion. Grok and Claude run through the coordinator. Codex uses the registered adapter directly with representative dynamic tools. The following complementary checks passed separately. Failure scenarios and image cases were not repeated in every cell.

- AssistantOfferSnapshotTest, AssistantToolGatewayTest, AssistantHarnessTest and AssistantCapabilityTest cover mode offers, scope, denied calls, approvals, prompt assembly and provider differences.
- AssistantImagesTest, AssistantSamplerTest, AssistantClaudeClientTest and the Codex client fixture cover image storage and wire formats. The sampler checks call identity and plain tool content independently of JSON key order and excludes the descriptive observation from payload scanning.
- Provider fixtures cover multi-tool results, interrupted streams, bounded retries, thread and session recovery, unsafe replay and cleanup.
- AssistantProviderTest, AssistantTurnContractsTest and AssistantTurnCoordinatorTest cover switching, request snapshots, transcript order, duplicate completion, stale callbacks and shutdown. The shutdown fixture destroys the coordinator with completion pending, delivers late output and checks one cancelled row with no observer callback.

## Live coverage

An authenticated ChatGPT session returned MATRIX_OK through an ephemeral read-only Codex CLI invocation with no tools requested. This checks account access only. No authenticated Claude or Grok runtime was available through the test environment. The installed IDE package and a full interactive Lazarus shutdown were not exercised. For manual verification in a disposable IDE profile, switch connections between turns, close Lazarus during streaming and during approval, then reopen the conversation. Check for one terminal row, no late writes and no remaining child process or listener.

## Rollback

Stop active turns, close the test IDE and preserve the conversation store and local changes. In a clean maintenance branch revert the form cutover with `git revert 6187517a`. This restores the previous dispatch paths while retaining the provider wrappers and policy gateway. Resolve any later dependencies before deploying. Rebuild the six packages and the IDE against the same Lazarus profile, restart and verify one turn, a follow-up and cancellation per available connection. Keep existing approvals and target restrictions enabled. To restore the cutover, revert the rollback commit and rerun the matrix.
