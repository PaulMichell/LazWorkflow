# LazWorkflow

**AI-assisted Pascal programming inside the Lazarus IDE.**

LazWorkflow is a set of Lazarus packages that put an AI coding assistant and a full Git client inside the IDE you
already use. The assistant does more than chat. It reads your units, finds declarations through CodeTools, edits files,
adds components to forms, compiles with the IDE's own build, runs your tests, and works through a written plan one item
at a time. Edits that need your approval wait for you.

If you write Object Pascal and want to try AI-assisted development without moving to VS Code or giving up the LCL form
designer, this project is for you.

![The Project Assistant running a plan inside Lazarus](Documents/AssistantPlanRun.png)

*The Project Assistant in Build mode, part way through a plan. The conversation and tool calls are on the left. The plan
on the right tracks each item as Not Started, In Progress, Incomplete, Blocked or Complete.*

Only the item currently being worked on shows **In Progress**. When you press Stop, an error interrupts work, or the turn ends, any item still in progress becomes **Incomplete**. The desktop and phone show it on a pastel yellow ground, with the same text colour as **Not Started**. Run Plan resumes incomplete items before starting new ones.

## Why use an assistant inside Lazarus?

General AI coding tools know little about Lazarus. They cannot see your `.lpi`, they do not know which units the IDE has
open, they cannot keep an `.lfm` in step with its `.pas`, and they guess at whether the code compiles. LazWorkflow gives
the model the same view of the project that you have:

- **The IDE's own build.** The assistant compiles through Lazarus and reads the compiler messages, so it can fix its own
  errors before it reports that the work is done.
- **CodeTools navigation.** `find_declaration`, `find_references` and `symbol_context` use the IDE's parser, not text
  search, so the model can follow a symbol across units and packages.
- **Form-aware editing.** `ensure_form_component` and `add_unit_to_project` change forms and projects the way the IDE
  would, keeping the streamed fields and the `.lfm` object tree in step.
- **Live editor context.** Each message can include the active editor and the project file list, so you can ask about
  "this procedure" without pasting it in.
- **Your own house style.** Skills are Markdown documents that you write, such as a Pascal style guide or a review
  checklist. You choose which skills are sent in which mode.

## What is included

| Package | What it gives you |
|---|---|
| **LazAssistantTools** | The Project Assistant: chat, plans, tasks, tool approvals, live Markdown windows, and compiler integration. |
| **LazRepositoryTools** | Git inside the IDE: commit history graph, diffs, staging, push and pull, remotes, clone, init and `.gitignore`. |
| **LazAssistantMonitor** | A remote monitor. Follow and steer a running assistant turn from your phone over the local network. |
| **LazStyledText** | Styled edit, memo and virtual-list controls with a compact Markdown loader. You can use these in your own applications. |
| **SpellingControls** | Spell-check memo and engines (Hunspell, Aspell, Windows) for ordinary LCL applications. No IDE dependency. |
| **LazWorkflowCommon** | Shared foundation: event bus, logging, and UI helpers. |
| **LazWorkflowSpeech** | Optional. Dictation into the assistant prompt and the commit message: adds the **Dictate** buttons and the Speech page of the assistant settings. Needs SpeechInput. |
| **SpeechInput** | Optional. On-device speech input for ordinary applications: microphone capture, engines for Vosk and sherpa-onnx, and an optional second pass with sherpa-onnx or whisper.cpp. The libraries and speech models are not included. No IDE dependency. |

### Project Assistant

