Unit SpeechMemoController;

{ Dictates into one TSpellMemo through the shared speech session (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, ExtCtrls, StdCtrls, ActnList, SpellMemo, SpeechDictation;

Type
  { Owned by a form, but created with Create(Nil) and freed by it, so that the designer never streams it. Main thread only.

    One speech session serves every controller. The model is therefore loaded once, only one memo listens at a time, and
    closing a form does not wait for a load. While dictating, the controller owns the memo's OnProvisionalClosed. }
  TSpeechMemoController = Class(TComponent)
  Private
    FMemo: TSpellMemo;
    FOnStateChanged: TNotifyEvent;
    Dictation: TSpeechDictation;
    DeadlineTimer: TTimer;
    EngineSession: Integer; { the shared session's number for this dictation, or zero }
    SpanStart: Integer; { UTF-8 characters, as in TSpellMemo.SelStart }
    HeardReady: Boolean;
    ShownListening: Boolean;
    ShownStatus: String;
    Function GetListening: Boolean;
    Function GetStatusText: String;
    Procedure SetMemo(NewMemo: TSpellMemo);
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
    Procedure Notification(AComponent: TComponent; Operation: TOperation); Override;
  Public
    Constructor Create(TheOwner: TComponent); Override;
    Destructor Destroy; Override;
    /// Starts dictating at the caret, or asks for the last words and stops. Starting ends dictation in any other memo.
    Procedure Toggle;
    /// Keeps the text shown and ends at once. Later results are ignored.
    Procedure StopAndKeep;
    Property Memo: TSpellMemo Read FMemo Write SetMemo;
    /// True from the start command until the session ends, including while the model loads and the last words arrive.
    Property Listening: Boolean Read GetListening;
    /// What dictation is doing, or why it last ended. Empty when there is nothing to report.
    Property StatusText: String Read GetStatusText;
    /// Listening or StatusText has changed. The handler must not free the controller.
    Property OnStateChanged: TNotifyEvent Read FOnStateChanged Write FOnStateChanged;
  End;

/// Shows the same command text and status in every window. The status is also the label's hint, in case it is cut off.
Procedure ShowDictationState(Controller: TSpeechMemoController; DictateAction: TAction; StatusLabel: TLabel);

Implementation

Uses
  SysUtils, LazUTF8, SpeechEngine, SpeechSession, SpeechConfig, WorkflowLog;

Const
  DeadlineIntervalMs = 200;
  CommandHint = 'Speak instead of typing. Recognition is on this computer only.';
  ReadOnlyMessage = 'This text cannot be changed, so there is nowhere to dictate.';

Var
  SharedSpeech: TSpeechSession = Nil; { made by the first dictation; keeps the model until the IDE closes }
  ActiveController: TSpeechMemoController = Nil;
  { Each dictation numbers its own sessions from one, so two controllers would clash in the shared session. }
  LastEngineSession: Integer = 0;

Procedure ShowDictationState(Controller: TSpeechMemoController; DictateAction: TAction; StatusLabel: TLabel);
Begin
  If Controller.Listening Then
    DictateAction.Caption := 'Stop Dictation'
  Else
    DictateAction.Caption := 'Dictate';
  If Controller.StatusText = '' Then
    DictateAction.Hint := CommandHint
  Else
    DictateAction.Hint := Controller.StatusText;
  StatusLabel.Caption := Controller.StatusText;
  StatusLabel.Hint := Controller.StatusText;
  StatusLabel.Visible := Controller.StatusText <> '';
End;

Constructor TSpeechMemoController.Create(TheOwner: TComponent);
Begin
  Inherited Create(TheOwner);
  Dictation := TSpeechDictation.Create;
  DeadlineTimer := TTimer.Create(Nil);
  DeadlineTimer.Enabled := False;
  DeadlineTimer.Interval := DeadlineIntervalMs;
  DeadlineTimer.OnTimer := @DeadlineTimerTimer;
End;

Destructor TSpeechMemoController.Destroy;
Begin
  FOnStateChanged := Nil;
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

Function TSpeechMemoController.GetStatusText: String;
Begin
  Result := Dictation.StatusText;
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
      ApplyStep(Dictation.Stop(GetTickCount64));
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
  If (ShownListening = Listening) And (ShownStatus = StatusText) Then
    Exit;
  ShownListening := Listening;
  ShownStatus := StatusText;
  If Assigned(FOnStateChanged) Then
    FOnStateChanged(Self);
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
End;

Finalization

FreeAndNil(SharedSpeech);

End.
