Unit AssistantClaudeClient;

{ Process wrapper for the installed Claude Code program (c) 2026 Michell Computing.

  Not an HTTP client and not an OAuth client: the assistant never reads or copies Claude sign-in files. Turns run
  on the user's Claude subscription. The child environment drops the variables that select per-use billing, and
  the program's own auth status is checked once per executable per IDE session. Each turn is claude -p with
  stream-json output, folded into TClaudeStreamState so the IDE sees text, tool calls, usage and the
  subscription's rate-limit windows while the turn runs. Outside Chat a turn reaches the IDE's Lazarus tools
  through the MCP server named in its config file. The first request of a session also receives the harness
  prompt (policy, mode overlay, skills and AGENTS.md) in a file named by --append-system-prompt-file, never on the
  command line, which Windows limits to 32,767 characters. Claude Code stores that prompt and reuses it on resume. This client does not receive the assistant's own tool list or transcript
  compactor, and it never reads Claude sign-in files or sets a billing flag.

  Size note: over the 1000 line preference. The turn runner and the executable search are one
  client. Reviewed 2026-12-22: native version files, package paths and PATH copies stay in this search. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, AssistantClaudeStream, AssistantConversation, AssistantEvents;

Type
  { The billing fields of claude auth status. Email and organisation are never read. }
  TClaudeAccount = Record
    SignedIn: Boolean;
    AuthMethod: String;
    ApiProvider: String;
    KeySource: String;
    SubscriptionType: String;
  End;

  TClaudeTurnSettings = Record
    PromptOrigin: TAssistantPromptOrigin;
    Executable: String;
    Model: String;
    { What the turn may write. AssistantWriteScopeForMode maps the conversation mode. The broker unit is not
      used here: its implementation pulls IDE units, and this client must not. }
    ToolScope: TAssistantWriteScope;
    { The --mcp-config file for the IDE's Lazarus tools. Empty loads no MCP server. }
    MCPConfigFile: String;
    WorkingDirectory: String;
    TimeoutMs: Integer;
    { Empty uses the model's default effort. }
    Effort: String;
    { Claude Code's own session: started with --session-id, continued with --resume. }
    SessionId: String;
    Resume: Boolean;
    { Harness prompt for a new session. Empty on resume: Claude Code already stored the first one. }
    SystemPrompt: String;
    { The prompt is one stream-json user message (AssistantClaudeInput), not plain text. }
    StreamInput: Boolean;
    { Events JSONL for this turn. Empty writes nothing. A retry of the same turn reuses the file. }
    EventsFile: String;
    { Keep the program running after this turn for the next ones (stream-json input on a pipe). The prompt is then
      one stream-json user message line. A turn that changes any launch setting needs a new run (CanContinue). }
    Session: Boolean;
  End;

  { The Claude session for the plan item being sent. Holding means the conversation session was set aside. }
  TClaudePlanItemSession = Record
    Active: Boolean;
    Resume: Boolean;
    Holding: Boolean;
    SessionId: String;
    HeldSessionId: String;
    HeldSessionKey: String;
  End;

  TClaudeRunSnapshot = Record
    ReportedModel: String;
    Content, ErrorText: String;
    { The claude process was started. A failure after that may follow edits or commands. }
    Started: Boolean;
    ToolCalls: Integer;
    { Each tool call so far. A copy: the worker never changes an array it has published. }
    Tools: TClaudeToolSteps;
    { The thinking notes the stream allows (see TClaudeStreamState.Thinking). }
    Thinking: String;
    Denials: Integer;
    SessionId: String;
    KeySource: String;
    RateLimitJson: String;
    RateLimitStatus: String;
    UsageState: String;
    InputTokens, OutputTokens, CachedInputTokens, ContextTokens: Int64;
    HasCached: Boolean;
    Done: Boolean;
  End;

  /// Worker for one Claude Code turn. Starts when created; the IDE timer reads Snapshot and Cancel stops the turn.
  TAssistantClaudeRun = Class(TThread)
  Private
    Lock: TRTLCriticalSection;
    Settings: TClaudeTurnSettings;
    Prompt: String;
    Stream: TClaudeStreamState;
    Latest: TClaudeRunSnapshot;
    Events: TAssistantEventLog;
    NotedStarts: Integer;
    NotedDone: TStringList;
    { Stream.ToolRevision when Latest.Tools was last copied. }
    PublishedToolRevision: Integer;
    CancelFlag: LongInt;
    { Session mode, under Lock: the next turn's message and events file, steer messages for the running turn, and
      whether the program has ended. }
    PendingLine, PendingEventsFile: String;
    SteerLines: TStringList;
    PromptOrigins: TAssistantPromptOrigins;
    Ended: Boolean;
    Function IsCancelled: Boolean;
    Procedure PublishTurnEnd(Const ErrorText: String);
    Procedure ExecuteSession;
    Procedure StartNextTurn(Const EventsFile: String);
    Procedure ProcessStarted;
    Procedure ReceiveLine(Const Line: String);
    Procedure NoteStreamTools;
    Procedure NoteEvent(Kind: TAssistantEventKind; Const Text: String = ''; Const ToolName: String = '';
      Const ToolId: String = ''; Ok: Boolean = True; Const AttachmentsJson: String = '');
  Protected
    Procedure Execute; Override;
  Public
    /// The caller owns the thread and frees it off the IDE thread.
    Constructor Create(Const TurnSettings: TClaudeTurnSettings; Const TurnPrompt: String);
    Destructor Destroy; Override;
    Procedure Cancel;
    Function Snapshot: TClaudeRunSnapshot;
    Function TurnSnapshot: TAssistantTurnSnapshot;
    Function TakeEvents: TAssistantEventArray;
    Function KeySource: String;
    /// Session mode: the program is still running and can take another turn.
    Function KeepsSession: Boolean;
    /// True when a kept program can run a turn with these settings: same program, model, effort, tools, working
    /// directory, MCP config and Claude Code session. The prompt, system prompt and events file may differ.
    Function CanContinue(Const TurnSettings: TClaudeTurnSettings): Boolean;
    /// Starts the next turn of a kept program with one stream-json user message line. False when the program has
    /// ended or a turn is still running.
    Function BeginNextTurn(Const MessageLine, EventsFile: String; Origin: TAssistantPromptOrigin = poManual): Boolean;
    /// Adds a stream-json user message to the running turn. Claude Code reads it before its next model call.
    Function Steer(Const MessageLine: String; Origin: TAssistantPromptOrigin = poManual): Boolean;
  End;

Const
  { Status text for a Claude connection row. }
  ClaudeKeepsSessionText = 'Claude Code keeps the session.';
  { How long Claude Code waits for one MCP tool call, as MCP_TOOL_TIMEOUT. Its own limit is about 60 s, and an
    approval dialog may stay open longer while the user decides. Shorter than the form's one-hour turn limit. }
  ClaudeMCPToolTimeoutMs = 1800000;
  { Appended to the system prompt of a turn that has the Lazarus tools. Read also opens a picture, but the IDE cannot
    show it. Claude Code records the system prompt on a session's first request and reuses it on resume, so the note
    is not repeated in the conversation. }
  ClaudeReadImageNote = 'When the user should see which picture you looked at, open it with the Lazarus read_image ' +
    'tool rather than Read: read_image shows the picture in the conversation.';
  { The option that names the system prompt file. The prompt text is never an argument. }
  ClaudeSystemPromptFileOption = '--append-system-prompt-file=';

/// The newest installed Claude Code, compared by the version in its path. Does not start the program. Empty when
/// none is there. A package binary whose path does not name a version is used only when no versioned install exists.
Function DetectClaudeExecutable: String;
/// Every known install, including a package or PATH program whose path does not name a version. That program is
/// started with --version. Version is the number of the program returned, or empty.
Function LocateClaudeExecutable(Out Version: String): String;
/// Newest executable in a native versions directory. The installer stores one file per version, and may also use
/// <version>/<build>/claude. Empty when none is there.
Function FindClaudeInNativeVersions(Const VersionsDir: String): String;
/// Newest Claude Code binary under a desktop data directory, or empty. The app stores it at
/// <profile>/claude-code/<version>/<build>/claude, or, on macOS, in that build's claude.app bundle.
/// Neither path is on PATH.
Function FindClaudeInDesktopData(Const DataRoot: String): String;
/// The desktop-app profile that holds RuntimePath (the folder above claude-code), or empty when the path is not a
/// copy kept by the desktop app.
Function ClaudeDesktopProfileOf(Const RuntimePath: String): String;
/// True for a native launcher, a native versions file, a desktop-app copy, or a known package path. A path the user
/// chose anywhere else is not managed.
Function ClaudeInstallIsManaged(Const RuntimePath: String): Boolean;
/// Version encoded in a native versions file name, a desktop claude-code folder, or the file a launcher symlink
/// names. Empty when the path does not name one. Does not start the program.
Function ClaudeVersionOfExecutable(Const Executable: String): String;
/// Negative when Left is older, zero when equal, positive when Left is newer. Text with no number sorts as empty.
Function CompareClaudeVersions(Const Left, Right: String): Integer;
/// A newer native binary, or a newer finished desktop-app build in the same profile, replaces a managed path, and
/// Moved is then true. A path the user chose anywhere else is returned unchanged, missing or not.
Function ResolveClaudeRuntime(Const Saved: String; Out Moved: Boolean): String;
/// The expanded path when it names an executable file, otherwise empty.
Function ClaudeRuntimeFromBrowsedPath(Const BrowsedPath: String): String;
/// AssistantWriteScopeForMode. Kept so a Claude call site names the same map as Codex.
Function ClaudeToolScopeForMode(Mode: TAssistantMode): TAssistantWriteScope;
/// True when the turn starts the Lazarus MCP server and appends the read-image note. Chat does not.
Function ClaudeTurnUsesMCP(Mode: TAssistantMode): Boolean;
/// Tool arguments that hold a turn to Scope. None has no tools. Every other scope reads with Claude Code's own
/// Read, Grep and Glob and does everything else through the Lazarus tools in MCPConfigFile. SystemPromptFile names
/// the file that holds the appended system prompt. Empty sends none. The caller adds ClaudeReadImageNote when the
/// Lazarus tools are loaded. An empty MCPConfigFile loads no server.
Procedure AppendClaudeModeArguments(Scope: TAssistantWriteScope; Const MCPConfigFile, SystemPromptFile: String;
  Args: TStrings);
/// The sentence for a Claude Code program that did not start. ProcessMessage is the EProcess text, whose trailing
/// number is the operating system's error. Recovery does not retry it: the same command fails the same way.
Function ClaudeStartFailureText(Const ProcessMessage: String): String;
/// Writes Text to a new owner-only file in the temporary directory. The caller deletes it. Prefix names the file.
Function WriteClaudeTempFile(Const Prefix, Text: String; Out FileName, ErrorText: String): Boolean;
/// True after this session id was given the harness prompt. A resume that returns false started before that.
Procedure NoteClaudeHarnessDelivered(Const SessionId: String);
Function ClaudeHarnessWasDelivered(Const SessionId: String): Boolean;
/// A tool name for the trace: mcp__lazarus__read_file is shown as read_file. Other names are unchanged.
Function ClaudeToolDisplayName(Const ToolName: String): String;
/// Print-mode arguments for one stream-json turn. The default model, an empty effort and an empty SessionId
/// leave those choices to Claude Code. No --permission-mode is passed: the turn has no Claude Code tool that
/// needs approval, and the approval setting is applied by the broker to the Lazarus tools.
Procedure AppendClaudeTurnArguments(Const Model, Effort, SessionId: String; Resume: Boolean; Args: TStrings);
/// True when a continue turn of the same plan item still has a session to resume.
Function ClaudePlanItemResumes(ContinueSameItem: Boolean; Const SessionId: String): Boolean;
/// Print arguments for one plan-item turn. A new item does not pass --resume. A continue turn resumes
/// SessionId. This builds arguments only: a fresh session is a new turn, not a replay of a turn that ran a tool.
Procedure AppendClaudePlanItemArguments(Const Model, Effort, SessionId: String; ContinueSameItem: Boolean; Args: TStrings);
/// A new plan item gets a new session. A continue turn keeps SessionId and may resume it.
Procedure PrepareClaudePlanItemSession(Var Item: TClaudePlanItemSession; ContinueSameItem, PlanRunning, UseClaude: Boolean);
/// Installs the plan-item session for this turn. False leaves the conversation session alone.
/// A fresh item's prompt is SubmitText: not a recap, and not a replay of a turn that ran a tool.
Function ApplyClaudePlanItemSession(Var Item: TClaudePlanItemSession; Var SessionId, SessionKey: String; Var Resume: Boolean;
  PlanRunning: Boolean; Const SubmitText: String; Out Prompt: String): Boolean;
/// Puts the conversation session back. Copies the item session out only when this turn had installed it.
Procedure ReleaseClaudePlanItemSession(Var Item: TClaudePlanItemSession; Var SessionId, SessionKey: String);
/// The models this sign-in offers, as Claude Code's own model picker lists them. No model call is made.
Function ReadClaudeModels(Const Executable: String; Out ModelsJson, ErrorText: String): Boolean;
/// The Claude Code session saved for Key in StoreFile, or empty. Key is the form's session key (connection, working
/// directory and the conversation's first turn), so a conversation reopened after an IDE restart resumes its session.
Function LoadClaudeSession(Const StoreFile, Key: String): String;
/// Saves SessionId for Key, newest first, keeping at most ClaudeSessionStoreLimit entries. False when the file
/// cannot be written; the turn is unaffected and the next one starts from the recap.
Function SaveClaudeSession(Const StoreFile, Key, SessionId: String): Boolean;
/// A new lower-case UUID without braces, as --session-id requires. Empty on failure.
Function NewClaudeSessionId: String;
/// True when a resumed session no longer exists in Claude Code's history.
Function ClaudeSessionMissing(Const ErrorText: String): Boolean;
/// Starts the program's own subscription sign-in. Its output and account files are not read.
Function StartClaudeSignIn(Const Executable: String; Out ErrorText: String): Boolean;
/// Copies NAME=VALUE lines from Source without the variables that move Claude Code onto metered billing, and
/// without those a Claude Code host sets for its own children (CLAUDECODE, CLAUDE_CODE_SIMPLE and session markers).
Procedure FilterClaudeEnvironment(Source, Environment: TStrings);
/// Sets MCP_TOOL_TIMEOUT to ClaudeMCPToolTimeoutMs, replacing any value already in Environment.
Procedure SetClaudeToolTimeout(Environment: TStrings);
/// FilterClaudeEnvironment applied to this process environment, with SetClaudeToolTimeout.
Procedure BuildClaudeEnvironment(Environment: TStrings);
/// Reads the billing fields from claude auth status --json output. False when the text is not that report.
Function ParseClaudeAccount(Const JsonText: String; Out Account: TClaudeAccount): Boolean;
/// Runs the program's own status report in the scrubbed environment.
Function ReadClaudeAccount(Const Executable: String; Out Account: TClaudeAccount; Out ErrorText: String): Boolean;
/// True only for a signed-in claude.ai subscription on the first-party service.
Function ClaudeAccountIsSubscription(Const Account: TClaudeAccount): Boolean;
/// One sentence for the settings page, or the reason a turn was refused.
Function ClaudeAccountText(Const Account: TClaudeAccount): String;
/// The next turn checks the account again. Call after saving settings or starting a sign-in.
Procedure ForgetClaudeAccounts;

Implementation

Uses
  SysUtils, Process, Pipes, FileUtil, LazFileUtils, DirectoryListing, fpjson, jsonparser, ProcessSession,
  SafeFileAccess, WorkflowLog, AssistantCodexTransport,
  AssistantMCPProtocol;

Type
  TClaudeStopQuery = Function: Boolean Of Object;
  TClaudeStartedEvent = Procedure Of Object;
  TClaudeLineEvent = Procedure(Const Line: String) Of Object;
  { Best desktop-app binary seen while scanning. Path empty means none yet. }
  TClaudeDesktopHit = Record
    Version: String;
    Verified: Boolean;
    Path: String;
  End;

Const
  ClaudeTurnTimeoutMs = 120000;
  { A kept program's lines can carry pictures, so they may be far larger than a Codex frame. }
  ClaudeSessionMaxFrameBytes = 67108864;
  ClaudeSessionMaxQueueBytes = 268435456;
  ClaudeSessionWriteTimeoutMs = 30000;
  { Saved Claude sessions kept per project. An older conversation starts from its recap. }
  ClaudeSessionStoreLimit = 200;
  ClaudeStatusTimeoutMs = 15000;
  { Each of these selects an API key, a gateway, or a cloud provider instead of the subscription. }
  ClaudeMeteredVariables: Array[0..5] Of String = ('ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL',
    'CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY');
  { Set by a Claude Code host for the processes it starts. An IDE launched from a Claude Code session inherits them,
    and a turn must not: CLAUDE_CODE_SIMPLE is what --bare sets and makes Claude Code ignore the subscription
    sign-in, and the others tie the turn to the host's session. User settings such as CLAUDE_CODE_GIT_BASH_PATH stay. }
  ClaudeHostVariables: Array[0..3] Of String = ('CLAUDECODE', 'CLAUDE_CODE_SIMPLE', 'CLAUDE_PID', 'CLAUDE_EFFORT');
  ClaudeHostVariablePrefixes: Array[0..14] Of String = ('CLAUDE_AGENT_SDK_', 'CLAUDE_CODE_ENTRYPOINT',
    'CLAUDE_CODE_SESSION_', 'CLAUDE_CODE_HOST_', 'CLAUDE_CODE_MESSAGING_', 'CLAUDE_CODE_CHILD_', 'CLAUDE_CODE_SDK_',
    'CLAUDE_CODE_EMIT_', 'CLAUDE_CODE_STARTUP_', 'CLAUDE_CODE_TERMINAL_', 'CLAUDE_CODE_DESKTOP_',
    'CLAUDE_CODE_EXECPATH', 'CLAUDE_CODE_ACCOUNT_', 'CLAUDE_CODE_ORGANIZATION_', 'CLAUDE_CODE_USER_');
  { The desktop app's own folder name. A sibling such as claude-code-vm is a different program and is not entered. }
  ClaudeDesktopCodeDirectory = 'claude-code';
  {$IFDEF WINDOWS}
  ClaudeProgramFileName = 'claude.exe';
  {$ELSE}
  ClaudeProgramFileName = 'claude';
  {$ENDIF}

Var
  { Executables whose account was confirmed as a subscription in this IDE session. }
  ConfirmedExecutables: TStringList;
  HarnessSessions: TStringList;
  AccountLock: TRTLCriticalSection;

{ First three numeric groups, so 2.1.330 sorts after 2.1.9. }
Function CompareClaudeVersions(Const Left, Right: String): Integer;
Var
  L, R, A, B: String;
  I, J: Integer;

  Function Number(Var Text: String): String;
  Begin
    While (Text <> '') And Not (Text[1] In ['0'..'9']) Do
      Delete(Text, 1, 1);
    Result := '';
    While (Text <> '') And (Text[1] In ['0'..'9']) Do
      Begin
        Result := Result + Text[1];
        Delete(Text, 1, 1);
      End;
    While (Length(Result) > 1) And (Result[1] = '0') Do
      Delete(Result, 1, 1);
  End;

Begin
  L := Left;
  R := Right;
  For I := 1 To 3 Do
    Begin
      A := Number(L);
      B := Number(R);
      J := Length(A) - Length(B);
      If J <> 0 Then
        Exit(J);
      J := CompareStr(A, B);
      If J <> 0 Then
        Exit(J);
    End;
  Result := 0;
End;

{ A download that has not been marked finished must not hide the last finished build, whatever order the
  directories are visited. Among builds with the same mark, the newer version wins. }
Function ClaudeDesktopHitIsBetter(Const Version: String; Verified: Boolean; Const Best: TClaudeDesktopHit): Boolean;
Begin
  If Best.Path = '' Then
    Exit(True);
  If Verified <> Best.Verified Then
    Exit(Verified);
  Result := CompareClaudeVersions(Version, Best.Version) > 0;
End;

Procedure NoteClaudeDesktopHit(Const Version, Path: String; Verified: Boolean; Var Best: TClaudeDesktopHit);
Begin
  If (Path = '') Or (Not ClaudeDesktopHitIsBetter(Version, Verified, Best)) Then
    Exit;
  Best.Version := Version;
  Best.Verified := Verified;
  Best.Path := Path;
End;

Procedure ScanClaudeBuildDirectory(Const Version, BuildDir: String; Var Best: TClaudeDesktopHit);
Var
  Verified: Boolean;

  Procedure NoteIfExecutable(Const Path: String);
  Begin
    If FileIsExecutable(Path) Then
      NoteClaudeDesktopHit(Version, Path, Verified, Best);
  End;

Begin
  { The desktop app marks the build directory, not the file inside a macOS bundle. }
  Verified := FileExistsUTF8(IncludeTrailingPathDelimiter(BuildDir) + '.verified');
  NoteIfExecutable(IncludeTrailingPathDelimiter(BuildDir) + ClaudeProgramFileName);
  { macOS: <build>/claude.app/Contents/MacOS/claude. Other hosts have no such bundle. }
  NoteIfExecutable(IncludeTrailingPathDelimiter(BuildDir) + 'claude.app' + PathDelim + 'Contents' + PathDelim +
    'MacOS' + PathDelim + 'claude');
End;

Procedure ScanClaudeVersionDirectory(Const VersionDir: String; Var Best: TClaudeDesktopHit);
Var
  Version: String;
  Builds: TStringList;
  I: Integer;
Begin
  Version := ExtractFileName(ExcludeTrailingPathDelimiter(VersionDir));
  ScanClaudeBuildDirectory(Version, VersionDir, Best);
  Builds := TStringList.Create;
  Try
    CollectChildDirectories(VersionDir, Builds);
    For I := 0 To Builds.Count - 1 Do
      ScanClaudeBuildDirectory(Version, Builds[I], Best);
  Finally
    Builds.Free;
  End;
End;

Procedure ScanClaudeCodeDirectory(Const CodeRoot: String; Var Best: TClaudeDesktopHit);
Var
  Versions: TStringList;
  I: Integer;
Begin
  If Not DirectoryExistsUTF8(CodeRoot) Then
    Exit;
  Versions := TStringList.Create;
  Try
    CollectChildDirectories(CodeRoot, Versions);
    For I := 0 To Versions.Count - 1 Do
      ScanClaudeVersionDirectory(Versions[I], Best);
  Finally
    Versions.Free;
  End;
End;

Procedure ScanClaudeProfile(Const ProfileDir: String; Var Best: TClaudeDesktopHit);
Begin
  ScanClaudeCodeDirectory(IncludeTrailingPathDelimiter(ProfileDir) + ClaudeDesktopCodeDirectory, Best);
End;

Procedure ScanClaudeDesktopRoot(Const DataRoot: String; Var Best: TClaudeDesktopHit);
Var
  Profiles: TStringList;
  I: Integer;
Begin
  If (DataRoot = '') Or (Not DirectoryExistsUTF8(DataRoot)) Then
    Exit;
  { The data directory may be the profile itself, or a parent of several profiles. }
  ScanClaudeProfile(DataRoot, Best);
  Profiles := TStringList.Create;
  Try
    CollectChildDirectories(DataRoot, Profiles);
    For I := 0 To Profiles.Count - 1 Do
      ScanClaudeProfile(Profiles[I], Best);
  Finally
    Profiles.Free;
  End;
End;

Function FindClaudeInDesktopData(Const DataRoot: String): String;
Var
  Best: TClaudeDesktopHit;
Begin
  Best := Default(TClaudeDesktopHit);
  ScanClaudeDesktopRoot(DataRoot, Best);
  Result := Best.Path;
End;

Function FindClaudeDesktopExecutable: String;
Var
  Best: TClaudeDesktopHit;
  Root: String;
Begin
  Best := Default(TClaudeDesktopHit);
  {$IFDEF WINDOWS}
  { Store and packaged builds keep a profile directory here. The program is not added to PATH. }
  Root := GetEnvironmentVariable('LOCALAPPDATA');
  If Root <> '' Then
    ScanClaudeDesktopRoot(IncludeTrailingPathDelimiter(Root) + 'Claude-Data', Best);
  Root := GetEnvironmentVariable('APPDATA');
  If Root <> '' Then
    ScanClaudeDesktopRoot(IncludeTrailingPathDelimiter(Root) + 'Claude', Best);
  {$ENDIF}
  {$IFDEF DARWIN}
  ScanClaudeDesktopRoot(IncludeTrailingPathDelimiter(GetUserDir) + 'Library' + PathDelim + 'Application Support' +
    PathDelim + 'Claude', Best);
  {$ENDIF}
  {$IFDEF LINUX}
  ScanClaudeDesktopRoot(IncludeTrailingPathDelimiter(GetUserDir) + '.config' + PathDelim + 'Claude', Best);
  ScanClaudeDesktopRoot(IncludeTrailingPathDelimiter(GetUserDir) + '.local' + PathDelim + 'share' + PathDelim + 'Claude',
    Best);
  {$ENDIF}
  Result := Best.Path;
End;

Function LooksLikeClaudeVersion(Const Text: String): Boolean;
Begin
  Result := (Text <> '') And (Text[1] In ['0'..'9']) And (Pos('.', Text) > 1);
End;

Function VersionFileName(Const FileName: String): String;
Begin
  Result := FileName;
  {$IFDEF WINDOWS}
  If SameText(ExtractFileExt(Result), '.exe') Then
    Result := ChangeFileExt(Result, '');
  {$ENDIF}
End;

Function UserNativeVersionsDir: String;
Begin
  Result := IncludeTrailingPathDelimiter(GetUserDir) + '.local' + PathDelim + 'share' + PathDelim + 'claude' +
    PathDelim + 'versions';
End;

Function NativeLauncherPath: String;
Begin
  Result := IncludeTrailingPathDelimiter(GetUserDir) + '.local' + PathDelim + 'bin' + PathDelim + ClaudeProgramFileName;
End;

{ .../claude/versions, or empty. A launcher symlink is not itself inside that directory. }
Function NativeVersionsDirOf(Const RuntimePath: String): String;
Var
  Directory, Parent: String;
Begin
  Result := '';
  Directory := ExcludeTrailingPathDelimiter(ExtractFilePath(RuntimePath));
  While Directory <> '' Do
    Begin
      If SameText(ExtractFileName(Directory), 'versions') And
        SameText(ExtractFileName(ExcludeTrailingPathDelimiter(ExtractFilePath(Directory))), 'claude') Then
        Exit(Directory);
      Parent := ExcludeTrailingPathDelimiter(ExtractFilePath(Directory));
      If (Parent = '') Or (CompareFilenames(Parent, Directory) = 0) Then
        Exit;
      Directory := Parent;
    End;
End;

Function DesktopVersionSegment(Const RuntimePath: String): String;
Var
  Marker, Rest: String;
  At: Integer;
Begin
  Result := '';
  Marker := PathDelim + ClaudeDesktopCodeDirectory + PathDelim;
  At := 0;
  While Pos(LowerCase(Marker), LowerCase(Copy(RuntimePath, At + 1, MaxInt))) > 0 Do
    At := At + Pos(LowerCase(Marker), LowerCase(Copy(RuntimePath, At + 1, MaxInt)));
  If At < 1 Then
    Exit;
  Rest := Copy(RuntimePath, At + Length(Marker), MaxInt);
  If Pos(PathDelim, Rest) > 1 Then
    Rest := Copy(Rest, 1, Pos(PathDelim, Rest) - 1);
  If LooksLikeClaudeVersion(Rest) Then
    Result := Rest;
End;

Function InstallPathNamesVersion(Const Executable: String): Boolean;
Var
  Name: String;
Begin
  Name := VersionFileName(ExtractFileName(Executable));
  Result := (SameText(ExtractFileName(ExcludeTrailingPathDelimiter(ExtractFilePath(Executable))), 'versions') And
    LooksLikeClaudeVersion(Name)) Or (DesktopVersionSegment(Executable) <> '');
End;

Function ClaudeVersionOfExecutable(Const Executable: String): String;
Var
  Name, Physical: String;
Begin
  Result := '';
  If Executable = '' Then
    Exit;
  Name := VersionFileName(ExtractFileName(Executable));
  If SameText(ExtractFileName(ExcludeTrailingPathDelimiter(ExtractFilePath(Executable))), 'versions') And
    LooksLikeClaudeVersion(Name) Then
    Exit(Name);
  Result := DesktopVersionSegment(Executable);
  If Result <> '' Then
    Exit;
  Physical := GetPhysicalFilename(Executable, pfeOriginal);
  If (Physical <> '') And (CompareFilenames(Physical, Executable) <> 0) Then
    Result := ClaudeVersionOfExecutable(Physical);
End;

Function FindClaudeInNativeVersions(Const VersionsDir: String): String;
Var
  Best: TClaudeDesktopHit;
  Files, Versions: TStringList;
  I: Integer;
  Name: String;
Begin
  Best := Default(TClaudeDesktopHit);
  If (VersionsDir = '') Or (Not DirectoryExistsUTF8(VersionsDir)) Then
    Exit('');
  Files := TStringList.Create;
  Try
    CollectMatchingFiles(VersionsDir, '*', False, Files);
    For I := 0 To Files.Count - 1 Do
      Begin
        Name := VersionFileName(ExtractFileName(Files[I]));
        If LooksLikeClaudeVersion(Name) And FileIsExecutable(Files[I]) Then
          NoteClaudeDesktopHit(Name, Files[I], True, Best);
      End;
  Finally
    Files.Free;
  End;
  Versions := TStringList.Create;
  Try
    CollectChildDirectories(VersionsDir, Versions);
    For I := 0 To Versions.Count - 1 Do
      ScanClaudeVersionDirectory(Versions[I], Best);
  Finally
    Versions.Free;
  End;
  Result := Best.Path;
End;

Function FindClaudeNativeExecutable: String;
Begin
  Result := FindClaudeInNativeVersions(UserNativeVersionsDir);
  If Result <> '' Then
    Exit;
  If FileIsExecutable(NativeLauncherPath) Then
    Exit(NativeLauncherPath);
  {$IFDEF WINDOWS}
  Result := GetEnvironmentVariable('LOCALAPPDATA');
  If Result = '' Then
    Exit;
  Result := IncludeTrailingPathDelimiter(Result) + 'Microsoft' + PathDelim + 'WinGet' + PathDelim + 'Links' +
    PathDelim + 'claude.exe';
  If Not FileIsExecutable(Result) Then
    Result := '';
  {$ENDIF}
End;

Function FindClaudeNpmExecutable: String;
Var
  Root: String;
Begin
  Result := '';
  {$IFDEF WINDOWS}
  Root := GetEnvironmentVariable('APPDATA');
  If Root = '' Then
    Exit;
  Root := IncludeTrailingPathDelimiter(Root) + 'npm' + PathDelim;
  If FileIsExecutable(Root + 'claude.cmd') Then
    Exit(Root + 'claude.cmd');
  If FileIsExecutable(Root + 'claude.exe') Then
    Result := Root + 'claude.exe';
  {$ENDIF}
End;

Function IsPackageClaudePath(Const RuntimePath: String): Boolean;
Begin
  Result := False;
  {$IFDEF LINUX}
  Result := (CompareFilenames(RuntimePath, '/usr/bin/claude') = 0) Or
    (CompareFilenames(RuntimePath, '/usr/local/bin/claude') = 0) Or
    (CompareFilenames(RuntimePath, '/opt/claude-code/bin/claude') = 0) Or
    (CompareFilenames(RuntimePath, '/usr/lib/claude-code/bin/claude') = 0);
  {$ENDIF}
  {$IFDEF DARWIN}
  Result := Result Or (CompareFilenames(RuntimePath, '/opt/homebrew/bin/claude') = 0) Or
    (CompareFilenames(RuntimePath, '/usr/local/bin/claude') = 0);
  {$ENDIF}
End;

Function ClaudeInstallIsManaged(Const RuntimePath: String): Boolean;
Begin
  Result := (RuntimePath <> '') And ((NativeVersionsDirOf(RuntimePath) <> '') Or
    (CompareFilenames(RuntimePath, NativeLauncherPath) = 0) Or (ClaudeDesktopProfileOf(RuntimePath) <> '') Or
    IsPackageClaudePath(RuntimePath));
End;

Procedure AddClaudeInstall(Installs: TStrings; Const Path: String);
Var
  I: Integer;
Begin
  If (Not Assigned(Installs)) Or (Path = '') Or (Not FileIsExecutable(Path)) Then
    Exit;
  For I := 0 To Installs.Count - 1 Do
    If CompareFilenames(Installs[I], Path) = 0 Then
      Exit;
  Installs.Add(Path);
End;

Procedure AddPathClaudeInstalls(Installs: TStrings);
Var
  PathEnv, Directory: String;
  Separator: Integer;
Begin
  PathEnv := GetEnvironmentVariable('PATH');
  While PathEnv <> '' Do
    Begin
      Separator := Pos(PathSeparator, PathEnv);
      If Separator = 0 Then
        Begin
          Directory := PathEnv;
          PathEnv := '';
        End
      Else
        Begin
          Directory := Copy(PathEnv, 1, Separator - 1);
          Delete(PathEnv, 1, Separator);
        End;
      Directory := ExcludeTrailingPathDelimiter(Trim(Directory));
      If Directory = '' Then
        Continue;
      AddClaudeInstall(Installs, Directory + PathDelim + ClaudeProgramFileName);
      {$IFDEF WINDOWS}
      AddClaudeInstall(Installs, Directory + PathDelim + 'claude.cmd');
      {$ENDIF}
    End;
End;

Procedure AddPackageClaudeInstalls(Installs: TStrings);
Begin
  {$IFDEF LINUX}
  AddClaudeInstall(Installs, '/usr/bin/claude');
  AddClaudeInstall(Installs, '/usr/local/bin/claude');
  AddClaudeInstall(Installs, '/opt/claude-code/bin/claude');
  AddClaudeInstall(Installs, '/usr/lib/claude-code/bin/claude');
  {$ENDIF}
  {$IFDEF DARWIN}
  AddClaudeInstall(Installs, '/opt/homebrew/bin/claude');
  AddClaudeInstall(Installs, '/usr/local/bin/claude');
  {$ENDIF}
End;

Procedure CollectClaudeInstalls(Installs: TStrings);
Begin
  If Not Assigned(Installs) Then
    Exit;
  { Version files first. A launcher of the same version is preferred later, when the numbers match. }
  AddClaudeInstall(Installs, FindClaudeInNativeVersions(UserNativeVersionsDir));
  AddClaudeInstall(Installs, NativeLauncherPath);
  AddClaudeInstall(Installs, FindClaudeNativeExecutable);
  {$IFDEF WINDOWS}
  AddClaudeInstall(Installs, IncludeTrailingPathDelimiter(GetEnvironmentVariable('LOCALAPPDATA')) + 'Microsoft' +
    PathDelim + 'WinGet' + PathDelim + 'Links' + PathDelim + 'claude.exe');
  {$ENDIF}
  AddClaudeInstall(Installs, FindClaudeDesktopExecutable);
  AddClaudeInstall(Installs, FindClaudeNpmExecutable);
  AddPackageClaudeInstalls(Installs);
  AddPathClaudeInstalls(Installs);
  AddClaudeInstall(Installs, FindDefaultExecutablePath('claude'));
  {$IFDEF WINDOWS}
  AddClaudeInstall(Installs, FindDefaultExecutablePath('claude.exe'));
  {$ENDIF}
End;

Function ClaudeVersionText(Const Text: String): String;
Var
  I, Start: Integer;
Begin
  Result := '';
  I := 1;
  While I <= Length(Text) Do
    If Text[I] In ['0'..'9'] Then
      Begin
        Start := I;
        While (I <= Length(Text)) And (Text[I] In ['0'..'9', '.']) Do
          Inc(I);
        Result := Copy(Text, Start, I - Start);
        If LooksLikeClaudeVersion(Result) Then
          Exit;
        Result := '';
      End
    Else
      Inc(I);
End;

Function ReadClaudeProgramVersion(Const Executable: String): String; Forward;

Function BestClaudeInstall(Installs: TStrings; ReadProgramVersion: Boolean; Out Version: String): String;
Var
  I: Integer;
  Path, PathVersion, BestVersion: String;
Begin
  Result := '';
  Version := '';
  BestVersion := '';
  If Not Assigned(Installs) Then
    Exit;
  For I := 0 To Installs.Count - 1 Do
    Begin
      Path := Installs[I];
      PathVersion := ClaudeVersionOfExecutable(Path);
      If (PathVersion = '') And ReadProgramVersion Then
        PathVersion := ReadClaudeProgramVersion(Path);
      If PathVersion = '' Then
        Begin
          If Result = '' Then
            Result := Path;
          Continue;
        End;
      If (BestVersion = '') Or (CompareClaudeVersions(PathVersion, BestVersion) > 0) Then
        Begin
          Result := Path;
          BestVersion := PathVersion;
          Version := PathVersion;
        End
      Else If (CompareClaudeVersions(PathVersion, BestVersion) = 0) And (Not InstallPathNamesVersion(Path)) And
        InstallPathNamesVersion(Result) Then
        Begin
          { Same version: keep the launcher, not the version file it names. }
          Result := Path;
          Version := PathVersion;
        End;
    End;
End;

Function DetectClaudeExecutable: String;
Var
  Installs: TStringList;
  Version: String;
Begin
  Installs := TStringList.Create;
  Try
    CollectClaudeInstalls(Installs);
    Result := BestClaudeInstall(Installs, False, Version);
  Finally
    Installs.Free;
  End;
End;

Function LocateClaudeExecutable(Out Version: String): String;
Var
  Installs: TStringList;
Begin
  Installs := TStringList.Create;
  Try
    CollectClaudeInstalls(Installs);
    Result := BestClaudeInstall(Installs, True, Version);
  Finally
    Installs.Free;
  End;
End;

Function ClaudeDesktopProfileOf(Const RuntimePath: String): String;
Var
  Marker: String;
  At: Integer;
Begin
  Result := '';
  If CompareFilenames(ExtractFileName(RuntimePath), ClaudeProgramFileName) <> 0 Then
    Exit;
  { <profile>/claude-code/<version>[/<build>]/claude, including a macOS claude.app bundle under that build.
    The last marker wins: a profile path may itself contain one. }
  Marker := PathDelim + ClaudeDesktopCodeDirectory + PathDelim;
  At := 0;
  While Pos(LowerCase(Marker), LowerCase(Copy(RuntimePath, At + 1, MaxInt))) > 0 Do
    At := At + Pos(LowerCase(Marker), LowerCase(Copy(RuntimePath, At + 1, MaxInt)));
  If At > 1 Then
    Result := Copy(RuntimePath, 1, At - 1);
End;

Function ReplaceWithNewerInstall(Const Saved, Found: String; Out Moved: Boolean): String;
Var
  SavedVersion, FoundVersion: String;
Begin
  Moved := False;
  Result := Saved;
  If (Found = '') Or (CompareFilenames(Found, Saved) = 0) Then
    Exit;
  If Not FileIsExecutable(Saved) Then
    Begin
      Result := Found;
      Moved := True;
      Exit;
    End;
  SavedVersion := ClaudeVersionOfExecutable(Saved);
  FoundVersion := ClaudeVersionOfExecutable(Found);
  If (FoundVersion <> '') And ((SavedVersion = '') Or (CompareClaudeVersions(FoundVersion, SavedVersion) > 0)) Then
    Begin
      Result := Found;
      Moved := True;
    End;
End;

Function ResolveClaudeRuntime(Const Saved: String; Out Moved: Boolean): String;
Var
  Profile, VersionsDir: String;
Begin
  Moved := False;
  Result := Saved;
  If Saved = '' Then
    Exit;
  VersionsDir := NativeVersionsDirOf(Saved);
  If (VersionsDir = '') And (CompareFilenames(Saved, NativeLauncherPath) = 0) Then
    VersionsDir := UserNativeVersionsDir;
  If VersionsDir <> '' Then
    Begin
      { Only this install's versions directory. Another user's copy is not a silent replacement. }
      Result := ReplaceWithNewerInstall(Saved, FindClaudeInNativeVersions(VersionsDir), Moved);
      Exit;
    End;
  Profile := ClaudeDesktopProfileOf(Saved);
  If Profile = '' Then
    Exit;
  Result := ReplaceWithNewerInstall(Saved, FindClaudeInDesktopData(Profile), Moved);
End;

Function ClaudeRuntimeFromBrowsedPath(Const BrowsedPath: String): String;
Var
  Path: String;
Begin
  Result := '';
  Path := Trim(BrowsedPath);
  If Path = '' Then
    Exit;
  Path := ExpandFileName(Path);
  If FileIsExecutable(Path) Then
    Result := Path;
End;

Function ClaudeToolScopeForMode(Mode: TAssistantMode): TAssistantWriteScope;
Begin
  Result := AssistantWriteScopeForMode(Mode);
End;

Function ClaudeTurnUsesMCP(Mode: TAssistantMode): Boolean;
Begin
  Result := ClaudeToolScopeForMode(Mode) <> awsNone;
End;

Procedure NoteClaudeHarnessDelivered(Const SessionId: String);
Begin
  If (SessionId = '') Or (HarnessSessions.IndexOf(SessionId) >= 0) Then
    Exit;
  HarnessSessions.Add(SessionId);
End;

Function ClaudeHarnessWasDelivered(Const SessionId: String): Boolean;
Begin
  Result := (SessionId <> '') And (HarnessSessions.IndexOf(SessionId) >= 0);
End;

Procedure AppendClaudeModeArguments(Scope: TAssistantWriteScope; Const MCPConfigFile, SystemPromptFile: String;
  Args: TStrings);
Const
  ReadTools = 'Read,Grep,Glob';
Begin
  If Not Assigned(Args) Then
    Exit;
  { One argument each, so an empty list cannot be lost or swallow the next option. }
  If Scope = awsNone Then
    Args.Add('--tools=')
  Else
    Begin
      { No Edit, Write or Bash: writes, builds and git go through the broker, which holds the scope and asks. }
      Args.Add('--tools=' + ReadTools);
      If MCPConfigFile <> '' Then
        Begin
          Args.Add('--mcp-config=' + MCPConfigFile);
          { The only --allowedTools list. Whether a second one adds to it or replaces it is not known. }
          Args.Add('--allowedTools=mcp__' + MCPServerName + '__*');
        End;
    End;
  { A path, not the text: the harness prompt with a skill body is longer than a Windows command line allows. }
  If SystemPromptFile <> '' Then
    Args.Add(ClaudeSystemPromptFileOption + SystemPromptFile);
  { Only the server named above, never one from the user's or the project's Claude Code settings. }
  Args.Add('--strict-mcp-config');
End;

Function ClaudeToolDisplayName(Const ToolName: String): String;
Var
  Rest: String;
  Separator: Integer;
Begin
  Result := ToolName;
  If Copy(ToolName, 1, 5) <> 'mcp__' Then
    Exit;
  Rest := Copy(ToolName, 6, MaxInt);
  Separator := Pos('__', Rest);
  If (Separator > 1) And (Separator + 2 <= Length(Rest)) Then
    Result := Copy(Rest, Separator + 2, MaxInt);
End;

{ The sessions array of StoreFile, or a new empty one. The caller frees it. }
Function ReadClaudeSessions(Const StoreFile: String): TJSONArray;
Var
  Lines: TStringList;
  Data: TJSONData;
Begin
  Result := Nil;
  If FileExists(StoreFile) Then
    Begin
      Lines := TStringList.Create;
      Try
        Try
          Lines.LoadFromFile(StoreFile);
          Data := GetJSON(Lines.Text);
          If (Data Is TJSONObject) And (TJSONObject(Data).Find('sessions') Is TJSONArray) Then
            Result := TJSONArray(TJSONObject(Data).Extract('sessions'));
          Data.Free;
        Except
          { An unreadable store is an empty one: the turn starts from the recap. }
          FreeAndNil(Result);
        End;
      Finally
        Lines.Free;
      End;
    End;
  If Not Assigned(Result) Then
    Result := TJSONArray.Create;
End;

Function LoadClaudeSession(Const StoreFile, Key: String): String;
Var
  Sessions: TJSONArray;
  I: Integer;
Begin
  Result := '';
  If (StoreFile = '') Or (Key = '') Then
    Exit;
  Sessions := ReadClaudeSessions(StoreFile);
  Try
    For I := 0 To Sessions.Count - 1 Do
      If (Sessions[I] Is TJSONObject) And (TJSONObject(Sessions[I]).Get('key', '') = Key) Then
        Exit(TJSONObject(Sessions[I]).Get('session_id', ''));
  Finally
    Sessions.Free;
  End;
End;

Function SaveClaudeSession(Const StoreFile, Key, SessionId: String): Boolean;
Var
  Sessions: TJSONArray;
  Root: TJSONObject;
  Lines: TStringList;
  I: Integer;
  ErrorText: String;
Begin
  Result := False;
  If (StoreFile = '') Or (Key = '') Or (SessionId = '') Then
    Exit;
  Sessions := ReadClaudeSessions(StoreFile);
  Root := TJSONObject.Create;
  Lines := TStringList.Create;
  Try
    For I := Sessions.Count - 1 DownTo 0 Do
      If (Not (Sessions[I] Is TJSONObject)) Or (TJSONObject(Sessions[I]).Get('key', '') = Key) Then
        Sessions.Delete(I);
    Sessions.Insert(0, TJSONObject.Create(['key', Key, 'session_id', SessionId]));
    While Sessions.Count > ClaudeSessionStoreLimit Do
      Sessions.Delete(Sessions.Count - 1);
    Root.Add('sessions', Sessions);
    Sessions := Nil;
    Lines.Text := Root.FormatJSON;
    If Not ForceDirectories(ExtractFileDir(StoreFile)) Then
      ErrorText := 'Could not create the session directory.'
    Else
      Result := SavePrivateFile(StoreFile, Lines.Text, ErrorText);
    If Not Result Then
      WorkflowLogger.Warning('AssistantClaudeClient', 'Could not save Claude sessions: ' + ErrorText);
  Finally
    Lines.Free;
    Root.Free;
    Sessions.Free;
  End;
End;

Function NewClaudeSessionId: String;
Var
  Identifier: TGUID;
Begin
  Result := '';
  If CreateGUID(Identifier) <> 0 Then
    Exit;
  Result := LowerCase(Copy(GUIDToString(Identifier), 2, 36));
End;

Function ClaudeSessionMissing(Const ErrorText: String): Boolean;
Begin
  Result := Pos('no conversation found', LowerCase(ErrorText)) > 0;
End;

Procedure AppendClaudeTurnArguments(Const Model, Effort, SessionId: String; Resume: Boolean; Args: TStrings);
Begin
  If Not Assigned(Args) Then
    Exit;
  Args.Add('-p');
  Args.Add('--output-format');
  Args.Add('stream-json');
  { Required with stream-json in print mode. }
  Args.Add('--verbose');
  { Text deltas, so an answer appears as it is written rather than one whole message at a time. }
  Args.Add('--include-partial-messages');
  If (Model <> '') And (Model <> ClaudeDefaultModel) Then
    Begin
      Args.Add('--model');
      Args.Add(Model);
    End;
  If Effort <> '' Then
    Begin
      Args.Add('--effort');
      Args.Add(Effort);
    End;
  If SessionId = '' Then
    Exit;
  If Resume Then
    Args.Add('--resume')
  Else
    Args.Add('--session-id');
  Args.Add(SessionId);
End;

Function ClaudePlanItemResumes(ContinueSameItem: Boolean; Const SessionId: String): Boolean;
Begin
  Result := ContinueSameItem And (SessionId <> '');
End;

Procedure AppendClaudePlanItemArguments(Const Model, Effort, SessionId: String; ContinueSameItem: Boolean; Args: TStrings);
Begin
  { A new item must not resume: that session still holds every earlier item's file dump.
    Arguments only. The caller sends this turn's prompt and does not replay a turn that ran a tool. }
  AppendClaudeTurnArguments(Model, Effort, SessionId, ClaudePlanItemResumes(ContinueSameItem, SessionId), Args);
End;

Procedure PrepareClaudePlanItemSession(Var Item: TClaudePlanItemSession; ContinueSameItem, PlanRunning, UseClaude: Boolean);
Begin
  Item.Active := PlanRunning And UseClaude;
  Item.Resume := False;
  If Not Item.Active Then
    Exit;
  { A new item is a new turn. Do not resume the previous item and do not replay its prompt. }
  If ContinueSameItem And (Item.SessionId <> '') Then
    Item.Resume := True
  Else
    Begin
      Item.SessionId := NewClaudeSessionId;
      Item.Resume := False;
    End;
End;

Function ApplyClaudePlanItemSession(Var Item: TClaudePlanItemSession; Var SessionId, SessionKey: String; Var Resume: Boolean;
  PlanRunning: Boolean; Const SubmitText: String; Out Prompt: String): Boolean;
Begin
  Result := Item.Active And PlanRunning;
  If Not Result Then
    Begin
      ReleaseClaudePlanItemSession(Item, SessionId, SessionKey);
      Exit;
    End;
  { Set the conversation session aside. A retry must not stash the item id over it. }
  If Not Item.Holding Then
    Begin
      Item.HeldSessionId := SessionId;
      Item.HeldSessionKey := SessionKey;
      Item.Holding := True;
    End;
  If Not ClaudePlanItemResumes(Item.Resume, Item.SessionId) Then
    Begin
      If Item.SessionId = '' Then
        Item.SessionId := NewClaudeSessionId;
      Item.Resume := False;
    End;
  Resume := ClaudePlanItemResumes(Item.Resume, Item.SessionId);
  SessionId := Item.SessionId;
  { This turn's prompt only. No recap of earlier items, and no replay of a turn that ran a tool. }
  Prompt := SubmitText;
End;

Procedure ReleaseClaudePlanItemSession(Var Item: TClaudePlanItemSession; Var SessionId, SessionKey: String);
Begin
  { Only a launched plan-item turn replaced the conversation session. An early exit must not copy it back. }
  If Item.Holding Then
    Begin
      Item.SessionId := SessionId;
      SessionId := Item.HeldSessionId;
      SessionKey := Item.HeldSessionKey;
      Item.Holding := False;
      Item.HeldSessionId := '';
      Item.HeldSessionKey := '';
    End;
  Item.Active := False;
  Item.Resume := False;
End;

Procedure DrainPipe(Pipe: TInputPipeStream; Buffer: TStream);
Var
  Chunk: Array[0..4095] Of Byte;
  Count: Integer;
Begin
  While Pipe.NumBytesAvailable > 0 Do
    Begin
      Count := Pipe.Read(Chunk, SizeOf(Chunk));
      If Count <= 0 Then
        Exit;
      Buffer.WriteBuffer(Chunk, Count);
    End;
End;

Function StreamText(Buffer: TMemoryStream): String;
Begin
  SetString(Result, PAnsiChar(Buffer.Memory), Buffer.Size);
End;

{ Drops delivered lines once they pass 64 KB, so a long turn's output is not all held. LineStart moves with them. }
Procedure CompactDelivered(Buffer: TMemoryStream; Var LineStart: Int64);
Var
  Remaining: Int64;
Begin
  If LineStart < 65536 Then
    Exit;
  Remaining := Buffer.Size - LineStart;
  If Remaining > 0 Then
    Move((PAnsiChar(Buffer.Memory) + LineStart)^, Buffer.Memory^, Remaining);
  Buffer.Size := Remaining;
  Buffer.Position := Remaining;
  LineStart := 0;
End;

{ Hands each complete line after LineStart to OnLine. Stream-json puts one event on each line. }
Procedure DeliverLines(Buffer: TMemoryStream; Var LineStart: Int64; OnLine: TClaudeLineEvent);
Var
  Bytes: PAnsiChar;
  I: Int64;
  Line: String;
Begin
  Bytes := PAnsiChar(Buffer.Memory);
  I := LineStart;
  While I < Buffer.Size Do
    Begin
      If Bytes[I] = #10 Then
        Begin
          SetString(Line, Bytes + LineStart, I - LineStart);
          LineStart := I + 1;
          If (Line <> '') And (Line[Length(Line)] = #13) Then
            SetLength(Line, Length(Line) - 1);
          If Line <> '' Then
            OnLine(Line);
        End;
      Inc(I);
    End;
End;

Function ClaudeStartFailureText(Const ProcessMessage: String): String;
Var
  Detail: String;
  Code: Integer;
Begin
  Detail := Trim(ProcessMessage);
  { FPC: 'Failed to execute <command> : <code>'. The command can be the whole prompt, so it is not repeated. }
  Code := 0;
  If (Pos('Failed to execute', Detail) = 1) And (LastDelimiter(':', Detail) > 0) Then
    Code := StrToIntDef(Trim(Copy(Detail, LastDelimiter(':', Detail) + 1, MaxInt)), 0);
  If Code <> 0 Then
    Detail := Trim(SysErrorMessage(Code)) + ' (error ' + IntToStr(Code) + ')';
  While (Detail <> '') And (Detail[Length(Detail)] = '.') Do
    SetLength(Detail, Length(Detail) - 1);
  If Detail = '' Then
    Result := 'Claude Code could not start.'
  Else
    Result := 'Claude Code could not start: ' + Detail + '.';
End;

Function WriteClaudeTempFile(Const Prefix, Text: String; Out FileName, ErrorText: String): Boolean;
Var
  Identifier: TGUID;
  Handle: THandle;
  Offset, Written: Integer;
Begin
  Result := False;
  FileName := '';
  ErrorText := '';
  If CreateGUID(Identifier) <> 0 Then
    Begin
      ErrorText := 'Could not prepare the prompt for Claude Code.';
      Exit;
    End;
  FileName := IncludeTrailingPathDelimiter(GetTempDir(False)) + Prefix +
    LowerCase(Copy(GUIDToString(Identifier), 2, 36)) + '.txt';
  { Owner-only. The prompt can hold project source. }
  Handle := FileCreate(FileName, fmShareExclusive, &600);
  If Handle = THandle(-1) Then
    Begin
      ErrorText := 'Could not prepare the prompt for Claude Code.';
      FileName := '';
      Exit;
    End;
  Try
    Offset := 1;
    While Offset <= Length(Text) Do
      Begin
        Written := FileWrite(Handle, Text[Offset], Length(Text) - Offset + 1);
        If Written <= 0 Then
          Begin
            ErrorText := 'Could not prepare the prompt for Claude Code.';
            Exit;
          End;
        Inc(Offset, Written);
      End;
    Result := True;
  Finally
    FileClose(Handle);
    If Not Result Then
      Begin
        DeleteFile(FileName);
        FileName := '';
      End;
  End;
End;

{$IF FPC_FULLVERSION >= 30301}
{ FPC 3.3.1 TProcess: once Input has been used, its stream owns the pipe and CloseInput no longer closes it, so
  claude would wait for the end of the prompt until the turn limit. A file as standard input needs no close,
  cannot block on a full pipe, and cannot raise SIGPIPE. }
Function WritePromptFile(Const InputText: String; Out PromptFile, ErrorText: String): Boolean;
Begin
  Result := WriteClaudeTempFile('lazarus-claude-', InputText, PromptFile, ErrorText);
End;
{$ELSE}
{ False when the pipe is closed. An early exit closes it; the reason is then read from stderr. }
Function WriteInput(ClaudeProcess: TProcess; Const InputText: String; Offset: Integer; Out Written: Integer): Boolean;
{$IFDEF UNIX}
Var
  Closed, Again: Boolean;
  WriteError: String;
{$ENDIF}
Begin
  Result := False;
  Written := 0;
  {$IFDEF UNIX}
  { A plain write to a pipe whose reader has exited raises SIGPIPE in the IDE process. }
  Repeat
    If Not WritePipeNoSignal(ClaudeProcess.Input.Handle, InputText[Offset], Length(InputText) - Offset + 1, Written,
      Closed, Again, WriteError) Then
      Exit;
  Until Not Again;
  Result := (Not Closed) And (Written > 0);
  {$ELSE}
  Written := ClaudeProcess.Input.Write(InputText[Offset], Length(InputText) - Offset + 1);
  Result := Written > 0;
  {$ENDIF}
End;
{$ENDIF}

Function RunCaptured(Const Executable, WorkingDirectory: String; Args, Environment: TStrings; Const InputText: String;
  TimeoutMs: Integer; Out StdoutText, StderrText: String; Out ExitCode: Integer; Out ErrorText: String;
  StopQuery: TClaudeStopQuery = Nil; OnStarted: TClaudeStartedEvent = Nil; OnLine: TClaudeLineEvent = Nil): Boolean;
Var
  ClaudeProcess: TProcess;
  StdoutBuffer, StderrBuffer: TMemoryStream;
  Started: QWord;
  LineStart: Int64;
  {$IF FPC_FULLVERSION >= 30301}
  PromptFile: String;
  {$ELSE}
  Offset, Written: Integer;
  {$ENDIF}
Begin
  Result := False;
  StdoutText := '';
  StderrText := '';
  ExitCode := -1;
  ErrorText := '';
  If Not FileIsExecutable(Executable) Then
    Begin
      ErrorText := 'Claude Code was not found. Browse to the installed executable.';
      Exit;
    End;
  {$IF FPC_FULLVERSION >= 30301}
  PromptFile := '';
  If (InputText <> '') And (Not WritePromptFile(InputText, PromptFile, ErrorText)) Then
    Exit;
  {$ENDIF}
  StdoutBuffer := TMemoryStream.Create;
  StderrBuffer := TMemoryStream.Create;
  ClaudeProcess := TProcess.Create(Nil);
  Try
    ClaudeProcess.Executable := Executable;
    If WorkingDirectory <> '' Then
      ClaudeProcess.CurrentDirectory := WorkingDirectory;
    ClaudeProcess.Options := [poUsePipes, poNoConsole];
    { After Executable: on Windows each argument and the program are quoted by the C runtime rules. }
    If Not AssignProcessArguments(ClaudeProcess, Args, ErrorText) Then
      Begin
        ErrorText := ClaudeStartFailureText(ErrorText);
        Exit;
      End;
    If Assigned(Environment) Then
      ClaudeProcess.Environment.Assign(Environment);
    { Own process group on Unix; on Windows TerminateSession ends the descendants. Either way a stop also ends the
      commands and servers Claude Code started. }
    StartInOwnSession(ClaudeProcess);
    PreferBackgroundPriority(ClaudeProcess);
    { The 1 KB default made Claude Code wait for each poll before writing more. }
    ClaudeProcess.PipeBufferSize := TransportPipeBufferBytes;
    {$IF FPC_FULLVERSION >= 30301}
    { Last before Execute. Assigning Options resets every descriptor to a pipe, and on Windows StartInOwnSession
      adds poNewProcessGroup to Options: a prompt file set earlier became an empty pipe that never closed. }
    If PromptFile <> '' Then
      Begin
        If Not UseFileAsChildInput(ClaudeProcess, PromptFile, ErrorText) Then
          Begin
            ErrorText := ClaudeStartFailureText(ErrorText);
            Exit;
          End;
      End
    Else
      ClaudeProcess.InputDescriptor.IOType := iotNull;
    {$ENDIF}
    Try
      ClaudeProcess.Execute;
    Except
      On Error: EProcess Do
        Begin
          ErrorText := ClaudeStartFailureText(Error.Message);
          Exit;
        End;
    End;
    If Assigned(OnStarted) Then
      OnStarted();
    {$IF FPC_FULLVERSION < 30301}
    { Optional: without it WriteInput masks SIGPIPE instead. }
    SetPipeNoSignal(ClaudeProcess.Input.Handle);
    Offset := 1;
    While Offset <= Length(InputText) Do
      Begin
        If Assigned(StopQuery) And StopQuery() Then
          Begin
            TerminateSession(ClaudeProcess);
            ErrorText := 'Cancelled.';
            Exit;
          End;
        If Not WriteInput(ClaudeProcess, InputText, Offset, Written) Then
          Break;
        Inc(Offset, Written);
      End;
    ClaudeProcess.CloseInput;
    {$ENDIF}
    Started := GetTickCount64;
    LineStart := 0;
    While ClaudeProcess.Running Or (ClaudeProcess.Output.NumBytesAvailable > 0) Or
      (ClaudeProcess.Stderr.NumBytesAvailable > 0) Do
      Begin
        DrainPipe(ClaudeProcess.Output, StdoutBuffer);
        DrainPipe(ClaudeProcess.Stderr, StderrBuffer);
        If Assigned(OnLine) Then
          Begin
            DeliverLines(StdoutBuffer, LineStart, OnLine);
            { With OnLine, StdoutText is only the undelivered tail; every line has gone to OnLine. }
            CompactDelivered(StdoutBuffer, LineStart);
          End;
        If Assigned(StopQuery) And StopQuery() Then
          Begin
            TerminateSession(ClaudeProcess);
            ErrorText := 'Cancelled.';
            Exit;
          End;
        If GetTickCount64 - Started >= QWord(TimeoutMs) Then
          Begin
            TerminateSession(ClaudeProcess);
            { Not a network timeout. Recovery must not replay a turn that may have changed files. }
            ErrorText := 'Claude Code did not finish within the turn limit.';
            Exit;
          End;
        If ClaudeProcess.Running And (ClaudeProcess.Output.NumBytesAvailable = 0) And
          (ClaudeProcess.Stderr.NumBytesAvailable = 0) Then
          Sleep(5);
      End;
    If Assigned(OnLine) Then
      Begin
        DeliverLines(StdoutBuffer, LineStart, OnLine);
        { A last line without a line ending. }
        If LineStart < StdoutBuffer.Size Then
          OnLine(Copy(StreamText(StdoutBuffer), LineStart + 1, MaxInt));
      End;
    StdoutText := StreamText(StdoutBuffer);
    StderrText := StreamText(StderrBuffer);
    If ProcessWasSignalled(ClaudeProcess) Then
      Begin
        ErrorText := 'Claude Code was stopped by a signal.';
        Exit;
      End;
    ExitCode := ClaudeProcess.ExitCode;
    Result := True;
  Finally
    ClaudeProcess.Free;
    StderrBuffer.Free;
    StdoutBuffer.Free;
    {$IF FPC_FULLVERSION >= 30301}
    If PromptFile <> '' Then
      DeleteFile(PromptFile);
    {$ENDIF}
  End;
End;

Function ReadClaudeProgramVersion(Const Executable: String): String;
Var
  Args, Environment: TStringList;
  StdoutText, StderrText, ErrorText: String;
  ExitCode: Integer;
Begin
  Result := '';
  If Not FileIsExecutable(Executable) Then
    Exit;
  Args := TStringList.Create;
  Environment := TStringList.Create;
  Try
    Args.Add('--version');
    BuildClaudeEnvironment(Environment);
    If Not RunCaptured(Executable, '', Args, Environment, '', ClaudeStatusTimeoutMs, StdoutText, StderrText, ExitCode,
      ErrorText) Then
      Exit;
    Result := ClaudeVersionText(StdoutText);
    If Result = '' Then
      Result := ClaudeVersionText(StderrText);
  Finally
    Environment.Free;
    Args.Free;
  End;
End;

Function StartClaudeSignIn(Const Executable: String; Out ErrorText: String): Boolean;
Begin
  Result := False;
  ErrorText := '';
  If Not FileIsExecutable(Executable) Then
    Begin
      ErrorText := 'Claude Code was not found. Browse to the installed executable.';
      Exit;
    End;
  { Start the program's own login on the subscription. Do not read its output or account files. }
  ForgetClaudeAccounts;
  Result := SpawnDetached(Executable, ['auth', 'login', '--claudeai'], ErrorText);
End;

Procedure FilterClaudeEnvironment(Source, Environment: TStrings);
Var
  I, J: Integer;
  VariableName: String;
  Metered: Boolean;
Begin
  If (Not Assigned(Source)) Or (Not Assigned(Environment)) Then
    Exit;
  Environment.Clear;
  For I := 0 To Source.Count - 1 Do
    Begin
      VariableName := Copy(Source[I], 1, Pos('=', Source[I]) - 1);
      Metered := False;
      For J := Low(ClaudeMeteredVariables) To High(ClaudeMeteredVariables) Do
        If CompareText(VariableName, ClaudeMeteredVariables[J]) = 0 Then
          Metered := True;
      For J := Low(ClaudeHostVariables) To High(ClaudeHostVariables) Do
        If CompareText(VariableName, ClaudeHostVariables[J]) = 0 Then
          Metered := True;
      For J := Low(ClaudeHostVariablePrefixes) To High(ClaudeHostVariablePrefixes) Do
        If CompareText(Copy(VariableName, 1, Length(ClaudeHostVariablePrefixes[J])), ClaudeHostVariablePrefixes[J]) = 0 Then
          Metered := True;
      If Not Metered Then
        Environment.Add(Source[I]);
    End;
End;

Procedure SetClaudeToolTimeout(Environment: TStrings);
Var
  I: Integer;
Begin
  If Not Assigned(Environment) Then
    Exit;
  For I := Environment.Count - 1 DownTo 0 Do
    If CompareText(Copy(Environment[I], 1, Pos('=', Environment[I]) - 1), 'MCP_TOOL_TIMEOUT') = 0 Then
      Environment.Delete(I);
  Environment.Add('MCP_TOOL_TIMEOUT=' + IntToStr(ClaudeMCPToolTimeoutMs));
End;

Procedure BuildClaudeEnvironment(Environment: TStrings);
Var
  Source: TStringList;
  I: Integer;
Begin
  If Not Assigned(Environment) Then
    Exit;
  Source := TStringList.Create;
  Try
    For I := 1 To GetEnvironmentVariableCount Do
      Source.Add(GetEnvironmentString(I));
    FilterClaudeEnvironment(Source, Environment);
    SetClaudeToolTimeout(Environment);
  Finally
    Source.Free;
  End;
End;

Function JsonStringField(Root: TJSONObject; Const Key: String): String;
Begin
  { A missing subscription is a JSON null, not a string. }
  If Root.Find(Key) Is TJSONString Then
    Result := Root.Get(Key, '')
  Else
    Result := '';
End;

Function ParseClaudeAccount(Const JsonText: String; Out Account: TClaudeAccount): Boolean;
Var
  Data: TJSONData;
  Root: TJSONObject;
Begin
  Result := False;
  Account := Default(TClaudeAccount);
  Data := Nil;
  Try
    Try
      Data := GetJSON(JsonObjectText(JsonText));
    Except
      On EParserError Do
        Exit;
    End;
    If Not (Data Is TJSONObject) Then
      Exit;
    Root := TJSONObject(Data);
    If Not (Root.Find('loggedIn') Is TJSONBoolean) Then
      Exit;
    Account.SignedIn := Root.Get('loggedIn', False);
    Account.AuthMethod := JsonStringField(Root, 'authMethod');
    Account.ApiProvider := JsonStringField(Root, 'apiProvider');
    Account.KeySource := JsonStringField(Root, 'apiKeySource');
    Account.SubscriptionType := JsonStringField(Root, 'subscriptionType');
    Result := True;
  Finally
    Data.Free;
  End;
End;

Function ReadClaudeAccount(Const Executable: String; Out Account: TClaudeAccount; Out ErrorText: String): Boolean;
Var
  Args, Environment: TStringList;
  StdoutText, StderrText: String;
  ExitCode: Integer;
Begin
  Result := False;
  Account := Default(TClaudeAccount);
  ErrorText := '';
  Args := TStringList.Create;
  Environment := TStringList.Create;
  Try
    Args.Add('auth');
    Args.Add('status');
    Args.Add('--json');
    BuildClaudeEnvironment(Environment);
    If Not RunCaptured(Executable, '', Args, Environment, '', ClaudeStatusTimeoutMs, StdoutText, StderrText, ExitCode,
      ErrorText) Then
      Exit;
    If Not ParseClaudeAccount(StdoutText, Account) Then
      Begin
        ErrorText := 'Claude Code did not report its sign-in state.';
        Exit;
      End;
    Result := True;
  Finally
    Environment.Free;
    Args.Free;
  End;
End;

Function ReadClaudeModels(Const Executable: String; Out ModelsJson, ErrorText: String): Boolean;
Const
  RequestId = 'lazarus-models';
Var
  Args, Environment: TStringList;
  StdoutText, StderrText: String;
  ExitCode: Integer;
Begin
  Result := False;
  ModelsJson := '';
  ErrorText := '';
  Args := TStringList.Create;
  Environment := TStringList.Create;
  Try
    { The SDK's initialize request. It answers from the sign-in without sending anything to a model. }
    Args.Add('-p');
    Args.Add('--input-format');
    Args.Add('stream-json');
    Args.Add('--output-format');
    Args.Add('stream-json');
    Args.Add('--verbose');
    Args.Add('--no-session-persistence');
    BuildClaudeEnvironment(Environment);
    If Not RunCaptured(Executable, '', Args, Environment,
      '{"type":"control_request","request_id":"' + RequestId + '","request":{"subtype":"initialize"}}' + LineEnding,
      ClaudeStatusTimeoutMs, StdoutText, StderrText, ExitCode, ErrorText) Then
      Exit;
    If Not ClaudeModelsFromControlResponse(StdoutText, RequestId, ModelsJson) Then
      Begin
        ErrorText := 'Claude Code did not list its models.';
        If Trim(StderrText) <> '' Then
          ErrorText := ErrorText + ' ' + Trim(Copy(StderrText, 1, 300));
        Exit;
      End;
    Result := True;
  Finally
    Environment.Free;
    Args.Free;
  End;
End;

Function ClaudeAccountIsSubscription(Const Account: TClaudeAccount): Boolean;
Begin
  Result := Account.SignedIn And (Account.AuthMethod = 'claude.ai') And (Account.ApiProvider = 'firstParty') And
    (Account.SubscriptionType <> '');
End;

Function ClaudeAccountText(Const Account: TClaudeAccount): String;
Begin
  If ClaudeAccountIsSubscription(Account) Then
    Result := 'Signed in with a Claude ' + UpperCase(Copy(Account.SubscriptionType, 1, 1)) +
      Copy(Account.SubscriptionType, 2, MaxInt) + ' subscription.'
  Else If Not Account.SignedIn Then
    Result := 'Claude Code is not signed in. Use Sign in with Claude.'
  Else If Account.ApiProvider <> 'firstParty' Then
    Result := 'Claude Code is set to use ' + Account.ApiProvider + ', not a Claude subscription. ' +
      'This assistant does not send Claude turns that are billed per use.'
  Else If Account.KeySource <> '' Then
    Result := 'Claude Code is using an API key from ' + Account.KeySource + ', which is billed per use. ' +
      'Remove it from Claude Code settings, or sign in with Claude.'
  Else
    Result := 'Claude Code is not using a Claude subscription (found ' + Account.AuthMethod + '). ' +
      'Use Sign in with Claude.';
End;

Procedure ForgetClaudeAccounts;
Begin
  EnterCriticalSection(AccountLock);
  Try
    ConfirmedExecutables.Clear;
  Finally
    LeaveCriticalSection(AccountLock);
  End;
End;

Function ClaudeAccountConfirmed(Const Executable: String): Boolean;
Begin
  EnterCriticalSection(AccountLock);
  Try
    Result := ConfirmedExecutables.IndexOf(Executable) >= 0;
  Finally
    LeaveCriticalSection(AccountLock);
  End;
End;

Procedure ConfirmClaudeAccount(Const Executable: String);
Begin
  EnterCriticalSection(AccountLock);
  Try
    If ConfirmedExecutables.IndexOf(Executable) < 0 Then
      ConfirmedExecutables.Add(Executable);
  Finally
    LeaveCriticalSection(AccountLock);
  End;
End;

{ Checked once per executable per IDE session, then trusted. The turn itself runs in the same scrubbed environment. }
Function EnsureClaudeSubscription(Const Executable: String; Out ErrorText: String): Boolean;
Var
  Account: TClaudeAccount;
Begin
  Result := ClaudeAccountConfirmed(Executable);
  ErrorText := '';
  If Result Then
    Exit;
  If Not ReadClaudeAccount(Executable, Account, ErrorText) Then
    Exit;
  If Not ClaudeAccountIsSubscription(Account) Then
    Begin
      ErrorText := ClaudeAccountText(Account);
      Exit;
    End;
  ConfirmClaudeAccount(Executable);
  Result := True;
End;

Function TAssistantClaudeRun.IsCancelled: Boolean;
Begin
  Result := InterlockedCompareExchange(CancelFlag, 0, 0) <> 0;
End;

Procedure TAssistantClaudeRun.ProcessStarted;
Begin
  EnterCriticalSection(Lock);
  Try
    Latest.Started := True;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Procedure TAssistantClaudeRun.NoteEvent(Kind: TAssistantEventKind; Const Text: String; Const ToolName: String;
  Const ToolId: String; Ok: Boolean; Const AttachmentsJson: String);
Var
  Event: TAssistantEvent;
Begin
  If Not Assigned(Events) Then
    Exit;
  Event := MakeAssistantEvent(Kind, apWaiting, Text, ToolName, ToolId, Ok, 0, AttachmentsJson);
  If Kind In [aekToolStarted, aekToolCompleted] Then
    Event.Phase := apTools;
  If Kind = aekTurnStarted Then
    Event.PromptOrigin := Settings.PromptOrigin;
  Events.Append(Event);
End;

Procedure TAssistantClaudeRun.NoteStreamTools;
Var
  I: Integer;
  Step: TClaudeToolStep;
  Name: String;
Begin
  { Called under Lock. File append stays on the event log's own lock. }
  For I := NotedStarts To High(Latest.Tools) Do
    Begin
      Step := Latest.Tools[I];
      Name := ClaudeToolDisplayName(Step.Name);
      NoteEvent(aekToolStarted, Step.Input, Name, Step.Id);
    End;
  NotedStarts := Length(Latest.Tools);
  If Not Assigned(NotedDone) Then
    Exit;
  For I := 0 To High(Latest.Tools) Do
    Begin
      Step := Latest.Tools[I];
      If (Not Step.Done) Or (Step.Id = '') Or (NotedDone.IndexOf(Step.Id) >= 0) Then
        Continue;
      NotedDone.Add(Step.Id);
      Name := ClaudeToolDisplayName(Step.Name);
      NoteEvent(aekToolCompleted, Step.Output, Name, Step.Id, Not Step.IsError);
    End;
End;

Procedure TAssistantClaudeRun.ReceiveLine(Const Line: String);
Var
  ToolsChanged: Boolean;
Begin
  If Not ApplyClaudeStreamLine(Line, Stream) Then
    Exit;
  ToolsChanged := False;
  EnterCriticalSection(Lock);
  Try
    Latest.ReportedModel := Stream.Model;
    Latest.Content := ClaudeStreamShownText(Stream);
    Latest.ToolCalls := Stream.ToolCalls;
    { Dynamic arrays are shared on assignment, not copied on write. The form reads this one without the lock.
      Copied only when a call was added or finished: most lines are text, and the copy grows with the turn. }
    If Stream.ToolRevision <> PublishedToolRevision Then
      Begin
        Latest.Tools := Copy(Stream.Tools);
        PublishedToolRevision := Stream.ToolRevision;
        ToolsChanged := True;
      End;
    Latest.Thinking := Stream.Thinking;
    Latest.Denials := Stream.Denials;
    Latest.SessionId := Stream.SessionId;
    Latest.KeySource := Stream.KeySource;
    Latest.RateLimitJson := Stream.RateLimitJson;
    Latest.RateLimitStatus := Stream.RateLimitStatus;
    Latest.ContextTokens := Stream.ContextTokens;
    Latest.UsageState := Stream.Turn.UsageState;
    Latest.InputTokens := Stream.Turn.InputTokens;
    Latest.OutputTokens := Stream.Turn.OutputTokens;
    Latest.CachedInputTokens := Stream.Turn.CachedInputTokens;
    Latest.HasCached := Stream.Turn.HasCached;
    If ToolsChanged Then
      NoteStreamTools;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Constructor TAssistantClaudeRun.Create(Const TurnSettings: TClaudeTurnSettings; Const TurnPrompt: String);
Begin
  InitCriticalSection(Lock);
  Settings := TurnSettings;
  If Settings.TimeoutMs < 1 Then
    Settings.TimeoutMs := ClaudeTurnTimeoutMs;
  Prompt := TurnPrompt;
  PromptOrigins := [Settings.PromptOrigin];
  ClearClaudeStream(Stream);
  Latest := Default(TClaudeRunSnapshot);
  Latest.UsageState := ClaudeUsageUnavailable;
  Events := TAssistantEventLog.Create(Settings.EventsFile);
  NotedDone := TStringList.Create;
  SteerLines := TStringList.Create;
  NotedStarts := 0;
  CancelFlag := 0;
  FreeOnTerminate := False;
  { Last: this starts the thread. }
  Inherited Create(False);
End;

Destructor TAssistantClaudeRun.Destroy;
Begin
  Cancel;
  WaitFor;
  FreeAndNil(Events);
  FreeAndNil(NotedDone);
  FreeAndNil(SteerLines);
  DoneCriticalSection(Lock);
  Inherited Destroy;
End;

Procedure TAssistantClaudeRun.Cancel;
Begin
  InterlockedExchange(CancelFlag, 1);
End;

Function TAssistantClaudeRun.Snapshot: TClaudeRunSnapshot;
Begin
  EnterCriticalSection(Lock);
  Try
    Result := Latest;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Function TAssistantClaudeRun.KeySource: String;
Begin
  EnterCriticalSection(Lock);
  Try
    Result := Latest.KeySource;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Function TAssistantClaudeRun.TakeEvents: TAssistantEventArray;
Begin
  { Under Lock: a kept program's worker replaces the log between turns. }
  EnterCriticalSection(Lock);
  Try
    If Assigned(Events) Then
      Result := Events.TakePending
    Else
      Result := Nil;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Function TAssistantClaudeRun.TurnSnapshot: TAssistantTurnSnapshot;
Var
  OpenTool: Boolean;
Begin
  Result := EmptyAssistantTurnSnapshot;
  EnterCriticalSection(Lock);
  Try
    Result.Content := Latest.Content;
    Result.Thinking := Latest.Thinking;
    Result.ErrorText := Latest.ErrorText;
    { A program that never started has run nothing; one that started may have. }
    If Latest.ErrorText = '' Then
      Result.Fault := afkNone
    Else If (Latest.ErrorText = 'Cancelled.') Or IsCancelled Then
      Result.Fault := afkCancelled
    Else If Not Latest.Started Then
      Result.Fault := afkStartFailed
    Else
      Result.Fault := afkTurnFailed;
    Result.PromptOrigins := Copy(PromptOrigins);
    Result.Attribution.ReportedModel := Latest.ReportedModel;
    Result.Done := Latest.Done;
    Result.ToolCount := Latest.ToolCalls;
    Result.ReplaySafe := Latest.ToolCalls = 0;
    OpenTool := (Length(Latest.Tools) > 0) And (Not Latest.Tools[High(Latest.Tools)].Done) And (Not Latest.Done);
    Result.Usage.InputTokens := Latest.InputTokens;
    Result.Usage.OutputTokens := Latest.OutputTokens;
    Result.Usage.CachedInputTokens := Latest.CachedInputTokens;
    Result.Usage.HasCached := Latest.HasCached;
    Result.Usage.ContextTokens := Latest.ContextTokens;
    Result.Usage.RateLimitJson := Latest.RateLimitJson;
    Result.Usage.Reported := Latest.UsageState = ClaudeUsageReported;
    Result.Usage.HasReasoning := Latest.Thinking <> '';
  Finally
    LeaveCriticalSection(Lock);
  End;
  If OpenTool Then
    Result.Phase := AssistantPhaseRunning
  Else If Result.Content <> '' Then
    Result.Phase := AssistantPhaseStreaming
  Else If Result.Thinking <> '' Then
    Result.Phase := AssistantPhaseThinking
  Else
    Result.Phase := AssistantPhaseWaiting;
  EnterCriticalSection(Lock);
  Try
    If Assigned(Events) Then
      Begin
        Result.EventsFile := Events.FileName;
        If Events.ToolRan Then
          Result.ReplaySafe := False;
      End;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Function CheckTurnSettings(Const Settings: TClaudeTurnSettings; Out ErrorText: String): Boolean;
Begin
  Result := False;
  If Not FileIsExecutable(Settings.Executable) Then
    ErrorText := 'Claude Code was not found. Browse to the installed executable.'
  Else If (Settings.WorkingDirectory <> '') And (Not DirectoryExists(Settings.WorkingDirectory)) Then
    ErrorText := 'The working directory does not exist.'
  Else
    Begin
      ErrorText := '';
      Result := True;
    End;
End;

Procedure TAssistantClaudeRun.Execute;
Var
  Args, Environment: TStringList;
  StdoutText, StderrText, ErrorText, SystemPromptFile: String;
  ExitCode: Integer;
  Answered: Boolean;
Begin
  If Settings.Session Then
    Begin
      ExecuteSession;
      Exit;
    End;
  ErrorText := '';
  SystemPromptFile := '';
  Answered := False;
  Args := TStringList.Create;
  Environment := TStringList.Create;
  NoteEvent(aekTurnStarted, Settings.Model);
  Try
    Try
      If IsCancelled Then
        ErrorText := 'Cancelled.'
      Else If CheckTurnSettings(Settings, ErrorText) And EnsureClaudeSubscription(Settings.Executable, ErrorText) And
        ((Trim(Settings.SystemPrompt) = '') Or
         WriteClaudeTempFile('lazarus-claude-system-', Trim(Settings.SystemPrompt), SystemPromptFile, ErrorText)) Then
        Begin
          AppendClaudeTurnArguments(Settings.Model, Settings.Effort, Settings.SessionId, Settings.Resume, Args);
          AppendClaudeModeArguments(Settings.ToolScope, Settings.MCPConfigFile, SystemPromptFile, Args);
          If Settings.StreamInput Then
            Begin
              Args.Add('--input-format');
              Args.Add('stream-json');
            End;
          BuildClaudeEnvironment(Environment);
          If RunCaptured(Settings.Executable, Settings.WorkingDirectory, Args, Environment, Prompt, Settings.TimeoutMs,
            StdoutText, StderrText, ExitCode, ErrorText, @IsCancelled, @ProcessStarted, @ReceiveLine) Then
            Answered := ClaudeTurnOutcome(Stream, ExitCode, StderrText, ErrorText);
        End;
      If IsCancelled Then
        ErrorText := 'Cancelled.'
      Else If (Not Answered) And (ErrorText = '') Then
        ErrorText := 'Claude Code did not complete the turn.';
    Except
      On Error: Exception Do
        If IsCancelled Then
          ErrorText := 'Cancelled.'
        Else If Error.Message <> '' Then
          ErrorText := Error.Message
        Else
          ErrorText := Error.ClassName;
    End;
  Finally
    If SystemPromptFile <> '' Then
      DeleteFile(SystemPromptFile);
    Environment.Free;
    Args.Free;
  End;
  PublishTurnEnd(ErrorText);
End;

{ The finished turn's text, usage and calls, then Done. ErrorText empty is an answer. }
Procedure TAssistantClaudeRun.PublishTurnEnd(Const ErrorText: String);
Begin
  EnterCriticalSection(Lock);
  Try
    If ErrorText = '' Then
      Begin
        { Every text block, so the final answer matches what was shown while it streamed. }
        If Stream.Text <> '' Then
          Latest.Content := Stream.Text
        Else
          Latest.Content := Stream.Turn.Text;
      End
    Else
      Latest.ErrorText := ErrorText;
    Latest.UsageState := Stream.Turn.UsageState;
    Latest.InputTokens := Stream.Turn.InputTokens;
    Latest.OutputTokens := Stream.Turn.OutputTokens;
    Latest.CachedInputTokens := Stream.Turn.CachedInputTokens;
    Latest.HasCached := Stream.Turn.HasCached;
    Latest.Tools := Copy(Stream.Tools);
    Latest.Thinking := Stream.Thinking;
    Latest.ReportedModel := Stream.Model;
    Latest.Done := True;
    NoteStreamTools;
  Finally
    LeaveCriticalSection(Lock);
  End;
  If ErrorText <> '' Then
    NoteEvent(aekError, ErrorText, '', '', False)
  Else
    NoteEvent(aekTurnEnded, Latest.Content);
End;

{ One stream-json line without its line ending: the transport adds its own and refuses a frame that holds one. }
Function MessageFrame(Const MessageLine: String): String;
Begin
  Result := MessageLine;
  While (Result <> '') And (Result[Length(Result)] In [#10, #13]) Do
    SetLength(Result, Length(Result) - 1);
End;

{ Worker side of BeginNextTurn: a new stream and events file for the turn. The init event came once, at the start
  of the program, so its billing source is kept. }
Procedure TAssistantClaudeRun.StartNextTurn(Const EventsFile: String);
Var
  Billing: String;
Begin
  Billing := Stream.KeySource;
  ClearClaudeStream(Stream);
  Stream.KeySource := Billing;
  EnterCriticalSection(Lock);
  Try
    FreeAndNil(Events);
    Events := TAssistantEventLog.Create(EventsFile);
    NotedStarts := 0;
    NotedDone.Clear;
    PublishedToolRevision := 0;
  Finally
    LeaveCriticalSection(Lock);
  End;
  NoteEvent(aekTurnStarted, Settings.Model);
End;

{ One program for many turns. Each turn is one user message line and ends at its result event; the program then
  waits for the next line. Cancel, the turn limit, or the program ending stops it, and a turn in progress then fails
  with that reason. A turn that ran a tool is never sent again here: recovery decides that, as for a single turn. }
Procedure TAssistantClaudeRun.ExecuteSession;
Var
  Args, Environment, Steers: TStringList;
  Transport: TAssistantCodexTransport;
  ErrorText, SystemPromptFile, Frame, NextLine, NextEvents, Detail: String;
  TurnStarted: QWord;
  Busy, Got: Boolean;
  I, Sent, SeenResults: Integer;
Begin
  ErrorText := '';
  SystemPromptFile := '';
  Busy := True;
  Sent := 1;
  SeenResults := 0;
  Transport := Nil;
  Args := TStringList.Create;
  Environment := TStringList.Create;
  Steers := TStringList.Create;
  NoteEvent(aekTurnStarted, Settings.Model);
  Try
    Try
      If IsCancelled Then
        ErrorText := 'Cancelled.'
      Else If CheckTurnSettings(Settings, ErrorText) And EnsureClaudeSubscription(Settings.Executable, ErrorText) And
        ((Trim(Settings.SystemPrompt) = '') Or
         WriteClaudeTempFile('lazarus-claude-system-', Trim(Settings.SystemPrompt), SystemPromptFile, ErrorText)) Then
        Begin
          AppendClaudeTurnArguments(Settings.Model, Settings.Effort, Settings.SessionId, Settings.Resume, Args);
          AppendClaudeModeArguments(Settings.ToolScope, Settings.MCPConfigFile, SystemPromptFile, Args);
          Args.Add('--input-format');
          Args.Add('stream-json');
          { Each message is echoed when Claude Code takes it in, so a turn knows when an added message is answered. }
          Args.Add('--replay-user-messages');
          BuildClaudeEnvironment(Environment);
          Transport := TAssistantCodexTransport.Create(ClaudeSessionWriteTimeoutMs, 'Claude Code',
            ClaudeSessionMaxFrameBytes, ClaudeSessionMaxQueueBytes);
          If Not Transport.Start(Settings.Executable, Settings.WorkingDirectory, Args, Environment) Then
            ErrorText := ClaudeStartFailureText(Transport.LastError)
          Else
            Begin
              ProcessStarted;
              Transport.Queue(MessageFrame(Prompt));
              TurnStarted := GetTickCount64;
              While True Do
                Begin
                  If IsCancelled Then
                    Begin
                      ErrorText := 'Cancelled.';
                      Break;
                    End;
                  Transport.Poll;
                  Got := False;
                  While Transport.TakeFrame(Frame) Do
                    Begin
                      Got := True;
                      ReceiveLine(Frame);
                      { A result ends the turn once every message sent in it has been taken in. Claude Code answers a
                        message added after the model finished with a further result (seen with 2.1.330). }
                      If Busy And (Stream.Results <> SeenResults) And (Stream.Replayed >= Sent) Then
                        Begin
                          SeenResults := Stream.Results;
                          If ClaudeTurnOutcome(Stream, 0, '', Detail) Then
                            Detail := '';
                          { Done only if no message is waiting to be added; Steer is refused once Done is set. }
                          EnterCriticalSection(Lock);
                          Try
                            If SteerLines.Count = 0 Then
                              Begin
                                PublishTurnEnd(Detail);
                                Busy := False;
                              End;
                          Finally
                            LeaveCriticalSection(Lock);
                          End;
                        End;
                    End;
                  If Transport.LastError <> '' Then
                    Begin
                      { The program ended. While idle that only ends the session; during a turn it is the turn's error. }
                      If Busy Then
                        If (Not ClaudeTurnOutcome(Stream, Transport.ExitCode, Transport.StderrTail, ErrorText)) And
                          (ErrorText = 'Claude Code did not complete the turn.') Then
                          ErrorText := Transport.LastError;
                      Break;
                    End;
                  If Busy And (GetTickCount64 - TurnStarted >= QWord(Settings.TimeoutMs)) Then
                    Begin
                      ErrorText := 'Claude Code did not finish within the turn limit.';
                      Break;
                    End;
                  NextLine := '';
                  NextEvents := '';
                  Steers.Clear;
                  EnterCriticalSection(Lock);
                  Try
                    If Busy Then
                      Begin
                        Steers.AddStrings(SteerLines);
                        SteerLines.Clear;
                      End
                    Else If PendingLine <> '' Then
                      Begin
                        NextLine := PendingLine;
                        NextEvents := PendingEventsFile;
                        PendingLine := '';
                        PendingEventsFile := '';
                      End;
                  Finally
                    LeaveCriticalSection(Lock);
                  End;
                  For I := 0 To Steers.Count - 1 Do
                    If Transport.Queue(MessageFrame(Steers[I])) Then
                      Inc(Sent);
                  If NextLine <> '' Then
                    Begin
                      StartNextTurn(NextEvents);
                      Transport.Queue(MessageFrame(NextLine));
                      TurnStarted := GetTickCount64;
                      Busy := True;
                      Sent := 1;
                      SeenResults := 0;
                    End;
                  If Not Got Then
                    Sleep(5);
                End;
            End;
        End;
      If (ErrorText = 'Cancelled.') Or IsCancelled Then
        ErrorText := 'Cancelled.';
    Except
      On Error: Exception Do
        If IsCancelled Then
          ErrorText := 'Cancelled.'
        Else If Error.Message <> '' Then
          ErrorText := Error.Message
        Else
          ErrorText := Error.ClassName;
    End;
  Finally
    { Stop ends the program and everything it started. }
    If Assigned(Transport) Then
      Transport.Stop;
    FreeAndNil(Transport);
    If SystemPromptFile <> '' Then
      DeleteFile(SystemPromptFile);
    Steers.Free;
    Environment.Free;
    Args.Free;
  End;
  EnterCriticalSection(Lock);
  Try
    Ended := True;
    { A turn waiting to start never ran: it fails like a program that did not start. }
    If PendingLine <> '' Then
      Begin
        PendingLine := '';
        Busy := True;
        If ErrorText = '' Then
          ErrorText := 'Claude Code ended before the turn started.';
      End;
  Finally
    LeaveCriticalSection(Lock);
  End;
  If Busy Then
    Begin
      If ErrorText = '' Then
        ErrorText := 'Claude Code did not complete the turn.';
      PublishTurnEnd(ErrorText);
    End;
End;

Function TAssistantClaudeRun.KeepsSession: Boolean;
Begin
  EnterCriticalSection(Lock);
  Try
    Result := Settings.Session And (Not Ended) And (Not IsCancelled);
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Function TAssistantClaudeRun.CanContinue(Const TurnSettings: TClaudeTurnSettings): Boolean;
Begin
  Result := KeepsSession And TurnSettings.Session And (TurnSettings.Executable = Settings.Executable) And
    (TurnSettings.Model = Settings.Model) And (TurnSettings.Effort = Settings.Effort) And
    (TurnSettings.ToolScope = Settings.ToolScope) And (TurnSettings.WorkingDirectory = Settings.WorkingDirectory) And
    (TurnSettings.MCPConfigFile = Settings.MCPConfigFile) And (TurnSettings.SessionId = Settings.SessionId) And
    (TurnSettings.SessionId <> '');
End;

Function TAssistantClaudeRun.BeginNextTurn(Const MessageLine, EventsFile: String; Origin: TAssistantPromptOrigin): Boolean;
Begin
  Result := False;
  If MessageLine = '' Then
    Exit;
  EnterCriticalSection(Lock);
  Try
    If (Not Settings.Session) Or Ended Or IsCancelled Or (Not Latest.Done) Or (PendingLine <> '') Then
      Exit;
    PendingLine := MessageLine;
    Settings.PromptOrigin := Origin;
    PromptOrigins := [Origin];
    PendingEventsFile := EventsFile;
    { The new turn is visible at once, so a poll before the worker takes it does not see the last turn's end. }
    Latest.ReportedModel := '';
    Latest.Content := '';
    Latest.ErrorText := '';
    Latest.ToolCalls := 0;
    Latest.Tools := Nil;
    Latest.Thinking := '';
    Latest.Denials := 0;
    Latest.UsageState := ClaudeUsageUnavailable;
    Latest.InputTokens := 0;
    Latest.OutputTokens := 0;
    Latest.CachedInputTokens := 0;
    Latest.HasCached := False;
    Latest.Done := False;
    SteerLines.Clear;
    Result := True;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Function TAssistantClaudeRun.Steer(Const MessageLine: String; Origin: TAssistantPromptOrigin): Boolean;
Begin
  Result := False;
  If MessageLine = '' Then
    Exit;
  EnterCriticalSection(Lock);
  Try
    If (Not Settings.Session) Or Ended Or IsCancelled Or Latest.Done Then
      Exit;
    SteerLines.Add(MessageLine);
    PromptOrigins := Concat(PromptOrigins, [Origin]);
    Result := True;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Initialization

InitCriticalSection(AccountLock);
ConfirmedExecutables := TStringList.Create;
HarnessSessions := TStringList.Create;

Finalization

FreeAndNil(HarnessSessions);
FreeAndNil(ConfirmedExecutables);
DoneCriticalSection(AccountLock);

End.
