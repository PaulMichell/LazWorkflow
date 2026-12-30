Program SpeechPermissionTest;

{ The microphone permission and the build step that maintains the usage text (c) 2026 Michell Computing.

  Opens no microphone and asks the user nothing. The property lists are its own, in a scratch folder. The build step is also run
  on a bundle that is given as an argument. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Classes, SysUtils, SpeechPermission, MicrophoneUsage;

Const
  Before = '<?xml version="1.0" encoding="UTF-8"?>'#10'<plist version="1.0">'#10'<dict>'#10#9'<key>Types</key>'#10#9'<array>'#10#9#9'<dict>'#10 +
    #9#9#9'<key>Role</key>'#10#9#9#9'<string>Editor</string>'#10#9#9'</dict>'#10#9'</array>'#10#9'<key>Name</key>'#10#9'<string>Läzarus</string>'#10;
  After = '</dict>'#10'</plist>'#10;

Var
  FailureCount: Integer = 0;
  Scratch: String;

Procedure Check(Const Note: String; Passed: Boolean);
Begin
  If Passed Then
    WriteLn('ok   ', Note)
  Else
    Begin
      WriteLn('FAIL ', Note);
      Inc(FailureCount);
    End;
End;

Function ReadText(Const FileName: String): String;
Var
  Stream: TStringStream;
Begin
  Stream := TStringStream.Create('');
  Try
    Stream.LoadFromFile(FileName);
    Result := Stream.DataString;
  Finally
    Stream.Free;
  End;
End;

Procedure WriteText(Const FileName, Text: String);
Var
  Stream: TStringStream;
Begin
  Stream := TStringStream.Create(Text);
  Try
    Stream.SaveToFile(FileName);
  Finally
    Stream.Free;
  End;
End;

Procedure TestRefusals;
Var
  Permission: TMicrophonePermission;
Begin
  Check('allowed and undecided may open the microphone', (MicrophoneRefusal(mpAllowed) = '') And (MicrophoneRefusal(mpUndecided) = ''));
  Check('denied names System Settings', Pos('System Settings', MicrophoneRefusal(mpDenied)) > 0);
  Check('restricted names System Settings', Pos('System Settings', MicrophoneRefusal(mpRestricted)) > 0);
  Check('a missing text is named', Pos(MicrophoneUsageKey, MicrophoneRefusal(mpNoUsageText)) > 0);
  MissingUsageTextAdvice := 'Do this.';
  Check('with the advice of the program', MicrophoneRefusal(mpNoUsageText).EndsWith(' Do this.'));
  Permission := MicrophonePermission;
  WriteLn('     the state here is ', Permission);
  { This program has no bundle. }
  Check('a program without a bundle needs no text', Permission <> mpNoUsageText);
  {$IFNDEF DARWIN}
  Check('only macOS has a check', Permission = mpAllowed);
  {$ENDIF}
End;

Function MaintainFailure(Const BundleFolder: String): String;
Begin
  Result := '';
  Try
    MaintainMicrophoneUsage(BundleFolder);
  Except
    On Error: EMicrophoneUsage Do
      Result := Error.Message;
  End;
End;

Procedure TestBuildStep;
Var
  Contents, FileName, Added: String;
Begin
  Contents := Scratch + 'Contents' + PathDelim;
  FileName := Contents + 'Info.plist';
  ForceDirectories(Contents);
  Check('a bundle without the file is reported', Pos('Info.plist', MaintainFailure(Scratch)) > 0);
  WriteText(FileName, Before + After);
  Check('the text is added', MaintainMicrophoneUsage(Scratch));
  Added := ReadText(FileName);
  Check('at the end of the outermost dictionary, and nothing else changes', Added = Before + #9'<key>' + MicrophoneUsageKey + '</key>'#10#9'<string>' +
    MicrophoneUsageText + '</string>'#10 + After);
  Check('a second run changes nothing', (Not MaintainMicrophoneUsage(Scratch)) And (ReadText(FileName) = Added));
  WriteText(FileName, Before + #9'<key>' + MicrophoneUsageKey + '</key>'#10#9'<string>Mine</string>'#10 + After);
  Check('another text is kept', (Not MaintainMicrophoneUsage(Scratch)) And (Pos('Mine', ReadText(FileName)) > 0));

  WriteText(FileName, 'bplist00');
  Check('a file of another kind is refused', Pos('not an XML', MaintainFailure(Scratch)) > 0);
  Check('and kept', ReadText(FileName) = 'bplist00');
  WriteText(FileName, Before + After);
  CreateDir(Contents + '_CodeSignature');
  Check('a signed bundle is refused', Pos('signed', MaintainFailure(Scratch)) > 0);
  Check('and kept too', ReadText(FileName) = Before + After);
  RemoveDir(Contents + '_CodeSignature');
  DeleteFile(FileName);
  Check('no other file is left', RemoveDir(Contents));
End;

Var
  Guid: TGuid;
Begin
  CreateGUID(Guid);
  Scratch := IncludeTrailingPathDelimiter(GetTempDir) + 'laz-speech-permission-' + GUIDToString(Guid) + PathDelim;
  TestRefusals;
  TestBuildStep;
  RemoveDir(Scratch);
  If ParamStr(1) <> '' Then
    WriteLn('     changed ', ParamStr(1), ': ', MaintainMicrophoneUsage(ParamStr(1)));
  If FailureCount > 0 Then
    Begin
      WriteLn(FailureCount, ' failures');
      Halt(1);
    End;
  WriteLn('ok   speech permission');
End.
