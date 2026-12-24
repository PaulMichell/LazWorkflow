Program SpeechSessionTest;

{ Speech worker lifetime and main-thread delivery checks with a fake engine. Needs no microphone or speech library.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Classes, SysUtils, SpeechEngine, SpeechSession;

Type
  { Options.ModelFolder chooses what goes wrong. It runs on the worker, so it only counts; the main thread checks. }
  TFakeEngine = Class(TSpeechEngine)
  Private
    Finishing: Boolean;
    Procedure CheckThread;
  Protected
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    Constructor Create(Const NewOptions: TSpeechEngineOptions); Override;
    Destructor Destroy; Override;
    Class Function Kind: TSpeechEngineKind; Override;
    { So that no microphone is opened. SpeechCaptureTest covers an engine that is sent audio. }
    Class Function CapturesOwnAudio: Boolean; Override;
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Procedure Poll; Override;
  End;

  THandlerAction = (haNone, haRaise, haFree, haRestart);

  TRecorder = Class
    Speech: TSpeechSession;
    Events: String;
    EventCount, WrongThread: Integer;
    ActOn: String; { the event, as it is written to Events, that triggers Action }
    Action: THandlerAction;
    Constructor Create;
    Destructor Destroy; Override;
    Procedure Note(Const EventText: String);
    Procedure Ready(Sender: TObject; ResultSession: Integer);
    Procedure Partial(Sender: TObject; ResultSession: Integer; Const ResultText: String);
    Procedure SegmentFinal(Sender: TObject; ResultSession: Integer; Const ResultText: String);
    Procedure SessionEnded(Sender: TObject; ResultSession: Integer);
    Procedure Failure(Sender: TObject; ResultSession: Integer; Const Reason: String);
  End;

Const
  WaitLimitMs = 10000;
  FloodSize = 20000;

Var
  Failures: Integer;
  EnginesCreated, EnginesFreed, LoadsStarted, LoadsFinished, SessionsStarted, EngineOnMainThread, EngineThreadChanged: LongInt;
  LoadGate: PRTLEvent; { a 'gated' load waits for this }

Procedure Check(Const Name: String; Condition: Boolean);
Begin
  If Condition Then
    WriteLn('ok   ', Name)
  Else
    Begin
      Inc(Failures);
      WriteLn('FAIL ', Name);
    End;
End;

Procedure CheckEvents(Const Name: String; Recorder: TRecorder; Const Expected: String);
Begin
  Check(Name, Recorder.Events = Expected);
  If Recorder.Events <> Expected Then
    WriteLn('     got ', Copy(Recorder.Events, 1, 400));
End;

Function CountOf(Var Counter: LongInt): LongInt;
Begin
  Result := InterlockedExchangeAdd(Counter, 0);
End;

{ Waits without running queued calls, so results stay undelivered. }
Function WaitForCount(Var Counter: LongInt; Wanted: LongInt): Boolean;
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + WaitLimitMs;
  While (CountOf(Counter) < Wanted) And (GetTickCount64 < GiveUp) Do
    Sleep(1);
  Result := CountOf(Counter) >= Wanted;
End;

{ Delivers queued calls until the recorder has had this event. }
Function PumpUntil(Recorder: TRecorder; Const EventText: String): Boolean;
Var
  GiveUp: QWord;
Begin
  GiveUp := GetTickCount64 + WaitLimitMs;
  While (Pos(EventText + ';', Recorder.Events) = 0) And (GetTickCount64 < GiveUp) Do
    CheckSynchronize(5);
  Result := Pos(EventText + ';', Recorder.Events) > 0;
End;

Procedure PumpFor(Milliseconds: Integer);
Var
  Finish: QWord;
Begin
  Finish := GetTickCount64 + QWord(Milliseconds);
  Repeat
    CheckSynchronize(5);
  Until GetTickCount64 >= Finish;
End;

Function FakeOptions(Const Behaviour: String): TSpeechEngineOptions;
Begin
  Result := EmptySpeechEngineOptions;
  Result.ModelFolder := Behaviour;
End;

Threadvar
  EngineThreadMark: TObject;

Constructor TFakeEngine.Create(Const NewOptions: TSpeechEngineOptions);
Begin
  Inherited Create(NewOptions);
  EngineThreadMark := Self;
  InterlockedIncrement(EnginesCreated);
End;

Destructor TFakeEngine.Destroy;
Begin
  CheckThread;
  InterlockedIncrement(EnginesFreed);
  Inherited Destroy;
  If Options.ModelFolder = 'free raises' Then
    Begin
      { Free Pascal does not release an instance whose destructor raises. Without this, --heaptrc reports the fake. }
      FreeInstance;
      Raise Exception.Create('free broke');
    End;
End;

Procedure TFakeEngine.CheckThread;
Begin
  If GetCurrentThreadId = MainThreadID Then
    InterlockedIncrement(EngineOnMainThread);
  If EngineThreadMark <> Self Then
    InterlockedIncrement(EngineThreadChanged);
End;

Class Function TFakeEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkVosk;
End;

Class Function TFakeEngine.CapturesOwnAudio: Boolean;
Begin
  Result := True;
End;

Class Function TFakeEngine.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  Reason := '';
  Result := EngineOptions.ModelFolder <> '';
End;

Function TFakeEngine.Load: Boolean;
Begin
  CheckThread;
  InterlockedIncrement(LoadsStarted);
  If Options.ModelFolder = 'gated' Then
    RTLEventWaitFor(LoadGate)
  Else If Options.ModelFolder = 'slow' Then
    Sleep(150)
  Else If Options.ModelFolder = 'load raises' Then
    Raise Exception.Create('load broke');
  Result := Options.ModelFolder <> 'load fails';
  If Not Result Then
    SetLastError('no model');
  InterlockedIncrement(LoadsFinished);
End;

Procedure TFakeEngine.StartSession(SampleRate: Integer);
Var
  Index: Integer;
Begin
  CheckThread;
  Finishing := False;
  If Options.ModelFolder = 'start raises' Then
    Raise Exception.Create('start broke');
  If Options.ModelFolder = 'start fails' Then
    DoFailure('device busy');
  If Options.ModelFolder = 'flood' Then
    Begin
      For Index := 1 To FloodSize Do
        DoPartial('a' + IntToStr(Index));
      DoSegmentFinal('A');
      DoSegmentFinal('B');
      For Index := 1 To FloodSize Do
        DoPartial('c' + IntToStr(Index));
      DoSegmentFinal('C');
      For Index := 1 To FloodSize Do
        DoPartial('d' + IntToStr(Index));
    End;
  If Options.ModelFolder = 'partial then failure' Then
    Begin
      DoPartial('heard');
      DoFailure('unplugged');
    End;
  InterlockedIncrement(SessionsStarted);
End;

Procedure TFakeEngine.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
  CheckThread;
End;

Procedure TFakeEngine.Poll;
Begin
  CheckThread;
  If Options.ModelFolder = 'poll raises' Then
    Raise Exception.Create('poll broke');
  If Finishing Then
    DoSessionEnded;
End;

Procedure TFakeEngine.FinishSession;
Begin
  CheckThread;
  If Options.ModelFolder = 'finish raises' Then
    Raise Exception.Create('finish broke');
  DoPartial('las');
  DoSegmentFinal('last');
  { The end arrives from a later Poll, as it does with an engine that calls back. }
  Finishing := True;
End;

Procedure TFakeEngine.CancelSession;
Begin
  CheckThread;
End;

Constructor TRecorder.Create;
Begin
  Inherited Create;
  Speech := TSpeechSession.Create;
  Speech.OnReady := @Ready;
  Speech.OnPartial := @Partial;
  Speech.OnSegmentFinal := @SegmentFinal;
  Speech.OnSessionEnded := @SessionEnded;
  Speech.OnFailure := @Failure;
End;

Destructor TRecorder.Destroy;
Begin
  FreeAndNil(Speech);
  Inherited Destroy;
End;

Procedure TRecorder.Note(Const EventText: String);
Begin
  If GetCurrentThreadId <> MainThreadID Then
    Inc(WrongThread);
  Inc(EventCount);
  Events := Events + EventText + ';';
  If EventText <> ActOn Then
    Exit;
  ActOn := '';
  Case Action Of
    haRaise: Raise Exception.Create('handler broke');
    haFree: FreeAndNil(Speech);
    haRestart: Speech.Start(99, spkVosk, FakeOptions('ok'));
  Else
    { Only record. }
  End;
End;

Procedure TRecorder.Ready(Sender: TObject; ResultSession: Integer);
Begin
  Note(IntToStr(ResultSession) + ' ready');
End;

Procedure TRecorder.Partial(Sender: TObject; ResultSession: Integer; Const ResultText: String);
Begin
  Note(IntToStr(ResultSession) + ' partial ' + ResultText);
End;

Procedure TRecorder.SegmentFinal(Sender: TObject; ResultSession: Integer; Const ResultText: String);
Begin
  Note(IntToStr(ResultSession) + ' final ' + ResultText);
End;

Procedure TRecorder.SessionEnded(Sender: TObject; ResultSession: Integer);
Begin
  Note(IntToStr(ResultSession) + ' ended');
End;

Procedure TRecorder.Failure(Sender: TObject; ResultSession: Integer; Const Reason: String);
Begin
  Note(IntToStr(ResultSession) + ' failed ' + Reason);
End;

{ Every test ends here: after the session is freed, no event arrives and no engine is left. }
Procedure CheckFinished(Const Name: String; Recorder: TRecorder);
Var
  Before: Integer;
Begin
  FreeAndNil(Recorder.Speech);
  Before := Recorder.EventCount;
  PumpFor(20);
  Check(Name + ': no event after the session is freed', Recorder.EventCount = Before);
  Check(Name + ': every event was on the main thread', Recorder.WrongThread = 0);
  Check(Name + ': every engine is freed', CountOf(EnginesCreated) = CountOf(EnginesFreed));
End;

Procedure TestStartStop;
Var
  Recorder: TRecorder;
  Index, LoadsBefore, Complete: Integer;
Begin
  Recorder := TRecorder.Create;
  Try
    LoadsBefore := CountOf(LoadsStarted);
    Complete := 0;
    For Index := 1 To 100 Do
      Begin
        Recorder.Events := '';
        Recorder.Speech.Start(Index, spkVosk, FakeOptions('ok'));
        PumpUntil(Recorder, IntToStr(Index) + ' ready');
        Recorder.Speech.Stop;
        PumpUntil(Recorder, IntToStr(Index) + ' ended');
        { The partial may be delivered or replaced by the final. }
        If StringReplace(Recorder.Events, IntToStr(Index) + ' partial las;', '', []) =
          Format('%0:d ready;%0:d final last;%0:d ended;', [Index]) Then
          Inc(Complete);
      End;
    Check('100 sessions each give ready, final and ended', Complete = 100);
    Check('100 sessions load the engine once', CountOf(LoadsStarted) = LoadsBefore + 1);
    Check('no session is active after the last', Not Recorder.Speech.Active);

    { The same with no pause, so commands meet the worker in every state, including loading. }
    Recorder.Events := '';
    For Index := 101 To 200 Do
      Begin
        Recorder.Speech.Start(Index, spkVosk, FakeOptions('ok'));
        Recorder.Speech.Stop;
      End;
    Recorder.Speech.Start(201, spkVosk, FakeOptions('ok'));
    Check('a session works after 100 hurried ones', PumpUntil(Recorder, '201 ready'));
    Recorder.Speech.Stop;
    PumpUntil(Recorder, '201 ended');
    Check('superseded sessions raise nothing', Pos('201 ready;', Recorder.Events) = 1);
    CheckFinished('start and stop', Recorder);
  Finally
    Recorder.Free;
  End;
  Recorder := TRecorder.Create;
  Try
    For Index := 1 To 100 Do
      Begin
        Recorder.Speech.Start(Index, spkVosk, FakeOptions('ok'));
        Recorder.Speech.Cancel;
      End;
    PumpFor(50);
    CheckEvents('100 cancelled sessions raise nothing', Recorder, '');
    CheckFinished('start and cancel', Recorder);
  Finally
    Recorder.Free;
  End;
End;

Procedure TestStopWhileLoading;
Var
  Recorder: TRecorder;
  LoadsBefore, FinishedBefore: Integer;
Begin
  Recorder := TRecorder.Create;
  Try
    LoadsBefore := CountOf(LoadsStarted);
    FinishedBefore := CountOf(LoadsFinished);
    Recorder.Speech.Start(1, spkVosk, FakeOptions('gated'));
    Check('the load begins', WaitForCount(LoadsStarted, LoadsBefore + 1));
    Recorder.Speech.Stop;
    Check('stop returns while the load is held', CountOf(LoadsFinished) = FinishedBefore);
    Check('stop while loading ends the session', Not Recorder.Speech.Active);
    { The first load is still held, so this needs a worker of its own. }
    Recorder.Speech.Start(2, spkVosk, FakeOptions('ok'));
    Check('another session starts beside the held load', PumpUntil(Recorder, '2 ready'));
    Check('the held load is still held', CountOf(LoadsFinished) = FinishedBefore + 1);
    RTLEventSetEvent(LoadGate);
    Check('the held load finishes', WaitForCount(LoadsFinished, FinishedBefore + 2));
    PumpFor(50);
    CheckEvents('the retired worker raises nothing', Recorder, '2 ready;');
    CheckFinished('stop while loading', Recorder);
  Finally
    Recorder.Free;
  End;
End;

Procedure TestDestroy;
Var
  Recorder: TRecorder;
  Before: Integer;
Begin
  Recorder := TRecorder.Create;
  Try
    Before := CountOf(LoadsStarted);
    Recorder.Speech.Start(1, spkVosk, FakeOptions('slow'));
    WaitForCount(LoadsStarted, Before + 1);
    CheckFinished('destroy while loading', Recorder);
    CheckEvents('destroy while loading raises nothing', Recorder, '');
  Finally
    Recorder.Free;
  End;

  Recorder := TRecorder.Create;
  Try
    Recorder.Speech.Start(1, spkVosk, FakeOptions('ok'));
    CheckFinished('destroy straight after start', Recorder);
    CheckEvents('destroy straight after start raises nothing', Recorder, '');
  Finally
    Recorder.Free;
  End;

  Recorder := TRecorder.Create;
  Try
    Before := CountOf(SessionsStarted);
    Recorder.Speech.Start(1, spkVosk, FakeOptions('flood'));
    Check('results are waiting', WaitForCount(SessionsStarted, Before + 1));
    CheckFinished('destroy with queued events', Recorder);
    CheckEvents('queued events are not delivered', Recorder, '');
  Finally
    Recorder.Free;
  End;

  Recorder := TRecorder.Create;
  Try
    Recorder.ActOn := '1 final A';
    Recorder.Action := haFree;
    Recorder.Speech.Start(1, spkVosk, FakeOptions('flood'));
    PumpUntil(Recorder, '1 final A');
    CheckFinished('free in a handler', Recorder);
    Check('nothing follows the handler that freed the session', Copy(Recorder.Events, Length(Recorder.Events) - 9, 10) = '1 final A;');
  Finally
    Recorder.Free;
  End;

  Recorder := TRecorder.Create;
  Try
    Recorder.ActOn := '1 failed no model';
    Recorder.Action := haFree;
    Recorder.Speech.Start(1, spkVosk, FakeOptions('load fails'));
    PumpUntil(Recorder, '1 failed no model');
    CheckFinished('free in the failure handler', Recorder);
    CheckEvents('failure is reported once', Recorder, '1 failed no model;');
  Finally
    Recorder.Free;
  End;
End;

Procedure TestFailure(Const Behaviour, Expected: String; StopFirst: Boolean);
Var
  Recorder: TRecorder;
Begin
  Recorder := TRecorder.Create;
  Try
    Recorder.Speech.Start(1, spkVosk, FakeOptions(Behaviour));
    If StopFirst Then
      Begin
        PumpUntil(Recorder, '1 ready');
        Recorder.Speech.Stop;
      End;
    PumpUntil(Recorder, Copy(Expected, Pos('1 failed', Expected), Length(Expected) - Pos('1 failed', Expected)));
    PumpFor(30);
    CheckEvents(Behaviour + ' is one failure event', Recorder, Expected);
    Check(Behaviour + ' ends the session', Not Recorder.Speech.Active);
    Recorder.Events := '';
    Recorder.Speech.Start(2, spkVosk, FakeOptions(Behaviour));
    If StopFirst Then
      Begin
        PumpUntil(Recorder, '2 ready');
        Recorder.Speech.Stop;
      End;
    Check(Behaviour + ' can be tried again', PumpUntil(Recorder, StringReplace(
      Copy(Expected, Pos('1 failed', Expected), Length(Expected) - Pos('1 failed', Expected)), '1 ', '2 ', [])));
    Recorder.Events := '';
    Recorder.Speech.Start(3, spkVosk, FakeOptions('ok'));
    Check(Behaviour + ' does not affect a good engine', PumpUntil(Recorder, '3 ready'));
    CheckFinished(Behaviour, Recorder);
  Finally
    Recorder.Free;
  End;
End;

Procedure TestFailures;
Var
  Recorder: TRecorder;
Begin
  TestFailure('load fails', '1 failed no model;', False);
  TestFailure('load raises', '1 failed load broke;', False);
  TestFailure('start fails', '1 failed device busy;', False);
  TestFailure('start raises', '1 failed start broke;', False);
  TestFailure('poll raises', '1 ready;1 failed poll broke;', False);
  TestFailure('finish raises', '1 ready;1 failed finish broke;', True);

  Recorder := TRecorder.Create;
  Try
    Recorder.Speech.Start(1, spkMacOS, FakeOptions('ok'));
    PumpUntil(Recorder, '1 failed');
    PumpFor(20);
    Check('an unregistered engine gives its reason', (Pos('1 failed ', Recorder.Events) = 1) And (Pos('macOS', Recorder.Events) > 0));
    Recorder.Events := '';
    Recorder.Speech.Start(2, spkVosk, FakeOptions('partial then failure'));
    PumpUntil(Recorder, '2 failed unplugged');
    CheckEvents('text heard before a failure is delivered first', Recorder, '2 ready;2 partial heard;2 failed unplugged;');
    CheckFinished('other failures', Recorder);
  Finally
    Recorder.Free;
  End;

  { An exception while the engine is freed has no session to report to, but must not escape the worker. }
  Recorder := TRecorder.Create;
  Try
    Recorder.Speech.Start(1, spkVosk, FakeOptions('free raises'));
    PumpUntil(Recorder, '1 ready');
    CheckFinished('exception while freeing the engine', Recorder);
    CheckEvents('exception while freeing the engine is not an event', Recorder, '1 ready;');
  Finally
    Recorder.Free;
  End;
End;

Procedure TestHandlers;
Var
  Recorder: TRecorder;
  Escaped: Boolean;
Begin
  Recorder := TRecorder.Create;
  Try
    Recorder.ActOn := '1 final A';
    Recorder.Action := haRaise;
    Recorder.Speech.Start(1, spkVosk, FakeOptions('flood'));
    Escaped := False;
    Try
      PumpUntil(Recorder, '1 failed handler broke');
      PumpFor(30);
    Except
      Escaped := True;
    End;
    Check('a handler exception does not reach the message loop', Not Escaped);
    Check('a handler exception is the last event of the session',
      Pos('1 final A;1 failed handler broke;', Recorder.Events) = Length(Recorder.Events) - Length('1 final A;1 failed handler broke;') + 1);
    Check('a handler exception ends the session', Not Recorder.Speech.Active);

    Recorder.Events := '';
    Recorder.ActOn := '2 failed no model';
    Recorder.Speech.Start(2, spkVosk, FakeOptions('load fails'));
    Escaped := False;
    Try
      PumpUntil(Recorder, '2 failed handler broke');
      PumpFor(30);
    Except
      Escaped := True;
    End;
    Check('an exception in the failure handler does not escape', Not Escaped);

    Recorder.Events := '';
    Recorder.ActOn := '3 failed no model';
    Recorder.Action := haRestart;
    Recorder.Speech.Start(3, spkVosk, FakeOptions('load fails'));
    PumpUntil(Recorder, '99 ready');
    CheckEvents('the failure handler can start another session', Recorder, '3 failed no model;99 ready;');
    CheckFinished('handlers', Recorder);
  Finally
    Recorder.Free;
  End;
End;

Procedure TestDelivery;
Var
  Recorder: TRecorder;
  Before, LoadsBefore, FreedBefore: Integer;
Begin
  Recorder := TRecorder.Create;
  Try
    Before := CountOf(SessionsStarted);
    LoadsBefore := CountOf(LoadsStarted);
    Recorder.Speech.Start(1, spkVosk, FakeOptions('flood'));
    WaitForCount(SessionsStarted, Before + 1);
    PumpUntil(Recorder, '1 partial d' + IntToStr(FloodSize));
    PumpFor(30);
    CheckEvents('a flood keeps every final in order and only the newest partial', Recorder,
      '1 ready;1 final A;1 final B;1 final C;1 partial d' + IntToStr(FloodSize) + ';');

    { The second flood is delivered while it is produced. }
    Recorder.Events := '';
    Recorder.EventCount := 0;
    Recorder.Speech.Start(2, spkVosk, FakeOptions('flood'));
    PumpUntil(Recorder, '2 partial d' + IntToStr(FloodSize));
    Check('finals keep their order during delivery', (Pos('2 ready;', Recorder.Events) = 1) And
      (Pos('2 final A;2 final B;', Recorder.Events) > 0) And (Pos('2 final C;', Recorder.Events) > Pos('2 final B;', Recorder.Events)));
    Check('no older partial follows a final', (Pos('2 partial a', Copy(Recorder.Events, Pos('2 final A;', Recorder.Events), MaxInt)) = 0) And
      (Pos('2 partial c', Copy(Recorder.Events, Pos('2 final C;', Recorder.Events), MaxInt)) = 0));

    Recorder.Events := '';
    Before := CountOf(SessionsStarted);
    Recorder.Speech.Start(3, spkVosk, FakeOptions('flood'));
    WaitForCount(SessionsStarted, Before + 1);
    Recorder.Speech.Cancel;
    PumpFor(30);
    CheckEvents('cancel drops results that were not delivered', Recorder, '');
    Check('three sessions used one engine', CountOf(LoadsStarted) = LoadsBefore + 1);

    FreedBefore := CountOf(EnginesFreed);
    Recorder.Speech.Start(4, spkVosk, FakeOptions('ok'));
    Check('changed options load another engine', PumpUntil(Recorder, '4 ready') And (CountOf(LoadsStarted) = LoadsBefore + 2));
    Check('the engine with the old options is released', WaitForCount(EnginesFreed, FreedBefore + 1));
    CheckFinished('delivery', Recorder);
  Finally
    Recorder.Free;
  End;
End;

Begin
  Failures := 0;
  LoadGate := RTLEventCreate;
  RegisterSpeechEngine(TFakeEngine);
  TestStartStop;
  TestStopWhileLoading;
  TestDestroy;
  TestFailures;
  TestHandlers;
  TestDelivery;
  Check('no engine ran on the main thread', CountOf(EngineOnMainThread) = 0);
  Check('each engine stayed on one thread', CountOf(EngineThreadChanged) = 0);
  RTLEventDestroy(LoadGate);
  WriteLn(Failures, ' failure(s).');
  If Failures <> 0 Then
    Halt(1);
End.