- **Several model providers.** You set up one or more connections and choose one for each chat:
  - **Grok** (xAI), signed in with a SuperGrok or X Premium account, with live search and citations. The status bar
    shows the weekly credit pool as **Credits used: N%**, the same caption as Grok Build. Click it for the limit and
    reset. The phone shows the same caption.
  - **ChatGPT**, through the Codex app, using your ChatGPT account. When that connection can draw, it can save a still
    image into the project.
  - **Claude**, through the installed Claude Code program on your Claude subscription. Lazarus tools are offered to
    Claude Code through a built-in MCP broker, so edits, builds and Git still go through the IDE and its approval
    dialogs. Credits for Claude come from a running turn, not from a separate read.
  - **OpenRouter**, with a model catalogue and the credit balance, over the chat completions API. Tick *May Draw
    Images* and choose one of its image models to let it save a still image into the project.
  - **Generic Endpoint**, any `/v1/chat/completions` compatible server, including a local model server.
    HTTP is allowed for `localhost`, `127.0.0.1` and `[::1]`. Any other HTTP address asks before it is saved, because
    the API key and prompts are not encrypted.
- **Modes that match how you work.** Chat, Inspect, Document, Plan and Build. Each mode gives the model a different set
  of tools. Inspect can read but not change anything. Build can edit, compile and run.
- **Plans you can read.** In Plan mode the assistant writes a Markdown plan into `Documents/`, with numbered sections,
  items and acceptance checks. *Run Plan* then works through it item by item and records progress in the plan file, so
  you can stop, review or edit the plan, and continue later.
- **Approval you control.** Choose for each connection whether to ask before each write or compile, auto-approve
  project tools, or never ask. Requests appear as ordinary IDE dialogs.
- **Subagents.** The assistant can hand work to focused helpers: Explore, Plan, General, and Pascal-specific Naming,
  Structure and Review agents.
- **Recovery.** Credit limits, dropped connections and context limits are handled with retries, automatic continuation
  and auto-compaction. A plan can continue in a new chat when the context fills up.
- **Named connections.** A new connection takes the selected model's name. Clearing the name restores that automatic
  name. A name you type is kept until you clear it. Two connections can share a model and still be told apart.
- **Who said what.** A prompt you type is titled **User**. A prompt the assistant writes, including a plan step, is
  titled **Assistant** and keeps the same card. A reply is titled with the connection name used for that turn, so
  switching or renaming a connection does not rewrite older replies. Chats are listed newest first and titled from
  their first turn.
- **Readable output.** Conversations, thinking and tool calls are drawn with the LazStyledText controls: Markdown,
  tables and syntax-highlighted code, at the IDE's editor font size or your own.

### Repository Manager

![The Repository Manager showing commit history and a diff](Documents/RepositoryManager.png)

A Git client built for Lazarus: a commit graph with branches and merges, history, files and changes views, a
syntax-highlighted diff, and the everyday commands (push, pull, fetch, amend, checkout, remotes). It is useful by itself,
and especially useful for reviewing what the assistant has just changed before you commit it.

### Assistant Monitor

<img src="Documents/AssistantPlanRunApp.png" alt="The Assistant Monitor phone app following a plan run" width="270" align="right">

Long plan runs do not need you at the desk. The monitor pairs the IDE with an Android phone app over your local network
using TLS and a one-time pairing code. From the phone you can follow the conversation and the plan as they update,
approve tool calls, send a message, or stop the turn. An approval that arrives while the phone is in the background
posts a heads-up. The plan rows stay visible if the link drops. The side menu can hide thinking and tool calls, and a
**New** chip brings you back when you have scrolled away from new text. If the phone sleeps, unlocking it reconnects
to the saved desktop. You do not need to restart the app.

The phone app is in `Source/KotlinMonitorApp/`. The phone never calls a model and never runs a tool; everything still
happens in the IDE.

<br clear="right">

## Getting started

### Requirements

- Lazarus and Free Pascal. The project is developed against Lazarus `main` and FPC 3.3.1.
- Git on your `PATH`, for the Repository Manager.
- At least one model account: a Grok account, a ChatGPT account with the Codex app installed, a Claude subscription with
  Claude Code installed, an OpenRouter key, or a Generic Endpoint.

### Install the packages

1. Clone the repository:

   ```sh
   git clone https://github.com/PaulMichell/LazWorkflow.git
   ```

