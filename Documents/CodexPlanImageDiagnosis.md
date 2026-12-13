# Codex image output in Plan mode

## First failure

On Win64 the selected managed ChatGPT profile used gpt-6.3-astra and a saved codex.exe. Both AssistantConnections and AssistantCodexClient resolved the same executable and reported `codex-cli 0.177.4`. Authentication succeeded. There was no version discrepancy.

The first failing capability check is local. AssistantConnections.AssistantBackendCanDraw has a nonempty runtime and a successful version read, but AssistantCodexQualification.CodexVersionOffersImageGeneration accepts only the literal `codex-cli 0.167.0-alpha.3.2`. It returns false for the selected release. This predicate examines neither the account nor the model.

AssistantSettingsForm disables and unchecks image output when CanDraw is false (451–453) and sets Item.ImageOutput to false when storing that connection (741–742). The saved flag was already false. The audit did not change it or determine who last saved it. For a turn with that saved state, ActiveProfileImageOutput short-circuits on the flag before the version check. Enabling the flag alone would still fail the version check.

## Plan trace

1. Plan passes the mode test in AssistantConnections.AssistantTurnOffersImageOutput. The profile test fails. AssistantTools.BuildAssistantToolsJsonForSession omits `write_image` from the catalogue used by AssistantIDEGateway.
2. AssistantTurnCoordinator.Start also requires the static Codex `acImageOutput` capability for the prompt and filters gated tool specs against that same capability (328–351). It was false. AssistantToolSpecs marks `write_image` as gated in Document, Plan and Build. Even with a qualified version and enabled profile, this independent filter would drop the tool.
3. AssistantHarness.BuildSystemPrompt (516–519) included AssistantCannotWriteImagesLine instead of the image-output instructions. The OpenAI dynamic list contained 16 tools and no `write_image`.
4. AssistantCodexClient.StartThread (556–559) would reject an explicitly offered `write_image` on this version before sending the request. With the actual list, the managed app-server accepted the thread. A text-only turn asking whether the tool was offered completed with NO. The outgoing list establishes the omission independently of the model's answer.

## What this establishes

The integration withheld the project save operation before the provider could use it. In AssistantCodexRun, an approved `write_image` call reserves a destination. Native generation is separate. AssistantCodexClient correlates a subsequent imageGeneration item with the pending reservation. The ccImages checks cover localImage input and inputImage tool replies. They do not establish native generation support. Neither the negative harness instruction nor the model's answer proves that this account and model lack native generation. No generation, reservation or image write was requested.

## Repeat the observation

Build Tests/AssistantCodexProbe.lpr with the assistant test unit paths and compiler outputs under Temporary. From the repository root run `AssistantCodexProbe --plan-audit "<Lazarus primary config directory>"` with the saved Codex connection selected. This explicit diagnostic uses the existing managed home, sends one authenticated text turn and refuses any dynamic call. It uses an empty working directory under Temporary, no selected skills and no project content. It reads the saved profile, builds the Plan harness and catalogue, mirrors the coordinator's tool filters and uses the actual client for isolation, thread startup and the response. It does not drive the IDE settings UI. The report excludes account identifiers, credentials, raw frames and image data.
