#!/usr/bin/env instantfpc
Program WorkflowSettingsLockTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

{ Run with instantfpc -B -dTEST_PRIVATE_SAVE and the Tests/, workflow common and LazUtils unit paths. }

Uses
  {$IFDEF UNIX}cthreads, BaseUnix, Unix,{$ENDIF}
  Classes, SysUtils, Process, fpjson, SafeFileAccess, WorkflowSettings, FileFailureFixtures;

Procedure Check(Condition: Boolean; Const Description: String);
Begin
  If Not Condition Then
    Raise Exception.Create(Description);
End;

Function ReadBytes(Const Path: String): String;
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

{ Signal only after a genuine failed lock attempt. The parent owns the
  lock until both children have signalled. }
Procedure SignalContention;
Var
  Marker: TFileStream;
Begin
  OnSettingsLockBusy := Nil;
  Marker := TFileStream.Create(WorkflowSettingsPath + '.' + ParamStr(2), fmCreate);
  Marker.Free;
End;

Procedure WriteSeries(Const SectionName: String);
Var
  Section: TJSONObject;
  Index: Integer;
  ErrorText: String;
Begin
  SetWorkflowSettingsDirectory(ParamStr(1));
  Section := TJSONObject.Create;
  Try
    OnSettingsLockBusy := @SignalContention;
    For Index := 1 To 30 Do
      Begin
        Section.Integers['revision'] := Index;
        If Not WriteWorkflowSection(SectionName, Section, ErrorText) Then
          Raise Exception.Create(ErrorText);
      End;
  Finally
    Section.Free;
  End;
End;

Procedure StartWriter(Child: TProcess; Const Directory, SectionName: String);
Begin
  Child.Executable := ExpandFileName(ParamStr(0));
  Child.Parameters.Add(Directory);
  Child.Parameters.Add(SectionName);
  Child.Execute;
End;

Procedure VerifyWriter(Child: TProcess; Const SectionName: String);
Var
  Section: TJSONObject;
Begin
  Check(Child.WaitOnExit(10000), 'writer stalled');
  Check(Child.ExitStatus = 0, 'writer failed');
  Section := ReadWorkflowSection(SectionName);
  Try
    Check(Assigned(Section) And (Section.Get('revision', 0) = 30), 'lost section ' + SectionName);
  Finally
    Section.Free;
  End;
End;

Procedure RunTest;
Var
  Identifier: TGUID;
  Path, Directory, Original, ErrorText: String;
  Section: TJSONObject;
  First, Second: TProcess;
  Holder: TFileStream;
  Started: QWord;
Begin
  Check(CreateGUID(Identifier) = 0, 'GUID');
  Directory := ExpandFileName('Temporary' + DirectorySeparator + GUIDToString(Identifier));
  SetWorkflowSettingsDirectory(Directory);
  Path := WorkflowSettingsPath;
  First := TProcess.Create(Nil);
  Second := TProcess.Create(Nil);
  Section := TJSONObject.Create(['value', 1]);
  Try
    CheckSettingsFailures;
    Check(WriteWorkflowSection('seed', Section, ErrorText), 'initial write');
    SaveFailure := sfWrite;
    Try
      Check(Not WriteWorkflowSection('failed', Section, ErrorText), 'failure injection');
    Finally
      SaveFailure := sfNone;
    End;
    Check(WriteWorkflowSection('retry', Section, ErrorText), 'failed writer retained lock');
    WriteLn('PASS failed writer releases lock');
    Original := ReadBytes(Path);
    Holder := TFileStream.Create(Path + '.lock', fmOpenReadWrite Or fmShareExclusive);
    Try
      {$IFDEF UNIX}
      Check(fpFcntl(Holder.Handle, F_SETFD, 1) = 0, 'close lock on exec');
      Check(fpFlock(Holder.Handle, LOCK_EX Or LOCK_NB) = 0, 'hold lock');
      {$ENDIF}
      Started := GetTickCount64;
      Check(Not WriteWorkflowSection('blocked', Section, ErrorText), 'unexpected success');
      Check((Pos('busy', ErrorText) > 0) And (GetTickCount64 - Started < 5000), 'expected bounded busy error: ' + ErrorText);
      Check(ReadBytes(Path) = Original, 'timeout changed file');
      WriteLn('PASS timeout preserves bytes');
      StartWriter(First, Directory, 'first');
      StartWriter(Second, Directory, 'second');
      Started := GetTickCount64;
      While Not (FileExists(Path + '.first') And FileExists(Path + '.second')) Do
        Begin
          Check(GetTickCount64 - Started < 1500, 'both writers must encounter the held lock');
          Sleep(10);
        End;
      Check(First.Running And Second.Running And (ReadBytes(Path) = Original), 'writers bypassed lock');
    Finally
      {$IFDEF UNIX}
      fpFlock(Holder.Handle, LOCK_UN);
      {$ENDIF}
      Holder.Free;
    End;
    VerifyWriter(First, 'first');
    VerifyWriter(Second, 'second');
    WriteLn('PASS both processes retained final sections');
  Finally
    Section.Free;
    First.Free;
    Second.Free;
    DeleteFile(Path + '.first');
    DeleteFile(Path + '.second');
    DeleteFile(Path + '.lock');
    DeleteFile(Path);
    RemoveDir(Directory);
  End;
End;

Begin
  If ParamCount = 2 Then
    WriteSeries(ParamStr(2))
  Else
    RunTest;
End.
