Unit RegLazWorkflowCommon;

{ Designer registration for shared LazWorkflow controls (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils;

Procedure Register;

Implementation

{ SpeechMemoController registers dictation. MemoDictation is used only so that the package compiles it for the packages that need it. }
Uses
  LazIDEIntf, StatusFooterFrame, SpellCheckerSettingsFrame, SpellCheckerConfig, SpeechSettingsFrame, MemoDictation, SpeechMemoController,
  WorkflowLog;

Procedure Register;
Begin
  { TSpellMemo is registered by SpellingControls. Do not register it here. }
  RegisterNoIcon([TStatusFooterFrame, TSpellCheckerSettingsFrame, TSpeechSettingsFrame]);
  If Assigned(LazarusIDE) Then
    InitializeSpellCheckerStorage(LazarusIDE.GetPrimaryConfigPath);
  { Start Hunspell as soon as the IDE loads this package so first form open does not wait. }
  If Assigned(WorkflowSpellConfig) Then
    Begin
      WorkflowSpellConfig.EnsurePreloaded;
      If Assigned(WorkflowLogger) Then
        WorkflowLogger.Info('Spell', 'Preloading spell engine in the background');
    End;
End;

End.
