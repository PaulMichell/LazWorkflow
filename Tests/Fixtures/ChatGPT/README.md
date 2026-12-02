# ChatGPT offer snapshots

`inspect.txt`, `document.txt`, `plan.txt`, `build.txt` and `chat.txt` are the tool names a ChatGPT turn is offered and the developer text actually attached, for each conversation mode. `Tests/AssistantOfferSnapshotTest.lpr` compares them. A catalogue or prompt change fails until the file is updated on purpose.

The names are the Codex dynamic-tool names, after `CodexDynamicToolsFromCatalogue`. The fixture has no saved profile, so image output is off. OS, project root and compiler lines are placeholders. Live editor state is not in the prefix. OpenAI-compatible has no snapshot.
