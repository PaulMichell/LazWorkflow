#!/usr/bin/env instantfpc
Program WorkflowSettingsReadTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  Classes, SysUtils, fpjson, WorkflowSettings;

Var
  Identifier: TGUID;
  Directory, Path, ErrorText, Original: String;
  Section, Other: TJSONObject;
  Lock: TFileStream;

Procedure Check(Condition: Boolean; Const Description: String);
Begin
  If Not Condition Then
    Raise Exception.Create(Description);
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

Procedure CheckRejected(Const Contents: String);
Var
  Output: TFileStream;
Begin
  Output := TFileStream.Create(Path, fmCreate);
  Try
    Output.WriteBuffer(Contents[1], Length(Contents));
  Finally
    Output.Free;
  End;
  Check(ReadWorkflowSection('other') = Nil, 'display defaults');
  Check(Not WriteWorkflowSection('new', Section, ErrorText), 'accepted invalid document');
  Check((ErrorText <> '') And (ReadBytes = Contents), 'invalid document changed or missing error');
  WriteLn('PASS rejected ', Contents);
End;

Begin
  Check(CreateGUID(Identifier) = 0, 'GUID');
  Directory := 'Temporary' + DirectorySeparator + GUIDToString(Identifier);
  SetWorkflowSettingsDirectory(Directory);
  Path := WorkflowSettingsPath;
  Section := TJSONObject.Create(['value', 42]);
  Try
    Check(WriteWorkflowSection('other', Section, ErrorText), 'initial creation');
    Original := ReadBytes;
    Lock := TFileStream.Create(Path, fmOpenReadWrite Or fmShareExclusive);
    Try
      Check(ReadWorkflowSection('other') = Nil, 'locked display defaults');
      Check(Not WriteWorkflowSection('new', Section, ErrorText), 'accepted locked file');
      Check(Pos('Cannot read', ErrorText) > 0, 'expected read error, got ' + ErrorText);
    Finally
      Lock.Free;
    End;
    Check(ReadBytes = Original, 'read failure changed bytes');
    Section.Integers['value'] := 99;
    Check(WriteWorkflowSection('new', Section, ErrorText), 'retry after unlock');
    Other := ReadWorkflowSection('other');
    Try
      Check(Assigned(Other) And (Other.Get('value', 0) = 42), 'unrelated section lost');
    Finally
      Other.Free;
    End;
    WriteLn('PASS creation, transient read failure and unrelated section');
    CheckRejected('{"other":');
    CheckRejected('[]');
    CheckRejected('{"other":{}} garbage');
  Finally
    Section.Free;
    DeleteFile(Path);
    DeleteFile(Path + '.lock');
    RemoveDir(Directory);
  End;
End.
