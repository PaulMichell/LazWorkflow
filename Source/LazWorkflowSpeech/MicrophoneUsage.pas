Unit MicrophoneUsage;

{ Keeps the microphone usage text in the Info.plist of the Lazarus application bundle (c) 2026 Michell Computing.

  macOS lets no program without that text use the microphone. The file belongs to the Lazarus sources, so an update of those can take
  the text out again. RegLazWorkflowSpeech therefore calls this whenever the IDE is built. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils;

Type
  EMicrophoneUsage = Class(Exception);

Const
  MicrophoneUsageText = 'Lazarus uses the microphone to turn your speech into text when you choose Dictate. ' +
    'Speech is recognised on this computer.';

/// Adds the text to an XML property list and changes nothing else. False when a text is already there.
Function AddMicrophoneUsage(Var PropertyList: String): Boolean;
/// The same for the bundle in BundleFolder. True when the file was changed. Raises an exception when it could not be.
Function MaintainMicrophoneUsage(Const BundleFolder: String): Boolean;

Implementation

Uses
  SafeFileAccess, SpeechPermission;

Function AddMicrophoneUsage(Var PropertyList: String): Boolean;
Const
  EndOfList = '</dict>';
Var
  Position: SizeInt;
Begin
  Result := Pos('<key>' + MicrophoneUsageKey + '</key>', PropertyList) = 0;
  If Not Result Then
    Exit;
  { The last one closes the outermost dictionary. }
  Position := PropertyList.LastIndexOf(EndOfList) + 1;
  If (Position = 0) Or (Pos('<plist', PropertyList) = 0) Then
    Raise EMicrophoneUsage.Create('it is not an XML property list');
  Insert(#9'<key>' + MicrophoneUsageKey + '</key>' + LineEnding + #9'<string>' + MicrophoneUsageText + '</string>' + LineEnding,
    PropertyList, Position);
End;

Function MaintainMicrophoneUsage(Const BundleFolder: String): Boolean;
Var
  ContentsFolder, FileName, PropertyList: String;
  Lines: TStringList;
Begin
  ContentsFolder := IncludeTrailingPathDelimiter(BundleFolder) + 'Contents' + PathDelim;
  FileName := ContentsFolder + 'Info.plist';
  Lines := TStringList.Create;
  Try
    Try
      Lines.LoadFromFile(FileName);
      PropertyList := Lines.Text;
      Result := AddMicrophoneUsage(PropertyList);
      If Not Result Then
        Exit;
      { A signature of the bundle covers this file. Lazarus builds have none. }
      If DirectoryExists(ContentsFolder + '_CodeSignature') Then
        Raise EMicrophoneUsage.Create('the application is signed, and a change would break its signature');
      Lines.Text := PropertyList;
      SaveDocumentLines(FileName, Lines);
    Except
      On Error: Exception Do
        Raise EMicrophoneUsage.Create(MicrophoneUsageKey + ' could not be added to ' + FileName + ': ' + Error.Message);
    End;
  Finally
    Lines.Free;
  End;
End;

End.
