Unit SpeechDictation;

{ Dictation session state, text spacing and user messages, with no LCL, threads or clock (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  SysUtils;

Type
  TDictationPhase = (dpIdle, dpLoading, dpListening, dpAwaitingFinal);

  { What the host does after an event, in this order: show SpanText in the provisional span if ShowSpan, commit the span
    if CommitSpan, cancel the engine if CancelEngine. When CommitSpan is set and the dictation is still Active, the host
    opens a new span at the caret for the next segment. Showing empty text puts back the text that was selected at the
    start. An event that is stale or does not fit the phase gives an empty step and changes nothing. }
  TDictationStep = Record
    ShowSpan: Boolean;
    SpanText: String;
    CommitSpan: Boolean;
    CancelEngine: Boolean;
  End;

  { The state of one memo's dictation, used by one thread. It holds only the text of the current segment. Times are
    GetTickCount64 values passed in by the host.

    Follows PromptDictation.kt in the Android monitor, except that a session has many segments, any edit ends the session,
    and sending does not wait for the final result. The host calls KeepAndClose for both. }
  TSpeechDictation = Class
  Private
    FPhase: TDictationPhase;
    FSession: Integer;
    FMessage: String;
    SpanText: String; { the current segment as shown, with its spaces; empty until something is heard }
    FixedLength: Integer; { characters outside the span, without the selected text that it replaces }
    SpaceBefore, SpaceAfter: Boolean;
    SegmentKept: Boolean;
    Deadline: QWord; { for the final result, after Stop }
    Function GetActive: Boolean;
    Function GetStatusText: String;
    Function AcceptsResult(ResultSession: Integer): Boolean;
    Function ShowRecognised(Const Recognised: String; IsFinal: Boolean): TDictationStep;
    Function CloseSession(Const Reason: String; CancelEngine: Boolean): TDictationStep;
  Public
    /// Opens a session in the loading phase and gives its number, which every later result must carry. TextBefore and
    /// TextAfter are the memo's text on each side of the selection. Gives 0 and changes nothing if a session is open.
    Function Start(Const TextBefore, TextAfter: String): Integer;
    /// The model is loaded and the microphone is open.
    Procedure Ready(ResultSession: Integer);
    Function PartialResult(ResultSession: Integer; Const SpokenText: String): TDictationStep;
    /// Commits one segment. The session stays open. Empty text withdraws the segment's partial text.
    Function SegmentFinal(ResultSession: Integer; Const SpokenText: String): TDictationStep;
    Function SessionEnded(ResultSession: Integer): TDictationStep;
    /// Keeps partial text already shown.
    Function Failed(ResultSession: Integer; Const Reason: String): TDictationStep;
    /// The user turned dictation off. While listening, waits for the final result: the host asks the engine to finish
    /// and calls CheckDeadline until the dictation is no longer Active. While loading, closes at once. ExtraMs is how much
    /// longer than usual the final result may take.
    Function Stop(CurrentTime: QWord; ExtraMs: Integer = 0): TDictationStep;
    /// Closes the session if the final result is overdue.
    Function CheckDeadline(CurrentTime: QWord): TDictationStep;
    /// Keeps the text shown and closes at once. For an edit, a send, a host text change, or a closing form.
    Function KeepAndClose: TDictationStep;
    Property Phase: TDictationPhase Read FPhase;
    Property Active: Boolean Read GetActive;
    /// The number of the current or most recent session.
    Property Session: Integer Read FSession;
    /// Why the last session ended, or empty if there is nothing to report. Cleared by Start.
    Property Message: String Read FMessage;
    /// The phase while active, otherwise Message.
    Property StatusText: String Read GetStatusText;
  End;

Const
  { The same limit as the Android monitor. Counted in UTF-8 characters, as TSpellMemo counts them. }
  DictationTextLimit = 65536;
  DictationFinalDeadlineMs = 4000;

  { Shown to the user. Engines use these, so the same problem always has the same wording. }
  DictationLoadingMessage = 'Loading the speech model…';
  DictationListeningMessage = 'Listening…';
  DictationFinishingMessage = 'Finishing dictation…';
  DictationNoSpeechMessage = 'No speech recognised.';
  DictationTooLongMessage = 'Text is longer than 65536 characters.';
  DictationExpiredMessage = 'Dictation did not finish. Try again.';
  DictationStoppedMessage = 'Speech recognition stopped. Try again.';
  DictationFailedMessage = 'Speech recognition failed.';
  DictationMicrophoneMessage = 'The microphone could not be used.';

Implementation

Const
  NoBreakSpace = #$C2#$A0;

Function CharacterCount(Const Value: String): Integer;
Var
  Index: Integer;
Begin
  Result := 0;
  For Index := 1 To Length(Value) Do
    If (Ord(Value[Index]) And $C0) <> $80 Then
      Inc(Result);
End;

Function StartsWithSpace(Const Value: String): Boolean;
Begin
  Result := (Value <> '') And ((Value[1] <= ' ') Or (Copy(Value, 1, Length(NoBreakSpace)) = NoBreakSpace));
End;

Function EndsWithSpace(Const Value: String): Boolean;
Begin
  Result := (Value <> '') And ((Value[Length(Value)] <= ' ') Or
    (Copy(Value, Length(Value) - Length(NoBreakSpace) + 1, Length(NoBreakSpace)) = NoBreakSpace));
End;

Function TSpeechDictation.GetActive: Boolean;
Begin
  Result := FPhase <> dpIdle;
End;

Function TSpeechDictation.GetStatusText: String;
Begin
  Case FPhase Of
    dpLoading: Result := DictationLoadingMessage;
    dpListening: Result := DictationListeningMessage;
    dpAwaitingFinal: Result := DictationFinishingMessage;
  Else
    Result := FMessage;
  End;
End;

Function TSpeechDictation.AcceptsResult(ResultSession: Integer): Boolean;
Begin
  Result := (FPhase In [dpListening, dpAwaitingFinal]) And (ResultSession = FSession);
End;

Function TSpeechDictation.CloseSession(Const Reason: String; CancelEngine: Boolean): TDictationStep;
Begin
  Result := Default(TDictationStep);
  Result.CommitSpan := True;
  Result.CancelEngine := CancelEngine;
  FPhase := dpIdle;
  FMessage := Reason;
  SpanText := '';
End;

Function TSpeechDictation.ShowRecognised(Const Recognised: String; IsFinal: Boolean): TDictationStep;
Var
  Spaced: String;
Begin
  Spaced := Recognised;
  If SpaceBefore Then
    Spaced := ' ' + Spaced;
  If SpaceAfter Then
    Spaced := Spaced + ' ';
  If FixedLength + CharacterCount(Spaced) > DictationTextLimit Then
    Begin
      Result := CloseSession(DictationTooLongMessage, True);
      Result.ShowSpan := True;
      Exit;
    End;
  Result := Default(TDictationStep);
  Result.ShowSpan := True;
  Result.SpanText := Spaced;
  SpanText := Spaced;
  If Not IsFinal Then
    Exit;
  { The committed segment is now part of the text before the next one. }
  Result.CommitSpan := True;
  FixedLength := FixedLength + CharacterCount(Spaced);
  SpaceBefore := Not EndsWithSpace(Spaced);
  SegmentKept := True;
  SpanText := '';
End;

Function TSpeechDictation.Start(Const TextBefore, TextAfter: String): Integer;
Begin
  Result := 0;
  If Active Then
    Exit;
  Inc(FSession);
  FPhase := dpLoading;
  FMessage := '';
  SpanText := '';
  SegmentKept := False;
  FixedLength := CharacterCount(TextBefore) + CharacterCount(TextAfter);
  SpaceBefore := (TextBefore <> '') And Not EndsWithSpace(TextBefore);
  SpaceAfter := (TextAfter <> '') And Not StartsWithSpace(TextAfter);
  Result := FSession;
End;

Procedure TSpeechDictation.Ready(ResultSession: Integer);
Begin
  If (FPhase = dpLoading) And (ResultSession = FSession) Then
    FPhase := dpListening;
End;

Function TSpeechDictation.PartialResult(ResultSession: Integer; Const SpokenText: String): TDictationStep;
Var
  Recognised: String;
Begin
  Result := Default(TDictationStep);
  Recognised := Trim(SpokenText);
  If AcceptsResult(ResultSession) And (Recognised <> '') Then
    Result := ShowRecognised(Recognised, False);
End;

Function TSpeechDictation.SegmentFinal(ResultSession: Integer; Const SpokenText: String): TDictationStep;
Var
  Recognised: String;
Begin
  Result := Default(TDictationStep);
  If Not AcceptsResult(ResultSession) Then
    Exit;
  Recognised := Trim(SpokenText);
  If Recognised <> '' Then
    Result := ShowRecognised(Recognised, True)
  Else If SpanText <> '' Then
    Begin
      Result.ShowSpan := True;
      SpanText := '';
    End;
End;

Function TSpeechDictation.SessionEnded(ResultSession: Integer): TDictationStep;
Var
  Reason: String;
Begin
  Result := Default(TDictationStep);
  If (Not Active) Or (ResultSession <> FSession) Then
    Exit;
  Reason := '';
  If FPhase <> dpAwaitingFinal Then
    Reason := DictationStoppedMessage
  Else If (Not SegmentKept) And (SpanText = '') Then
    Reason := DictationNoSpeechMessage;
  Result := CloseSession(Reason, False);
End;

Function TSpeechDictation.Failed(ResultSession: Integer; Const Reason: String): TDictationStep;
Var
  FailureText: String;
Begin
  Result := Default(TDictationStep);
  If (Not Active) Or (ResultSession <> FSession) Then
    Exit;
  FailureText := Trim(Reason);
  If FailureText = '' Then
    FailureText := DictationFailedMessage;
  Result := CloseSession(FailureText, False);
End;

Function TSpeechDictation.Stop(CurrentTime: QWord; ExtraMs: Integer): TDictationStep;
Begin
  Result := Default(TDictationStep);
  Case FPhase Of
    dpLoading: Result := CloseSession('', True);
    dpListening:
      Begin
        FPhase := dpAwaitingFinal;
        Deadline := CurrentTime + QWord(DictationFinalDeadlineMs + ExtraMs);
      End;
  Else
    { Idle, or already stopping: a second stop does not extend the deadline. }
  End;
End;

Function TSpeechDictation.CheckDeadline(CurrentTime: QWord): TDictationStep;
Begin
  Result := Default(TDictationStep);
  If (FPhase = dpAwaitingFinal) And (CurrentTime >= Deadline) Then
    Result := CloseSession(DictationExpiredMessage, True);
End;

Function TSpeechDictation.KeepAndClose: TDictationStep;
Begin
  Result := Default(TDictationStep);
  If Active Then
    Result := CloseSession('', True);
End;

End.
