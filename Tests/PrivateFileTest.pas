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
