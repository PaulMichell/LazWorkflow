Program AssistantTraceTest;

{ Console checks for the current-turn trace model (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, SysUtils, AssistantTrace, AssistantEvents, AssistantConversation;

Var
  FailCount: Integer;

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

Procedure TestImageRowTallerThanText;
Var
  None, Refs: TTraceImageRefArray;
  W, H: Integer;
Begin
  SetLength(None, 0);
  SetLength(Refs, 1);
  Refs[0].Id := 'img100';
  Refs[0].Name := 'wide.png';
  Refs[0].Width := 100;
  Refs[0].Height := 50;
  Refs[0].Missing := False;
  Check('100 by 50 image row is taller than the same text',
    UserImageRowHeight(Refs, 400, 96) > UserImageRowHeight(None, 400, 96));
  Check('100 by 50 stays 1:1 in a wide bubble', ScaledImageExtent(100, 50, 400, 96, W, H) And (W = 100) And (H = 50));
End;

Procedure TestBlocks;
Var
  Trace: TAssistantTrace;
  Think, Tool, Answer: TTraceBlock;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Trace.AddUser('please review');
    Think := Trace.StartThinking(0);
    Think.Body := 'Looking at Foo.pas';
    Check('user first', (Trace.Count >= 1) And (Trace[0].Kind = tbkUser));
    Check('thinking running', Assigned(Think) And Think.Running);
    Tool := Trace.AddTool('call_1', 'read_file', '{"path":"Source/Foo.pas"}');
    Check('thinking finished for tool', Not Think.Running);
    Check('tool caption has file', Pos('Foo.pas', Tool.Title) > 0);
    Check('new tool starts collapsed', Tool.Collapsed);
    Trace.CollapseThinking;
    Check('thinking collapsed', Think.Collapsed And (Not Think.Running));
    Check('thinking title', Pos('Thinking', Think.Title) > 0);
    Answer := Trace.EnsureAnswer;
    Answer.Body := 'Looks fine.';
    Check('same answer', Trace.EnsureAnswer = Answer);
    Tool := Trace.FindTool('call_1');
    Check('find tool', Assigned(Tool) And (Tool.ToolName = 'read_file'));
    Trace.AddTool('call_1', 'read_file', '{"path":"Source/Foo.pas"}');
    Check('reuse tool id', Trace.Count = 4);
  Finally
    Trace.Free;
  End;
End;

Procedure TestEnsureUser;
Var
  Trace: TAssistantTrace;
  User: TTraceBlock;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Check('empty ensure skips', Trace.EnsureUser('') = Nil);
    Trace.StartThinking(0);
    User := Trace.EnsureUser('please review');
    Check('ensure user first', (Trace.Count >= 1) And (Trace[0].Kind = tbkUser));
    Check('ensure user body', User.Body = 'please review');
    Check('ensure user reuse', Trace.EnsureUser('please review') = User);
    Check('stable block identity', Trace[0].ID <> '');
  Finally
    Trace.Free;
  End;
End;

Procedure TestEventOrder;
Var
  Trace: TAssistantTrace;
  FirstAnswer, FinalAnswer: TTraceBlock;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Trace.AddUser('what does this project do?');
    Trace.StartThinking(0);
    FirstAnswer := Trace.EnsureAnswer;
    FirstAnswer.Body := 'early content';
    Trace.AddTool('call_1', 'get_project_info', '{}');
    Trace.StartThinking(1);
    Trace.AddTool('call_2', 'read_file', '{"path":"Main.pas"}');
    FinalAnswer := Trace.EnsureAnswer;
    FinalAnswer.Body := 'final answer';
    Check('user first', Trace[0].Kind = tbkUser);
    Check('think then answer', (Trace[1].Kind = tbkThinking) And (Trace[2].Kind = tbkAnswer));
    Check('intermediate stays put', Trace[2] = FirstAnswer);
    Check('tool after intermediate', Trace[3].Kind = tbkTool);
    Check('new answer after later tools', FinalAnswer <> FirstAnswer);
    Check('final answer last', Trace[Trace.Count - 1] = FinalAnswer);
    Check('reuse last answer', Trace.EnsureAnswer = FinalAnswer);
    Check('thinking finished before tool', Not Trace[1].Running);
  Finally
    Trace.Free;
  End;
End;

Procedure TestToolCaptionsAndResults;
Var
  Trace: TAssistantTrace;
  Tool: TTraceBlock;
  Event: TAssistantEvent;
Begin
  Check('replace caption is path only',
    Pos('Selectable', ToolCardCaption('replace_in_file',
      '{"path":"Planner.pas","old_text":"Selectable: Boolean; { False = no highlight}"}')) < 1);
  Check('replace caption has file',
    Pos('Planner.pas', ToolCardCaption('replace_in_file',
      '{"path":"Planner.pas","old_text":"Selectable: Boolean;"}')) > 0);
  Check('grep caption keeps query',
    Pos('CalendarSubject', ToolCardCaption('grep',
      '{"pattern":"CalendarSubject","path":"Source"}')) > 0);
  Trace := TAssistantTrace.Create;
  Try
    Tool := Trace.AddTool('call_9', 'replace_in_file', '{"path":"Main.pas","old_text":"Foo"}');
    Check('replace row collapsed', Tool.Collapsed);
    Event := Default(TAssistantEvent);
    Event.Kind := aekToolCompleted;
    Event.ToolId := 'call_9';
    Event.ToolName := 'replace_in_file';
    Event.Ok := True;
    Event.Text := 'Replaced 1 occurrence(s) in Main.pas. Updated open editor buffer and saved to disk.';
    Event.DurationMs := 12;
    Trace.ApplyEvent(Event);
    Check('ok result stored on body', Pos('Replaced 1', Tool.Body) > 0);
    Check('ok result stays collapsed', Tool.Collapsed);
    Tool := Trace.AddTool('call_10', 'replace_in_file', '{"path":"Main.pas","old_text":"Bar"}');
    Event.ToolId := 'call_10';
    Event.Ok := False;
    Event.Text := 'Error: old_text not found in open editor buffer: Main.pas';
    Trace.ApplyEvent(Event);
    Check('failed result stored', Pos('old_text not found', Tool.Body) > 0);
    Check('failed result expands', Not Tool.Collapsed);
    Check('failed title marks failed', Pos('failed', LowerCase(Tool.Title)) > 0);
  Finally
    Trace.Free;
  End;
End;

Procedure TestElapsed;
Begin
  Check('short content follows', ScrollShouldFollowTail(0, 100, 200, 24));
  Check('at max follows', ScrollShouldFollowTail(400, 500, 100, 24));
  Check('within slop follows', ScrollShouldFollowTail(380, 500, 100, 24));
  Check('scrolled up stays', Not ScrollShouldFollowTail(0, 500, 100, 24));
  Check('mid view stays', Not ScrollShouldFollowTail(100, 500, 100, 24));
  Check('subsecond', Pos('s', FormatThoughtElapsed(4200)) > 0);
  Check('zero', FormatThoughtElapsed(0) = '0.0s');
  Check('clock under a minute', FormatThinkingClock(12000) = '0:12');
  Check('clock one minute', FormatThinkingClock(60000) = '1:00');
  Check('thought footer', FormatThoughtFooter(12000) = 'Thought for 0:12');
  Check('worked under an hour', FormatWorkedFooter(125000) = 'Worked for 2:05');
  Check('worked over an hour', FormatWorkedFooter(3723000) = 'Worked for 1:02:03');
End;

Procedure TestFooters;
Var
  Trace: TAssistantTrace;
  Think, Answer, Note: TTraceBlock;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Trace.AddUser('please review');
    Think := Trace.StartThinking(0);
    Think.Body := 'Looking at Foo.pas';
    Think.DurationMs := 45000;
    Trace.FinishCurrentThinking;
    Check('completed title has no clock', Think.Title = 'Thinking');
    Check('thought footer on completed think', Think.Footer = 'Thought for 0:45');
    Check('thinking not running', Not Think.Running);
    Check('running title still clocks', Pos('Thinking…', ThinkingCardTitle(12000, True)) = 1);
    Answer := Trace.EnsureAnswer;
    Answer.Body := 'Looks fine.';
    Trace.ApplyWorkedFooter(125000);
    Check('worked is last card', Trace[Trace.Count - 1].Kind = tbkWorked);
    Check('worked card text', Trace[Trace.Count - 1].Body = 'Worked for 2:05');
    Check('answer has no worked footer', Answer.Footer = '');
    Note := Trace.AddNote('*Stream cancelled.*');
    Check('note inserts before worked', (Note.Kind = tbkNote) And (Trace[Trace.Count - 2] = Note));
    Trace.ApplyWorkedFooter(3661000);
    Check('worked stays last after note', Trace[Trace.Count - 1].Kind = tbkWorked);
    Check('worked card updates', Trace[Trace.Count - 1].Body = 'Worked for 1:01:01');
    Check('thinking duration sum', Trace.ThinkingDurationMs = 45000);
  Finally
    Trace.Free;
  End;
End;

Procedure TestGrowingSnapshotReusesCards;
Var
  Trace: TAssistantTrace;
  Think, Answer, Think2, Answer2: TTraceBlock;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Trace.AddUser('Please review this project for bugs?');
    Think := Trace.StartThinking(0);
    Think.Body := 'The user wants me to review the project for bugs. Looking at the IDE context:';
    Answer := Trace.EnsureAnswer;
    Answer.Body := 'I''ll start from';
    Check('ensure answer reuses', Trace.EnsureAnswer = Answer);
    Check('thinking stays this sample', Trace.LatestBlockSinceLastTool(tbkThinking) = Think);
    Answer.Body := 'I''ll start from the active project tree and walk';
    Check('second snapshot still one answer', Trace.EnsureAnswer = Answer);
    Check('user+think+answer only', Trace.Count = 3);
    Check('thinking stays open while message grows', Think.Running);
    Trace.AddTool('call_1', 'read_file', '{"path":"A.pas"}');
    Check('thinking closed on tool', Not Think.Running);
    Check('answer closed on tool', Not Answer.Running);
    Check('no thinking card after last tool', Trace.LatestBlockSinceLastTool(tbkThinking) = Nil);
    Check('no answer card after last tool', Trace.LatestBlockSinceLastTool(tbkAnswer) = Nil);
    Think2 := Trace.StartThinking(1);
    Answer2 := Trace.EnsureAnswer;
    Answer2.Body := 'Here is the review.';
    Check('new thinking after tool', Think2 <> Think);
    Check('new answer after tool', Answer2 <> Answer);
    Check('six cards after next sample', Trace.Count = 6);
  Finally
    Trace.Free;
  End;
End;

Procedure TestLiveChannelSlice;
Var
  StartAt: Integer;
Begin
  StartAt := 1;
  Check('first loop whole', SliceLiveChannel('hello', StartAt) = 'hello');
  StartAt := Length('I will review this project.') + 1;
  Check('same loop after tool is empty', SliceLiveChannel('I will review this project.', StartAt) = '');
  Check('start stays past end when empty', StartAt > Length('I will review this project.'));
  { New loop must reset StartAt; slicing alone must not reopen the previous body. }
  Check('stale start does not steal a shorter loop', SliceLiveChannel('Here is the review.', StartAt) = '');
  StartAt := 1;
  Check('new loop after reset', SliceLiveChannel('Here is the review.', StartAt) = 'Here is the review.');
  StartAt := 0;
  Check('zero start', SliceLiveChannel('ab', StartAt) = 'ab');
  StartAt := High(Integer);
  Check('frozen after tool ignores period', SliceLiveChannel('hello.', StartAt) = '');
  Check('period is not an answer', Not SliceLooksLikeAnswer('.'));
  Check('real answer', SliceLooksLikeAnswer('Gathering the main sources'));
End;

Procedure TestTraceJsonRoundTrip;
Var
  Trace: TAssistantTrace;
  Json: String;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Trace.AddUser('please review');
    Trace.StartThinking(0).Body := 'Looking at Foo.pas';
    Trace.FinishCurrentThinking;
    Trace.AddTool('call_1', 'get_project_info', '{}');
    Trace.StartThinking(1).Body := 'Now read the units.';
    Trace.FinishCurrentThinking;
    Trace.EnsureAnswer.Body := 'Looks fine.';
    Json := Trace.SaveToJson;
    Check('json is array', (Length(Json) > 0) And (Json[1] = '['));
    Check('json one line', Pos(#10, Json) < 1);
    Trace.LoadFromJson(Json);
    Check('roundtrip count', Trace.Count = 5);
    Check('roundtrip user', Trace[0].Kind = tbkUser);
    Check('roundtrip think 0', (Trace[1].Kind = tbkThinking) And (Pos('Foo.pas', Trace[1].Body) > 0));
    Check('roundtrip tool', (Trace[2].Kind = tbkTool) And (Trace[2].ToolName = 'get_project_info'));
    Check('roundtrip think 1', (Trace[3].Kind = tbkThinking) And (Pos('units', Trace[3].Body) > 0));
    Check('roundtrip answer', (Trace[4].Kind = tbkAnswer) And (Pos('Looks fine', Trace[4].Body) > 0));
    Check('joined answers', Pos('Looks fine', Trace.JoinedAnswers) > 0);
  Finally
    Trace.Free;
  End;
End;

Procedure CheckCardIdentity(Trace: TAssistantTrace; Const Events: TAssistantEventArray);
Var
  Identity: TAssistantAttribution;
  Baseline: TAssistantTrace;

  Procedure CompareCards;
  Var
    Index: Integer;
    FoundTool, FoundThinking: Boolean;
  Begin
    FoundTool := False;
    FoundThinking := False;
    Check('matching card count', Trace.Count = Baseline.Count);
    For Index := 0 To Baseline.Count - 1 Do
      If Baseline[Index].Kind In [tbkTool, tbkThinking] Then
        Begin
          Check('attribution preserves card content and state', (Trace[Index].Kind = Baseline[Index].Kind) And
            (Trace[Index].Title = Baseline[Index].Title) And (Trace[Index].Body = Baseline[Index].Body) And
            (Trace[Index].Footer = Baseline[Index].Footer) And (Trace[Index].Collapsed = Baseline[Index].Collapsed));
          If Baseline[Index].Kind = tbkTool Then FoundTool := True Else FoundThinking := True;
        End;
    Check('compared tool and thinking cards', FoundTool And FoundThinking);
  End;

Begin
  Baseline := TAssistantTrace.Create;
  Try
    Check('baseline replay', Baseline.ReplayEvents('please review', Events, 'Looking at Foo.pas', 'Looks fine.'));
    Identity := Default(TAssistantAttribution);
    Identity.ConnectionName := 'Review';
    Trace.SetTurnIdentity(Identity, [poHarness]);
    CompareCards;
    Baseline.LoadFromJson(Baseline.SaveToJson);
    Trace.LoadFromJson(Trace.SaveToJson);
    Trace.SetTurnIdentity(Identity, [poHarness]);
    CompareCards;
  Finally
    Baseline.Free;
  End;
End;

Procedure TestReplayEvents;
Var
  Trace: TAssistantTrace;
  Events: TAssistantEventArray;
  Event: TAssistantEvent;
Begin
  SetLength(Events, 3);
  Event := Default(TAssistantEvent);
  Event.Kind := aekToolStarted;
  Event.ToolName := 'read_file';
  Event.ToolId := 'call_1';
  Event.Text := '{"path":"Foo.pas"}';
  Events[0] := Event;
  Event := Default(TAssistantEvent);
  Event.Kind := aekToolCompleted;
  Event.ToolName := 'read_file';
  Event.ToolId := 'call_1';
  Event.Ok := True;
  Event.DurationMs := 30;
  Event.Text := 'File: Foo.pas (12 lines total); lines 1–12';
  Events[1] := Event;
  Event := Default(TAssistantEvent);
  Event.Kind := aekTurnEnded;
  Events[2] := Event;
  Trace := TAssistantTrace.Create;
  Try
    Check('replay ok', Trace.ReplayEvents('please review', Events, 'Looking at Foo.pas', 'Looks fine.'));
    Check('replay user', (Trace.Count >= 1) And (Trace[0].Kind = tbkUser));
    Check('replay thinking filled', Pos('Foo.pas', Trace.JoinedThinking) > 0);
    Check('replay has tool', Assigned(Trace.FindTool('call_1')));
    Check('replay tool not running', Assigned(Trace.FindTool('call_1')) And (Not Trace.FindTool('call_1').Running));
    Check('replay tool body', Pos('Foo.pas', Trace.FindTool('call_1').Body) > 0);
    Check('replay answer', Pos('Looks fine', Trace.JoinedAnswers) > 0);
    CheckCardIdentity(Trace, Events);
  Finally
    Trace.Free;
  End;
End;

Procedure TestRecordedAttribution;
Var
  Trace: TAssistantTrace;
  Turn: TConversationTurn;
  Events: TAssistantEventArray;
  Event: TAssistantEvent;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Turn := Default(TConversationTurn);
    Turn.Prompt := 'Work on this plan item in **Build mode**.';
    Turn.TraceJson := '[{"kind":"user"},{"kind":"note","body":"Plan item | codex | Example | in 1 | out 2 | wall 3ms"}]';
    Trace.RestoreTurn(Turn, '');
    Check('older plan run with usage note', Trace[0].Title = 'Assistant');
    Turn.PromptOrigins := [poManual];
    Trace.RestoreTurn(Turn, '');
    Check('explicit manual origin takes precedence', Trace[0].Title = 'User');
    Trace.Clear;
    Turn.Prompt := 'same words';
    Turn.Response := 'saved reply';
    Turn.Attribution.ConnectionName := 'Before rename';
    Turn.Attribution.RequestedModel := 'requested';
    Turn.Attribution.ReportedModel := 'served';
    Turn.PromptOrigins := [poHarness, poManual];
    Trace.AddUser(Turn.Prompt).PromptOrigin := poHarness;
    Trace.AddSteer(Turn.Prompt).PromptOrigin := poManual;
    Trace.EnsureAnswer.Body := Turn.Response;
    Turn.TraceJson := Trace.SaveToJson;
    Trace.RestoreTurn(Turn, '');
    Check('saved cards keep separate origins', (Trace[0].PromptOrigin = poHarness) And (Trace[1].PromptOrigin = poManual));
    Check('saved reply keeps original name', Trace[2].Title = 'Before rename');
    Turn.TraceJson := '';
    Turn.Attribution.ConnectionName := '';
    Trace.RestoreTurn(Turn, '');
    Check('text fallback uses reported model', (Trace[0].Title = 'Assistant') And (Trace[1].Title = 'served'));
    Turn.Attribution := Default(TAssistantAttribution);
    Turn.Model := 'legacy-model';
    Turn.PromptOrigins := Nil;
    Trace.RestoreTurn(Turn, '');
    Check('legacy user and recorded model', (Trace[0].Title = 'User') And (Trace[1].Title = 'legacy-model'));
    Turn.Model := '';
    Trace.RestoreTurn(Turn, '');
    Check('unattributed legacy reply', Trace[1].Title = 'Unknown model');
    Turn.Model := 'ChatGPT / gpt-6.3-astra';
    Turn.PromptOrigins := [poHarness];
    Trace.RestoreTurn(Turn, '');
    Check('plan prompt and legacy provider', (Trace[0].Title = 'Assistant') And (Trace[1].Title = 'ChatGPT'));
    Turn.Attribution.ConnectionName := 'ChatGPT / Team';
    Turn.PromptOrigins := [poManual];
    Trace.RestoreTurn(Turn, '');
    Check('manual prompt and explicit name', (Trace[0].Title = 'User') And (Trace[1].Title = 'ChatGPT / Team'));
    SetLength(Events, 2);
    Event := Default(TAssistantEvent);
    Event.Kind := aekAttribution;
    Event.Attribution.ConnectionName := 'Recorded';
    Event.PromptOrigins := [poHarness, poManual];
    Check('read attribution event', ParseAssistantEventJson(AssistantEventToJson(Event), Events[0]));
    Event := Default(TAssistantEvent);
    Event.Kind := aekSteerQueued;
    Event.PromptOrigin := poManual;
    Event.Text := Turn.Prompt;
    Check('read steer event', ParseAssistantEventJson(AssistantEventToJson(Event), Events[1]));
    Check('attributed event replay', Trace.ReplayEvents(Turn.Prompt, Events, '', Turn.Response) And
      (Trace[0].PromptOrigin = poHarness) And (Trace[Trace.Count - 1].Title = 'Recorded'));
  Finally
    Trace.Free;
  End;
End;

Procedure TestLiveTitles;
Var
  Trace: TAssistantTrace;
  Identity: TAssistantAttribution;
  Answer: TTraceBlock;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Identity := Default(TAssistantAttribution);
    Trace.SetTurnIdentity(Identity, [poHarness]);
    Trace.SetUserImages(['image'], ['sample.png']);
    Check('image-only harness prompt', (Trace[0].Kind = tbkUser) And (Trace[0].Title = 'Assistant'));
    Trace.EnsureUser('instructions');
    Trace.SetUserImageRefs(Trace[0].ImageRefs);
    Check('attachment update preserves harness title', (Trace.Count = 1) And (Trace[0].Title = 'Assistant'));
    Trace.AddUser('manual', poManual);
    Answer := Trace.EnsureAnswer;
    Answer.Body := 'partial';
    Check('unattributed partial answer', Answer.Title = 'Unknown model');
    Identity.ConnectionName := 'Review';
    Trace.SetTurnIdentity(Identity, [poHarness, poManual]);
    Check('partial answer updated in place', (Trace.EnsureAnswer = Answer) And (Answer.Title = 'Review') And (Answer.Body = 'partial'));
    Check('independent prompt titles', (Trace[0].Title = 'Assistant') And (Trace[1].Title = 'User'));
    Trace.FinishCurrentAnswer;
    Check('completed title retained', Answer.Title = 'Review');
  Finally
    Trace.Free;
  End;
End;

Procedure TestIdentitySurvivesBlank;
Var
  Trace: TAssistantTrace;
  Identity: TAssistantAttribution;
  Answer: TTraceBlock;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Identity := Default(TAssistantAttribution);
    Identity.ConnectionId := 'grok';
    Identity.ConnectionName := 'Grok';
    Identity.RequestedModel := 'grok-4.7';
    Trace.SetTurnIdentity(Identity, [poHarness]);
    Trace.EnsureUser('work');
    Answer := Trace.EnsureAnswer;
    Answer.Body := 'partial';
    Check('named answer', Answer.Title = 'Grok');
    Trace.SetTurnIdentity(Default(TAssistantAttribution), Nil);
    Check('blank update keeps the name', (Trace.Attribution.ConnectionName = 'Grok') And
      (Trace.Attribution.RequestedModel = 'grok-4.7') And (Answer.Title = 'Grok'));
    Trace.FinishCurrentAnswer;
    Trace.AddTool('call', 'read_file', '{}');
    Answer := Trace.EnsureAnswer;
    Check('card after suspension keeps the name', Answer.Title = 'Grok');
    Identity.ReportedModel := 'grok-4.7';
    Trace.SetTurnIdentity(Identity, [poHarness]);
    Check('reported model fills in', (Trace.Attribution.ReportedModel = 'grok-4.7') And (Answer.Title = 'Grok'));
  Finally
    Trace.Free;
  End;
End;

Procedure TestTraceMarkdownExport;
Var
  Trace: TAssistantTrace;
  Md: String;
  Block: TTraceBlock;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Trace.Attribution.ConnectionName := 'Review';
    Trace.AddUser('please review');
    Block := Trace.AddSubagent('sub_1', 'pascal-review', 'Subagent · Review');
    Block.Running := False;
    Block.Body := 'No F-prefix issues.';
    Block.Footer := '24.9s';
    Trace.EnsureAnswer.Body := 'Merged findings.';
    Trace.FinishCurrentAnswer;
    Md := Trace.FormatMarkdown(False);
    Check('export skips user', Pos('### User', Md) < 1);
    Check('export has subagent heading', Pos('### Subagent · Review', Md) > 0);
    Check('export has subagent body', Pos('No F-prefix issues', Md) > 0);
    Check('export has recorded assistant name', Pos('### Review', Md) > 0);
    Check('export has answer', Pos('Merged findings', Md) > 0);
    Trace.ApplyWorkedFooter(125000);
    Md := Trace.FormatMarkdown(False);
    Check('export has worked footer', Pos('*Worked for 2:05*', Md) > 0);
    Md := Trace.FormatMarkdown(True);
    Check('export can include user', Pos('### User', Md) > 0);
  Finally
    Trace.Free;
  End;
End;

Procedure TestSteerImages;
Var
  Trace: TAssistantTrace;
  Event: TAssistantEvent;
  I, UserImages: Integer;
  Steer: TTraceBlock;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Event := Default(TAssistantEvent);
    Event.Kind := aekSteerQueued;
    Event.Text := 'use this instead';
    Event.AttachmentsJson := '[{"id":"img1","name":"shot.png","display":".assistant/images/img1.png","width":100,"height":50}]';
    Trace.ApplyEvent(Event);
    Steer := Trace.FindLatestSteer;
    Check('steer block queued', Assigned(Steer) And (Steer.Body = 'use this instead'));
    Check('steer text is not a file note', Pos('shot.png', Steer.Body) = 0);
    UserImages := 0;
    For I := 0 To Trace.Count - 1 Do
      If (Trace[I].Kind = tbkUser) And (Length(Trace[I].ImageRefs) = 1) And (Trace[I].ImageRefs[0].Id = 'img1') Then
        Inc(UserImages);
    Check('steer image is a user block', UserImages = 1);
    Event := Default(TAssistantEvent);
    Event.Kind := aekInterjected;
    Event.Text := 'use this instead';
    Trace.ApplyEvent(Event);
    Check('steer applied after image block', Assigned(Steer) And (Steer.Title = 'Steer · applied') And (Not Steer.Running));
    UserImages := 0;
    For I := 0 To Trace.Count - 1 Do
      If (Trace[I].Kind = tbkUser) And (Length(Trace[I].ImageRefs) > 0) Then
        Inc(UserImages);
    Check('applied steer did not duplicate the image', UserImages = 1);
  Finally
    Trace.Free;
  End;
End;

Procedure TestToolImagesAreNotUserCards;
Var
  Trace: TAssistantTrace;
  Event: TAssistantEvent;
  Tool: TTraceBlock;
  I, UserImages: Integer;
Begin
  Trace := TAssistantTrace.Create;
  Try
    Event := Default(TAssistantEvent);
    Event.Kind := aekToolStarted;
    Event.ToolId := 'call_img';
    Event.ToolName := 'read_image';
    Event.Text := '{"path":"layout.jpg"}';
    Trace.ApplyEvent(Event);
    Event := Default(TAssistantEvent);
    Event.Kind := aekToolCompleted;
    Event.ToolId := 'call_img';
    Event.ToolName := 'read_image';
    Event.Ok := True;
    Event.Text := 'Read.';
    Event.AttachmentsJson := '[{"id":"img9","name":"layout.jpg","display":"Documents/layout.jpg","width":80,"height":40}]';
    Trace.ApplyEvent(Event);
    Tool := Trace.FindTool('call_img');
    Check('tool keeps the picture', Assigned(Tool) And (Length(Tool.ImageRefs) = 1) And (Tool.ImageRefs[0].Id = 'img9'));
    UserImages := 0;
    For I := 0 To Trace.Count - 1 Do
      If (Trace[I].Kind = tbkUser) And (Length(Trace[I].ImageRefs) > 0) Then
        Inc(UserImages);
    Check('tool picture is not a user card', UserImages = 0);
    Trace.AddUser('');
    SetLength(Trace[Trace.Count - 1].ImageRefs, 1);
    Trace[Trace.Count - 1].ImageRefs[0] := Tool.ImageRefs[0];
    Trace[Trace.Count - 1].ImageRefs[0].Id := 'img9b';
    Trace.FoldModelImageCards;
    Check('saved user picture folds onto the tool', (Length(Tool.ImageRefs) = 2) And
      (Tool.ImageRefs[1].Id = 'img9b') And (Trace.Count = 1));
  Finally
    Trace.Free;
  End;
End;

Procedure TestPlanItemUsage;
Const
  Fixture = '{"type":"result","subtype":"success","result":"done","usage":{"input_tokens":120,"output_tokens":30,' +
    '"cache_read_input_tokens":800,"cache_creation_input_tokens":20}}';
  NativeFixture = '{"response":{"usage":{"prompt_tokens":80,"completion_tokens":10}}}';
Var
  InputTokens, OutputTokens, Cached: Int64;
  HasCached: Boolean;
  First, Second, Summary, Notes: String;
  Trace: TAssistantTrace;
Begin
  Check('fixture result event reports usage', PlanItemUsageFromResultEvent(Fixture, InputTokens, OutputTokens, Cached,
    HasCached) And (InputTokens = 120) And (OutputTokens = 30) And HasCached And (Cached = 820));
  First := PlanItemUsageLine('claude', '5.1 Name tools', InputTokens, OutputTokens, Cached, HasCached, 4500);
  Check('trace line names the item and tokens', (Pos('claude', First) > 0) And (Pos('5.1 Name tools', First) > 0) And
    (Pos('in 120', First) > 0) And (Pos('out 30', First) > 0) And (Pos('cached 820', First) > 0) And
    (Pos('wall 4500ms', First) > 0));
  Second := PlanItemUsageLine('grok', '5.2 Fresh session', 80, 10, 0, False, 1500);
  Summary := PlanRunUsageSummary(First + LineEnding + Second);
  Check('summary adds two items', (Pos('2 items', Summary) > 0) And (Pos('in 200', Summary) > 0) And
    (Pos('out 40', Summary) > 0) And (Pos('cached 820', Summary) > 0) And (Pos('wall 6000ms', Summary) > 0));
  Check('native response usage', PlanItemUsageFromResultEvent(NativeFixture, InputTokens, OutputTokens, Cached,
    HasCached) And (InputTokens = 80) And (OutputTokens = 10) And (Not HasCached));
  Trace := TAssistantTrace.Create;
  Try
    Notes := '';
    RememberPlanItemUsage(Notes, Trace, '5.1 Name tools', True, False, True, True, False, 940, 30, 820, 0, 0, 4500);
    Check('inclusive Claude input stores exclusive in', (Pos('in 120', Notes) > 0) And (Pos('cached 820', Notes) > 0));
    Check('usage line is a trace note', (Trace.Count > 0) And (Trace[Trace.Count - 1].Kind = tbkNote) And
      (Pos('in 120', Trace[Trace.Count - 1].Body) > 0));
  Finally
    Trace.Free;
  End;
End;

Begin
  FailCount := 0;
  TestPlanItemUsage;
  TestBlocks;
  TestImageRowTallerThanText;
  TestSteerImages;
  TestToolImagesAreNotUserCards;
  TestEnsureUser;
  TestEventOrder;
  TestToolCaptionsAndResults;
  TestElapsed;
  TestFooters;
  TestGrowingSnapshotReusesCards;
  TestLiveChannelSlice;
  TestTraceJsonRoundTrip;
  TestReplayEvents;
  TestRecordedAttribution;
  TestLiveTitles;
  TestIdentitySurvivesBlank;
  TestTraceMarkdownExport;
  If FailCount = 0 Then
    Begin
      WriteLn('All AssistantTrace tests passed.');
      Halt(0);
    End
  Else
    Begin
      WriteLn(FailCount, ' AssistantTrace test(s) failed.');
      Halt(1);
    End;
End.
