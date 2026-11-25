Program AssistantMonitorChaosTest;

{ Scripted form source for the monitor fault stack (c) 2026 Michell Computing.

  --host serves the real listener. The JVM test drives SyncEngine and
  CommandSender through a proxy that drops, stalls, truncates and restarts.
  With no arguments, two prompts run once and Stop applies at once. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, DateUtils, SyncObjs, fpjson, WorkflowSettings, AssistantMonitorSnapshot,
  AssistantMonitorCommands, AssistantMonitorPair, AssistantMonitorServer, AssistantMonitorStore, AssistantMonitorPulse,
  AssistantMonitorCodec;

Const
  ChaosConversation = '11111111-1111-4111-8111-111111111111';
  PlanPathText = 'Documents/Plan.md';
  StreamCount = 3;
  StreamSlotMs = 900;
  StreamBodyMax = 1600;
  PromptHoldMs = 4000;

Type
  TChaosItem = Record
    Id, Kind, State, Body: String;
  End;

  TChaosTurn = Record
    Id, Prompt, CommandId: String;
    Tool, Image: TChaosItem;
  End;

  TChaosSource = Class(TMonitorSnapshotSource)
    Function Fill(Snap: TMonitorSnapshot): Boolean; Override;
  End;

  TChaosCommands = Class(TMonitorCommandHost)
    Function KnownTurn(Const CommandId: String; Out TurnId: String): Boolean; Override;
    Function Send(Const Text: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer; Override;
    Function Stop: TMonitorHostAnswer; Override;
  End;

Var
  FailCount: Integer;
  StateLock: TRTLCriticalSection;
  PromptRuns, StreamIndex, StreamBodyLen, PlanStep, LastCommandSeq, RestartCount: Integer;
  KnownIds: TStringList;
  StoredTurns: Array Of TChaosTurn;
  StoreDir, CommandPath, StatePath, PromptTurnId, PromptText, PromptCommandId: String;
  ListenPort: Integer;
  ScriptStarted, StreamSlotStart, LastGrow, PromptUntil, ClockBaseTick: QWord;
  ClockBaseUnix, StopAppliedMs: Int64;
  StreamRev: QWord;
  PromptLive, PromptStop, StoppedPrompt, QuitAsked: Boolean;

Procedure Check(Const Title: String; Condition: Boolean);
Begin
  If Condition Then
    WriteLn('ok   ', Title)
  Else
    Begin
      WriteLn('FAIL ', Title);
      Inc(FailCount);
    End;
End;

Procedure CaptureClock;
Begin
  ClockBaseTick := GetTickCount64;
  ClockBaseUnix := DateTimeToUnix(LocalTimeToUniversal(Now), True) * 1000 + MilliSecondOf(Now);
End;

Function UnixNowMs: Int64;
Begin
  Result := ClockBaseUnix + Int64(GetTickCount64 - ClockBaseTick);
End;

Function AnswerOk(Const TurnId: String): TMonitorHostAnswer;
Begin
  Result.Ok := True;
  Result.Reason := '';
  Result.Message := '';
  Result.TurnId := TurnId;
End;

Function PlanTitle(Index: Integer): String;
Begin
  Case Index Of
    1: Result := 'One';
    2: Result := 'Two';
    3: Result := 'Three';
    4: Result := 'Four';
    5: Result := 'Five';
  Else
    Result := 'Item';
  End;
End;

Function RowsJson(Step: Integer): String;
Var
  Row: TJSONObject;
  List: TJSONArray;
  Index: Integer;
  Status: String;
Begin
  List := TJSONArray.Create;
  Try
    For Index := 1 To 5 Do
      Begin
        If Step >= 5 Then
          Status := 'complete'
        Else If Index < Step Then
          Status := 'complete'
        Else If Index = Step Then
          Status := 'running'
        Else
          Status := 'not started';
        Row := TJSONObject.Create;
        Row.Add('index', Index);
        Row.Add('level', 2);
        Row.Add('title', PlanTitle(Index));
        Row.Add('parent_title', '');
        Row.Add('status', Status);
        Row.Add('actionable', True);
        List.Add(Row);
      End;
    Result := List.AsJSON;
  Finally
    List.Free;
  End;
End;

Function CurrentPlanJson: String;
Begin
  Result := MonitorPlanJson(PlanPathText, 'Chaos', 'plan-' + IntToStr(PlanStep), (PlanStep > 0) And (PlanStep < 5), RowsJson(PlanStep));
End;

Function PromptToolBody(Const Text: String): String;
Begin
  Result := 'tool output for ' + Text + ' ' + StringOfChar('y', 240);
End;

Function PromptImageBody(Const TurnId: String): String;
Begin
  Result := 'img-' + TurnId + '-' + StringOfChar('q', 120);
End;

Function TurnLine(Const Turn: TChaosTurn): String;
Var
  Root, Tool, Image: TJSONObject;
  Trace: TJSONArray;
Begin
  Root := TJSONObject.Create;
  Trace := TJSONArray.Create;
  Try
    Root.Add('id', Turn.Id);
    Root.Add('mode', 'build');
    Root.Add('prompt', Turn.Prompt);
    Root.Add('created_at', '2026-11-24T10:00:00Z');
    If Turn.CommandId <> '' Then
      Root.Add('client_command_id', Turn.CommandId);
    Tool := TJSONObject.Create;
    Tool.Add('id', Turn.Tool.Id);
    Tool.Add('kind', Turn.Tool.Kind);
    Tool.Add('state', Turn.Tool.State);
    Tool.Add('rev', 1);
    Tool.Add('body', Turn.Tool.Body);
    Trace.Add(Tool);
    Image := TJSONObject.Create;
    Image.Add('id', Turn.Image.Id);
    Image.Add('kind', Turn.Image.Kind);
    Image.Add('state', Turn.Image.State);
    Image.Add('rev', 1);
    Image.Add('body', Turn.Image.Body);
    Trace.Add(Image);
    Root.Add('trace', Trace);
    Result := Root.AsJSON;
  Finally
    Root.Free;
  End;
End;

Procedure AppendTurn(Const Turn: TChaosTurn);
Begin
  SetLength(StoredTurns, Length(StoredTurns) + 1);
  StoredTurns[High(StoredTurns)] := Turn;
End;

Procedure WriteStore;
Var
  Identity, Jsonl: TStringList;
  Index: Integer;
  Dir: String;
Begin
  If StoreDir = '' Then
    Exit;
  Dir := IncludeTrailingPathDelimiter(StoreDir) + '.assistant' + PathDelim;
  ForceDirectories(Dir);
  Identity := TStringList.Create;
  Jsonl := TStringList.Create;
  Try
    EnterCriticalSection(StateLock);
    Try
      Identity.Text := '{"id":"' + ChaosConversation + '"}';
      For Index := 0 To High(StoredTurns) Do
        Jsonl.Add(TurnLine(StoredTurns[Index]));
    Finally
      LeaveCriticalSection(StateLock);
    End;
    Identity.SaveToFile(Dir + 'conversation.identity.json');
    Jsonl.SaveToFile(Dir + 'conversation.jsonl');
  Finally
    Identity.Free;
    Jsonl.Free;
  End;
End;

Procedure Publish;
Var
  Plan: String;
Begin
  EnterCriticalSection(StateLock);
  Try
    Plan := CurrentPlanJson;
  Finally
    LeaveCriticalSection(StateLock);
  End;
  SetMonitorServedPlan(Plan);
  WriteStore;
  RefreshMonitorSnapshot;
End;

Procedure StoreStreamLocked;
Var
  Turn: TChaosTurn;
  Index, BodyLen: Integer;
Begin
  Index := StreamIndex + 1;
  BodyLen := StreamBodyLen;
  If BodyLen < 800 Then
    BodyLen := 800;
  Turn.Id := 'stream-' + IntToStr(Index);
  Turn.Prompt := 'stream ' + IntToStr(Index);
  Turn.CommandId := '';
  Turn.Tool.Id := Turn.Id + '-tool';
  Turn.Tool.Kind := 'tool';
  Turn.Tool.State := 'done';
  Turn.Tool.Body := StringOfChar('x', BodyLen) + ' stream ' + IntToStr(Index);
  Turn.Image.Id := Turn.Id + '-image';
  Turn.Image.Kind := 'image';
  Turn.Image.State := 'done';
  Turn.Image.Body := 'img-stream-' + IntToStr(Index) + '-' + StringOfChar('p', 160);
  AppendTurn(Turn);
End;

Procedure StorePromptLocked(Const TurnId, Text, CommandId: String);
Var
  Turn: TChaosTurn;
Begin
  Turn.Id := TurnId;
  Turn.Prompt := Text;
  Turn.CommandId := CommandId;
  Turn.Tool.Id := TurnId + '-tool';
  Turn.Tool.Kind := 'tool';
  Turn.Tool.State := 'done';
  Turn.Tool.Body := PromptToolBody(Text);
  Turn.Image.Id := TurnId + '-image';
  Turn.Image.Kind := 'image';
  Turn.Image.State := 'done';
  Turn.Image.Body := PromptImageBody(TurnId);
  AppendTurn(Turn);
End;

Function Streaming: Boolean;
Begin
  Result := (ScriptStarted <> 0) And (StreamIndex < StreamCount);
End;

Procedure AdvanceScript;
Var
  NowTick: QWord;
  Changed: Boolean;
Begin
  Changed := False;
  EnterCriticalSection(StateLock);
  Try
    NowTick := GetTickCount64;
    If ScriptStarted = 0 Then
      Begin
        ScriptStarted := NowTick;
        StreamSlotStart := NowTick;
        LastGrow := NowTick;
        StreamIndex := 0;
        StreamBodyLen := 200;
        PlanStep := 1;
        Changed := True;
      End;
    If Streaming Then
      Begin
        If (NowTick - LastGrow >= 120) And (StreamBodyLen < StreamBodyMax) Then
          Begin
            StreamBodyLen := StreamBodyLen + 90;
            If StreamBodyLen > StreamBodyMax Then
              StreamBodyLen := StreamBodyMax;
            Inc(StreamRev);
            LastGrow := NowTick;
            Changed := True;
          End;
        If NowTick - StreamSlotStart >= StreamSlotMs Then
          Begin
            StoreStreamLocked;
            Inc(StreamIndex);
            StreamSlotStart := NowTick;
            StreamBodyLen := 200;
            Inc(StreamRev);
            If Streaming Then
              PlanStep := StreamIndex + 1
            Else
              PlanStep := 5;
            Changed := True;
          End;
      End
    Else If PromptLive And (PromptStop Or (NowTick >= PromptUntil)) Then
      Begin
        StorePromptLocked(PromptTurnId, PromptText, PromptCommandId);
        If PromptStop Then
          StoppedPrompt := True;
        PromptLive := False;
        PromptStop := False;
        Changed := True;
      End;
  Finally
    LeaveCriticalSection(StateLock);
  End;
  If Changed Then
    Publish;
End;

Procedure AddLiveItem(Snap: TMonitorSnapshot; Index: Integer; Const Id, Kind, State, Body: String; Revision: QWord);
Begin
  Snap.Items[Index].Id := Id;
  Snap.Items[Index].Kind := Kind;
  Snap.Items[Index].State := State;
  Snap.Items[Index].Revision := Revision;
  Snap.Items[Index].Body := Body;
End;

Function TChaosSource.Fill(Snap: TMonitorSnapshot): Boolean;
Var
  LiveId, ToolBody, ImageBody: String;
  Sending: Boolean;
Begin
  EnterCriticalSection(StateLock);
  Try
    Sending := PromptLive Or Streaming;
    Snap.Available := True;
    Snap.Busy := Sending;
    Snap.Sending := Sending;
    Snap.CanSend := Not Sending;
    Snap.CanStop := Sending;
    Snap.Mode := 'build';
    Snap.Phase := 'tool';
    If Not Sending Then
      Snap.Phase := 'idle';
    Snap.StatusText := 'Running build';
    If Not Sending Then
      Snap.StatusText := 'Idle';
    Snap.Activity := Snap.StatusText;
    Snap.ActivitySince := '2026-11-24T10:00:00.000Z';
    Snap.ConversationId := ChaosConversation;
    Snap.ConversationTitle := 'Chaos';
    Snap.ConversationEtag := 'c-' + IntToStr(Length(StoredTurns)) + '-' + IntToStr(StreamRev);
    Snap.TurnCount := Length(StoredTurns);
    Snap.PlanPath := PlanPathText;
    Snap.PlanEtag := 'plan-' + IntToStr(PlanStep);
    Snap.PlanItemRunning := (PlanStep > 0) And (PlanStep < 5);
    If Snap.PlanItemRunning Then
      Snap.PlanItem := PlanTitle(PlanStep)
    Else
      Snap.PlanItem := '';
    Snap.ListConversations := 'list-chaos';
    Snap.HasLive := Sending;
    If PromptLive Then
      LiveId := PromptTurnId
    Else If Streaming Then
      LiveId := 'stream-' + IntToStr(StreamIndex + 1)
    Else
      LiveId := '';
    Snap.LiveTurnId := LiveId;
    Snap.LiveTurnIndex := Length(StoredTurns);
    Snap.LiveRev := StreamRev;
    If Sending Then
      Begin
        SetLength(Snap.Items, 2);
        If PromptLive Then
          Begin
            ToolBody := PromptToolBody(PromptText);
            ImageBody := PromptImageBody(PromptTurnId);
            AddLiveItem(Snap, 0, PromptTurnId + '-tool', 'tool', 'running', ToolBody, StreamRev);
            AddLiveItem(Snap, 1, PromptTurnId + '-image', 'image', 'done', ImageBody, 1);
          End
        Else
          Begin
            ToolBody := StringOfChar('x', StreamBodyLen);
            ImageBody := 'img-stream-' + IntToStr(StreamIndex + 1);
            AddLiveItem(Snap, 0, LiveId + '-tool', 'tool', 'running', ToolBody, StreamRev);
            AddLiveItem(Snap, 1, LiveId + '-image', 'image', 'done', ImageBody, 1);
          End;
      End;
    Result := True;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Function TurnIdFor(Const CommandId: String): String;
Var
  Index: Integer;
Begin
  Result := '';
  Index := KnownIds.IndexOf(CommandId);
  If Index >= 0 Then
    Result := 'turn-' + IntToStr(Index + 1);
End;

Function TChaosCommands.KnownTurn(Const CommandId: String; Out TurnId: String): Boolean;
Begin
  EnterCriticalSection(StateLock);
  Try
    TurnId := TurnIdFor(CommandId);
    Result := TurnId <> '';
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Function TChaosCommands.Send(Const Text: String; SaveFirst: Boolean; Const CommandId: String): TMonitorHostAnswer;
Var
  TurnId: String;
Begin
  EnterCriticalSection(StateLock);
  Try
    TurnId := TurnIdFor(CommandId);
    If TurnId <> '' Then
      Exit(AnswerOk(TurnId));
    KnownIds.Add(CommandId);
    Inc(PromptRuns);
    TurnId := 'turn-' + IntToStr(PromptRuns);
    If (Not PromptLive) And (Not Streaming) And (PromptRuns > 1) Then
      Begin
        PromptLive := True;
        PromptStop := False;
        PromptTurnId := TurnId;
        PromptText := Text;
        PromptCommandId := CommandId;
        PromptUntil := GetTickCount64 + PromptHoldMs;
      End
    Else
      StorePromptLocked(TurnId, Text, CommandId);
    Result := AnswerOk(TurnId);
  Finally
    LeaveCriticalSection(StateLock);
  End;
  Publish;
End;

Function TChaosCommands.Stop: TMonitorHostAnswer;
Begin
  EnterCriticalSection(StateLock);
  Try
    StopAppliedMs := UnixNowMs;
    If PromptLive Then
      Begin
        PromptStop := True;
        StorePromptLocked(PromptTurnId, PromptText, PromptCommandId);
        PromptLive := False;
        PromptStop := False;
        StoppedPrompt := True;
      End;
    Result := AnswerOk('');
  Finally
    LeaveCriticalSection(StateLock);
  End;
  Publish;
End;

Procedure SaveJson(Const Path: String; Obj: TJSONObject);
Var
  Lines: TStringList;
Begin
  Lines := TStringList.Create;
  Try
    Lines.Text := Obj.AsJSON;
    Lines.SaveToFile(Path);
  Finally
    Lines.Free;
  End;
End;

Procedure WriteLive;
Var
  Root: TJSONObject;
  Epoch, LiveId: String;
  Stored, Step, Prompts, Restarts: Integer;
  Applied: Int64;
  Sending, Stopped: Boolean;
Begin
  If StoreDir = '' Then
    Exit;
  Epoch := MonitorPulseEpoch;
  EnterCriticalSection(StateLock);
  Try
    Stored := Length(StoredTurns);
    Step := PlanStep;
    Prompts := PromptRuns;
    Applied := StopAppliedMs;
    Stopped := StoppedPrompt;
    Restarts := RestartCount;
    Sending := PromptLive Or Streaming;
    If PromptLive Then
      LiveId := PromptTurnId
    Else If Streaming Then
      LiveId := 'stream-' + IntToStr(StreamIndex + 1)
    Else
      LiveId := '';
  Finally
    LeaveCriticalSection(StateLock);
  End;
  Root := TJSONObject.Create;
  Try
    Root.Add('epoch', Epoch);
    Root.Add('prompts', Prompts);
    Root.Add('stopAppliedMs', Applied);
    Root.Add('stoppedPrompt', Stopped);
    Root.Add('stored', Stored);
    Root.Add('sending', Sending);
    Root.Add('liveId', LiveId);
    Root.Add('planStep', Step);
    Root.Add('restarted', Restarts);
    SaveJson(IncludeTrailingPathDelimiter(StoreDir) + 'live.json', Root);
  Finally
    Root.Free;
  End;
End;

Procedure WriteState(Const Path: String);
Var
  Root, Turn, Item: TJSONObject;
  Turns, Items, Plan: TJSONArray;
  Index: Integer;
  Step: Integer;
  Status: String;
Begin
  If Path = '' Then
    Exit;
  Root := TJSONObject.Create;
  Turns := TJSONArray.Create;
  Plan := TJSONArray.Create;
  Try
    EnterCriticalSection(StateLock);
    Try
      Root.Add('prompts', PromptRuns);
      Root.Add('stopAppliedMs', StopAppliedMs);
      Root.Add('stoppedPrompt', StoppedPrompt);
      For Index := 0 To High(StoredTurns) Do
        Begin
          Turn := TJSONObject.Create;
          Items := TJSONArray.Create;
          Turn.Add('id', StoredTurns[Index].Id);
          Turn.Add('prompt', StoredTurns[Index].Prompt);
          Item := TJSONObject.Create;
          Item.Add('id', StoredTurns[Index].Tool.Id);
          Item.Add('kind', StoredTurns[Index].Tool.Kind);
          Item.Add('state', StoredTurns[Index].Tool.State);
          Item.Add('body', StoredTurns[Index].Tool.Body);
          Items.Add(Item);
          Item := TJSONObject.Create;
          Item.Add('id', StoredTurns[Index].Image.Id);
          Item.Add('kind', StoredTurns[Index].Image.Kind);
          Item.Add('state', StoredTurns[Index].Image.State);
          Item.Add('body', StoredTurns[Index].Image.Body);
          Items.Add(Item);
          Turn.Add('items', Items);
          Turns.Add(Turn);
        End;
      Step := PlanStep;
    Finally
      LeaveCriticalSection(StateLock);
    End;
    For Index := 1 To 5 Do
      Begin
        If Step >= 5 Then
          Status := 'complete'
        Else If Index < Step Then
          Status := 'complete'
        Else If Index = Step Then
          Status := 'running'
        Else
          Status := 'not started';
        Turn := TJSONObject.Create;
        Turn.Add('title', PlanTitle(Index));
        Turn.Add('status', Status);
        Plan.Add(Turn);
      End;
    Root.Add('turns', Turns);
    Root.Add('plan', Plan);
    Root.Add('path', PlanPathText);
    SaveJson(Path, Root);
  Finally
    Root.Free;
  End;
End;

Function ArgValue(Const Name: String): String;
Var
  Index: Integer;
Begin
  Result := '';
  For Index := 1 To ParamCount - 1 Do
    If ParamStr(Index) = Name Then
      Exit(ParamStr(Index + 1));
End;

Function PairToken(Out Token: String): Boolean;
Var
  Code, Answer: String;
  Status: Integer;
  Data: TJSONData;
Begin
  Result := False;
  Token := '';
  BeginMonitorPairFixture;
  If Not IssueMonitorPairCode(Code) Then
    Exit;
  If Not ServeMonitorPair('{"code":"' + Code + '","client_id":"chaos-phone","client_name":"Chaos"}', Status, Answer) Then
    Exit;
  If Status <> 200 Then
    Exit;
  Data := GetJSON(Answer);
  Try
    If Data Is TJSONObject Then
      Token := TJSONObject(Data).Get('token', '');
  Finally
    Data.Free;
  End;
  Result := Token <> '';
End;

Function NextCommand(Out Verb: String): Boolean;
Var
  Lines: TStringList;
  Text: String;
  Seq, SpaceAt: Integer;
Begin
  Result := False;
  Verb := '';
  If (CommandPath = '') Or (Not FileExists(CommandPath)) Then
    Exit;
  Lines := TStringList.Create;
  Try
    Try
      Lines.LoadFromFile(CommandPath);
    Except
      Exit;
    End;
    If Lines.Count = 0 Then
      Exit;
    Text := Trim(Lines[0]);
    SpaceAt := Pos(' ', Text);
    If SpaceAt <= 1 Then
      Exit;
    Seq := StrToIntDef(Copy(Text, 1, SpaceAt - 1), 0);
    If Seq <= LastCommandSeq Then
      Exit;
    LastCommandSeq := Seq;
    Verb := Trim(Copy(Text, SpaceAt + 1, MaxInt));
    Result := Verb <> '';
  Finally
    Lines.Free;
  End;
End;

Procedure RestartListener;
Var
  ErrorText: String;
  Attempt: Integer;
Begin
  StopMonitorHttps;
  For Attempt := 1 To 30 Do
    Begin
      If StartMonitorHttps('127.0.0.1', ListenPort, ErrorText) Then
        Begin
          EnterCriticalSection(StateLock);
          Try
            Inc(RestartCount);
          Finally
            LeaveCriticalSection(StateLock);
          End;
          Exit;
        End;
      Sleep(100);
    End;
  WriteLn('restart failed: ', ErrorText);
End;

Procedure HostMode;
Var
  ErrorText, ReadyPath, Token, Verb: String;
  Ready: TStringList;
  Source: TChaosSource;
  Commands: TChaosCommands;
Begin
  ListenPort := StrToIntDef(ArgValue('--port'), 0);
  StoreDir := ArgValue('--dir');
  ReadyPath := ArgValue('--ready');
  CommandPath := ArgValue('--command');
  StatePath := ArgValue('--state');
  If (ListenPort = 0) Or (StoreDir = '') Or (ReadyPath = '') Then
    Halt(2);
  CaptureClock;
  KnownIds := TStringList.Create;
  InitCriticalSection(StateLock);
  SetWorkflowSettingsDirectory(IncludeTrailingPathDelimiter(StoreDir));
  SetMonitorStoreRoot(StoreDir);
  If Not PairToken(Token) Then
    Halt(4);
  Source := TChaosSource.Create;
  Commands := TChaosCommands.Create;
  StartMonitorSnapshot(Source);
  SetMonitorCommandHost(Commands);
  If Not StartMonitorHttps('127.0.0.1', ListenPort, ErrorText) Then
    Begin
      WriteLn(ErrorText);
      Halt(3);
    End;
  AdvanceScript;
  Ready := TStringList.Create;
  Try
    Ready.Text := '{"port":' + IntToStr(ListenPort) + ',"token":"' + Token + '","epoch":"' + MonitorPulseEpoch + '"}';
    Ready.SaveToFile(ReadyPath);
  Finally
    Ready.Free;
  End;
  While Not QuitAsked Do
    Begin
      AdvanceScript;
      If NextCommand(Verb) Then
        Begin
          If Verb = 'restart' Then
            RestartListener
          Else If Verb = 'dump' Then
            WriteState(StatePath)
          Else If Verb = 'quit' Then
            QuitAsked := True;
        End;
      WriteLive;
      CheckSynchronize(20);
      Sleep(20);
    End;
  StopMonitorHttps;
  StopMonitorSnapshot;
  SetMonitorCommandHost(Nil);
  EndMonitorPairFixture;
  Commands.Free;
  KnownIds.Free;
  DoneCriticalSection(StateLock);
End;

Procedure LocalCheck;
Var
  Commands: TChaosCommands;
  First, Again, Second: TMonitorHostAnswer;
Begin
  CaptureClock;
  KnownIds := TStringList.Create;
  InitCriticalSection(StateLock);
  Commands := TChaosCommands.Create;
  Try
    First := Commands.Send('one', False, 'cmd-1');
    Again := Commands.Send('one', False, 'cmd-1');
    Second := Commands.Send('two', False, 'cmd-2');
    Commands.Stop;
    Check('each prompt ran once', PromptRuns = 2);
    Check('same id returns the same turn', (First.TurnId = Again.TurnId) And (First.TurnId = 'turn-1'));
    Check('second prompt has its own turn', Second.TurnId = 'turn-2');
    Check('stop applied at once', StoppedPrompt And (StopAppliedMs > 0));
    Check('both turns stored', Length(StoredTurns) = 2);
  Finally
    Commands.Free;
    KnownIds.Free;
    DoneCriticalSection(StateLock);
  End;
  If FailCount = 0 Then
    WriteLn('All monitor chaos checks passed.')
  Else
    Begin
      WriteLn(FailCount, ' monitor chaos check(s) failed.');
      Halt(1);
    End;
End;

Begin
  FailCount := 0;
  If (ParamCount >= 1) And (ParamStr(1) = '--host') Then
    HostMode
  Else
    LocalCheck;
End.
