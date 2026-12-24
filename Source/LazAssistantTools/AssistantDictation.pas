Unit AssistantDictation;

{ Dictation into the project assistant's prompt (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  ProjectAssistantForm;

Procedure Seam_PrepareDictation(Form: TProjectAssistantForm);
Procedure Seam_DictateActionExecute(Form: TProjectAssistantForm);
Procedure Seam_DictationStateChanged(Form: TProjectAssistantForm);
/// Before a send, and when the window is hidden. The text shown stays, and later results are ignored.
Procedure Seam_KeepDictation(Form: TProjectAssistantForm);
Procedure Seam_ReleaseDictation(Form: TProjectAssistantForm);

Implementation

Uses
  SysUtils, SpeechMemoController;

Procedure Seam_PrepareDictation(Form: TProjectAssistantForm);
Begin
  If Assigned(Form.Dictation) Or Not Assigned(Form.InputMemo) Then
    Exit;
  Form.Dictation := TSpeechMemoController.Create(Nil);
  Form.Dictation.Memo := Form.InputMemo;
  Form.Dictation.OnStateChanged := @Form.DictationStateChanged;
  Seam_DictationStateChanged(Form);
End;

Procedure Seam_DictateActionExecute(Form: TProjectAssistantForm);
Begin
  If Not Assigned(Form.Dictation) Then
    Exit;
  Form.Dictation.Toggle;
  { The next key goes to the prompt, not to the button. }
  If Form.Visible And Form.InputMemo.CanFocus Then
    Form.InputMemo.SetFocus;
End;

Procedure Seam_DictationStateChanged(Form: TProjectAssistantForm);
Begin
  ShowDictationState(Form.Dictation, Form.DictateAction, Form.DictationStatusLabel);
End;

Procedure Seam_KeepDictation(Form: TProjectAssistantForm);
Begin
  If Assigned(Form.Dictation) Then
    Form.Dictation.StopAndKeep;
End;

Procedure Seam_ReleaseDictation(Form: TProjectAssistantForm);
Begin
  FreeAndNil(Form.Dictation);
End;

End.
