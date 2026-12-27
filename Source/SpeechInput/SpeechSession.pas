Unit SpeechSession;

{ Runs a speech engine on a worker thread and delivers its results on the main thread (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, SpeechEngine, SpeechCapture;

Type
  TSpeechSessionEvent = Procedure(Sender: TObject; ResultSession: Integer) Of Object;
  TSpeechSessionTextEvent = Procedure(Sender: TObject; ResultSession: Integer; Const ResultText: String) Of Object;

  TSpeechCommandKind = (sckStart, sckFinish, sckCancel);
  TSpeechCommand = Record
    Kind: TSpeechCommandKind;
    Session: Integer;
  End;

  TSpeechResultKind = (srkReady, srkPartial, srkSegmentFinal, srkEnded, srkFailure);
  TSpeechResult = Record
    Kind: TSpeechResultKind;
    Session: Integer;
    ResultText: String;
  End;

  TSpeechSession = Class;

  { Used only by TSpeechSession, which creates, stops, waits for and frees it. The engine is created, used and freed
    inside Execute. A failed load or any exception ends the worker; it then refuses commands and the session starts
    another. The lock is never held while the engine or a handler runs. }
  TSpeechWorker = Class(TThread)
  Private
    Owner: TSpeechSession; { read and cleared on the main thread only }
    EngineKind: TSpeechEngineKind;
    EngineOptions: TSpeechEngineOptions;
    Engine: TSpeechEngine;
    Capture: TSpeechCapture; { created for the first session of an engine that does not capture its own audio }
    RunningSession: Integer;
    ReadyPosted: Boolean;
    WakeEvent: PRTLEvent;
    StateLock: TRTLCriticalSection;
    { The rest is guarded by StateLock. }
    Commands: Array Of TSpeechCommand;
    Results: Array Of TSpeechResult; { each entry has exactly one queued DeliverNext }
    NewestSession: Integer;
    EngineLoaded: Boolean;
    Closed: Boolean;
    Overflows: Integer; { in the running session }
    Procedure NoteOverflows(Count: Integer);
    Procedure StartEngine;
    Procedure FeedEngine;
    Procedure FinishEngine;
    Procedure CloseCapture;
    Procedure AddResult(Kind: TSpeechResultKind; ResultSession: Integer; Const ResultText: String);
    Procedure PostResult(Kind: TSpeechResultKind; Const ResultText: String);
    Procedure PostReady;
    Procedure CloseWithFailure(Const Reason: String);
    Function TakeCommand(Out Command: TSpeechCommand): Boolean;
    Function TakeResult(Out NextResult: TSpeechResult): Boolean;
    Procedure DeliverNext;
    Procedure EnginePartial(Sender: TObject; Const SpokenText: String);
    Procedure EngineSegmentFinal(Sender: TObject; Const SpokenText: String);
    Procedure EngineSessionEnded(Sender: TObject);
    Procedure EngineFailure(Sender: TObject; Const Reason: String);
    Function LoadEngine: Boolean;
    Procedure RunCommand(Const Command: TSpeechCommand);
    Procedure RunEngine;
  Protected
    Procedure Execute; Override;
  Public
    Constructor Create(NewOwner: TSpeechSession; Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions; FirstSession: Integer);
    Destructor Destroy; Override;
    Function UsesEngine(Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions): Boolean;
    Function IsLoaded: Boolean;
    Function OverflowCount: Integer;
    /// False when the worker has ended or is about to, so the command would never run.
    Function PostCommand(Kind: TSpeechCommandKind; CommandSession: Integer): Boolean;
    /// No handler is called after this. The worker ends as soon as the engine returns.
    Procedure Disown;
  End;

  { One user of speech recognition. Every method is called on the main thread and every event is raised there. No method
    except Destroy waits for the worker. A handler may call any method, and may free the session.

    The caller numbers its sessions (see TSpeechDictation.Start) and every event carries that number. A session raises
    OnReady, any number of partial results and segment finals, then one of OnSessionEnded and OnFailure. An undelivered
    partial is replaced by the next partial or final; nothing else is dropped or reordered.

    The loaded engine is kept for the next session until the engine or its options change. }
  TSpeechSession = Class
  Private
    FSession: Integer;
    FOnReady: TSpeechSessionEvent;
    FOnPartial: TSpeechSessionTextEvent;
    FOnSegmentFinal: TSpeechSessionTextEvent;
    FOnSessionEnded: TSpeechSessionEvent;
    FOnFailure: TSpeechSessionTextEvent;
    Worker: TSpeechWorker;
    RetiredWorkers: TFPList;
    DestroyedFlag: PBoolean; { tells a running DeliverResult that its handler freed this object }
    Function GetActive: Boolean;
    Function GetInputOverflows: Integer;
    Procedure RetireWorker;
    Procedure FreeRetiredWorker(Index: Integer);
    Procedure FreeFinishedWorkers;
    Procedure CallHandler(Const NextResult: TSpeechResult);
    Procedure ReportHandlerFailure(ResultSession: Integer; Const Reason: String);
    Procedure DeliverResult(Const NextResult: TSpeechResult);
  Public
    Constructor Create;
    /// Waits for the engine to return, including from a load that Stop or Cancel left behind.
    Destructor Destroy; Override;
    /// Starts a session, cancelling any unfinished one. NewSession must be above zero.
    Procedure Start(NewSession: Integer; Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions);
    /// Asks for the last final result. OnSessionEnded or OnFailure follows. While the engine is loading this is Cancel.
    Procedure Stop;
    /// Ends the session at once. It raises no more events.
    Procedure Cancel;
    /// The session that events are being raised for, or zero.
    Property Session: Integer Read FSession;
    Property Active: Boolean Read GetActive;
    /// How many times sound was lost in the newest session because recognition fell behind. For the log.
    Property InputOverflows: Integer Read GetInputOverflows;
    /// The engine is loaded and listening.
    Property OnReady: TSpeechSessionEvent Read FOnReady Write FOnReady;
    Property OnPartial: TSpeechSessionTextEvent Read FOnPartial Write FOnPartial;
    Property OnSegmentFinal: TSpeechSessionTextEvent Read FOnSegmentFinal Write FOnSegmentFinal;
    Property OnSessionEnded: TSpeechSessionEvent Read FOnSessionEnded Write FOnSessionEnded;
    /// Also raised when a handler raises an exception.
    Property OnFailure: TSpeechSessionTextEvent Read FOnFailure Write FOnFailure;
  End;

Implementation

Uses
  Math, SpeechCorrection;

Const
  { How often a running engine is polled. A command wakes the worker sooner. }
  PollIntervalMs = 20;
  { The most sound that is still recognised after a stop: one second. }
  MaxLastBlocks = 10;

Function RaisedText(Raised: TObject): String;
Begin
  If Raised Is Exception Then
    Result := Exception(Raised).Message
  Else If Assigned(Raised) Then
    Result := Raised.ClassName
  Else
    Result := '';
End;

Constructor TSpeechWorker.Create(NewOwner: TSpeechSession; Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions; FirstSession: Integer);
Begin
  InitCriticalSection(StateLock);
  WakeEvent := RTLEventCreate;
  Owner := NewOwner;
  EngineKind := Kind;
  EngineOptions := Options;
  { Given here, not posted afterwards: a load that fails at once must know which session to report. }
  SetLength(Commands, 1);
  Commands[0].Kind := sckStart;
  Commands[0].Session := FirstSession;
  NewestSession := FirstSession;
  FreeOnTerminate := False;
  Inherited Create(False);
End;

Destructor TSpeechWorker.Destroy;
Begin
  { The session has already waited for Execute to end. }
  RTLEventDestroy(WakeEvent);
  DoneCriticalSection(StateLock);
  Inherited Destroy;
End;

Function TSpeechWorker.UsesEngine(Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions): Boolean;
Begin
  Result := (Kind = EngineKind) And (Options.Language = EngineOptions.Language) And
    (Options.EngineLibrary = EngineOptions.EngineLibrary) And (Options.CaptureLibrary = EngineOptions.CaptureLibrary) And
    (Options.ModelFolder = EngineOptions.ModelFolder) And (Options.InputDevice = EngineOptions.InputDevice) And
    (Options.SpeechFolder = EngineOptions.SpeechFolder) And (Options.Corrector = EngineOptions.Corrector) And
    (Options.CorrectorLibrary = EngineOptions.CorrectorLibrary) And (Options.CorrectorModel = EngineOptions.CorrectorModel) And
    (Options.ExpectedWords = EngineOptions.ExpectedWords);
End;

Function TSpeechWorker.IsLoaded: Boolean;
Begin
  EnterCriticalSection(StateLock);
  Try
    Result := EngineLoaded;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Function TSpeechWorker.PostCommand(Kind: TSpeechCommandKind; CommandSession: Integer): Boolean;
Begin
  EnterCriticalSection(StateLock);
  Try
    Result := Not Closed;
    If Result Then
      Begin
        SetLength(Commands, Length(Commands) + 1);
        Commands[High(Commands)].Kind := Kind;
        Commands[High(Commands)].Session := CommandSession;
        If Kind = sckStart Then
          NewestSession := CommandSession;
      End;
  Finally
    LeaveCriticalSection(StateLock);
  End;
  RTLEventSetEvent(WakeEvent);
End;

Procedure TSpeechWorker.Disown;
Begin
  Owner := Nil;
  Terminate;
  RTLEventSetEvent(WakeEvent);
End;

Function TSpeechWorker.TakeCommand(Out Command: TSpeechCommand): Boolean;
Begin
  Command := Default(TSpeechCommand);
  EnterCriticalSection(StateLock);
  Try
    Result := Length(Commands) > 0;
    If Result Then
      Begin
        Command := Commands[0];
        Delete(Commands, 0, 1);
      End;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Function TSpeechWorker.TakeResult(Out NextResult: TSpeechResult): Boolean;
Begin
  NextResult := Default(TSpeechResult);
  EnterCriticalSection(StateLock);
  Try
    Result := Length(Results) > 0;
    If Result Then
      Begin
        NextResult := Results[0];
        Delete(Results, 0, 1);
      End;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Procedure TSpeechWorker.AddResult(Kind: TSpeechResultKind; ResultSession: Integer; Const ResultText: String);
Var
  Last: Integer;
  ReplacesPartial: Boolean;
Begin
  EnterCriticalSection(StateLock);
  Try
    Last := High(Results);
    ReplacesPartial := (Kind In [srkPartial, srkSegmentFinal]) And (Last >= 0) And (Results[Last].Kind = srkPartial) And
      (Results[Last].Session = ResultSession);
    { The replaced partial's queued call delivers the new result, so a flood of partials queues one call. }
    If Not ReplacesPartial Then
      Begin
        SetLength(Results, Length(Results) + 1);
        Last := High(Results);
      End;
    Results[Last].Kind := Kind;
    Results[Last].Session := ResultSession;
    Results[Last].ResultText := ResultText;
  Finally
    LeaveCriticalSection(StateLock);
  End;
  If Not ReplacesPartial Then
    Queue(@DeliverNext);
End;

Procedure TSpeechWorker.PostResult(Kind: TSpeechResultKind; Const ResultText: String);
Begin
  AddResult(Kind, RunningSession, ResultText);
End;

Procedure TSpeechWorker.PostReady;
Begin
  If ReadyPosted Then
    Exit;
  ReadyPosted := True;
  PostResult(srkReady, '');
End;

Procedure TSpeechWorker.CloseWithFailure(Const Reason: String);
Var
  FailedSession: Integer;
Begin
  { A start accepted just before this never runs, so the failure is reported for the newest session. }
  EnterCriticalSection(StateLock);
  Try
    Closed := True;
    FailedSession := NewestSession;
  Finally
    LeaveCriticalSection(StateLock);
  End;
  AddResult(srkFailure, FailedSession, Reason);
End;

Procedure TSpeechWorker.DeliverNext;
Var
  NextResult: TSpeechResult;
Begin
  { Queued on the main thread. An exception here would be raised again in the IDE, so DeliverResult catches them all.
    Its handler may free the session and this worker: nothing may follow the call. }
  If TakeResult(NextResult) And Assigned(Owner) Then
    Owner.DeliverResult(NextResult);
End;

Procedure TSpeechWorker.EnginePartial(Sender: TObject; Const SpokenText: String);
Begin
  PostReady;
  PostResult(srkPartial, SpokenText);
End;

Procedure TSpeechWorker.EngineSegmentFinal(Sender: TObject; Const SpokenText: String);
Begin
  PostReady;
  PostResult(srkSegmentFinal, SpokenText);
End;

Procedure TSpeechWorker.EngineSessionEnded(Sender: TObject);
Begin
  PostResult(srkEnded, '');
End;

Procedure TSpeechWorker.EngineFailure(Sender: TObject; Const Reason: String);
Begin
  PostResult(srkFailure, Reason);
End;

Function TSpeechWorker.LoadEngine: Boolean;
Var
  Reason: String;
Begin
  Result := False;
  Engine := CreateCorrectedEngine(EngineKind, EngineOptions, Reason);
  If Assigned(Engine) Then
    Begin
      Engine.OnPartial := @EnginePartial;
      Engine.OnSegmentFinal := @EngineSegmentFinal;
      Engine.OnSessionEnded := @EngineSessionEnded;
      Engine.OnFailure := @EngineFailure;
      Result := Engine.Load;
      Reason := Engine.LastError;
    End;
  If Not Result Then
    Begin
      CloseWithFailure(Reason);
      Exit;
    End;
  EnterCriticalSection(StateLock);
  Try
    EngineLoaded := True;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Procedure TSpeechWorker.NoteOverflows(Count: Integer);
Begin
  EnterCriticalSection(StateLock);
  Try
    Overflows := Count;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Function TSpeechWorker.OverflowCount: Integer;
Begin
  EnterCriticalSection(StateLock);
  Try
    Result := Overflows;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Procedure TSpeechWorker.StartEngine;
Var
  SampleRate: Integer;
Begin
  SampleRate := SpeechSampleRate;
  NoteOverflows(0);
  If Not Engine.CapturesOwnAudio Then
    Begin
      If Not Assigned(Capture) Then
        Capture := SpeechCaptureClass.Create(EngineOptions);
      If Not Capture.Open Then
        Begin
          { The engine stays loaded, so the next start is quick once the microphone is back. }
          PostResult(srkFailure, Capture.LastError);
          Exit;
        End;
      SampleRate := Capture.SampleRate;
    End;
  Engine.Start(SampleRate);
  If Engine.SessionActive Then
    PostReady;
End;

Procedure TSpeechWorker.CloseCapture;
Begin
  If Assigned(Capture) Then
    Capture.Close;
End;

Procedure TSpeechWorker.FeedEngine;
Var
  Samples: PSmallInt;
  SampleCount: Integer;
  State: TSpeechCaptureState;
Begin
  If Not Assigned(Capture) Then
    Exit;
  State := Capture.ReadBlock(Samples, SampleCount);
  If Capture.OverflowCount > 0 Then
    NoteOverflows(Capture.OverflowCount);
  If State = scsBlock Then
    Engine.AcceptAudio(Samples, SampleCount)
  Else If State = scsFailed Then
    Begin
      Engine.Cancel;
      Capture.Close;
      PostResult(srkFailure, Capture.LastError);
    End;
End;

Procedure TSpeechWorker.FinishEngine;
Var
  Samples: PSmallInt;
  SampleCount, BlockIndex: Integer;
Begin
  { What was said just before the user stopped is still in the device. Sound goes on arriving, so the count is limited. }
  If Assigned(Capture) And Engine.SessionActive Then
    Begin
      For BlockIndex := 1 To MaxLastBlocks Do
        If Terminated Or (Capture.ReadBlock(Samples, SampleCount) <> scsBlock) Then
          Break
        Else
          Engine.AcceptAudio(Samples, SampleCount);
      If Capture.TakeRest(Samples, SampleCount) Then
        Engine.AcceptAudio(Samples, SampleCount);
    End;
  CloseCapture;
  Engine.Finish;
End;

Procedure TSpeechWorker.RunCommand(Const Command: TSpeechCommand);
Begin
  If Command.Kind = sckStart Then
    Begin
      Engine.Cancel;
      RunningSession := Command.Session;
      ReadyPosted := False;
      StartEngine;
    End
  Else If Command.Session = RunningSession Then
    Begin
      If Command.Kind = sckFinish Then
        FinishEngine
      Else
        Engine.Cancel;
    End;
End;

Procedure TSpeechWorker.RunEngine;
Var
  Command: TSpeechCommand;
Begin
  If Terminated Then
    Exit;
  { Free Pascal traps floating point conditions that C and C++ libraries expect to pass silently. This is per thread. }
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  If Not LoadEngine Then
    Exit;
  While Not Terminated Do
    If TakeCommand(Command) Then
      RunCommand(Command)
    Else If Engine.SessionActive Then
      Begin
        FeedEngine;
        Engine.Poll;
        RTLEventWaitFor(WakeEvent, PollIntervalMs);
      End
    Else
      Begin
        { However the session ended, the microphone is not left on. }
        CloseCapture;
        RTLEventWaitFor(WakeEvent);
      End;
  Engine.Cancel;
End;

Procedure TSpeechWorker.Execute;
Begin
  Try
    Try
      RunEngine;
    Finally
      Try
        FreeAndNil(Capture);
      Finally
        FreeAndNil(Engine);
      End;
    End;
  Except
    CloseWithFailure(RaisedText(ExceptObject));
  End;
End;

Constructor TSpeechSession.Create;
Begin
  Inherited Create;
  RetiredWorkers := TFPList.Create;
End;

Destructor TSpeechSession.Destroy;
Begin
  FOnReady := Nil;
  FOnPartial := Nil;
  FOnSegmentFinal := Nil;
  FOnSessionEnded := Nil;
  FOnFailure := Nil;
  FSession := 0;
  If Assigned(DestroyedFlag) Then
    DestroyedFlag^ := True;
  If Assigned(RetiredWorkers) Then
    Begin
      RetireWorker;
      While RetiredWorkers.Count > 0 Do
        FreeRetiredWorker(RetiredWorkers.Count - 1);
    End;
  FreeAndNil(RetiredWorkers);
  Inherited Destroy;
End;

Function TSpeechSession.GetActive: Boolean;
Begin
  Result := FSession <> 0;
End;

Function TSpeechSession.GetInputOverflows: Integer;
Begin
  Result := 0;
  If Assigned(Worker) Then
    Result := Worker.OverflowCount;
End;

Procedure TSpeechSession.RetireWorker;
Begin
  If Not Assigned(Worker) Then
    Exit;
  Worker.Disown;
  RetiredWorkers.Add(Worker);
  Worker := Nil;
End;

Procedure TSpeechSession.FreeRetiredWorker(Index: Integer);
Var
  Retired: TSpeechWorker;
Begin
  Retired := TSpeechWorker(RetiredWorkers[Index]);
  RetiredWorkers.Delete(Index);
  { On the main thread WaitFor runs queued calls. This worker's are harmless, because it has no owner. }
  Retired.WaitFor;
  TThread.RemoveQueuedEvents(Retired);
  Retired.Free;
End;

Procedure TSpeechSession.FreeFinishedWorkers;
Var
  Index: Integer;
Begin
  For Index := RetiredWorkers.Count - 1 DownTo 0 Do
    If TSpeechWorker(RetiredWorkers[Index]).Finished Then
      FreeRetiredWorker(Index);
End;

Procedure TSpeechSession.Start(NewSession: Integer; Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions);
Begin
  If NewSession <= 0 Then
    Exit;
  FSession := 0;
  FreeFinishedWorkers;
  If Assigned(Worker) Then
    If (Not Worker.UsesEngine(Kind, Options)) Or (Not Worker.PostCommand(sckStart, NewSession)) Then
      RetireWorker;
  If Not Assigned(Worker) Then
    Worker := TSpeechWorker.Create(Self, Kind, Options, NewSession);
  FSession := NewSession;
End;

Procedure TSpeechSession.Stop;
Begin
  If Not Active Then
    Exit;
  { A refused command means that a failure is already on its way. }
  If Assigned(Worker) And Worker.IsLoaded Then
    Worker.PostCommand(sckFinish, FSession)
  Else
    Cancel;
End;

Procedure TSpeechSession.Cancel;
Var
  CancelledSession: Integer;
Begin
  If Not Active Then
    Exit;
  CancelledSession := FSession;
  FSession := 0;
  If Not Assigned(Worker) Then
    Exit;
  If Worker.IsLoaded Then
    Worker.PostCommand(sckCancel, CancelledSession)
  Else
    RetireWorker;
  FreeFinishedWorkers;
End;

Procedure TSpeechSession.CallHandler(Const NextResult: TSpeechResult);
Begin
  { The handler may free this object, so nothing may follow a call. }
  Case NextResult.Kind Of
    srkReady:
      If Assigned(FOnReady) Then
        FOnReady(Self, NextResult.Session);
    srkPartial:
      If Assigned(FOnPartial) Then
        FOnPartial(Self, NextResult.Session, NextResult.ResultText);
    srkSegmentFinal:
      If Assigned(FOnSegmentFinal) Then
        FOnSegmentFinal(Self, NextResult.Session, NextResult.ResultText);
    srkEnded:
      If Assigned(FOnSessionEnded) Then
        FOnSessionEnded(Self, NextResult.Session);
  Else
    If Assigned(FOnFailure) Then
      FOnFailure(Self, NextResult.Session, NextResult.ResultText);
  End;
End;

Procedure TSpeechSession.ReportHandlerFailure(ResultSession: Integer; Const Reason: String);
Begin
  Try
    { The handler may have started another session before it raised. That one goes on. }
    If FSession = ResultSession Then
      Cancel;
    If Assigned(FOnFailure) Then
      FOnFailure(Self, ResultSession, Reason);
  Except
    { The failure handler itself failed, so there is nobody left to tell. }
  End;
End;

Procedure TSpeechSession.DeliverResult(Const NextResult: TSpeechResult);
Var
  Destroyed: Boolean;
  OuterFlag: PBoolean;
Begin
  { A result of a cancelled or superseded session. }
  If (Not Active) Or (NextResult.Session <> FSession) Then
    Exit;
  If NextResult.Kind In [srkEnded, srkFailure] Then
    FSession := 0;
  { A handler that shows a dialog lets a later result in, so the flags nest. }
  Destroyed := False;
  OuterFlag := DestroyedFlag;
  DestroyedFlag := @Destroyed;
  Try
    CallHandler(NextResult);
  Except
    If Not Destroyed Then
      ReportHandlerFailure(NextResult.Session, RaisedText(ExceptObject));
  End;
  If Not Destroyed Then
    DestroyedFlag := OuterFlag
  Else If Assigned(OuterFlag) Then
    OuterFlag^ := True;
End;

End.