2. In Lazarus, open each package from `Packages/` with *Package → Open Package File (.lpk)* and choose
   *Use → Install*, in this order:

   1. `Packages/SpellingControls.lpk`
   2. `Packages/LazStyledText.lpk`
   3. `Packages/LazWorkflowCommon.lpk`
   4. `Packages/LazRepositoryTools.lpk`
   5. `Packages/LazAssistantTools.lpk`
   6. `Packages/LazAssistantMonitor.lpk` (optional, for the phone monitor)
   7. `Packages/SpeechInput.lpk` and then `Packages/LazWorkflowSpeech.lpk` (optional, for dictation)

3. Rebuild the IDE when asked. After any later change to a package, rebuild with *Tools → Build Lazarus* to see it.

### Add dictation (optional)

Nothing else needs the two speech packages. Without them there are no Dictate buttons and no Speech settings page.

1. Install `SpeechInput.lpk` and `LazWorkflowSpeech.lpk`, and rebuild the IDE.
2. Install PortAudio, which records from the microphone. On Debian and Ubuntu, run `sudo apt install libportaudio2`. On other
   Linux systems, use the package manager. On 64-bit Windows and on macOS, skip this step, because the next one does it.
3. Open the Speech page of the assistant settings, choose an engine, a model and, if you want one, a second pass. The usual engine
   is [Vosk](https://alphacephei.com/vosk/). Then choose *Install…*. It shows what it will download and asks first. Then it
   installs the parts you chose and tests them. You do not need to restart the IDE. The button works on Linux and Windows with a
   64-bit Intel or AMD processor, and on macOS. On macOS, whisper.cpp needs version 13.3 or later.
4. On macOS, choose *Tools → Build Lazarus* once more after the speech packages are installed, and start Lazarus again. See
   [The microphone on macOS](#the-microphone-on-macos).

There are two Vosk models: a small one (41 MB) and a larger, more accurate one (131 MB). Both are for US English.

#### Other languages

To dictate in another language, choose *sherpa-onnx* as the engine on the Speech page, with the Parakeet Ultra model. Its authors
list 25 languages, and it finds the language by itself. The words appear about once a second instead of at once, and are settled
when you pause, with punctuation. Vosk is not needed then, and there is no second pass. The engine and the second pass below share
the same sherpa-onnx library and models, so nothing is downloaded twice.

#### Better text with a second pass (optional)

Vosk shows the words as you speak. With a second pass, a slower and more accurate recogniser listens to each sentence again when
you pause, and replaces Vosk's words with its own, with punctuation. If it fails, Vosk's words stay. It is off until you choose a
recogniser on the Speech page:

| Recogniser | Model | Download | Licence | Languages |
|---|---|---|---|---|
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) | Parakeet Ultra (recommended) | 672 MB | CC BY 4.0 | 25 |
| | Parakeet v2 | 661 MB | CC BY 4.0 | English |
| | Moonshine base | 287 MB | MIT | English |
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp) | Small English (recommended) | 190 MB | MIT | English |
| | Base English | 60 MB | MIT | English |
| | Large turbo | 574 MB | MIT | 99 |

