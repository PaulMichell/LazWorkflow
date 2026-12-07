#!/usr/bin/env instantfpc
Program CreatePackageTargetFixture;

{ Create a new disposable workspace for Tests/CodexPackageFixture.pas.
  (c) 2026 Michell Computing.

  instantfpc Tests/CreatePackageTargetFixture.pas /tmp/package-target-check
  Refuses to overwrite an existing directory. Does not configure accounts or IDEs.
  The disposable test command is instantfpc with argument RunTests.pas. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  Classes, SysUtils;

{$I ../Source/LazAssistantTools/AssistantBenchmarkFixture.inc}

Begin
  If ParamCount <> 1 Then
    Begin
      WriteLn(StdErr, 'Usage: instantfpc Tests/CreatePackageTargetFixture.pas <new-directory>');
      Halt(2);
    End;
  Try
    CreateFixture(ExpandFileName(ParamStr(1)));
    WriteLn(ExpandFileName(ParamStr(1)));
  Except
    On E: Exception Do
      Begin
        WriteLn(StdErr, E.Message);
        Halt(1);
      End;
  End;
End.
