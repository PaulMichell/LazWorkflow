Program AssistantClaudeClientTest;

{ Fixture coverage for the Claude Code wrapper. Does not start claude and does
  not read account files. (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads, BaseUnix,
  {$ENDIF}
  {$IFDEF WINDOWS}
  Windows, Process,
  {$ENDIF}
  Interfaces,
  {$IFDEF TEST_PRIVATE_SAVE}AssistantTestIDEHost, SafeFileAccess, FileFailureFixtures, WorkflowSettings,{$ENDIF}
  Classes, SysUtils, LazFileUtils, fpjson, jsonparser, AssistantConversation, AssistantClaudeClient,
  AssistantClaudeStream, AssistantClaudeInput,
  AssistantImages, ClaudeCaptureSupport, ProcessSession, AssistantEvents;

Const
  UsageFixture = '{"result":"fixture answer","usage":{"input_tokens":9,"output_tokens":3,"cost":1.25}}';
  NoUsageFixture = '{"result":"plain answer"}';
  { Claude Code 2.1.312 stderr for an unknown mode. }
  RefusedModeFixture = 'error: option ''--permission-mode <mode>'' argument ''ask'' is invalid. ' +
    'Allowed choices are acceptEdits, auto, bypassPermissions, manual, dontAsk, plan.';

Procedure Check(Const Name: String; OK: Boolean);
Begin
  If Not OK Then
    Begin
      WriteLn('FAIL ', Name);
      Halt(1);
    End;
  WriteLn('ok   ', Name);
End;

Function UnitSource: String;
Var
  Candidates: Array[0..3] Of String;
  Lines: TStringList;
  I: Integer;
Begin
  Result := '';
  Candidates[0] := ExpandFileName('Source/LazAssistantTools/AssistantClaudeClient.pas');
  Candidates[1] := ExpandFileName('../Source/LazAssistantTools/AssistantClaudeClient.pas');
  Candidates[2] := ExpandFileName('../../Source/LazAssistantTools/AssistantClaudeClient.pas');
  Candidates[3] := ExpandFileName(ExtractFilePath(ParamStr(0)) + '../Source/LazAssistantTools/AssistantClaudeClient.pas');
  Lines := TStringList.Create;
  Try
    For I := 0 To High(Candidates) Do
      If FileExists(Candidates[I]) Then
        Begin
          Lines.LoadFromFile(Candidates[I]);
          Result := Lines.Text;
          Exit;
        End;
  Finally
    Lines.Free;
  End;
End;

{ Captured from Claude Code 2.1.312 and redacted. See Tests/Fixtures/Claude/README.md. }
Function FixtureText(Const Name: String): String;
Var
  Candidates: Array[0..2] Of String;
  Lines: TStringList;
  I: Integer;
Begin
  Result := '';
  Candidates[0] := ExpandFileName('Tests/Fixtures/Claude/' + Name);
  Candidates[1] := ExpandFileName('../Tests/Fixtures/Claude/' + Name);
  Candidates[2] := ExpandFileName(ExtractFilePath(ParamStr(0)) + '../Tests/Fixtures/Claude/' + Name);
  Lines := TStringList.Create;
  Try
    For I := 0 To High(Candidates) Do
      If FileExists(Candidates[I]) Then
        Begin
          Lines.LoadFromFile(Candidates[I]);
          Result := Lines.Text;
          Exit;
        End;
  Finally
    Lines.Free;
  End;
  WriteLn('FAIL fixture not found: ', Name);
  Halt(1);
End;

{ The file's exact bytes, or empty when it cannot be read. }
Function WholeFileText(Const FileName: String): String;
Var
  Stream: TFileStream;
Begin
  Result := '';
  If Not FileExists(FileName) Then
    Exit;
  Stream := TFileStream.Create(FileName, fmOpenRead Or fmShareDenyNone);
  Try
    SetLength(Result, Stream.Size);
    If Stream.Size > 0 Then
      Stream.ReadBuffer(Result[1], Stream.Size);
  Finally
    Stream.Free;
  End;
End;

{ True when both texts parse to the same JSON value, whatever their spacing. }
Function SameJson(Const Left, Right: String): Boolean;
Var
  A, B: TJSONData;
Begin
  Result := False;
  A := Nil;
  B := Nil;
  Try
    A := GetJSON(Left);
    B := GetJSON(Right);
    Result := A.AsJSON = B.AsJSON;
  Except
    Result := False;
  End;
  A.Free;
  B.Free;
End;

Procedure TestImageInput;
Var
  Images: TClaudeImageArray;
  Line, ErrorText, Root: String;
Begin
  SetLength(Images, 1);
  Images[0].MediaType := 'image/png';
  Images[0].Data := 'iVBORw0KGgo=';
  Line := ClaudeUserMessageLine('What is this?', Images);
  Check('a picture message is one line ending in a line feed',
    (Length(Line) > 1) And (Line[Length(Line)] = #10) And (Pos(#10, Line) = Length(Line)));
  { CaptureImageMessage built the line that the image-input capture sent. }
  Check('one picture matches the captured message shape',
    SameJson(Line, CaptureImageMessage('What is this?', 'image/png', 'iVBORw0KGgo=', cmsPlain)));

  SetLength(Images, 2);
  Images[1].MediaType := 'image/jpeg';
  Images[1].Data := '/9j/4AAQ';
  Line := ClaudeUserMessageLine('Two' + #10 + 'lines', Images);
  Check('two pictures follow the text block in order', SameJson(Line,
    '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Two\nlines"},' +
    '{"type":"image","source":{"type":"base64","media_type":"image/png","data":"iVBORw0KGgo="}},' +
    '{"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"/9j/4AAQ"}}]}}'));
  Check('a line feed in the text stays inside the one line', Pos(#10, Line) = Length(Line));

  Root := GetTempDir + 'laz-claude-images-' + IntToStr(GetProcessID);
  ForceDirectories(Root);
  Try
    Check('no refs gives no pictures', ClaudeImagesFromRefs(Root, '', Images, ErrorText) And (Length(Images) = 0) And
      (ErrorText = ''));
    Check('an empty ref list gives no pictures', ClaudeImagesFromRefs(Root, '[]', Images, ErrorText) And
      (Length(Images) = 0));
    Check('a missing upload copy fails the send', (Not ClaudeImagesFromRefs(Root,
      '[{"id":"img1","name":"red.png","upload":".assistant/images/img1-upload.png","upload_mime":"image/png"}]',
      Images, ErrorText)) And (Length(Images) = 0) And (Pos(AssistantImageSendFailedPrefix, ErrorText) = 1));
    Check('a broken ref list fails the send', (Not ClaudeImagesFromRefs(Root, '{not json', Images, ErrorText)) And
      (Pos(AssistantImageSendFailedPrefix, ErrorText) = 1));
  Finally
    RemoveDir(Root);
  End;
End;

{$IFDEF UNIX}
Const
  { Stands in for claude. Answers auth status as a subscription; --model picks the behaviour. }
  FakeClaudeScript =
    '#!/bin/sh' + LineEnding +
    'if [ "$1" = "auth" ]; then' + LineEnding +
    '  printf ''%s\n'' ''{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","subscriptionType":"pro"}''' +
    LineEnding +
    '  exit 0' + LineEnding +
    'fi' + LineEnding +
    'model=""' + LineEnding +
    'printf ''%s\n'' "$@" > args.txt' + LineEnding +
    'while [ $# -gt 0 ]; do' + LineEnding +
    '  if [ "$1" = "--model" ]; then model="$2"; fi' + LineEnding +
    '  shift' + LineEnding +
    'done' + LineEnding +
    'case "$model" in' + LineEnding +
    '  refuse)' + LineEnding +
    '    echo "error: option ''--permission-mode <mode>'' argument ''ask'' is invalid." >&2' + LineEnding +
    '    exit 1 ;;' + LineEnding +
    '  hang)' + LineEnding +
    '    sleep 600 &' + LineEnding +
    '    echo $! > child.pid' + LineEnding +
    '    wait ;;' + LineEnding +
    '  *)' + LineEnding +
    '    cat > stdin.txt' + LineEnding +
    '    printf ''%s\n'' ''{"type":"system","subtype":"init","apiKeySource":"none","session_id":"s1"}''' + LineEnding +
    '    printf ''%s\n'' ''{"type":"assistant","message":{"content":[{"type":"text","text":"fake answer"}]}}''' + LineEnding +
    '    printf ''%s\n'' ''{"type":"result","subtype":"success","is_error":false,"result":"fake answer"}'' ;;' +
    LineEnding +
    'esac' + LineEnding;

Function WriteFakeClaude(Const Directory: String): String;
Var
  Lines: TStringList;
Begin
  Result := IncludeTrailingPathDelimiter(Directory) + 'claude';
  Lines := TStringList.Create;
  Try
    Lines.Text := FakeClaudeScript;
    Lines.SaveToFile(Result);
  Finally
    Lines.Free;
  End;
  FpChmod(Result, &755);
End;

Function WaitForRun(Run: TAssistantClaudeRun; TimeoutMs: Integer): TClaudeRunSnapshot;
Var
  Started: QWord;
Begin
  Started := GetTickCount64;
  Result := Run.Snapshot;
  While (Not Result.Done) And (GetTickCount64 - Started < QWord(TimeoutMs)) Do
    Begin
      Sleep(20);
      Result := Run.Snapshot;
    End;
End;

Function ReadChildPid(Const Directory: String; TimeoutMs: Integer): Integer;
Var
  Started: QWord;
  Lines: TStringList;
  PidFile: String;
Begin
  Result := 0;
  PidFile := IncludeTrailingPathDelimiter(Directory) + 'child.pid';
  Started := GetTickCount64;
  While (Not FileExists(PidFile)) And (GetTickCount64 - Started < QWord(TimeoutMs)) Do
    Sleep(20);
  If Not FileExists(PidFile) Then
    Exit;
  Sleep(50);
  Lines := TStringList.Create;
  Try
    Lines.LoadFromFile(PidFile);
    If Lines.Count > 0 Then
      Result := StrToIntDef(Trim(Lines[0]), 0);
  Finally
    Lines.Free;
  End;
End;
{$ENDIF}

{ Folds every line of a stream-json fixture. }
Function FoldFixture(Const Name: String): TClaudeStreamState;
Var
  Lines: TStringList;
  I: Integer;
Begin
  ClearClaudeStream(Result);
  Lines := TStringList.Create;
  Try
    Lines.Text := FixtureText(Name);
    For I := 0 To Lines.Count - 1 Do
      If Trim(Lines[I]) <> '' Then
        ApplyClaudeStreamLine(Lines[I], Result);
  Finally
    Lines.Free;
  End;
End;

Function SourceContains(Const Source, Needle: String): Boolean;
Begin
  Result := Pos(LowerCase(Needle), LowerCase(Source)) > 0;
End;

{ The desktop app keeps Claude Code off PATH. A planted tree checks version and finished-download selection. }
{$IFDEF WINDOWS}
Function CommandLineToArgvW(CommandLine: PWideChar; Out Count: Integer): PPWideChar; StdCall; External 'shell32.dll';

{ How a Windows program reads its arguments: the C runtime rules, which CommandLineToArgvW implements. }
Procedure SplitWindowsCommandLine(Const CommandLine: UnicodeString; Words: TStrings);
Var
  List: PPWideChar;
  Count, I: Integer;
Begin
  Words.Clear;
  List := CommandLineToArgvW(PWideChar(CommandLine), Count);
  If List = Nil Then
    Exit;
  Try
    For I := 0 To Count - 1 Do
      Words.Add(UTF8Encode(UnicodeString(List[I])));
  Finally
    LocalFree(HLOCAL(List));
  End;
End;

{ Child half of the round trip: each argument after the flag, as hex so nothing is lost on the way back. }
Procedure EchoArgumentsAndHalt;
Var
  Words: TStringList;
  I, J: Integer;
  Line: String;
Begin
  Words := TStringList.Create;
  Try
    SplitWindowsCommandLine(GetCommandLineW, Words);
    For I := 2 To Words.Count - 1 Do
      Begin
        Line := '';
        For J := 1 To Length(Words[I]) Do
          Line := Line + IntToHex(Ord(Words[I][J]), 2);
        WriteLn('arg:', Line);
      End;
  Finally
    Words.Free;
  End;
  Halt(0);
End;
{$ENDIF}

{$IFDEF WINDOWS}
{ Child half of the tree check: start a grandchild, report its id, then wait to be ended. }
Procedure SpawnGrandchildAndWait;
Var
  Grandchild: TProcess;
Begin
  Grandchild := TProcess.Create(Nil);
  Grandchild.Executable := ParamStr(0);
  Grandchild.Parameters.Add('--sleep');
  Grandchild.Options := [poNoConsole];
  Grandchild.Execute;
  WriteLn('grandchild:', Grandchild.ProcessID);
  Flush(Output);
  Sleep(60000);
  Halt(0);
End;

{ A stand-in for claude, chosen by the model name fake-model: it reports a subscription, then answers each
  stream-json user message. SLOW waits and folds in the next message (a steer); DIE ends without a result. }
Function FakeMessageText(Const Line: String): String;
Var
  Data: TJSONData;
Begin
  Result := '';
  Data := GetJSON(Line);
  Try
    If Data.FindPath('message.content[0].text') <> Nil Then
      Result := Data.FindPath('message.content[0].text').AsString;
  Finally
    Data.Free;
  End;
End;

Procedure FakeAnswer(Const Text: String);
Begin
  WriteLn('{"type":"assistant","message":{"content":[{"type":"text","text":"' + StringToJSONString(Text) + '"}]},' +
    '"session_id":"fake-session"}');
  WriteLn('{"type":"result","subtype":"success","is_error":false,"result":"' + StringToJSONString(Text) +
    '","session_id":"fake-session","usage":{"input_tokens":1,"output_tokens":1}}');
  Flush(Output);
End;

{ --replay-user-messages: Claude Code echoes each message when it takes it in. }
Procedure FakeReplay(Const Text: String);
Begin
  WriteLn('{"type":"user","isReplay":true,"message":{"role":"user","content":[{"type":"text","text":"' +
    StringToJSONString(Text) + '"}]},"session_id":"fake-session"}');
  Flush(Output);
End;

Procedure FakeClaudeAndHalt;
Var
  Line, Text, Steer: String;
Begin
  If ParamStr(1) = 'auth' Then
    Begin
      WriteLn('{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","subscriptionType":"pro"}');
      Halt(0);
    End;
  WriteLn('{"type":"system","subtype":"init","session_id":"fake-session","apiKeySource":"none","model":"fake"}');
  Flush(Output);
  While Not EOF(Input) Do
    Begin
      ReadLn(Input, Line);
      If Trim(Line) = '' Then
        Continue;
      Text := FakeMessageText(Line);
      FakeReplay(Text);
      If Text = 'DIE' Then
        Halt(3);
      If Pos('SLOW', Text) = 1 Then
        Begin
          { Taken in before the answer, as at a tool boundary: one result for both. }
          Sleep(1500);
          ReadLn(Input, Steer);
          FakeReplay(FakeMessageText(Steer));
          FakeAnswer('steered by ' + FakeMessageText(Steer));
        End
      Else If Pos('LATE', Text) = 1 Then
        Begin
          { As Claude Code 2.1.330 did with no tool call: the answer and its result, then the added message. }
          Sleep(1500);
          FakeAnswer('first answer');
          ReadLn(Input, Steer);
          FakeReplay(FakeMessageText(Steer));
          FakeAnswer('then ' + FakeMessageText(Steer));
        End
      Else
        FakeAnswer('echo: ' + Text);
    End;
  Halt(0);
End;

{ One kept program for several turns (plan 5.1), and a message added to a running turn (plan 5.2). }
Procedure TestClaudeSessionRun;
Var
  Settings, Other: TClaudeTurnSettings;
  Run: TAssistantClaudeRun;
  Snap: TClaudeRunSnapshot;
  None: TClaudeImageArray;

  Function WaitDone: TClaudeRunSnapshot;
  Var
    Deadline: QWord;
  Begin
    Deadline := GetTickCount64 + 20000;
    Repeat
      Sleep(10);
      Result := Run.Snapshot;
    Until Result.Done Or (GetTickCount64 > Deadline);
  End;

Begin
  None := Nil;
  ForgetClaudeAccounts;
  Settings := Default(TClaudeTurnSettings);
  Settings.Executable := ParamStr(0);
  Settings.Model := 'fake-model';
  Settings.ToolScope := awsNone;
  Settings.WorkingDirectory := GetTempDir(False);
  Settings.TimeoutMs := 20000;
  Settings.Session := True;
  Settings.StreamInput := True;
  Settings.SessionId := NewClaudeSessionId;
  Run := TAssistantClaudeRun.Create(Settings, ClaudeUserMessageLine('hello', None));
  Try
    Snap := WaitDone;
    Check('a kept program answers its first turn', Snap.Done And (Snap.ErrorText = '') And (Snap.Content = 'echo: hello'));
    Check('a kept program is still running after its turn', Run.KeepsSession);
    Check('the same settings continue the program', Run.CanContinue(Settings));
    Other := Settings;
    Other.Model := 'another-model';
    Check('another model needs a new program', Not Run.CanContinue(Other));
    Other := Settings;
    Other.SessionId := NewClaudeSessionId;
    Check('another session needs a new program', Not Run.CanContinue(Other));
    Check('the next turn starts in the same program', Run.BeginNextTurn(ClaudeUserMessageLine('second', None), ''));
    Check('a started turn is not done at once', Not Run.Snapshot.Done);
    Snap := WaitDone;
    Check('the second turn answers', Snap.Done And (Snap.ErrorText = '') And (Snap.Content = 'echo: second'));
    Check('a slow turn starts', Run.BeginNextTurn(ClaudeUserMessageLine('SLOW work', None), ''));
    Check('a turn cannot start while one runs', Not Run.BeginNextTurn(ClaudeUserMessageLine('queued', None), ''));
    Check('a message is added to the running turn', Run.Steer(ClaudeUserMessageLine('turn left', None)));
    Snap := WaitDone;
    Check('the running turn takes the added message', Snap.Done And (Snap.Content = 'steered by turn left'));
    Check('a message cannot be added between turns', Not Run.Steer(ClaudeUserMessageLine('late', None)));
    Check('a turn answered before the added message starts', Run.BeginNextTurn(ClaudeUserMessageLine('LATE list', None), ''));
    Check('a message is added before the answer ends', Run.Steer(ClaudeUserMessageLine('PINEAPPLE', None)));
    Snap := WaitDone;
    Check('the turn waits for the added message''s own result', Snap.Done And (Snap.ErrorText = '') And
      (Pos('first answer', Snap.Content) > 0) And (Pos('then PINEAPPLE', Snap.Content) > 0));
    Check('the next turn after a steered one is clean', Run.BeginNextTurn(ClaudeUserMessageLine('after', None), ''));
    Snap := WaitDone;
    Check('the next turn has only its own answer', Snap.Done And (Snap.Content = 'echo: after'));
    Check('a turn whose program ends starts', Run.BeginNextTurn(ClaudeUserMessageLine('DIE', None), ''));
    Snap := WaitDone;
    Check('a program that ends during a turn fails the turn', Snap.Done And (Snap.ErrorText <> ''));
    Check('a program that ended after starting is a turn failure, not a start failure',
      Run.TurnSnapshot.Fault = afkTurnFailed);
    Sleep(100);
    Check('an ended program is not kept', Not Run.KeepsSession);
    Check('an ended program takes no turn', Not Run.BeginNextTurn(ClaudeUserMessageLine('again', None), ''));
  Finally
    Run.Free;
  End;
  { A program that is not there never starts: recovery must not wait to retry it. }
  Settings.Executable := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'no-such-dir' + PathDelim + 'claude.exe';
  Run := TAssistantClaudeRun.Create(Settings, ClaudeUserMessageLine('hello', None));
  Try
    Snap := WaitDone;
    Check('a missing program fails the turn', Snap.Done And (Snap.ErrorText <> ''));
    Check('a missing program is a start failure', Run.TurnSnapshot.Fault = afkStartFailed);
  Finally
    Run.Free;
  End;
End;

{ Stop ends what the program started, not only the program: a stopped turn must not leave ripgrep running. }
Procedure TestTerminateSessionTree;
Var
  Child: TProcess;
  Line: String;
  Chunk: Array[0..255] Of Char;
  Count: Integer;
  Started: QWord;
  GrandchildId: DWORD;
  Handle: THandle;
Begin
  Child := TProcess.Create(Nil);
  Try
    Child.Executable := ParamStr(0);
    Child.Parameters.Add('--spawn-grandchild');
    Child.Options := [poUsePipes, poNoConsole];
    StartInOwnSession(Child);
    Child.Execute;
    Line := '';
    Started := GetTickCount64;
    While (Pos(#10, Line) = 0) And (GetTickCount64 - Started < 10000) Do
      Begin
        If Child.Output.NumBytesAvailable > 0 Then
          Begin
            Count := Child.Output.Read(Chunk, SizeOf(Chunk));
            Line := Line + Copy(Chunk, 0, Count);
          End
        Else
          Sleep(10);
      End;
    GrandchildId := StrToIntDef(Trim(Copy(Line, Pos(':', Line) + 1, Pos(#10, Line) - Pos(':', Line) - 1)), 0);
    Check('the child reports its grandchild', GrandchildId <> 0);
    Handle := OpenProcess(SYNCHRONIZE, False, GrandchildId);
    Check('the grandchild is running', (Handle <> 0) And (WaitForSingleObject(Handle, 0) = WAIT_TIMEOUT));
    TerminateSession(Child);
    Check('stopping the child ends it', Not Child.Running);
    Check('stopping the child ends the grandchild too', (Handle <> 0) And (WaitForSingleObject(Handle, 3000) = WAIT_OBJECT_0));
    If Handle <> 0 Then
      CloseHandle(Handle);
  Finally
    Child.Free;
  End;
End;
{$ENDIF}

{ An argument that has quotes, backslashes or newlines reaches the program unchanged. FPC's own quoting does not
  escape a quote, so a harness prompt or a path ending in a backslash used to split. }
Procedure TestWindowsArguments;
Const
  Samples: Array[0..9] Of String = ('plain', '', 'two words', 'say "hi"', 'C:\dir\', 'C:\dir with space\',
    'a\\"b', '--tools=', 'line one'#13#10'line "two"', 'caf'#$C3#$A9' \"');
Var
  Args, Words: TStringList;
  I: Integer;
  {$IFDEF WINDOWS}
  Child: TProcess;
  Output: TStringList;
  Hex, ErrorText: String;
  J: Integer;
  {$ENDIF}
Begin
  Check('a plain argument is not quoted', QuoteWindowsArgument('plain') = 'plain');
  Check('an empty argument is quoted', QuoteWindowsArgument('') = '""');
  Check('a quote is escaped', QuoteWindowsArgument('say "hi"') = '"say \"hi\""');
  Check('backslashes before the closing quote are doubled', QuoteWindowsArgument('C:\dir with space\') =
    '"C:\dir with space\\"');
  Check('backslashes not before a quote are kept', QuoteWindowsArgument('C:\a\b') = 'C:\a\b');
  Args := TStringList.Create;
  Words := TStringList.Create;
  Try
    For I := Low(Samples) To High(Samples) Do
      Args.Add(Samples[I]);
    {$IFDEF WINDOWS}
    SplitWindowsCommandLine(UnicodeString(WindowsCommandLine('C:\Program Files\x\claude.exe', Args)), Words);
    Check('the C runtime reads back the program and every argument', Words.Count = Args.Count + 1);
    If Words.Count = Args.Count + 1 Then
      Begin
        Check('the program path with a space is one word', Words[0] = 'C:\Program Files\x\claude.exe');
        For I := 0 To Args.Count - 1 Do
          Check('argument ' + IntToStr(I) + ' reads back unchanged', Words[I + 1] = Args[I]);
      End;
    { A real child: TProcess with AssignProcessArguments, read back by the child itself. }
    Child := TProcess.Create(Nil);
    Output := TStringList.Create;
    Try
      Child.Executable := ParamStr(0);
      Child.Options := [poUsePipes, poWaitOnExit, poNoConsole];
      Args.Insert(0, '--echo-arguments');
      Check('a child gets its arguments', AssignProcessArguments(Child, Args, ErrorText) And (ErrorText = ''));
      Args.Delete(0);
      Child.Execute;
      Output.LoadFromStream(Child.Output);
      Check('the child read every argument', Output.Count = Args.Count);
      For I := 0 To Args.Count - 1 Do
        If I < Output.Count Then
          Begin
            Hex := '';
            For J := 1 To Length(Args[I]) Do
              Hex := Hex + IntToHex(Ord(Args[I][J]), 2);
            Check('the child read argument ' + IntToStr(I) + ' unchanged', Output[I] = 'arg:' + Hex);
          End;
    Finally
      Output.Free;
      Child.Free;
    End;
    { Over the limit: refused before CreateProcessW, with the reason. }
    Child := TProcess.Create(Nil);
    Try
      Child.Executable := ParamStr(0);
      Args.Clear;
      Args.Add('--append-system-prompt=' + StringOfChar('x', WindowsCommandLineMaxChars));
      Check('an over-long command line is refused with the limit',
        (Not AssignProcessArguments(Child, Args, ErrorText)) And (Pos('32766', ErrorText) > 0));
    Finally
      Child.Free;
    End;
    {$ENDIF}
  Finally
    Words.Free;
    Args.Free;
  End;
End;

{ Captured from Claude Code 2.1.330 with --include-partial-messages: text deltas, then the complete message. }
Procedure TestPartialMessages;
Var
  Lines: TStringList;
  State: TClaudeStreamState;
  I, Grew: Integer;
  Shown, Previous: String;
Begin
  Lines := TStringList.Create;
  Try
    Lines.Text := FixtureText('partial.jsonl');
    ClearClaudeStream(State);
    Previous := '';
    Grew := 0;
    For I := 0 To Lines.Count - 1 Do
      Begin
        ApplyClaudeStreamLine(Lines[I], State);
        Shown := ClaudeStreamShownText(State);
        Check('the shown text only grows', (Previous = '') Or (Pos(Previous, Shown) = 1));
        If Length(Shown) > Length(Previous) Then
          Inc(Grew);
        Previous := Shown;
      End;
    Check('the answer appears in many steps, not one', Grew > 10);
    Check('the finished answer is the complete message, once', (State.Text <> '') And (State.Partial = '') And
      (ClaudeStreamShownText(State) = State.Text) And (Pos('kingfisher', LowerCase(State.Text)) > 0) And
      (Pos(Copy(State.Text, 1, 30), Copy(State.Text, 2, MaxInt)) = 0));
    Check('the partial turn still finishes', State.Finished And (Not State.IsError));
  Finally
    Lines.Free;
  End;
  ClearClaudeStream(State);
  State.Text := 'First block.';
  ApplyClaudeStreamLine('{"type":"stream_event","event":{"type":"content_block_delta","index":1,' +
    '"delta":{"type":"text_delta","text":"Second"}}}', State);
  Check('a later block is shown after a blank line', ClaudeStreamShownText(State) =
    'First block.' + LineEnding + LineEnding + 'Second');
End;

{ The worker copies the call list only when ToolRevision moves; text lines must not move it. }
Procedure TestToolRevision;
Var
  State: TClaudeStreamState;
  I, Before: Integer;
  Started: QWord;
Begin
  ClearClaudeStream(State);
  Started := GetTickCount64;
  For I := 1 To 200 Do
    Begin
      ApplyClaudeStreamLine('{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t' + IntToStr(I) +
        '","name":"Read","input":{"file_path":"a.pas"}}]}}', State);
      ApplyClaudeStreamLine('{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t' +
        IntToStr(I) + '","content":"text"}]}}', State);
    End;
  Check('each call added and finished moves the revision once', (State.ToolRevision = 400) And
    (Length(State.Tools) = 200) And State.Tools[199].Done);
  Before := State.ToolRevision;
  ApplyClaudeStreamLine('{"type":"stream_event","event":{"type":"content_block_delta","index":0,' +
    '"delta":{"type":"text_delta","text":"more"}}}', State);
  ApplyClaudeStreamLine('{"type":"assistant","message":{"content":[{"type":"text","text":"done"}]}}', State);
  Check('text lines do not move the revision', State.ToolRevision = Before);
  Check('a 200-call turn folds quickly', GetTickCount64 - Started < 2000);
End;

{$IFDEF TEST_PRIVATE_SAVE}
Procedure CheckSessionFailures;
Var
  Identifier: TGUID;
  Directory, Store, PreviousDirectory: String;
  Original: RawByteString;
  Failure: TSaveFailure;
Begin
  CreateGUID(Identifier);
  Directory := ExpandFileName('Temporary' + PathDelim + GUIDToString(Identifier));
  ForceDirectories(Directory);
  PreviousDirectory := WorkflowSettingsDirectory;
  SetWorkflowSettingsDirectory(Directory);
  Store := Directory + PathDelim + 'sessions.json';
  Try
    Check('seed session store', SaveClaudeSession(Store, 'first', 'original'));
    Original := FixtureBytes(Store);
    For Failure := sfWrite To sfReplace Do
      Begin
        SaveFailure := Failure;
        Try
          If SaveClaudeSession(Store, 'second', 'new') Then
            Raise Exception.Create('Expected session failure ' + IntToStr(Ord(Failure)));
        Finally
          SaveFailure := sfNone;
        End;
        If Not FixtureIntact(Store, Original) Then
          Raise Exception.Create('Session store changed or temporary file leaked');
        WriteLn('PASS session ', Failure);
      End;
    Check('session retry preserves both keys', SaveClaudeSession(Store, 'second', 'new') And
      (LoadClaudeSession(Store, 'first') = 'original') And (LoadClaudeSession(Store, 'second') = 'new'));
  Finally
    SetWorkflowSettingsDirectory(PreviousDirectory);
    SysUtils.DeleteFile(Store);
    RemoveDir(Directory);
  End;
End;
{$ENDIF}

{ A conversation reopened after an IDE restart finds its Claude Code session again. }
Procedure TestClaudeSessionStore;
Var
  Store: String;
  I: Integer;
Begin
  ForceDirectories('Temporary');
  Store := ExpandFileName('Temporary' + PathDelim + 'lazarus-claude-store-' + IntToStr(GetProcessID) + '.json');
  DeleteFile(Store);
  Check('a missing store has no session', LoadClaudeSession(Store, 'conn|/work|t1') = '');
  Check('a session is saved', SaveClaudeSession(Store, 'conn|/work|t1', 'aaaa-1'));
  Check('the saved session is found by its key', LoadClaudeSession(Store, 'conn|/work|t1') = 'aaaa-1');
  Check('another conversation has none', LoadClaudeSession(Store, 'conn|/work|t2') = '');
  SaveClaudeSession(Store, 'conn|/work|t1', 'aaaa-2');
  Check('a later session replaces the earlier one', LoadClaudeSession(Store, 'conn|/work|t1') = 'aaaa-2');
  For I := 1 To 205 Do
    SaveClaudeSession(Store, 'conn|/work|x' + IntToStr(I), 'id-' + IntToStr(I));
  Check('the store keeps the newest sessions', LoadClaudeSession(Store, 'conn|/work|x205') = 'id-205');
  Check('the store is bounded', LoadClaudeSession(Store, 'conn|/work|t1') = '');
  Check('no temporary file is left', Not FileExists(Store + '.tmp'));
  DeleteFile(Store);
  With TStringList.Create Do
    Try
      Text := '{not json';
      SaveToFile(Store);
    Finally
      Free;
    End;
  Check('an unreadable store has no session', LoadClaudeSession(Store, 'conn|/work|t1') = '');
  Check('an unreadable store is replaced on save', SaveClaudeSession(Store, 'conn|/work|t1', 'b') And
    (LoadClaudeSession(Store, 'conn|/work|t1') = 'b'));
  DeleteFile(Store);
End;

{ The harness prompt with a skill body is longer than a Windows command line, so it goes in a file. }
Procedure TestSystemPromptFile;
Var
  Text, FileName, ErrorText, ReadBack: String;
  Lines: TStringList;
  I: Integer;
Begin
  Text := '';
  For I := 1 To 2000 Do
    Text := Text + 'Line ' + IntToStr(I) + ' with "quotes", a back\slash\ and text.' + LineEnding;
  Check('the sample prompt is longer than a Windows command line', Length(Text) > 32767);
  Check('a long system prompt is written to a file',
    WriteClaudeTempFile('lazarus-claude-system-', Text, FileName, ErrorText) And (ErrorText = ''));
  Check('the file is in the temporary directory with the prefix',
    (Pos('lazarus-claude-system-', ExtractFileName(FileName)) = 1) And
    (CompareFilenames(ExtractFilePath(FileName), IncludeTrailingPathDelimiter(GetTempDir(False))) = 0));
  Lines := TStringList.Create;
  Try
    Lines.LoadFromFile(FileName);
    ReadBack := Lines.Text;
  Finally
    Lines.Free;
  End;
  Check('the file holds the prompt unchanged', ReadBack = Text);
  Check('the caller can delete the file', DeleteFile(FileName) And (Not FileExists(FileName)));
End;

Procedure TestClaudeDesktopDetect;
Var
  Temporary, Root, DirectRoot, PartialRoot, NativeRoot, MacRoot, BinaryName, Winner, Newer, Direct, Only, Found,
  Bundle: String;
  Moved: Boolean;

  Function Join(Const Parts: Array Of String): String;
  Var
    Part: String;
  Begin
    Result := '';
    For Part In Parts Do
      If Result = '' Then
        Result := Part
      Else
        Result := IncludeTrailingPathDelimiter(Result) + Part;
  End;

  Procedure RemoveTree(Const Directory: String);
  Var
    Info: TSearchRec;
    Child: String;
  Begin
    If Not DirectoryExists(Directory) Then
      Exit;
    If FindFirst(IncludeTrailingPathDelimiter(Directory) + '*', faAnyFile, Info) = 0 Then
      Try
        Repeat
          If (Info.Name = '.') Or (Info.Name = '..') Then
            Continue;
          Child := IncludeTrailingPathDelimiter(Directory) + Info.Name;
          If (Info.Attr And faDirectory) <> 0 Then
            RemoveTree(Child)
          Else
            DeleteFile(Child);
        Until FindNext(Info) <> 0;
      Finally
        FindClose(Info);
      End;
    RemoveDir(Directory);
  End;

  Procedure Plant(Const Path: String; Verified: Boolean);
  Var
    Handle: THandle;
    Marker: String;
  Begin
    If Not ForceDirectories(ExtractFilePath(Path)) Then
      Begin
        WriteLn('FAIL could not create ', ExtractFilePath(Path));
        Halt(1);
      End;
    Handle := FileCreate(Path);
    If Handle = THandle(-1) Then
      Begin
        WriteLn('FAIL could not create ', Path);
        Halt(1);
      End;
    FileClose(Handle);
    {$IFDEF UNIX}
    If fpchmod(Path, &755) <> 0 Then
      Begin
        WriteLn('FAIL could not mark executable ', Path);
        Halt(1);
      End;
    {$ENDIF}
    If Not Verified Then
      Exit;
    Marker := IncludeTrailingPathDelimiter(ExtractFilePath(Path)) + '.verified';
    Handle := FileCreate(Marker);
    If Handle = THandle(-1) Then
      Begin
        WriteLn('FAIL could not create ', Marker);
        Halt(1);
      End;
    FileClose(Handle);
  End;

  Procedure MarkVerified(Const Executable: String);
  Begin
    Plant(IncludeTrailingPathDelimiter(ExtractFilePath(Executable)) + '.verified', False);
  End;

Begin
  Temporary := '';
  If DirectoryExists('Tests') And DirectoryExists('Source') Then
    Temporary := IncludeTrailingPathDelimiter(ExpandFileName('Temporary'))
  Else If DirectoryExists('../Tests') And DirectoryExists('../Source') Then
    Temporary := IncludeTrailingPathDelimiter(ExpandFileName('../Temporary'));
  Check('fixture directory can be placed under Temporary', Temporary <> '');
  If Not ForceDirectories(Temporary) Then
    Begin
      WriteLn('FAIL could not create ', Temporary);
      Halt(1);
    End;
  {$IFDEF WINDOWS}
  BinaryName := 'claude.exe';
  {$ELSE}
  BinaryName := 'claude';
  {$ENDIF}
  Root := Temporary + 'ClaudeDetectFixture';
  DirectRoot := Temporary + 'ClaudeDetectDirect';
  PartialRoot := Temporary + 'ClaudeDetectPartial';
  RemoveTree(Root);
  RemoveTree(DirectRoot);
  RemoveTree(PartialRoot);
  Try
    Plant(Join([Root, 'claude_app', 'claude-code', '2.1.9', 'old', BinaryName]), True);
    Winner := Join([Root, 'claude_app', 'claude-code', '2.1.330', 'current', BinaryName]);
    Plant(Winner, True);
    Newer := Join([Root, 'claude_app', 'claude-code', '2.1.400', 'partial', BinaryName]);
    Plant(Newer, False);
    Plant(Join([Root, 'claude_app', 'claude-code-vm', '9.9.9', 'vm', BinaryName]), True);
    Plant(Join([Root, 'app', BinaryName]), True);
    Plant(Join([Root, 'only-partial', 'claude-code', '3.0.0', 'build', BinaryName]), False);
    Found := FindClaudeInDesktopData(Root);
    Check('desktop search prefers 2.1.330 over 2.1.9', Found = Winner);
    Check('desktop search ignores an unfinished newer build', Found <> Newer);
    Check('desktop search ignores the vm copy', Pos('claude-code-vm', Found) = 0);
    MarkVerified(Newer);
    Check('a finished newer build replaces the previous one', FindClaudeInDesktopData(Root) = Newer);
    Direct := Join([DirectRoot, 'claude-code', '1.2.3', 'build', BinaryName]);
    Plant(Direct, True);
    Check('a data directory that is itself the profile is found', FindClaudeInDesktopData(DirectRoot) = Direct);
    Only := Join([PartialRoot, 'profile', 'claude-code', '3.0.0', 'build', BinaryName]);
    Plant(Only, False);
    Check('an unfinished build is used when it is the only one', FindClaudeInDesktopData(PartialRoot) = Only);
    Check('missing desktop data is empty', FindClaudeInDesktopData(Join([Root, 'missing'])) = '');
    { A desktop-app update removes the saved version folder. }
    Found := ResolveClaudeRuntime(Join([Root, 'claude_app', 'claude-code', '2.1.200', 'gone', BinaryName]), Moved);
    Check('a removed desktop-app copy is found again in its profile', Moved And (Found = Newer));
    Check('the profile is the folder above claude-code',
      ClaudeDesktopProfileOf(Winner) = Join([Root, 'claude_app']));
    Found := ResolveClaudeRuntime(Winner, Moved);
    Check('a newer finished build in the same profile replaces the saved copy', Moved And (Found = Newer));
    Found := ResolveClaudeRuntime(Newer, Moved);
    Check('the newest finished build in the profile is kept', (Not Moved) And (Found = Newer));
    Found := ResolveClaudeRuntime(Join([Root, 'elsewhere', BinaryName]), Moved);
    Check('a browsed path outside the desktop data is never replaced', (Not Moved) And
      (Found = Join([Root, 'elsewhere', BinaryName])));
    Check('a profile with no copy left stays missing',
      (ResolveClaudeRuntime(Join([Root, 'empty', 'claude-code', '1.0.0', 'x', BinaryName]), Moved) =
       Join([Root, 'empty', 'claude-code', '1.0.0', 'x', BinaryName])) And (Not Moved));
  Finally
    RemoveTree(Root);
    RemoveTree(DirectRoot);
    RemoveTree(PartialRoot);
  End;
  { The macOS desktop app stores the program inside the build, not beside .verified. }
  MacRoot := Temporary + 'ClaudeDetectMacBundle';
  RemoveTree(MacRoot);
  Try
    Plant(Join([MacRoot, 'Claude', 'claude-code', '2.1.9', 'old', BinaryName]), True);
    Bundle := Join([MacRoot, 'Claude', 'claude-code', '2.1.358', 'build', 'claude.app', 'Contents', 'MacOS', 'claude']);
    Plant(Bundle, False);
    Check('an unverified macOS bundle does not hide a finished older build',
      FindClaudeInDesktopData(MacRoot) = Join([MacRoot, 'Claude', 'claude-code', '2.1.9', 'old', BinaryName]));
    MarkVerified(Join([MacRoot, 'Claude', 'claude-code', '2.1.358', 'build', 'marker']));
    Check('a finished macOS desktop bundle replaces the older build', FindClaudeInDesktopData(MacRoot) = Bundle);
    Check('a macOS desktop bundle reports its version', ClaudeVersionOfExecutable(Bundle) = '2.1.358');
    Found := ResolveClaudeRuntime(Join([MacRoot, 'Claude', 'claude-code', '2.1.200', 'gone', BinaryName]), Moved);
    Check('a removed desktop copy is replaced by the macOS bundle', Moved And (Found = Bundle));
    {$IFNDEF WINDOWS}
    Check('a macOS desktop bundle names its profile', ClaudeDesktopProfileOf(Bundle) = Join([MacRoot, 'Claude']));
    Check('a macOS desktop bundle is a managed install', ClaudeInstallIsManaged(Bundle));
    {$ENDIF}
  Finally
    RemoveTree(MacRoot);
  End;
  NativeRoot := Temporary + 'ClaudeNativeVersions';
  RemoveTree(NativeRoot);
  Try
    Plant(Join([NativeRoot, 'claude', 'versions', '2.1.9']), False);
    Winner := Join([NativeRoot, 'claude', 'versions', '2.1.330']);
    Plant(Winner, False);
    Plant(Join([NativeRoot, 'claude', 'versions', 'readme.txt']), False);
    Check('native versions search prefers 2.1.330 over 2.1.9',
      FindClaudeInNativeVersions(Join([NativeRoot, 'claude', 'versions'])) = Winner);
    Check('a native versions file reports its version', ClaudeVersionOfExecutable(Winner) = '2.1.330');
    Found := ResolveClaudeRuntime(Join([NativeRoot, 'claude', 'versions', '2.1.9']), Moved);
    Check('a saved older native binary is replaced by the newer file', Moved And (Found = Winner));
    Found := ResolveClaudeRuntime(Winner, Moved);
    Check('the newest native binary is kept', (Not Moved) And (Found = Winner));
    Check('a native versions file is a managed install', ClaudeInstallIsManaged(Winner));
    Check('a path chosen outside an install is not managed',
      Not ClaudeInstallIsManaged(Join([NativeRoot, 'elsewhere', BinaryName])));
  Finally
    RemoveTree(NativeRoot);
  End;
  {$IFDEF WINDOWS}
  Root := GetEnvironmentVariable('LOCALAPPDATA');
  If Root <> '' Then
    Begin
      Found := FindClaudeInDesktopData(IncludeTrailingPathDelimiter(Root) + 'Claude-Data');
      If Found <> '' Then
        Check('auto-detect finds a program when the desktop app has stored one',
          FileIsExecutable(DetectClaudeExecutable));
    End;
  {$ENDIF}
End;

Var
  Source, ErrorText, Script: String;
  Turn: TClaudeTurnResult;
  Account: TClaudeAccount;
  Stream: TClaudeStreamState;
  TurnSettings: TClaudeTurnSettings;
  Args, ParentVariables, Filtered: TStringList;
  Scope: TAssistantWriteScope;
  {$IFDEF UNIX}
  Handle: THandle;
  FakeDirectory, FakeClaude, LargePrompt, PictureLine: String;
  Pictures: TClaudeImageArray;
  Run: TAssistantClaudeRun;
  Snapshot: TClaudeRunSnapshot;
  ChildPid: Integer;
  {$ENDIF}
Begin
  {$IFDEF WINDOWS}
  If ParamStr(1) = '--echo-arguments' Then
    EchoArgumentsAndHalt;
  If ParamStr(1) = '--spawn-grandchild' Then
    SpawnGrandchildAndWait;
  If ((ParamStr(1) = 'auth') And (ParamStr(2) = 'status')) Or (Pos('fake-model', CmdLine) > 0) Then
    FakeClaudeAndHalt;
  If ParamStr(1) = '--sleep' Then
    Begin
      Sleep(60000);
      Halt(0);
    End;
  {$ENDIF}
  {$IFDEF TEST_PRIVATE_SAVE}
  CheckSessionFailures;
  If ParamStr(1) = '--file-failures' Then
    Exit;
  {$ENDIF}
  Check('usage fixture records input tokens', ParseClaudeTurnResult(UsageFixture, Turn, ErrorText) And
    (Turn.InputTokens = 9));
  Check('usage fixture records output tokens', Turn.OutputTokens = 3);
  Check('usage fixture is reported', Turn.UsageState = ClaudeUsageReported);
  Check('usage fixture keeps the answer', Turn.Text = 'fixture answer');

  Check('no-usage fixture parses', ParseClaudeTurnResult(NoUsageFixture, Turn, ErrorText));
  Check('no-usage fixture is unavailable', Turn.UsageState = ClaudeUsageUnavailable);
  Check('no-usage fixture keeps the answer', Turn.Text = 'plain answer');
  Check('error result is not an answer', (Not ParseClaudeTurnResult(
    '{"is_error":true,"result":"quota exceeded"}', Turn, ErrorText)) And (Pos('quota', LowerCase(ErrorText)) > 0) And
    (Turn.Text = ''));

  Stream := FoldFixture('plain.jsonl');
  Check('plain stream finishes', Stream.Finished And (Not Stream.IsError));
  Check('plain stream answer', Stream.Text = 'pong');
  Check('plain stream is on the subscription', Stream.KeySource = 'none');
  Check('plain stream has its session', Stream.SessionId <> '');
  Check('plain stream counts cached prompt tokens', (Stream.Turn.UsageState = ClaudeUsageReported) And
    (Stream.Turn.InputTokens = 2 + 6531 + 9013) And (Stream.Turn.OutputTokens = 4));
  Check('plain stream context includes the cache', Stream.ContextTokens = 2 + 6531 + 9013);
  Check('plain stream reports the subscription windows', (Stream.RateLimitStatus = 'allowed') And
    (Pos('five_hour', Stream.RateLimitJson) > 0));
  Check('plain stream ran no tool', Stream.ToolCalls = 0);
  Check('plain stream outcome is an answer', ClaudeTurnOutcome(Stream, 0, '', ErrorText) And (ErrorText = ''));

  Stream := FoldFixture('tool.jsonl');
  Check('tool stream counts the tool call', Stream.ToolCalls = 1);
  Check('tool stream answer', Stream.Text = 'Lazarus');
  Check('tool stream outcome is an answer', ClaudeTurnOutcome(Stream, 0, '', ErrorText));

  Check('tool stream records the call', (Length(Stream.Tools) = 1) And (Stream.Tools[0].Name = 'Read') And
    (Pos('notes.txt', Stream.Tools[0].Input) > 0));
  Check('tool stream records the result', Stream.Tools[0].Done And (Not Stream.Tools[0].IsError) And
    (Pos('Lazarus fixture notes', Stream.Tools[0].Output) > 0));
  Check('tool call comes before the answer text', Stream.Tools[0].TextBefore = 0);

  Stream := FoldFixture('plain.jsonl');
  Check('a turn without tools records none', (Length(Stream.Tools) = 0) And (Stream.Thinking = ''));

  Stream := FoldFixture('maxturns.jsonl');
  Check('thinking is shown as a size, not as text', Pos('Thought for about', Stream.Thinking) = 1);

  ClearClaudeStream(Stream);
  ApplyClaudeStreamLine('{"type":"system","subtype":"thinking_tokens","estimated_tokens":50}', Stream);
  Check('live thinking note', Stream.Thinking = 'Thinking… about 50 tokens.');
  ApplyClaudeStreamLine('{"type":"system","subtype":"thinking_tokens","estimated_tokens":200}', Stream);
  Check('live thinking note grows in place', Stream.Thinking = 'Thinking… about 200 tokens.');
  ApplyClaudeStreamLine('{"type":"assistant","message":{"content":[{"type":"thinking","thinking":""}]}}', Stream);
  Check('finished thinking note stays', Stream.Thinking = 'Thought for about 200 tokens.' + LineEnding);
  ApplyClaudeStreamLine('{"type":"assistant","message":{"content":[{"type":"text","text":"Reading now."},' +
    '{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}', Stream);
  Check('a call is placed after the text before it', (Length(Stream.Tools) = 1) And
    (Stream.Tools[0].TextBefore = Length('Reading now.')) And (Stream.Tools[0].ThinkingBefore = Length(Stream.Thinking)));
  Check('a pending call is not done', Not Stream.Tools[0].Done);
  ApplyClaudeStreamLine('{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1",' +
    '"content":[{"type":"text","text":"a.pas"}],"is_error":true}]}}', Stream);
  Check('a block-list result is read and its error kept', Stream.Tools[0].Done And Stream.Tools[0].IsError And
    (Stream.Tools[0].Output = 'a.pas'));
  ApplyClaudeStreamLine('{"type":"assistant","message":{"content":[{"type":"text","text":"Done."}]}}', Stream);
  Check('text after a call follows it', Stream.Text = 'Reading now.' + LineEnding + LineEnding + 'Done.');

  Stream := FoldFixture('denied.jsonl');
  Check('a refused call is an error result', (Length(Stream.Tools) = 1) And Stream.Tools[0].Done And
    Stream.Tools[0].IsError);

  Stream := FoldFixture('resume.jsonl');
  Check('resumed stream answer', Stream.Text = 'notes.txt');

  Stream := FoldFixture('denied.jsonl');
  Check('denied write still finishes', Stream.Finished And (Not Stream.IsError));
  Check('denied write is counted', Stream.Denials = 1);
  Check('denied write counts the attempted tool', Stream.ToolCalls = 1);

  Stream := FoldFixture('maxturns.jsonl');
  Check('turn limit is an error', Stream.Finished And Stream.IsError And (Stream.ResultSubtype = 'error_max_turns'));
  Check('turn limit has a sentence', (Not ClaudeTurnOutcome(Stream, 1, '', ErrorText)) And
    (ErrorText = 'Claude Code stopped at its turn limit.'));

  Stream := FoldFixture('badresume.jsonl');
  Check('unknown session reports the reason', (Not ClaudeTurnOutcome(Stream, 1, '', ErrorText)) And
    (Pos('No conversation found', ErrorText) > 0));
  Check('unknown session is recognised', ClaudeSessionMissing(ErrorText));
  Check('a model error is not a missing session', Not ClaudeSessionMissing('model not found'));
  Script := NewClaudeSessionId;
  Check('session id is a bare lower-case UUID', (Length(Script) = 36) And (Script[9] = '-') And
    (Script = LowerCase(Script)) And (Pos('{', Script) = 0));
  Check('session ids differ', NewClaudeSessionId <> Script);

  ClearClaudeStream(Stream);
  Check('noise line is not an event', Not ApplyClaudeStreamLine('Warning: config {legacy} ignored', Stream));
  Check('no result after a clean exit is not an answer', (Not ClaudeTurnOutcome(Stream, 0, '', ErrorText)) And
    (ErrorText <> ''));
  Check('no result after a refused flag says so', (Not ClaudeTurnOutcome(Stream, 1, RefusedModeFixture, ErrorText)) And
    (Pos('refused the permission mode flag', ErrorText) > 0));
  ApplyClaudeStreamLine('{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour"}}',
    Stream);
  ApplyClaudeStreamLine('{"type":"result","subtype":"success","is_error":true,"result":"Limit reached"}', Stream);
  Check('a refused subscription window reads as quota', (Not ClaudeTurnOutcome(Stream, 1, '', ErrorText)) And
    (Pos('quota', ErrorText) > 0));
  ClearClaudeStream(Stream);
  ApplyClaudeStreamLine('{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning",' +
    '"rateLimitType":"five_hour"}}', Stream);
  ApplyClaudeStreamLine('{"type":"result","subtype":"error_during_execution","is_error":true,' +
    '"errors":["API Error: 500 overloaded"]}', Stream);
  Check('a failure near the limit keeps its own cause', (Not ClaudeTurnOutcome(Stream, 1, '', ErrorText)) And
    (Pos('quota', LowerCase(ErrorText)) = 0));
  Check('single json result parses', ParseClaudeTurnResult(FixtureText('plain-result.json'), Turn, ErrorText) And
    (Turn.Text = 'pong'));
  Check('single json result with noise parses', ParseClaudeTurnResult('Warning: config {legacy} ignored' + LineEnding +
    '{"result":"hello","is_error":false}', Turn, ErrorText) And (Turn.Text = 'hello'));

  Check('models come from the initialize response', ClaudeModelsFromControlResponse(FixtureText('initialize.jsonl'),
    'init-1', Script));
  Check('another request id is not this response', Not ClaudeModelsFromControlResponse(
    FixtureText('initialize.jsonl'), 'other', ErrorText));
  Check('stream output without a control response has no models', Not ClaudeModelsFromControlResponse(
    FixtureText('plain.jsonl'), 'init-1', ErrorText));
  ParentVariables := TStringList.Create;
  Try
    CollectClaudeModels(Script, ParentVariables);
    Check('every reported model is listed', ParentVariables.Count = 13);
    Check('models keep the program order', (ParentVariables[0] = 'default') And (ParentVariables[1] = 'opus') And
      (ParentVariables.IndexOf('claude-opus-4-8') >= 0));
    Check('model description combines name and purpose',
      Pos('Opus 5.5', ClaudeModelDescription(Script, 'opus')) = 1);
    Check('unknown model has no description', ClaudeModelDescription(Script, 'nothing') = '');
    Check('effort levels for a model', CollectClaudeEffortLevels(Script, 'fable', ParentVariables) And
      (ParentVariables.IndexOf('max') >= 0) And (ParentVariables.IndexOf('low') = 0));
    Check('a model without effort levels has none', Not CollectClaudeEffortLevels(Script,
      'claude-haiku-4-5-20251001', ParentVariables));
    CollectClaudeModels('', ParentVariables);
    Check('no list falls back to the aliases', (ParentVariables.Count = 5) And (ParentVariables[0] = 'default'));
    CollectClaudeModels('not json', ParentVariables);
    Check('a bad list falls back to the aliases', ParentVariables.Count = 5);
  Finally
    FreeAndNil(ParentVariables);
  End;

  Check('refused mode stderr is recognised', PermissionFlagRefused(RefusedModeFixture));
  Check('unknown flag stderr is recognised', PermissionFlagRefused('error: unknown option ''--permission-mode'''));
  Check('a model error is not a refused flag', Not PermissionFlagRefused('model not found'));
  Check('an answer about the flag is not a refused flag', Not PermissionFlagRefused(
    'Use --permission-mode plan for read-only work; an invalid value stops the program.'));

  Args := TStringList.Create;
  Try
    AppendClaudeTurnArguments('sonnet', '', '', False, Args);
    Check('turn is claude print stream-json', (Args[0] = '-p') And (Args[1] = '--output-format') And
      (Args[2] = 'stream-json') And (Args[3] = '--verbose'));
    Check('turn streams text as it is written', Args[4] = '--include-partial-messages');
    Check('turn sets the connection model', (Args[5] = '--model') And (Args[6] = 'sonnet'));
    Check('turn leaves Claude Code''s permission mode at its default', (Args.Count = 7) And
      (Args.IndexOf('--permission-mode') < 0));
    Check('turn does not send tools or skills', (Args.IndexOf('--tools') < 0) And (Args.IndexOf('--skill') < 0));
    Check('turn without a session leaves it to Claude Code', (Args.IndexOf('--session-id') < 0) And
      (Args.IndexOf('--resume') < 0));
    Args.Clear;
    AppendClaudeTurnArguments('sonnet', '', 'a1b2', False, Args);
    Check('first turn names its session', (Args.IndexOf('--session-id') >= 0) And
      (Args[Args.IndexOf('--session-id') + 1] = 'a1b2') And (Args.IndexOf('--permission-mode') < 0));
    Args.Clear;
    AppendClaudeTurnArguments('sonnet', '', 'a1b2', True, Args);
    Check('later turn resumes its session', (Args.IndexOf('--resume') >= 0) And
      (Args[Args.IndexOf('--resume') + 1] = 'a1b2') And (Args.IndexOf('--session-id') < 0));
    Check('turn without an effort leaves it to the model', Args.IndexOf('--effort') < 0);
    Args.Clear;
    AppendClaudeTurnArguments('default', 'high', '', False, Args);
    Check('default model leaves the choice to Claude Code', Args.IndexOf('--model') < 0);
    Check('effort is passed', (Args.IndexOf('--effort') >= 0) And (Args[Args.IndexOf('--effort') + 1] = 'high'));

    Args.Clear;
    AppendClaudeModeArguments(awsNone, '/tmp/lazarus-mcp-x.json', '', Args);
    Check('chat turns get no tools and no server, even with a config file', (Args.Count = 2) And (Args[0] = '--tools=') And
      (Args[1] = '--strict-mcp-config'));
    For Scope In [awsReadOnly, awsMarkdown, awsProject] Do
      Begin
        Args.Clear;
        AppendClaudeModeArguments(Scope, '/tmp/lazarus-mcp-x.json', '/tmp/lazarus-claude-system-x.txt', Args);
        Check('turns outside chat read with Claude Code and act through the Lazarus server', (Args.Count = 5) And
          (Args[0] = '--tools=Read,Grep,Glob') And (Args[1] = '--mcp-config=/tmp/lazarus-mcp-x.json') And
          (Args[2] = '--allowedTools=mcp__lazarus__*') And (Args[4] = '--strict-mcp-config'));
        Check('the system prompt is named by a file, not passed as text',
          (Args[3] = '--append-system-prompt-file=/tmp/lazarus-claude-system-x.txt') And
          (Pos('--append-system-prompt=', Args.Text) = 0));
        Check('turns outside chat have no Claude Code edit, write or shell tool',
          (Pos('Edit', Args.Text) = 0) And (Pos('Write', Args.Text) = 0) And (Pos('Bash', Args.Text) = 0));
      End;
    Args.Clear;
    AppendClaudeModeArguments(awsProject, '', '', Args);
    Check('without a config file a turn only reads and loads no server', (Args.Count = 2) And
      (Args[0] = '--tools=Read,Grep,Glob') And (Args[1] = '--strict-mcp-config'));
    Check('a Lazarus tool is shown without the server prefix', ClaudeToolDisplayName('mcp__lazarus__read_file') = 'read_file');
    Check('a Claude Code tool keeps its name', ClaudeToolDisplayName('Read') = 'Read');
    Check('a malformed MCP name is left alone', (ClaudeToolDisplayName('mcp__lazarus__') = 'mcp__lazarus__') And
      (ClaudeToolDisplayName('mcp____x') = 'mcp____x'));
    Check('a settings record left at its default reads only', Default(TClaudeTurnSettings).ToolScope = awsReadOnly);
  Finally
    Args.Free;
  End;
  Check('row status says Claude Code keeps the session', ClaudeKeepsSessionText = 'Claude Code keeps the session.');

  Check('a missing file is not a runtime', ClaudeRuntimeFromBrowsedPath(ParamStr(0) + '.missing') = '');
  {$IFDEF UNIX}
  Script := GetTempDir + 'laz-claude-runtime-' + IntToStr(GetProcessID);
  Handle := FileCreate(Script);
  Check('runtime fixture created', Handle >= 0);
  If Handle >= 0 Then
    FileClose(Handle);
  Check('a plain file is not a runtime', ClaudeRuntimeFromBrowsedPath(Script) = '');
  Check('runtime fixture is executable', FpChmod(Script, &755) = 0);
  Check('browsed executable is the expanded runtime path', ClaudeRuntimeFromBrowsedPath(Script) = ExpandFileName(Script));
  DeleteFile(Script);
  {$ENDIF}

  Check('subscription status parses', ParseClaudeAccount(FixtureText('auth-sub.json'), Account));
  Check('subscription status is a subscription', ClaudeAccountIsSubscription(Account));
  Check('subscription text names the plan', ClaudeAccountText(Account) = 'Signed in with a Claude Pro subscription.');
  Check('api key status parses', ParseClaudeAccount(FixtureText('auth-key.json'), Account));
  Check('api key status is not a subscription', Not ClaudeAccountIsSubscription(Account));
  Check('api key text says billed per use', Pos('billed per use', ClaudeAccountText(Account)) > 0);
  Check('api key text names the key source', Pos('ANTHROPIC_API_KEY', ClaudeAccountText(Account)) > 0);
  Check('signed-out status is not a subscription', ParseClaudeAccount('{"loggedIn":false}', Account) And
    (Not ClaudeAccountIsSubscription(Account)) And (Pos('not signed in', ClaudeAccountText(Account)) > 0));
  Check('cloud provider is not a subscription', ParseClaudeAccount(
    '{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"bedrock","subscriptionType":"pro"}', Account) And
    (Not ClaudeAccountIsSubscription(Account)));
  Check('non-status text is refused', Not ParseClaudeAccount('error: unknown command', Account));
  Check('status without loggedIn is refused', Not ParseClaudeAccount('{"authMethod":"claude.ai"}', Account));

  ParentVariables := TStringList.Create;
  Filtered := TStringList.Create;
  Try
    ParentVariables.Add('PATH=/usr/bin');
    ParentVariables.Add('ANTHROPIC_API_KEY=sk-ant-fixture');
    ParentVariables.Add('ANTHROPIC_AUTH_TOKEN=fixture');
    ParentVariables.Add('ANTHROPIC_BASE_URL=http://127.0.0.1:1');
    ParentVariables.Add('CLAUDE_CODE_USE_BEDROCK=1');
    ParentVariables.Add('CLAUDE_CODE_USE_VERTEX=1');
    ParentVariables.Add('CLAUDE_CODE_USE_FOUNDRY=1');
    ParentVariables.Add('ANTHROPIC_MODEL=sonnet');
    ParentVariables.Add('HOME=/home/fixture');
    FilterClaudeEnvironment(ParentVariables, Filtered);
    Check('environment keeps ordinary variables', (Filtered.IndexOf('PATH=/usr/bin') >= 0) And
      (Filtered.IndexOf('HOME=/home/fixture') >= 0) And (Filtered.IndexOf('ANTHROPIC_MODEL=sonnet') >= 0));
    Check('environment drops every metered billing variable', Filtered.Count = 3);
    { An IDE started from a Claude Code session inherits the host's markers. }
    ParentVariables.Clear;
    ParentVariables.Add('PATH=/usr/bin');
    ParentVariables.Add('CLAUDECODE=1');
    ParentVariables.Add('CLAUDE_CODE_SIMPLE=1');
    ParentVariables.Add('CLAUDE_CODE_ENTRYPOINT=claude-desktop');
    ParentVariables.Add('CLAUDE_CODE_SESSION_ID=fixture');
    ParentVariables.Add('CLAUDE_CODE_HOST_SESSION_ID=fixture');
    ParentVariables.Add('CLAUDE_CODE_MESSAGING_SOCKET=fixture');
    ParentVariables.Add('CLAUDE_AGENT_SDK_VERSION=1');
    ParentVariables.Add('CLAUDE_PID=1');
    ParentVariables.Add('claude_code_child_session=1');
    ParentVariables.Add('CLAUDE_CODE_GIT_BASH_PATH=C:\Gitinash.exe');
    ParentVariables.Add('CLAUDE_CONFIG_DIR=/home/fixture/.config/claude-code');
    FilterClaudeEnvironment(ParentVariables, Filtered);
    Check('a Claude Code host''s markers are not passed to a turn', (Filtered.IndexOfName('CLAUDECODE') < 0) And
      (Filtered.IndexOfName('CLAUDE_CODE_SIMPLE') < 0) And (Filtered.IndexOfName('CLAUDE_CODE_SESSION_ID') < 0) And
      (Filtered.IndexOfName('CLAUDE_AGENT_SDK_VERSION') < 0) And (Filtered.IndexOfName('CLAUDE_PID') < 0));
    Check('host markers are matched without regard to case', Filtered.IndexOfName('claude_code_child_session') < 0);
    Check('the user''s own Claude Code settings are kept', (Filtered.Count = 3) And
      (Filtered.IndexOfName('CLAUDE_CODE_GIT_BASH_PATH') >= 0) And (Filtered.IndexOfName('CLAUDE_CONFIG_DIR') >= 0));
    ParentVariables.Clear;
    ParentVariables.Add('PATH=/usr/bin');
    ParentVariables.Add('ANTHROPIC_API_KEY=sk-ant-fixture');
    FilterClaudeEnvironment(ParentVariables, Filtered);
    BuildClaudeEnvironment(Filtered);
    Check('this process environment is copied', Filtered.Count > 0);
    Check('this process environment has no API key', Filtered.IndexOfName('ANTHROPIC_API_KEY') < 0);
    Check('the environment lets an MCP tool call wait for approval',
      Filtered.Values['MCP_TOOL_TIMEOUT'] = IntToStr(ClaudeMCPToolTimeoutMs));
    Check('the tool timeout outlasts Claude Code''s own 60 s', ClaudeMCPToolTimeoutMs > 60000);
    Filtered.Clear;
    Filtered.Add('PATH=/usr/bin');
    Filtered.Add('MCP_TOOL_TIMEOUT=5000');
    SetClaudeToolTimeout(Filtered);
    Check('an inherited tool timeout is replaced, not doubled',
      (Filtered.Count = 2) And (Filtered.Values['MCP_TOOL_TIMEOUT'] = IntToStr(ClaudeMCPToolTimeoutMs)));
  Finally
    Filtered.Free;
    ParentVariables.Free;
  End;

  {$IFDEF UNIX}
  FakeDirectory := GetTempDir + 'laz-claude-fake-' + IntToStr(GetProcessID);
  ForceDirectories(FakeDirectory);
  FakeClaude := WriteFakeClaude(FakeDirectory);

  TurnSettings := Default(TClaudeTurnSettings);
  TurnSettings.Executable := FakeClaude;
  TurnSettings.WorkingDirectory := FakeDirectory;
  TurnSettings.TimeoutMs := 20000;
  TurnSettings.Model := 'answer';
  Run := TAssistantClaudeRun.Create(TurnSettings, 'hello');
  Try
    Snapshot := WaitForRun(Run, 20000);
    Check('fake turn completes', Snapshot.Done And (Snapshot.ErrorText = ''));
    Check('fake turn returns its answer', Snapshot.Content = 'fake answer');
    Check('fake turn records the start', Snapshot.Started);
    Check('fake turn reports its session and billing source', (Snapshot.SessionId = 's1') And
      (Snapshot.KeySource = 'none'));
  Finally
    Run.Free;
  End;
  Check('a text-only turn sends its prompt as plain text',
    WholeFileText(IncludeTrailingPathDelimiter(FakeDirectory) + 'stdin.txt') = 'hello');
  Check('a text-only turn passes no input format',
    Pos('--input-format', WholeFileText(IncludeTrailingPathDelimiter(FakeDirectory) + 'args.txt')) = 0);

  SetLength(Pictures, 1);
  Pictures[0].MediaType := 'image/png';
  Pictures[0].Data := 'iVBORw0KGgo=';
  PictureLine := ClaudeUserMessageLine('look', Pictures);
  TurnSettings.StreamInput := True;
  Run := TAssistantClaudeRun.Create(TurnSettings, PictureLine);
  Try
    Snapshot := WaitForRun(Run, 20000);
    Check('a picture turn completes', Snapshot.Done And (Snapshot.ErrorText = ''));
  Finally
    Run.Free;
  End;
  TurnSettings.StreamInput := False;
  Check('a picture turn sends its one message line as stdin',
    WholeFileText(IncludeTrailingPathDelimiter(FakeDirectory) + 'stdin.txt') = PictureLine);
  Check('a picture turn passes the stream-json input format',
    Pos('--input-format' + #10 + 'stream-json' + #10, WholeFileText(IncludeTrailingPathDelimiter(FakeDirectory) +
    'args.txt')) > 0);

  { The fake exits before reading stdin. A 1 MB prompt cannot fit the pipe, so the write hits a closed pipe. }
  SetLength(LargePrompt, 1024 * 1024);
  FillChar(LargePrompt[1], Length(LargePrompt), Ord('x'));
  TurnSettings.Model := 'refuse';
  Run := TAssistantClaudeRun.Create(TurnSettings, LargePrompt);
  Try
    Snapshot := WaitForRun(Run, 20000);
    Check('early exit during a large prompt does not end this process', Snapshot.Done);
    Check('early exit reports the refused flag from stderr',
      Pos('refused the permission mode flag', Snapshot.ErrorText) > 0);
  Finally
    Run.Free;
  End;

  TurnSettings.Model := 'hang';
  TurnSettings.TimeoutMs := 60000;
  Run := TAssistantClaudeRun.Create(TurnSettings, 'hello');
  Try
    ChildPid := ReadChildPid(FakeDirectory, 10000);
    Check('fake turn started a child command', ChildPid > 0);
    Run.Cancel;
    Snapshot := WaitForRun(Run, 10000);
    Check('cancelled turn finishes', Snapshot.Done And (Snapshot.ErrorText = 'Cancelled.'));
  Finally
    Run.Free;
  End;
  Sleep(200);
  Check('cancel also ends commands the turn started', (ChildPid > 0) And (FpKill(ChildPid, 0) <> 0));
  If (ChildPid > 0) And (FpKill(ChildPid, 0) = 0) Then
    FpKill(ChildPid, SIGKILL);
  DeleteFile(IncludeTrailingPathDelimiter(FakeDirectory) + 'child.pid');
  DeleteFile(IncludeTrailingPathDelimiter(FakeDirectory) + 'args.txt');
  DeleteFile(IncludeTrailingPathDelimiter(FakeDirectory) + 'stdin.txt');
  DeleteFile(FakeClaude);
  RemoveDir(FakeDirectory);
  {$ENDIF}

  TestImageInput;
  Stream := FoldFixture('image-input.jsonl');
  Check('the captured picture turn answers', Stream.Finished And (Not Stream.IsError) And (Stream.Text <> ''));
  { The capture server's tool answered with text then an image; Claude Code echoes the image as base64 in the stream. }
  Stream := FoldFixture('mcp-image.jsonl');
  Check('the captured tool picture turn answers from the picture', Stream.Finished And (Not Stream.IsError) And
    (Pos('green triangle', Stream.Text) > 0));
  Check('the tool call with a picture result is recorded once and done', (Length(Stream.Tools) = 1) And
    Stream.Tools[0].Done And (Not Stream.Tools[0].IsError));
  Check('the trace keeps the tool text, not the echoed picture data',
    (Length(Stream.Tools) = 1) And (Stream.Tools[0].Output = 'The picture follows.'));

  TestClaudeDesktopDetect;
  TestSystemPromptFile;
  TestPartialMessages;
  TestToolRevision;
  TestClaudeSessionStore;
  TestWindowsArguments;
  {$IFDEF WINDOWS}
  TestTerminateSessionTree;
  TestClaudeSessionRun;
  {$ENDIF}
  ErrorText := ClaudeStartFailureText('Failed to execute  : 206');
  Check('a start failure names the system error and its code', (Pos('Claude Code could not start: ', ErrorText) = 1) And
    (Pos('(error 206).', ErrorText) > 0));
  ErrorText := ClaudeStartFailureText('The command line is 40000 characters. Windows allows at most 32766.');
  Check('a refused command line keeps its reason with one full stop', (Pos('40000 characters', ErrorText) > 0) And
    (Pos('..', ErrorText) = 0));
  Check('a start failure is not the old retried wording',
    Pos('could not start claude code', LowerCase(ClaudeStartFailureText('Failed to execute x : 2'))) = 0);

  Source := UnitSource;
  Check('client unit is available to scan', Source <> '');
  Check('unit does not name an OAuth token', Not SourceContains(Source, 'CLAUDE_CODE_OAUTH_TOKEN'));
  Check('unit does not name a Claude account directory', Not SourceContains(Source, '.claude'));
  Check('unit does not name a credential file', Not SourceContains(Source, 'credentials'));
  Check('unit does not name an auth file', Not SourceContains(Source, 'auth.json'));
End.
