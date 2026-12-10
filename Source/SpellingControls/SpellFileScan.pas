Unit SpellFileScan;

{ Directory scan for spell dictionaries (c) 2026 Michell Computing.

  Same 0-means-found contract as the LazWorkflow scanner, implemented with
  FindFirstUTF8 so this package does not depend on LazWorkflow. Symlink-only
  entries that FindFirstUTF8 omits are not reported. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils;

Type
  TDirectoryScan = Record
    Name: String;
    Attr: LongInt;
    Active: Boolean;
    Search: TSearchRec;
  End;

Function StartDirectoryScan(Const Pattern: String; Attr: LongInt; Out Scan: TDirectoryScan): Integer;
Function AdvanceDirectoryScan(Var Scan: TDirectoryScan): Integer;
Procedure CloseDirectoryScan(Var Scan: TDirectoryScan);

Implementation

Uses
  LazFileUtils;

Function StartDirectoryScan(Const Pattern: String; Attr: LongInt; Out Scan: TDirectoryScan): Integer;
Begin
  Scan.Name := '';
  Scan.Attr := 0;
  Scan.Active := False;
  Result := FindFirstUTF8(Pattern, Attr, Scan.Search);
  If Result = 0 Then
    Begin
      Scan.Active := True;
      Scan.Name := Scan.Search.Name;
      Scan.Attr := Scan.Search.Attr;
    End;
End;

Function AdvanceDirectoryScan(Var Scan: TDirectoryScan): Integer;
Begin
  If Not Scan.Active Then
    Exit(-1);
  Result := FindNextUTF8(Scan.Search);
  If Result = 0 Then
    Begin
      Scan.Name := Scan.Search.Name;
      Scan.Attr := Scan.Search.Attr;
    End;
End;

Procedure CloseDirectoryScan(Var Scan: TDirectoryScan);
Begin
  If Scan.Active Then
    FindCloseUTF8(Scan.Search);
  Scan.Active := False;
  Scan.Name := '';
  Scan.Attr := 0;
End;

End.
