Unit RegLazWorkflowSpeech;

{ Designer registration for the optional speech package (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils;

Procedure Register;

Implementation

{ SpeechMemoController and SpeechSettingsFrame each register themselves with MemoDictation when the package loads. }
Uses
  SpeechSettingsFrame, SpeechMemoController;

Procedure Register;
Begin
  RegisterNoIcon([TSpeechSettingsFrame]);
End;

End.
