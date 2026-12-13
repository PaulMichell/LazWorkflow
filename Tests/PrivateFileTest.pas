#!/usr/bin/env instantfpc
Program PrivateFileTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

{ Run from the repository root with instantfpc -B -dTEST_PRIVATE_SAVE -FuSource/LazWorkflowCommon Tests/PrivateFileTest.pas }

Uses
  {$IFDEF UNIX}
  cthreads, BaseUnix,
  {$ENDIF}
  Classes, SysUtils, SafeFileAccess;

Type
  TWriter = Class(TThread)
  Public
    Body, ErrorText: String;
    Successful: Boolean;
    Procedure Execute; Override;
  End;

Var
  Directory, Path, FailureText: String;
  Identifier: TGUID;
  Failure: TSaveFailure;
  First, Second: TWriter;
  Bytes: String;
  Index: Integer;

Procedure Check(Condition: Boolean; Const Description: String);
Begin
  If Not Condition Then
    Raise Exception.Create(Description);
End;

Procedure TWriter.Execute;
Begin
  Successful := SavePrivateFile(Path, Body, ErrorText);
End;

Function ReadBytes: String;
Var
  Input: TFileStream;
Begin
  Input := TFileStream.Create(Path, fmOpenRead);
  Try
    SetLength(Result, Input.Size);
    If Result <> '' Then
      Input.ReadBuffer(Result[1], Length(Result));
  Finally
    Input.Free;
  End;
End;

Procedure CheckCleanup;
Var
  Entry: TSearchRec;
Begin
  If FindFirst(Path + '.*.tmp', faAnyFile, Entry) = 0 Then
    Begin
      FindClose(Entry);
      Raise Exception.Create('Leaked temporary file');
    End;
End;

{$IFDEF UNIX}
Procedure CheckPermissions;
Var
  Info: Stat;
  OriginalMode: Integer;
  Lines: TStringList;
Begin
  Check(fpChmod(Path, &640) = 0, 'set fixture permissions');
  Check(fpStat(Path, Info) = 0, 'stat fixture');
  OriginalMode := Info.st_mode And &777;
  Lines := TStringList.Create;
  Try
    Lines.Add('replacement');
    LastRequestedMode := -1;
    SaveDocumentLines(Path, Lines);
    Check(LastRequestedMode = OriginalMode, 'document must request original permissions');
    Check((fpStat(Path, Info) = 0) And ((Info.st_mode And &777) = OriginalMode), 'document permissions changed');
    LastRequestedMode := -1;
    Check(SavePrivateFile(Path, 'private', FailureText), 'replace private file');
    Check(LastRequestedMode = &600, 'private file must request owner-only mode');
    WriteLn('PASS original document mode and private mode 0600 requested');
    If OriginalMode <> &640 Then
      WriteLn('SKIP on-disk mode enforcement unavailable on this filesystem')
    Else
      Begin
        Check((fpStat(Path, Info) = 0) And ((Info.st_mode And &777) = &600), 'private permissions widened');
        WriteLn('PASS document mode 0640 and private mode 0600 on disk');
      End;
  Finally
    Lines.Free;
  End;
End;
{$ENDIF}

Begin
  Check(CreateGUID(Identifier) = 0, 'GUID');
  Directory := 'Temporary' + DirectorySeparator + GUIDToString(Identifier);
  Check(ForceDirectories(Directory), 'fixture directory');
  Path := Directory + DirectorySeparator + 'store';
  Try
    Check(SavePrivateFile(Path, 'original', FailureText), 'create ' + FailureText);
    Check(ReadBytes = 'original', 'initial bytes');
    For Failure := sfWrite To sfReplace Do
      Begin
        SaveFailure := Failure;
        Check(Not SavePrivateFile(Path, 'new', FailureText, 'partial'), 'expected failure');
        Check((FailureText <> '') And (ReadBytes = 'original'), 'original lost or error missing');
        CheckCleanup;
        WriteLn('PASS ', Failure);
      End;
    SaveFailure := sfNone;
    Check(SavePrivateFile(Path, 'body', FailureText, 'header'), 'replace ' + FailureText);
    Check(ReadBytes = 'headerbody', 'replacement bytes');
    {$IFDEF UNIX}
    CheckPermissions;
    {$ENDIF}
    For Index := 1 To 20 Do
      Begin
        First := TWriter.Create(True);
        Second := TWriter.Create(True);
        Try
          First.Body := StringOfChar('A', 262144);
          Second.Body := StringOfChar('B', 262144);
          First.Start;
          Second.Start;
          First.WaitFor;
          Second.WaitFor;
          Check(First.Successful And Second.Successful, First.ErrorText + Second.ErrorText);
          Bytes := ReadBytes;
          Check((Bytes = First.Body) Or (Bytes = Second.Body), 'mixed or incomplete file');
          CheckCleanup;
        Finally
          First.Free;
          Second.Free;
        End;
      End;
    WriteLn('PASS create, replace and 20 concurrent writer pairs');
  Finally
    DeleteFile(Path);
    RemoveDir(Directory);
  End;
End.
