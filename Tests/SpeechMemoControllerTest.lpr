Program SpeechMemoControllerTest;

{ Dictation into real memos with a fake engine and no microphone (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces, Forms, Classes, SysUtils, ActnList, StdCtrls, MemoDictation, WorkflowSettings, SpellMemo, SpeechEngine, SpeechDictation, SpeechConfig,
  SpeechMemoController;

Type
  TSpokenKind = (skPartial, skFinal, skFailure);
  TSpoken = Record
    Kind: TSpokenKind;
    SpokenText: String;
  End;

  { Says what the test queued, on the worker, as a real engine would. }
  TFakeEngine = Class(TSpeechEngine)
  Protected
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    Class Function Kind: TSpeechEngineKind; Override;
    Class Function CapturesOwnAudio: Boolean; Override;
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Procedure Poll; Override;
  End;

Const
  MissingReason = 'The fake library is missing.';

Type
  TWatcher = Class
    Changes: Integer;
    Procedure StateChanged(Sender: TObject);
  End;

Var
  FailureCount: Integer;
  SpokenLock: TRTLCriticalSection;
  Spoken: Array Of TSpoken; { guarded by SpokenLock }
  LastWords: String; { said when the session is asked to finish }
  Loads: Integer;
  FailLoad, HoldLoad, HoldFinish: Boolean;
  EngineIsMissing: Boolean; { read on a worker, so set only while no check runs }
  LoadStarted, ReleaseLoad: PRTLEvent;
  Host: TForm;

Procedure Check(Const Note: String; Passed: Boolean);
Begin
  If Passed Then
    WriteLn('ok   ', Note)
  Else
    Begin
      WriteLn('FAIL ', Note);
      Inc(FailureCount);
    End;
End;

Procedure CheckText(Const Note, Found, Expected: String);
Begin
  Check(Note, Found = Expected);
  If Found <> Expected Then
    WriteLn('     got "', Found, '" not "', Expected, '"');
End;

Procedure Say(Kind: TSpokenKind; Const SpokenText: String);
Begin
  EnterCriticalSection(SpokenLock);
  Try
    SetLength(Spoken, Length(Spoken) + 1);
    Spoken[High(Spoken)].Kind := Kind;
    Spoken[High(Spoken)].SpokenText := SpokenText;
  Finally
    LeaveCriticalSection(SpokenLock);
  End;
End;

{ The worker takes and posts it, but this thread has not received it when the next statement runs. }
Procedure SayUndelivered(Const SpokenText: String);
Var
  Waiting: Integer;
Begin
  Say(skFinal, SpokenText);
  Repeat
    Sleep(20);
    EnterCriticalSection(SpokenLock);
    Waiting := Length(Spoken);
    LeaveCriticalSection(SpokenLock);
  Until Waiting = 0;
  Sleep(20);
End;

Function TakeSpoken(Out Next: TSpoken): Boolean;
Begin
  Next := Default(TSpoken);
  EnterCriticalSection(SpokenLock);
  Try
    Result := Length(Spoken) > 0;
    If Result Then
      Begin
        Next := Spoken[0];
        Delete(Spoken, 0, 1);
      End;
  Finally
    LeaveCriticalSection(SpokenLock);
  End;
End;

{$PUSH}{$HINTS OFF}
Procedure TFakeEngine.StartSession(SampleRate: Integer);
Begin
End;

Procedure TFakeEngine.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
End;

Class Function TFakeEngine.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  Reason := '';
  If EngineIsMissing Then
    Begin
      Reason := MissingReason;
      Exit(False);
    End;
  Result := True;
End;
{$POP}

Procedure TFakeEngine.CancelSession;
Var
  Ignored: TSpoken;
Begin
  While TakeSpoken(Ignored) Do;
End;

Procedure TFakeEngine.FinishSession;
Begin
  If HoldFinish Then
    Exit;
  DoSegmentFinal(LastWords);
  DoSessionEnded;
End;

Class Function TFakeEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkVosk;
End;

Class Function TFakeEngine.CapturesOwnAudio: Boolean;
Begin
  Result := True;
End;

Function TFakeEngine.Load: Boolean;
Begin
  InterlockedIncrement(Loads);
  If HoldLoad Then
    Begin
      RTLEventSetEvent(LoadStarted);
      RTLEventWaitFor(ReleaseLoad);
    End;
  Result := Not FailLoad;
  If FailLoad Then
    SetLastError('The fake model is missing.');
End;

Procedure TFakeEngine.Poll;
Var
  Next: TSpoken;
Begin
  While SessionActive And TakeSpoken(Next) Do
    Case Next.Kind Of
      skPartial: DoPartial(Next.SpokenText);
      skFinal: DoSegmentFinal(Next.SpokenText);
    Else
      DoFailure(Next.SpokenText);
    End;
End;

Procedure TWatcher.StateChanged(Sender: TObject);
Begin
  Inc(Changes);
End;

Procedure Pump;
Begin
  Application.ProcessMessages;
  CheckSynchronize(5);
End;

Procedure PumpFor(Milliseconds: Integer);
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + Milliseconds;
  Repeat
    Pump;
  Until GetTickCount64 >= Deadline;
End;

Procedure WaitText(Const Note: String; Memo: TSpellMemo; Const Expected: String);
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + 3000;
  While (Memo.Text <> Expected) And (GetTickCount64 < Deadline) Do
    Pump;
  CheckText(Note, Memo.Text, Expected);
End;

Procedure WaitStatus(Const Note: String; Controller: TSpeechMemoController; Const Expected: String; TimeoutMs: Integer = 3000);
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + TimeoutMs;
  While (Controller.StatusText <> Expected) And (GetTickCount64 < Deadline) Do
    Pump;
  CheckText(Note, Controller.StatusText, Expected);
End;

Procedure SaveSettings(Const EngineText, ModelFolder: String);
Var
  Settings: TSpeechSettings;
  ErrorText: String;
Begin
  Settings := DefaultSpeechSettings;
  Settings.EngineText := EngineText;
  Settings.ModelFolder := ModelFolder;
  If Not WriteSpeechSettings(Settings, ErrorText) Then
    Check('save settings: ' + ErrorText, False);
End;

Procedure Listen(Controller: TSpeechMemoController);
Begin
  Controller.Toggle;
  WaitStatus('  listening', Controller, DictationListeningMessage);
End;

Function NewMemo(Const StartText: String): TSpellMemo;
Begin
  Result := TSpellMemo.Create(Nil);
  Result.Parent := Host;
  Result.SetBounds(0, 0, 400, 150);
  Result.Text := StartText;
  Result.SelStart := Length(StartText);
End;

Function NewController(Memo: TSpellMemo): TSpeechMemoController;
Begin
  Result := TSpeechMemoController.Create(Nil);
  Result.Memo := Memo;
End;

Procedure TestSegments;
Var
  Memo: TSpellMemo;
  Controller: TSpeechMemoController;
  Watcher: TWatcher;
Begin
  Memo := NewMemo('Note:');
  Controller := NewController(Memo);
  Watcher := TWatcher.Create;
  Try
    Controller.OnStateChanged := @Watcher.StateChanged;
    Controller.Toggle;
    Check('the start command listens at once', Controller.Listening And (Controller.StatusText = DictationLoadingMessage));
    WaitStatus('then the engine is ready', Controller, DictationListeningMessage);
    Check('each state is reported once', Watcher.Changes = 2);
    Say(skPartial, 'open');
    WaitText('partial text is shown', Memo, 'Note: open');
    Say(skPartial, 'open the window');
    WaitText('a longer partial replaces it', Memo, 'Note: open the window');
    Check('partial text is not a state change', Watcher.Changes = 2);
    Say(skFinal, 'open the window');
    Say(skPartial, 'close');
    WaitText('the next segment follows', Memo, 'Note: open the window close');
    { The caret goes back into the words, and the final has the same words as the partial. }
    Memo.SelStart := Length('Note: open the window cl');
    Check('a caret within the words does not stop dictation', Controller.Listening);
    Say(skFinal, 'close');
    Say(skPartial, 'the door');
    WaitText('the third segment goes after the second', Memo, 'Note: open the window close the door');
    Memo.SelStart := Length('Note: open the window close the ');
    Memo.SelLength := 4;
    Say(skFinal, 'the door');
    LastWords := 'now';
    PumpFor(60);
    Controller.Toggle;
    CheckText('stop waits for the last words', Controller.StatusText, DictationFinishingMessage);
    WaitText('which arrive without replacing a selection in the words', Memo, 'Note: open the window close the door now');
    WaitStatus('and dictation ends with nothing to report', Controller, '');
    Check('it is no longer listening', Not Controller.Listening);
    Check('the memo event is given back', Not Assigned(Memo.OnProvisionalClosed));
    Memo.Undo;
    CheckText('undo removes the last segment', Memo.Text, 'Note: open the window close the door');
    Memo.Undo;
    CheckText('undo removes one segment at a time', Memo.Text, 'Note: open the window close');
  Finally
    LastWords := '';
    Controller.Free;
    Memo.Free;
    Watcher.Free;
  End;
End;

Procedure TestEdits;
Var
  Memo: TSpellMemo;
  Controller: TSpeechMemoController;
Begin
  Memo := NewMemo('');
  Controller := NewController(Memo);
  Try
    Listen(Controller);
    Say(skPartial, 'hello');
    WaitText('partial text before typing', Memo, 'hello');
    SayUndelivered('hello there');
    Memo.SelText := '!';
    Check('typing ends dictation', Not Controller.Listening);
    CheckText('and keeps the words and the typing', Memo.Text, 'hello!');
    PumpFor(100);
    CheckText('a late final is ignored', Memo.Text, 'hello!');

    Memo.Clear;
    Listen(Controller);
    Say(skPartial, 'something');
    WaitText('partial text before a host change', Memo, 'something');
    SayUndelivered('something else');
    Memo.Text := 'Restored message';
    Check('host text ends dictation', Not Controller.Listening);
    PumpFor(100);
    CheckText('and is not changed by a late final', Memo.Text, 'Restored message');

    Memo.Clear;
    Listen(Controller);
    Say(skPartial, 'send this');
    WaitText('partial text before a send', Memo, 'send this');
    Controller.StopAndKeep;
    Check('StopAndKeep ends at once', (Not Controller.Listening) And (Controller.StatusText = ''));
    CheckText('and keeps the words', Memo.Text, 'send this');

    Memo.SelectAll;
    Listen(Controller);
    LastWords := '';
    Controller.Toggle;
    WaitStatus('silence is reported', Controller, DictationNoSpeechMessage);
    CheckText('and does not delete the selected text', Memo.Text, 'send this');
  Finally
    Controller.Free;
    Memo.Free;
  End;
End;

Procedure TestFailures;
Var
  Memo: TSpellMemo;
  Controller: TSpeechMemoController;
Begin
  Memo := NewMemo('');
  Controller := NewController(Memo);
  Try
    Listen(Controller);
    Say(skPartial, 'half a');
    WaitText('partial text before a failure', Memo, 'half a');
    Say(skFailure, 'The microphone was unplugged.');
    WaitStatus('a failure gives its reason', Controller, 'The microphone was unplugged.');
    Check('it ends dictation and keeps the words', (Not Controller.Listening) And (Memo.Text = 'half a'));

    HoldFinish := True;
    Memo.Clear;
    Listen(Controller);
    Controller.Toggle;
    WaitStatus('a last result that never comes is given up', Controller, DictationExpiredMessage, 6000);
    Check('and dictation has ended', Not Controller.Listening);
    HoldFinish := False;

    Memo.ReadOnly := True;
    Controller.Toggle;
    Check('a read-only memo is refused with a reason', (Not Controller.Listening) And (Controller.StatusText <> ''));
    Memo.ReadOnly := False;

    SaveSettings('future', '');
    Controller.Toggle;
    Check('an unknown engine is refused with a reason', (Not Controller.Listening) And (Pos('"future"', Controller.StatusText) > 0));
    SaveSettings('vosk', '');
    Listen(Controller);
    Check('a corrected setting works at the next try', Controller.Listening);
    Controller.StopAndKeep;
  Finally
    HoldFinish := False;
    Controller.Free;
    Memo.Free;
  End;
End;

Procedure TestTwoMemos;
Var
  First, Second: TSpellMemo;
  FirstController, SecondController: TSpeechMemoController;
  FirstLoads: Integer;
Begin
  First := NewMemo('');
  Second := NewMemo('');
  FirstController := NewController(First);
  SecondController := NewController(Second);
  Try
    Listen(FirstController);
    FirstLoads := Loads;
    Say(skPartial, 'one');
    WaitText('the first memo listens', First, 'one');
    Listen(SecondController);
    Check('starting the second stops the first', SecondController.Listening And Not FirstController.Listening);
    Check('the model is not loaded again', Loads = FirstLoads);
    Say(skPartial, 'two');
    WaitText('speech goes to the second memo', Second, 'two');
    CheckText('and not to the first', First.Text, 'one');
    FirstController.StopAndKeep;
    Check('stopping the first does not stop the second', SecondController.Listening);
    SayUndelivered('two three');
    FreeAndNil(Second);
    Check('destroying the memo ends dictation', (Not SecondController.Listening) And Not Assigned(SecondController.Memo));
    PumpFor(100);
    SecondController.Toggle;
    Check('without a memo the command does nothing', Not SecondController.Listening);
    Listen(FirstController);
    SayUndelivered('late');
  Finally
    { Freed while listening, with a result on its way. }
    FirstController.Free;
    SecondController.Free;
    PumpFor(100);
    CheckText('nothing is written after the controller is freed', First.Text, 'one');
    First.Free;
    Second.Free;
  End;
End;

Procedure WaitUnavailable(Const Note: String; Controller: TSpeechMemoController; Const Expected: String);
Var
  Deadline: QWord;
Begin
  Deadline := GetTickCount64 + 3000;
  While (Controller.UnavailableReason <> Expected) And (GetTickCount64 < Deadline) Do
    Pump;
  CheckText(Note, Controller.UnavailableReason, Expected);
End;

Procedure TestAvailability;
Var
  Memo: TSpellMemo;
  Controller, Second: TSpeechMemoController;
  Watcher: TWatcher;
  Action: TAction;
  StatusLabel: TLabel;
Begin
  PumpFor(100);
  Memo := NewMemo('');
  Controller := NewController(Memo);
  Second := Nil;
  Watcher := TWatcher.Create;
  Action := TAction.Create(Nil);
  StatusLabel := TLabel.Create(Nil);
  Try
    PumpFor(100);
    ShowDictationState(Controller, Action, StatusLabel);
    Check('a working engine enables the command', Action.Enabled And Action.Visible And Not StatusLabel.Visible);
    Controller.OnStateChanged := @Watcher.StateChanged;
    EngineIsMissing := True;
    RefreshDictationAvailability;
    RefreshDictationAvailability;
    WaitUnavailable('a missing engine is noticed', Controller, MissingReason);
    PumpFor(100);
    Check('and reported once', Watcher.Changes = 1);
    ShowDictationState(Controller, Action, StatusLabel);
    Check('it disables the command, which stays visible', Action.Visible And Not Action.Enabled);
    Check('the label gives the reason', StatusLabel.Visible And (StatusLabel.Caption <> '') And (StatusLabel.Hint = MissingReason));
    Second := NewController(Memo);
    CheckText('a new controller knows it at once', Second.UnavailableReason, MissingReason);
    PumpFor(100);
    EngineIsMissing := False;
    RefreshDictationAvailability;
    WaitUnavailable('an installed engine is noticed', Controller, '');
    ShowDictationState(Controller, Action, StatusLabel);
    Check('it enables the command again', Action.Enabled And Not StatusLabel.Visible);

    { The engine disappears while it is in use. }
    Listen(Controller);
    EngineIsMissing := True;
    RefreshDictationAvailability;
    WaitUnavailable('a loss during dictation is noticed', Controller, MissingReason);
    ShowDictationState(Controller, Action, StatusLabel);
    Check('but dictation can still be stopped', Controller.Listening And Action.Enabled And (Action.Caption = 'Stop Dictation'));
    Controller.StopAndKeep;
    ShowDictationState(Controller, Action, StatusLabel);
    Check('and then not started', Not Action.Enabled);
    EngineIsMissing := False;
    RefreshDictationAvailability;
    WaitUnavailable('it is available again', Controller, '');

    SaveSettings('future', '');
    RefreshDictationAvailability;
    Check('an unknown engine is not available', Pos('"future"', Controller.UnavailableReason) > 0);
    SaveSettings('vosk', '');
    RefreshDictationAvailability;
    WaitUnavailable('and the default engine is', Controller, '');

    Listen(Controller);
    PumpFor(100);
    EngineIsMissing := True;
    Say(skFailure, 'The engine stopped.');
    WaitUnavailable('a failure repeats the check', Controller, MissingReason);
  Finally
    EngineIsMissing := False;
    Controller.OnStateChanged := Nil;
    { Freed while a check runs. }
    RefreshDictationAvailability;
    Second.Free;
    Controller.Free;
    PumpFor(100);
    StatusLabel.Free;
    Action.Free;
    Watcher.Free;
    Memo.Free;
  End;
End;

Procedure TestLoading;
Var
  Memo: TSpellMemo;
  Controller: TSpeechMemoController;
  Started: QWord;
Begin
  Memo := NewMemo('');
  Controller := NewController(Memo);
  Try
    { A changed option releases the loaded engine. }
    FailLoad := True;
    SaveSettings('vosk', '/fake/other');
    Controller.Toggle;
    WaitStatus('a failed load gives its reason', Controller, 'The fake model is missing.');
    FailLoad := False;
    Listen(Controller);
    Check('the next try can succeed', Controller.Listening);
    Controller.StopAndKeep;
    HoldLoad := True;
    SaveSettings('vosk', '/fake/slow');
    Controller.Toggle;
    RTLEventWaitFor(LoadStarted);
  Finally
    Started := GetTickCount64;
    Controller.Free;
    Memo.Free;
  End;
  Check('closing does not wait for a load', GetTickCount64 - Started < 1000);
  HoldLoad := False;
  RTLEventSetEvent(ReleaseLoad);
  PumpFor(100);
End;

Var
  Root: String;
  Guid: TGuid;
Begin
  Application.Initialize;
  CreateGUID(Guid);
  Root := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-speech-memo-' + GUIDToString(Guid);
  ForceDirectories(Root);
  SetWorkflowSettingsDirectory(Root);
  InitCriticalSection(SpokenLock);
  LoadStarted := RTLEventCreate;
  ReleaseLoad := RTLEventCreate;
  RegisterSpeechEngine(TFakeEngine);
  Host := TForm.CreateNew(Nil);
  Try
    Host.SetBounds(0, 0, 420, 200);
    Host.Show;
    TestSegments;
    TestEdits;
    TestFailures;
    TestTwoMemos;
    TestAvailability;
    TestLoading;
  Finally
    Host.Free;
    DeleteFile(WorkflowSettingsPath);
    DeleteFile(WorkflowSettingsPath + '.lock');
    SetWorkflowSettingsDirectory('');
    RemoveDir(Root);
  End;
  { The lock and events are left to the process: the shared session ends its worker in a unit finalization. }
  If FailureCount > 0 Then
    Begin
      WriteLn(FailureCount, ' failures');
      Halt(1);
    End;
  WriteLn('ok   speech memo controller');
End.
