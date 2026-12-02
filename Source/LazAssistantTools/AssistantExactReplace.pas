Unit AssistantExactReplace;

{ Exact buffer replacement and the native read-revision store (c) 2026 Michell Computing.

  ApplyExactReplace is the one matcher. The broker and the native tools both call it,
  so a repeated old_text fails with the broker's sentence and changes nothing.
  Native revisions are the text last read for a path. They are not a second wording. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Const
  { Same ceiling as the broker's MaxBufferBytes. A larger replacement is refused before any write. }
  ExactReplaceMaxBytes = 1048576;
  StaleBufferRevisionMessage = 'Stale buffer revision; read the buffer again before using this request.';
  SnapshotBudgetMessage = 'Snapshot budget exhausted.';
  EditorOwnsPathMessage = 'An editor buffer already owns this path; use its revision tools.';
  DestinationExistsMessage = 'Destination already exists; new-file creation never overwrites.';
  FileWrittenProjectNotUpdatedMessage = 'The file was written and the project was not updated.';

/// Exact match. Fails with Updated unused when old_text is missing or is not unique and ReplaceAll is false.
Function ApplyExactReplace(Const Source, OldText, NewText: String; ReplaceAll: Boolean;
  Out Updated, ErrorText: String): Boolean;
/// Records the full text last read for Path and returns its revision. Empty when Path is empty, the text
/// exceeds ExactReplaceMaxBytes, or the session snapshot budget is exhausted.
Function RememberNativeRead(Const Path, Text: String): String;
/// True when Revision is the revision last issued for Path and CurrentText is still that text.
Function NativeRevisionCurrent(Const Path, Revision, CurrentText: String; Out ErrorText: String): Boolean;
/// write_file gate. An empty revision may create a path that is neither on disk nor open. Anything else
/// must match the text last read. Does not write.
Function AcceptNativeWrite(Const Path, Revision, CurrentText: String; Exists, EditorOpen: Boolean;
  Out ErrorText: String): Boolean;
/// replace_in_file gate. Checks the revision, then ApplyExactReplace. On failure Updated is empty and the
/// caller must not write.
Function PrepareNativeReplace(Const Path, Revision, CurrentText, OldText, NewText: String; ReplaceAll: Boolean;
  Out Updated, ErrorText: String): Boolean;
/// Registration was requested and failed after the unit was written. Returns false. Does not delete WrittenPath.
Function FailWriteFileProjectRegistration(Const WrittenPath, Reason: String; Out ErrorText: String): Boolean;
/// Keeps the exact tool result for Path and Revision. A later read does not remove it. No-op when the
/// snapshot budget cannot hold it; the caller then keeps the original result.
Procedure RememberObservedRead(Const Path, Revision, Observed: String);
/// Text originally returned for this path and revision, including after a later edit or a later read.
/// False when that snapshot was not retained. Does not read the current file.
Function NativeObservedRead(Const Path, Revision: String; Out Observed: String): Boolean;
/// Pointer for a completed read result at least 1500 characters. False when the snapshot cannot
/// return that exact text. Smaller results and unrecoverable results stay intact.
Function ConciseRecoverableRead(Const ResultText: String; Out PointerText: String): Boolean;
/// Drops the session snapshots. A test uses this so one process can start from an empty store.
Procedure ResetNativeReads;

Implementation

Uses
  SysUtils;

Const
  ExactReplaceMaxSnapshotBytes = 8388608;
  RecoverableReadMinChars = 1500;

Type
  TNativeSnapshot = Record
    Path, Text, Revision: String;
  End;

Var
  NativeSnapshots: Array Of TNativeSnapshot;
  { Issued reads. A later read retires the edit gate but does not drop the earlier text. }
  NativeObserved: Array Of TNativeSnapshot;
  NativeRevisionCounter: Integer;

Function ApplyExactReplace(Const Source, OldText, NewText: String; ReplaceAll: Boolean;
  Out Updated, ErrorText: String): Boolean;
Var
  Count, P: Integer;
Begin
  Result := False;
  Updated := '';
  ErrorText := '';
  If OldText = '' Then
    Begin
      ErrorText := 'old_text must not be empty.';
      Exit;
    End;
  Count := 0;
  P := 1;
  While P <= Length(Source) - Length(OldText) + 1 Do
    If Copy(Source, P, Length(OldText)) = OldText Then
      Begin
        Inc(Count);
        Inc(P, Length(OldText));
        If (Count > 1) And Not ReplaceAll Then
          Begin
            ErrorText := 'old_text occurs more than once; set replace_all to replace every match.';
            Exit;
          End;
      End
    Else
      Inc(P);
  If Count = 0 Then
    Begin
      ErrorText := 'old_text not found in the buffer.';
      Exit;
    End;
  If ReplaceAll Then
    Updated := StringReplace(Source, OldText, NewText, [rfReplaceAll])
  Else
    Begin
      P := Pos(OldText, Source);
      Updated := Copy(Source, 1, P - 1) + NewText + Copy(Source, P + Length(OldText), MaxInt);
    End;
  If Length(Updated) > ExactReplaceMaxBytes Then
    Begin
      Updated := '';
      ErrorText := 'Replacement exceeds the buffer limit.';
      Exit;
    End;
  Result := True;
End;

Function RememberNativeRead(Const Path, Text: String): String;
Var
  I, Index, Bytes: Integer;
Begin
  Result := '';
  If (Path = '') Or (Length(Text) > ExactReplaceMaxBytes) Then Exit;
  Index := -1;
  Bytes := 0;
  For I := 0 To High(NativeSnapshots) Do
    If NativeSnapshots[I].Path = Path Then
      Index := I
    Else
      Inc(Bytes, Length(NativeSnapshots[I].Text));
  If Bytes + Length(Text) > ExactReplaceMaxSnapshotBytes Then Exit;
  If Index < 0 Then
    Begin
      Index := Length(NativeSnapshots);
      SetLength(NativeSnapshots, Index + 1);
    End;
  Inc(NativeRevisionCounter);
  Result := 'native:' + IntToStr(NativeRevisionCounter);
  NativeSnapshots[Index].Path := Path;
  NativeSnapshots[Index].Text := Text;
  NativeSnapshots[Index].Revision := Result;
End;

Function NativeRevisionCurrent(Const Path, Revision, CurrentText: String; Out ErrorText: String): Boolean;
Var
  I, Index: Integer;
Begin
  Result := False;
  ErrorText := StaleBufferRevisionMessage;
  Index := -1;
  For I := 0 To High(NativeSnapshots) Do
    If (Revision <> '') And (NativeSnapshots[I].Path = Path) And (NativeSnapshots[I].Revision = Revision) Then
      Index := I;
  If (Index < 0) Or (NativeSnapshots[Index].Text <> CurrentText) Then Exit;
  ErrorText := '';
  Result := True;
End;

Function AcceptNativeWrite(Const Path, Revision, CurrentText: String; Exists, EditorOpen: Boolean;
  Out ErrorText: String): Boolean;
Begin
  Result := False;
  ErrorText := '';
  { Same fork as the broker: an empty revision is the create path, never an overwrite. }
  If Revision = '' Then
    Begin
      If EditorOpen Then
        ErrorText := EditorOwnsPathMessage
      Else If Exists Then
        ErrorText := DestinationExistsMessage
      Else
        Result := True;
      Exit;
    End;
  Result := NativeRevisionCurrent(Path, Revision, CurrentText, ErrorText);
End;

Function PrepareNativeReplace(Const Path, Revision, CurrentText, OldText, NewText: String; ReplaceAll: Boolean;
  Out Updated, ErrorText: String): Boolean;
Begin
  Result := False;
  Updated := '';
  ErrorText := '';
  If Not NativeRevisionCurrent(Path, Revision, CurrentText, ErrorText) Then Exit;
  Result := ApplyExactReplace(CurrentText, OldText, NewText, ReplaceAll, Updated, ErrorText);
  If Not Result Then Updated := '';
End;

Function FailWriteFileProjectRegistration(Const WrittenPath, Reason: String; Out ErrorText: String): Boolean;
Begin
  Result := False;
  ErrorText := FileWrittenProjectNotUpdatedMessage;
  If Trim(Reason) <> '' Then
    ErrorText := ErrorText + ' ' + Trim(Reason);
  { WrittenPath is the unit already saved. This failure must not remove it. }
  If Trim(WrittenPath) <> '' Then
    ErrorText := ErrorText + ' (' + Trim(WrittenPath) + ' remains on disk.)';
End;

Function ObservedBytes: Integer;
Var
  I: Integer;
Begin
  Result := 0;
  For I := 0 To High(NativeObserved) Do
    Inc(Result, Length(NativeObserved[I].Text));
End;

Procedure RememberObservedRead(Const Path, Revision, Observed: String);
Var
  I, Index: Integer;
Begin
  If (Path = '') Or (Revision = '') Or (Observed = '') Then Exit;
  If Length(Observed) > ExactReplaceMaxSnapshotBytes Then Exit;
  For I := 0 To High(NativeObserved) Do
    If (NativeObserved[I].Path = Path) And (NativeObserved[I].Revision = Revision) Then
      Exit;
  While (Length(NativeObserved) > 0) And (ObservedBytes + Length(Observed) > ExactReplaceMaxSnapshotBytes) Do
    Begin
      For Index := 0 To High(NativeObserved) - 1 Do
        NativeObserved[Index] := NativeObserved[Index + 1];
      SetLength(NativeObserved, Length(NativeObserved) - 1);
    End;
  If ObservedBytes + Length(Observed) > ExactReplaceMaxSnapshotBytes Then Exit;
  Index := Length(NativeObserved);
  SetLength(NativeObserved, Index + 1);
  NativeObserved[Index].Path := Path;
  NativeObserved[Index].Revision := Revision;
  NativeObserved[Index].Text := Observed;
End;

Function NativeObservedRead(Const Path, Revision: String; Out Observed: String): Boolean;
Var
  I: Integer;
Begin
  Observed := '';
  Result := False;
  If (Path = '') Or (Revision = '') Then Exit;
  For I := 0 To High(NativeObserved) Do
    If (NativeObserved[I].Path = Path) And (NativeObserved[I].Revision = Revision) Then
      Begin
        Observed := NativeObserved[I].Text;
        Result := Observed <> '';
        Exit;
      End;
End;

Function FirstResultLine(Const ResultText: String): String;
Var
  At: Integer;
Begin
  At := Pos(#10, ResultText);
  If At < 1 Then
    Result := ResultText
  Else
    Result := Copy(ResultText, 1, At - 1);
  If (Result <> '') And (Result[Length(Result)] = #13) Then
    SetLength(Result, Length(Result) - 1);
End;

Function ConciseRecoverableRead(Const ResultText: String; Out PointerText: String): Boolean;
Var
  Header, Path, Revision, Observed: String;
  At, BodyChars: Integer;
Begin
  PointerText := '';
  Result := False;
  Header := FirstResultLine(ResultText);
  If Copy(Header, 1, 6) <> 'File: ' Then Exit;
  At := Pos('; revision ', Header);
  If At < 1 Then Exit;
  Revision := Trim(Copy(Header, At + Length('; revision '), MaxInt));
  At := Pos(' (', Header);
  If At < 8 Then Exit;
  Path := Copy(Header, 7, At - 7);
  If Not NativeObservedRead(Path, Revision, Observed) Then Exit;
  If FirstResultLine(Observed) <> Header Then Exit;
  BodyChars := Length(Observed) - Length(Header);
  If BodyChars < RecoverableReadMinChars Then Exit;
  PointerText := Header + LineEnding +
    Format('[Exact text omitted, %d characters. Recover it with read_file using this path and revision. ' +
      'The retained snapshot is the text originally read, not the file after a later edit.]',
      [BodyChars]);
  Result := True;
End;

Procedure ResetNativeReads;
Begin
  SetLength(NativeSnapshots, 0);
  SetLength(NativeObserved, 0);
End;

End.