Large turbo needs a fast computer. For whisper.cpp you can also list names and terms to expect. On Linux it needs the GNU OpenMP
library, which most systems have; on Debian and Ubuntu it is `libgomp1`. On Windows it needs the
[Microsoft Visual C++ Redistributable](https://aka.ms/vs/17/release/vc_redist.x64.exe) for x64, which many programs install. The
other recognisers do not need it. On a Mac with an Intel processor, whisper.cpp does not use the graphics card.

Only the tested library versions are accepted: sherpa-onnx 2.0.4 and whisper.cpp 1.9.6. The Speech page has fields for a library
or a model that you keep somewhere else.

#### The microphone on macOS

macOS lets a program use the microphone only if the program's `Info.plist` says what for. The file in `lazarus.app` does not, so
`LazWorkflowSpeech` adds the text (`NSMicrophoneUsageDescription`) each time you choose *Tools → Build Lazarus*. It changes nothing
else in the file. The IDE that you are running must already have the package for this, which is why a new installation needs a second
build. If an update of the Lazarus sources takes the text out again, the next build puts it back. Until the text is there, the
*Dictate* buttons are disabled and give the reason.

macOS asks for your permission when you first dictate. If you refused, allow Lazarus in *System Settings → Privacy & Security →
Microphone* and start it again. Start Lazarus from `lazarus.app`: when it is started from a terminal, macOS asks about the terminal.

#### Installing Vosk by hand

Instead of step 3:

1. Make a folder named `speech` inside your Lazarus configuration folder (`~/.lazarus/speech` on Linux).
2. Download the Vosk library and put `libvosk.so` directly in the `speech` folder, not in a subfolder. On Windows, put
   `libvosk.dll` there with the other DLLs from the same download, and a 64-bit PortAudio DLL. On macOS, put `libvosk.dylib` and
   `libportaudio.dylib` there. A file that a browser downloaded may be blocked by macOS until you allow it in *System Settings →
   Privacy & Security*; files from the *Install…* button are not marked in that way.
3. Download one Vosk model and unpack it into its own subfolder of `speech`.
4. Choose *Test* on the Speech page to check that the engine loads. You can also choose other places for the library and the
   model there.

The *Dictate* buttons are disabled while the chosen engine, its model or PortAudio is missing. Point at the text beside the
button to see the reason. The check is repeated when you use the Speech page.

Speech is recognised on your computer. Sound is never saved or sent anywhere. Dictation has been
tried in the IDE on Linux only so far. On Windows and on an Intel Mac, the installer and the speech engines have been tested
outside the IDE. Apple silicon has not been tried.

If you installed `SpeechInput` before `LazWorkflowSpeech` existed, delete the `Lib` folder in this repository before you
rebuild. It can hold old compiled copies of units that have moved.

### Your first assistant session

1. Open a project and open the Project Assistant.
2. Choose *Settings…*, add a connection, and sign in.
3. Pick a mode. Start with **Inspect** and ask about your own code: *"What does `TMainForm.LoadSettings` do, and where
   is it called?"*
4. When you trust the answers, switch to **Build** and ask for a small change. Watch the tool calls, approve the edits,
   and let it compile.
5. For anything larger, use **Plan** first, read the plan it writes, then press *Run Plan*.

### Tips for Pascal programmers new to AI tools

- **Be specific.** Name the unit, class or form, and say what "done" means, for example "it compiles and the test
  passes".
- **Write down your conventions.** A short style document added as a skill does more than repeating rules in every
  prompt. `Documents/free-pascal-engineer.md` is the one this project uses.
- **Review before you commit.** The Repository Manager shows every change as a diff. The assistant is fast, but you
  are still the engineer.
- **Plans are documents.** Edit them. Delete an item you do not want, or add an acceptance check before you run it.

## Building and testing

The tests are run with a single script, which also builds every package:

```sh
instantfpc Tests/RunAssistantTests.pas --lazarus-root /path/to/lazarus \
  --only AssistantClaudeClientTest --output-dir Temporary/run1
```

`--only` may be repeated. Add `--gui` for the GUI tests, which need a display. Leave out `--only` to run everything.

## Project layout

```text
Packages/    Lazarus package files (.lpk)
Source/      Package sources, the Android monitor app, and tools
Tests/       Test programs, fixtures and the test runner
Documents/   Plans, the Pascal style guide, and screenshots
```

## Status

LazWorkflow is under active development and the packages are at minor version 2. LazStyledText remains major 1
(1.2.0.0) while the others are 0.2.0.0. Expect changes to settings and to the monitor protocol between versions.
The assistant has been used to develop much of this repository, and its plans are in the Git history.

## Licence

LGPL-2.1-or-later with the static linking exception, as used by the Lazarus LCL.

© Michell Computing
