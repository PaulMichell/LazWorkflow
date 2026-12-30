Unit RegLazWorkflowSpeech;

{ Designer registration for the optional speech package, and its step in building the IDE on macOS (c) 2026 Michell Computing. }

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
  {$IFDEF DARWIN}
  System.UITypes, LazIDEIntf, IDEOptionsIntf, WorkflowLog, MicrophoneUsage, SpeechPermission,
  {$ENDIF}
  SpeechSettingsFrame, SpeechMemoController;

{$IFDEF DARWIN}
Type
  TMicrophoneUsageStep = Class
    Function LazarusBuilding(Sender: TObject): TModalResult;
  End;

Var
  MicrophoneUsageStep: TMicrophoneUsageStep = Nil;

{ Dictation is optional, so a failure here never stops the build. Dictate then stays disabled and gives the reason. }
Function TMicrophoneUsageStep.LazarusBuilding(Sender: TObject): TModalResult;
Var
  BundleFolder: String;
Begin
  Result := mrOK;
  Try
    If Not Assigned(IDEEnvironmentOptions) Then
      Exit;
    BundleFolder := IncludeTrailingPathDelimiter(IDEEnvironmentOptions.GetParsedLazarusDirectory) + 'lazarus.app';
    If MaintainMicrophoneUsage(BundleFolder) Then
      WorkflowLogger.Info('Speech', 'Added ' + MicrophoneUsageKey + ' to ' + BundleFolder);
  Except
    On Error: Exception Do
      WorkflowLogger.Error('Speech', Error.Message);
  End;
End;
{$ENDIF}

Procedure Register;
Begin
  RegisterNoIcon([TSpeechSettingsFrame]);
  {$IFDEF DARWIN}
  MissingUsageTextAdvice := 'Choose Tools, Build Lazarus, which adds it. Then start Lazarus again.';
  If Assigned(LazarusIDE) And Not Assigned(MicrophoneUsageStep) Then
    Begin
      MicrophoneUsageStep := TMicrophoneUsageStep.Create;
      LazarusIDE.AddHandlerOnLazarusBuilding(@MicrophoneUsageStep.LazarusBuilding);
    End;
  {$ENDIF}
End;

{$IFDEF DARWIN}
Finalization

If Assigned(LazarusIDE) And Assigned(MicrophoneUsageStep) Then
  LazarusIDE.RemoveHandlerOnLazarusBuilding(@MicrophoneUsageStep.LazarusBuilding);
FreeAndNil(MicrophoneUsageStep);
{$ENDIF}

End.
