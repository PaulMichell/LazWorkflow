# Package declaration audit, 14 December 2026

## Scope and method

Win64, FPC 3.3.1, Lazarus 5.99. The six package manifests have no named Debug and Release profiles. Clean builds used the package search paths and explicit Debug (`-dDEBUG -gl -O-`) and Release (`-dRELEASE -g- -O2`) flags. Both used `-B`. After the IDE truncated long logs, focused FPC rebuilds used Lazarus-generated package parameters and filtered unrelated diagnostics. Counts cover unused locals, local constants and assigned-only locals (5025, 5028 and 5027). Both configurations produced the same counts.

| Package | Before | After |
| --- | ---: | ---: |
| SpellingControls | 0 | 0 |
| LazStyledText | 0 | 0 |
| LazWorkflowCommon | 3 | 3 |
| LazRepositoryTools | 6 | 5 |
| LazAssistantTools | 17 | 1 |
| LazAssistantMonitor | 4 | 2 |

The review checked Pascal scopes and conditional branches, includes, form and action bindings, package registration, initialization and tests. Routine locals are inaccessible to external callers and streaming. Implementation constants were checked by name across the tree. Unused parameters and unit imports were excluded because callbacks, overrides and initialization can depend on them. No public signatures, streamed members or registration hooks changed.

## Removed

- AssistantToolBroker had twelve unused schema and description constants for form components, deletion, rename, adding a unit, reading a section, listing plans and setting the active plan. AssistantToolSpecs supplies the live definitions.
- ProjectAssistantForm had no reader for ClaudeKeepIdleMs.
- SkillIsEnumerated.I, ToolAddUnitToProject.Path and TAssistantActor.DoHttpRound.Svc had no uses in their own scopes. The JSON key 'path' remains in the checked resolver.
- AssistantMonitorServer had unused Hello and CapabilityIndex locals. The hello route passes Capabilities to MonitorHelloJson.
- TGitDiffView.ParseDiffIntoTree wrote only Boolean literals to InFile and never read it. RegisterClass still registers the view.

## Retained and possible callers

- SafeFileAccess.PublishNewText reads NewTextMaxBytes, NewTextMaxPathBytes and NewTextMaxDepth on Unix. Windows omits that branch.
- TAttemptSink.Drain holds KeepAlive across delivery because the terminal callback can release the coordinator's last reference.
- WriteLittleEndian and WriteMonitorGzip pass Bytes and Header to TStream.WriteBuffer as untyped buffers.
- TGitDiffView reads DiffEditor.Lines into LineText in RebuildVisualHunkStarts, SelectChangeLinesInRange, EditMouseDown, EditMouseUp and ToggleHunkSelectionAtLine. The reads could trigger editor access or bounds checks. Removing them needs separate behaviour verification.

## Validation

All twelve final builds passed. The default Lazarus rebuild completed with 19 warnings. AssistantMonitorFixtureTest passed. AssistantOfferSnapshotTest reported four plan prompt mismatches across Grok, ChatGPT and both Claude configurations. Captures include the status transition rule from unchanged AssistantPlan.pas around line 883, absent from the golden files. Fixtures and prompt behaviour were left unchanged. Unix and macOS builds and interactive editor behaviour were not exercised.
