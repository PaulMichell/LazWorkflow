Unit AssistantMarkdownDisk;

{ Byte snapshots for Markdown save conflict detection (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes;

Type
  TMarkdownDiskState = (mdsUnchanged, mdsChanged, mdsMissing);

Function ReadMarkdownBytes(Const Path: String): RawByteString;
Function MarkdownDiskState(Const Path: String; Const Baseline: RawByteString): TMarkdownDiskState;
Procedure SaveMarkdownBytes(Const Path: String; Lines: TStrings; Var Baseline: RawByteString);

Implementation

Uses
  SysUtils, SafeFileAccess;

Function ReadMarkdownBytes(Const Path: String): RawByteString;
Var
  Input: TFileStream;
Begin
  Input := TFileStream.Create(Path, fmOpenRead Or fmShareDenyNone);
  Try
    SetLength(Result, Input.Size);
    If Length(Result) > 0 Then
      Input.ReadBuffer(Result[1], Length(Result));
  Finally
    Input.Free;
  End;
End;

Function MarkdownDiskState(Const Path: String; Const Baseline: RawByteString): TMarkdownDiskState;
Begin
  If Not FileExists(Path) Then
    Exit(mdsMissing);
  If ReadMarkdownBytes(Path) = Baseline Then
    Result := mdsUnchanged
  Else
    Result := mdsChanged;
End;

Procedure SaveMarkdownBytes(Const Path: String; Lines: TStrings; Var Baseline: RawByteString);
Begin
  Baseline := SaveDocumentLines(Path, Lines);
End;

End.
