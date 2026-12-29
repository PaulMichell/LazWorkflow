Unit SpeechMemoController;

{ Dictates into one TSpellMemo through the shared speech session (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, ExtCtrls, SpellMemo, MemoDictation, SpeechDictation;

Type
  { Owned by a form, but created with Create(Nil) and freed by it, so that the designer never streams it. Main thread only.

    One speech session serves every controller. The model is therefore loaded once, only one memo listens at a time, and
    closing a form does not wait for a load. While dictating, the controller owns the memo's OnProvisionalClosed. }
  TSpeechMemoController = Class(TMemoDictation)
  Private
    FMemo: TSpellMemo;
    Dictation: TSpeechDictation;
    DeadlineTimer: TTimer;
    EngineSession: Integer; { the shared session's number for this dictation, or zero }
    SpanStart: Integer; { UTF-8 characters, as in TSpellMemo.SelStart }
    HeardReady: Boolean;
    CorrectionMs: Integer; { how much longer the last words may take with sherpa-onnx or a second pass }
    ShownListening: Boolean;
    ShownStatus: String;
    ShownUnavailable: String;
    Procedure StartDictation;
    Procedure OpenSpan;
    Procedure ApplyStep(Const Step: TDictationStep);
    Procedure CancelEngine;
    Procedure FinishDictation;
    Procedure ReportState;
    Procedure MemoProvisionalClosed(Sender: TObject);
    Procedure DeadlineTimerTimer(Sender: TObject);
    Procedure SpeechReady(Sender: TObject; ResultSession: Integer);
    Procedure SpeechPartial(Sender: TObject; ResultSession: Integer; Const ResultText: String);
    Procedure SpeechSegmentFinal(Sender: TObject; ResultSession: Integer; Const ResultText: String);
    Procedure SpeechSessionEnded(Sender: TObject; ResultSession: Integer);
    Procedure SpeechFailure(Sender: TObject; ResultSession: Integer; Const ResultText: String);
  Protected
    Function GetListening: Boolean; Override;
    Function GetMemo: TSpellMemo; Override;
    Function GetStatusText: String; Override;
    Function GetUnavailableReason: String; Override;
    Procedure SetMemo(NewMemo: TSpellMemo); Override;
    Procedure Notification(AComponent: TComponent; Operation: TOperation); Override;
  Public
    Constructor Create(TheOwner: TComponent); Override;
    Destructor Destroy; Override;
    Procedure Toggle; Override;
    Procedure StopAndKeep; Override;
  End;

/// Checks on a worker whether the saved engine, its files and the audio library are there, then tells every controller. Loads no model
/// and opens no microphone. Call it when the saved settings or the installed files may have changed.
Procedure RefreshDictationAvailability;

Implementation

Uses
  SysUtils, Math, LazUTF8, SpeechEngine, SpeechLibrary, SpeechPermission, SpeechCorrection, SpeechSession, SpeechConfig,
  WorkflowLog;

Const
  DeadlineIntervalMs = 200;
  ReadOnlyMessage = 'This text cannot be changed, so there is nowhere to dictate.';

Var
  SharedSpeech: TSpeechSession = Nil; { made by the first dictation; keeps the model until the IDE closes }
  ActiveController: TSpeechMemoController = Nil;
  { Each dictation numbers its own sessions from one, so two controllers would clash in the shared session. }
  LastEngineSession: Integer = 0;

Type
  { Looks for what the saved settings need. Loading a library runs its code, so this is not done on the main thread. }
  TAvailabilityCheck = Class(TThread)
  Private
    Kind: TSpeechEngineKind;
    Options: TSpeechEngineOptions;
    Reason: String;
    Procedure FindReason;
    Procedure Deliver;
  Protected
    Procedure Execute; Override;
  Public
    Constructor Create(NewKind: TSpeechEngineKind; Const NewOptions: TSpeechEngineOptions);
  End;

Var
  { Main thread only. One result serves every controller, because they share the settings. }
  Controllers: TFPList = Nil;
  LastCheck: TAvailabilityCheck = Nil;
  RetiredCheck: TAvailabilityCheck = Nil; { may still be calling Deliver, so it is freed when the check after it has begun }
  CheckRunning: Boolean = False;
  CheckAgain: Boolean = False; { something changed while a check ran, so its result is not used }
  SharedUnavailableReason: String = '';

Constructor TAvailabilityCheck.Create(NewKind: TSpeechEngineKind; Const NewOptions: TSpeechEngineOptions);
Begin
  Kind := NewKind;
  Options := NewOptions;
  FreeOnTerminate := False;
  Inherited Create(False);
End;

Procedure TAvailabilityCheck.FindReason;
Var
  EngineClass: TSpeechEngineClass;
  CorrectorClass: TSpeechCorrectorClass;
Begin
  EngineClass := FindSpeechEngine(Kind, Reason);
  If Not Assigned(EngineClass) Then
    Exit;
  If Not EngineClass.CheckAvailable(Options, Reason) Then
    Begin
      If Reason = '' Then
        Reason := SpeechEngineDisplayName(Kind) + ' cannot be used.';
      Exit;
    End;
  Reason := '';
  If EngineClass.CapturesOwnAudio Then
    Exit;
  { As in CreateCorrectedEngine: dictation does not start when a chosen second pass cannot be loaded. }
  If (Options.Corrector <> scoNone) And (Kind <> spkSherpa) Then
    Begin
      CorrectorClass := FindSpeechCorrector(Options.Corrector, Reason);
      If Not Assigned(CorrectorClass) Or Not CorrectorClass.CheckAvailable(Options, Reason) Then
        Exit;
    End;
  Reason := LoadSpeechLibrary(slkPortAudio, Options.CaptureLibrary, Options.SpeechFolder).Reason;
  If Reason = '' Then
    Reason := MicrophoneRefusal(MicrophonePermission);
End;

Procedure TAvailabilityCheck.Execute;
Begin
  { C and C++ libraries do not expect the traps that Free Pascal enables. This is per thread. }
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  Try
    FindReason;
  Except
    On Error: Exception Do
      Reason := Error.Message;
  End;
  Queue(@Deliver);
End;

Procedure SetUnavailableReason(Const NewReason: String);
Var
  Index: Integer;
Begin
  SharedUnavailableReason := NewReason;
  If Assigned(Controllers) Then
    For Index := Controllers.Count - 1 DownTo 0 Do
      TSpeechMemoController(Controllers[Index]).ReportState;
End;

Procedure TAvailabilityCheck.Deliver;
Begin
  CheckRunning := False;
  If CheckAgain Then
    RefreshDictationAvailability
  Else
    SetUnavailableReason(Reason);
End;

Procedure RefreshDictationAvailability;
Var
  Kind: TSpeechEngineKind;
  Options: TSpeechEngineOptions;
  Reason: String;
Begin
  { Without a controller nobody needs the result, and the next one asks for it. }
  If Not Assigned(Controllers) Or (Controllers.Count = 0) Then
    Exit;
  CheckAgain := CheckRunning;
  If CheckRunning Then
    Exit;
  If Not ResolveSpeechSettings(ReadSpeechSettings, Kind, Options, Reason) Then
    Begin
      SetUnavailableReason(Reason);
      Exit;
    End;
  FreeAndNil(RetiredCheck);
  RetiredCheck := LastCheck;
  CheckRunning := True;
  LastCheck := TAvailabilityCheck.Create(Kind, Options);
End;

{ The check is waited for. It takes no longer than loading the libraries. }
Procedure ReleaseCheck(Var Check: TAvailabilityCheck);
Begin
  If Not Assigned(Check) Then
    Exit;
  Check.WaitFor;
  TThread.RemoveQueuedEvents(Check);
  FreeAndNil(Check);
End;

Constructor TSpeechMemoController.Create(TheOwner: TComponent);
Begin
  Inherited Create(TheOwner);
  Dictation := TSpeechDictation.Create;
  DeadlineTimer := TTimer.Create(Nil);
  DeadlineTimer.Enabled := False;
  DeadlineTimer.Interval := DeadlineIntervalMs;
  DeadlineTimer.OnTimer := @DeadlineTimerTimer;
  If Not Assigned(Controllers) Then
    Controllers := TFPList.Create;
  Controllers.Add(Self);
  RefreshDictationAvailability;
  ShownUnavailable := UnavailableReason;
End;

Destructor TSpeechMemoController.Destroy;
Begin
  OnStateChanged := Nil;
  If Assigned(Controllers) Then
    Controllers.Remove(Self);
  If Assigned(Dictation) Then
    Memo := Nil;
  FreeAndNil(DeadlineTimer);
  FreeAndNil(Dictation);
  Inherited Destroy;
End;

Function TSpeechMemoController.GetListening: Boolean;
Begin
  Result := Dictation.Active;
End;

Function TSpeechMemoController.GetMemo: TSpellMemo;
Begin
  Result := FMemo;
End;

Function TSpeechMemoController.GetStatusText: String;
Begin
  Result := Dictation.StatusText;
End;

Function TSpeechMemoController.GetUnavailableReason: String;
Begin
  Result := SharedUnavailableReason;
End;

Procedure TSpeechMemoController.SetMemo(NewMemo: TSpellMemo);
Begin
  If FMemo = NewMemo Then
    Exit;
  StopAndKeep;
  If Assigned(FMemo) Then
    FMemo.RemoveFreeNotification(Self);
  FMemo := NewMemo;
  If Assigned(FMemo) Then
    FMemo.FreeNotification(Self);
End;

Procedure TSpeechMemoController.Notification(AComponent: TComponent; Operation: TOperation);
Begin
  Inherited Notification(AComponent, Operation);
  If (Operation <> opRemove) Or (AComponent <> FMemo) Or Not Assigned(FMemo) Then
    Exit;
  { The memo is being destroyed. Forget it first, so that closing does not touch it. }
  FMemo := Nil;
  StopAndKeep;
End;

Procedure TSpeechMemoController.Toggle;
Begin
  If Not Listening Then
    StartDictation
  Else If Dictation.Phase <> dpAwaitingFinal Then
    Begin
      ApplyStep(Dictation.Stop(GetTickCount64, CorrectionMs));
      If Listening Then
        Begin
          DeadlineTimer.Enabled := True;
          SharedSpeech.Stop;
        End;
    End;
End;

Procedure TSpeechMemoController.StopAndKeep;
Begin
  If Listening Then
    ApplyStep(Dictation.KeepAndClose);
End;

Procedure TSpeechMemoController.StartDictation;
Var
  Kind: TSpeechEngineKind;
  Options: TSpeechEngineOptions;
  Reason, FullText: String;
Begin
  If Not Assigned(FMemo) Then
    Exit;
  If Assigned(ActiveController) Then
    ActiveController.StopAndKeep;
  FullText := FMemo.Text;
  Dictation.Start(UTF8Copy(FullText, 1, FMemo.SelStart), UTF8Copy(FullText, FMemo.SelStart + FMemo.SelLength + 1, MaxInt));
  ActiveController := Self;
  HeardReady := False;
  { Read each time, so a corrected setting works at the next try. }
  If FMemo.ReadOnly Then
    ApplyStep(Dictation.Failed(Dictation.Session, ReadOnlyMessage))
  Else If Not ResolveSpeechSettings(ReadSpeechSettings, Kind, Options, Reason) Then
    ApplyStep(Dictation.Failed(Dictation.Session, Reason))
  Else
    Begin
      OpenSpan;
      CorrectionMs := 0;
      If (Kind = spkSherpa) Or (Options.Corrector <> scoNone) Then
        CorrectionMs := SpeechCorrectionDeadlineMs;
      If Not Assigned(SharedSpeech) Then
        SharedSpeech := TSpeechSession.Create;
      SharedSpeech.OnReady := @SpeechReady;
      SharedSpeech.OnPartial := @SpeechPartial;
      SharedSpeech.OnSegmentFinal := @SpeechSegmentFinal;
      SharedSpeech.OnSessionEnded := @SpeechSessionEnded;
      SharedSpeech.OnFailure := @SpeechFailure;
      Inc(LastEngineSession);
      EngineSession := LastEngineSession;
      { The worker finds the library and the model. A missing one arrives as a failure with its reason. }
      SharedSpeech.Start(EngineSession, Kind, Options);
      ReportState;
    End;
End;

Procedure TSpeechMemoController.OpenSpan;
Begin
  SpanStart := FMemo.SelStart;
  FMemo.OnProvisionalClosed := @MemoProvisionalClosed;
  FMemo.BeginProvisional;
End;

Procedure TSpeechMemoController.ApplyStep(Const Step: TDictationStep);
Begin
  If Assigned(FMemo) Then
    Begin
      { The memo's OnChange may edit the text. That closes the span and ends the dictation inside this call. }
      If Step.ShowSpan Then
        FMemo.UpdateProvisional(Step.SpanText);
      { The user may have moved the caret within the words. The next segment goes after them, not into them. }
      If Step.CommitSpan And Dictation.Active Then
        FMemo.SelStart := SpanStart + UTF8Length(Step.SpanText);
      If Step.CommitSpan Then
        FMemo.CommitProvisional;
    End;
  If Step.CancelEngine Then
    CancelEngine;
  If Not Dictation.Active Then
    FinishDictation
  Else If Step.CommitSpan And Assigned(FMemo) Then
    OpenSpan;
  ReportState;
End;

Procedure TSpeechMemoController.CancelEngine;
Begin
  If (EngineSession <> 0) And Assigned(SharedSpeech) And (SharedSpeech.Session = EngineSession) Then
    SharedSpeech.Cancel;
End;

Procedure TSpeechMemoController.FinishDictation;
Begin
  DeadlineTimer.Enabled := False;
  If Assigned(FMemo) Then
    FMemo.OnProvisionalClosed := Nil;
  If ActiveController <> Self Then
    Exit;
  ActiveController := Nil;
  EngineSession := 0;
  If Not Assigned(SharedSpeech) Then
    Exit;
  { The count only. Recognised text is never logged. }
  If HeardReady And (SharedSpeech.InputOverflows > 0) Then
    WorkflowLogger.Warning('Speech', Format('Sound was lost %d times because recognition fell behind.', [SharedSpeech.InputOverflows]));
  HeardReady := False;
  SharedSpeech.OnReady := Nil;
  SharedSpeech.OnPartial := Nil;
  SharedSpeech.OnSegmentFinal := Nil;
  SharedSpeech.OnSessionEnded := Nil;
  SharedSpeech.OnFailure := Nil;
End;

Procedure TSpeechMemoController.ReportState;
Begin
  If (ShownListening = Listening) And (ShownStatus = StatusText) And (ShownUnavailable = UnavailableReason) Then
    Exit;
  ShownListening := Listening;
  ShownStatus := StatusText;
  ShownUnavailable := UnavailableReason;
  If Assigned(OnStateChanged) Then
    OnStateChanged(Self);
End;

Procedure TSpeechMemoController.MemoProvisionalClosed(Sender: TObject);
Begin
  { The memo has already kept the words. }
  StopAndKeep;
End;

Procedure TSpeechMemoController.DeadlineTimerTimer(Sender: TObject);
Begin
  ApplyStep(Dictation.CheckDeadline(GetTickCount64));
End;

Procedure TSpeechMemoController.SpeechReady(Sender: TObject; ResultSession: Integer);
Begin
  If ResultSession <> EngineSession Then
    Exit;
  HeardReady := True;
  Dictation.Ready(Dictation.Session);
  ReportState;
End;

Procedure TSpeechMemoController.SpeechPartial(Sender: TObject; ResultSession: Integer; Const ResultText: String);
Begin
  If ResultSession = EngineSession Then
    ApplyStep(Dictation.PartialResult(Dictation.Session, ResultText));
End;

Procedure TSpeechMemoController.SpeechSegmentFinal(Sender: TObject; ResultSession: Integer; Const ResultText: String);
Begin
  If ResultSession = EngineSession Then
    ApplyStep(Dictation.SegmentFinal(Dictation.Session, ResultText));
End;

Procedure TSpeechMemoController.SpeechSessionEnded(Sender: TObject; ResultSession: Integer);
Begin
  If ResultSession = EngineSession Then
    ApplyStep(Dictation.SessionEnded(Dictation.Session));
End;

Procedure TSpeechMemoController.SpeechFailure(Sender: TObject; ResultSession: Integer; Const ResultText: String);
Begin
  If ResultSession = EngineSession Then
    ApplyStep(Dictation.Failed(Dictation.Session, ResultText));
  { The files may have gone since the last check. A failure for another reason leaves the command enabled for another try. }
  RefreshDictationAvailability;
End;

Initialization

RegisterMemoDictation(TSpeechMemoController);

Finalization

{ The list goes first: waiting can run a queued Deliver, which must then reach nobody. }
FreeAndNil(Controllers);
ReleaseCheck(LastCheck);
ReleaseCheck(RetiredCheck);
FreeAndNil(SharedSpeech);

End.
