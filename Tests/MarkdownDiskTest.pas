#!/usr/bin/env instantfpc
Program MarkdownDiskTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  Classes, SysUtils, AssistantMarkdownDisk;

Procedure Check(Condition: Boolean; Const Description: String);
Begin
  If Not Condition Then
    Raise Exception.Create(Description);
  WriteLn('PASS ', Description);
End;

Var
  Local, External: TStringList;
  Path: String;
  Baseline, OtherBytes: RawByteString;
  OriginalAge: LongInt;
Begin
  ForceDirectories('Temporary');
  Path := GetTempFileName('Temporary', 'md');
  Local := TStringList.Create;
  External := TStringList.Create;
  Try
    External.Text := 'first';
    External.SaveToFile(Path);
    Baseline := ReadMarkdownBytes(Path);
    OriginalAge := FileAge(Path);
    Local.Text := 'draft';
    Check(MarkdownDiskState(Path, Baseline) = mdsUnchanged, 'unchanged disk skips prompt');
    External.Text := 'other';
    External.SaveToFile(Path);
    Check(MarkdownDiskState(Path, Baseline) = mdsChanged, 'immediate external edit');
    Check(FileSetDate(Path, OriginalAge) = 0, 'restore timestamp');
    OtherBytes := ReadMarkdownBytes(Path);
    Check((FileAge(Path) = OriginalAge) And (MarkdownDiskState(Path, Baseline) = mdsChanged), 'same timestamp and size');
    Check((Local[0] = 'draft') And (ReadMarkdownBytes(Path) = OtherBytes) And (Baseline <> OtherBytes), 'declining write preserves both versions');
    SaveMarkdownBytes(Path, Local, Baseline);
    Check((Baseline <> OtherBytes) And (MarkdownDiskState(Path, Baseline) = mdsUnchanged), 'save updates baseline');
    Check(DeleteFile(Path) And (MarkdownDiskState(Path, Baseline) = mdsMissing), 'deletion requires confirmation');
    Check(Not FileExists(Path) And (Local[0] = 'draft'), 'declining recreation leaves draft intact');
    SaveMarkdownBytes(Path, Local, Baseline);
    Check(MarkdownDiskState(Path, Baseline) = mdsUnchanged, 'explicit recreation');
  Finally
    External.Free;
    Local.Free;
    DeleteFile(Path);
  End;
End.
