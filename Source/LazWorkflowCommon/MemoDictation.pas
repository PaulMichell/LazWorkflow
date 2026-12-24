Unit MemoDictation;

{ Connection point for the optional speech package (c) 2026 Michell Computing.

  The windows use this unit only. It knows no speech engine, so they compile and run without the speech package. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, ActnList, StdCtrls, SpellMemo;

Type
  { Dictates into one memo. A window owns it, but creates it with CreateMemoDictation and frees it, so that the designer
    never streams it. Main thread only. }
  TMemoDictation = Class(TComponent)
  Private
    FOnStateChanged: TNotifyEvent;
  Protected
    Function GetListening: Boolean; Virtual; Abstract;
    Function GetMemo: TSpellMemo; Virtual; Abstract;
    Function GetStatusText: String; Virtual; Abstract;
    Procedure SetMemo(NewMemo: TSpellMemo); Virtual; Abstract;
  Public
    /// Starts dictating at the caret, or asks for the last words and stops. Starting ends dictation in any other memo.
    Procedure Toggle; Virtual; Abstract;
    /// Keeps the text shown and ends at once. Later results are ignored.
    Procedure StopAndKeep; Virtual; Abstract;
    Property Memo: TSpellMemo Read GetMemo Write SetMemo;
    /// True from the start command until the session ends, including while the model loads and the last words arrive.
    Property Listening: Boolean Read GetListening;
    /// What dictation is doing, or why it last ended. Empty when there is nothing to report.
    Property StatusText: String Read GetStatusText;
    /// Listening or StatusText has changed. The handler must not free the controller.
    Property OnStateChanged: TNotifyEvent Read FOnStateChanged Write FOnStateChanged;
  End;

  TMemoDictationClass = Class Of TMemoDictation;

/// Called from the speech package's Initialization. A second class replaces the first.
Procedure RegisterMemoDictation(DictationClass: TMemoDictationClass);
/// The caller frees the result. Nil when the speech package is not installed, which is not an error.
Function CreateMemoDictation(Memo: TSpellMemo; StateChanged: TNotifyEvent): TMemoDictation;
/// Shows the same command text and status in every window. The status is also the label's hint, in case it is cut off.
/// Without a controller the command and the label are hidden.
Procedure ShowDictationState(Controller: TMemoDictation; DictateAction: TAction; StatusLabel: TLabel);

Implementation

Const
  CommandHint = 'Speak instead of typing. Recognition is on this computer only.';

Var
  RegisteredClass: TMemoDictationClass = Nil;

Procedure RegisterMemoDictation(DictationClass: TMemoDictationClass);
Begin
  RegisteredClass := DictationClass;
End;

Function CreateMemoDictation(Memo: TSpellMemo; StateChanged: TNotifyEvent): TMemoDictation;
Begin
  Result := Nil;
  If Not Assigned(RegisteredClass) Then
    Exit;
  Result := RegisteredClass.Create(Nil);
  Result.Memo := Memo;
  Result.OnStateChanged := StateChanged;
End;

Procedure ShowDictationState(Controller: TMemoDictation; DictateAction: TAction; StatusLabel: TLabel);
Var
  StatusText: String;
Begin
  DictateAction.Visible := Assigned(Controller);
  StatusText := '';
  If Assigned(Controller) Then
    StatusText := Controller.StatusText;
  If Assigned(Controller) And Controller.Listening Then
    DictateAction.Caption := 'Stop Dictation'
  Else
    DictateAction.Caption := 'Dictate';
  If StatusText = '' Then
    DictateAction.Hint := CommandHint
  Else
    DictateAction.Hint := StatusText;
  StatusLabel.Caption := StatusText;
  StatusLabel.Hint := StatusText;
  StatusLabel.Visible := StatusText <> '';
End;

End.
