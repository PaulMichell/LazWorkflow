# Lazarus tool policy

## Run and call ownership

The host creates one AssistantToolGateway grant per run from its selected target identity, mode, write scope and launch catalogue. AssistantToolWire renders the provider schemas and reads names back from the trusted catalogue. The model supplies the call ID, name and arguments. Arguments cannot select the mode, target or run. A tool must be advertised and allowed by the run. Chat grants no Lazarus tools.

Submit checks the run and target, reserves the call ID under a lock, then checks scope, name and object arguments against AssistantToolSpecs. The lock is released before any prompt, callback or IDE work. A duplicate ID cannot change the arguments and try again, even after a denial. Argument checks cover required fields and top-level types. Executors still own semantic checks such as paths, revision tokens, subcommands and command limits. A new valid call ID denotes a new request. The ledger does not deduplicate by content across turns.

## Execution paths

| Caller | Admission and scheduling | Approval and effect |
| --- | --- | --- |
| Grok | AssistantActor uses the launch mode and catalogue. IDE operations keep the cancellable main-thread queue. Worker-safe operations stay on the actor. Spawn requests enter the same gate before using the child pool. | A handled remote approval is consumed once. ExecuteAssistantToolForMode checks the grant, preflight and target again before dispatch. Queued work holds the original grant through cancellation or detach. |
| Codex | AssistantCodexRun.ServiceOneTool handles dynamic calls on the IDE thread. A retained thread gets a fresh grant and broker run ID on the next turn. | Preflight precedes the summary prompt. A successful decision is rechecked and passed to the executor without a second prompt. Image destination reservation is separate from native generation. The returned image is checked against the reserved target before saving. |
| Claude | AssistantMCPProtocol uses the tool-use ID or JSON-RPC request ID. AssistantMCPBridge carries that ID and the captured run to ExecuteCall, queuing off-thread requests. Internal command polls have distinct IDs and stay bound to the original run. | The broker prepares change and revision details before asking. It restores the outer approval ID after nested IDE calls and rechecks workspace identity after approval. Shared bodies use DispatchCommon without recursively invoking the approval wrapper. |

The broker owns editor snapshots, change sets, rename previews and asynchronous jobs. Native file edits retain their revision checks. Approval is separate from access. An automatic approval setting does not expand the offer. Tool errors and image references remain separate from the text reply until each adapter encodes its result.

## Managed runtime limits

* Codex uses a dedicated profile with a read-only sandbox and shell tool disabled. AssistantCodexWire requests the Lazarus permission profile. AssistantCodexClient checks provider, on-request approval, read-only sandbox and disabled sandbox network access on thread start. It declines native command and file-change approval requests. The sandbox covers runtime operations. Authorised Lazarus tools execute in the IDE process.
* AssistantClaudeClient passes an empty native tool list in Chat. Other modes enable Read, Grep and Glob alongside the named Lazarus MCP server with strict MCP configuration. Native Bash, Edit and Write are omitted. The MCP allow list lets requests reach the broker. It cannot grant a Lazarus write. Native reads can bypass IDE target filtering, revision tracking and tool logging. Their reach depends on Claude Code and OS permissions.
* Neither runtime routes all native activity through Lazarus. The gateway cannot attest to provider internals, restrict model networking or independently sandbox the host. Runtime settings and advertised permissions must be checked again when client versions change.

## Verification

AssistantToolGatewayTest exercises OpenAI function, Responses, Codex and MCP offers against disposable folders. It checks reads, malformed arguments, denied writes, changed targets, cancellation during approval, stale runs and duplicate calls with different arguments. AssistantMCPBridgeTest covers the queue, command polling, images and revisions. AssistantMCPApprovalTest holds a real listener call across a simulated modal approval and checks a nested read and a single edit. AssistantCodexGateTest and AssistantApprovalIdTest check preflight, approval identity and summaries. These are offline checks.
