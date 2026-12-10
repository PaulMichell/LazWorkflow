Unit RegSpellingControls;

{ Lazarus component palette registration for TSpellMemo (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Procedure Register;

Implementation

Uses
  Classes, SpellMemo;

Procedure Register;
Begin
  RegisterComponents('Spelling', [TSpellMemo]);
End;

End.
