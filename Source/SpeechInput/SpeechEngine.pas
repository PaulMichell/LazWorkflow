Unit SpeechEngine;

{ Abstract speech recognition engine and engine registry (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils;

Type
  { Registered engines are listed in this order, so Vosk is always offered first. }
  TSpeechEngineKind = (spkNone, spkVosk, spkSherpa, spkWindows, spkMacOS);
  TSpeechEngineKindArray = Array Of TSpeechEngineKind;

  { What recognises each segment a second time, for better text. See SpeechCorrection. }
  TSpeechCorrectorKind = (scoNone, scoSherpa, scoWhisper);

  { What the user chose. An empty value means the engine's own default. }
  TSpeechEngineOptions = Record
    Language: String;
    EngineLibrary: String;
    CaptureLibrary: String;
    ModelFolder: String;
    InputDevice: String;
    Corrector: TSpeechCorrectorKind;
    CorrectorLibrary: String;
    CorrectorModel: String; { a folder for sherpa-onnx, a file for whisper.cpp }
    ExpectedWords: String; { names and terms that whisper.cpp is told to expect }
    { Where libraries and models are kept. The host supplies it, because this package does not know the settings folder. }
    SpeechFolder: String;
  End;

  TSpeechTextEvent = Procedure(Sender: TObject; Const SpokenText: String) Of Object;
  TSpeechFailureEvent = Procedure(Sender: TObject; Const Reason: String) Of Object;

  { One engine, used by one thread: every method is called there and every event is raised there. An engine whose
    system calls back on another thread keeps those results until Poll.

    Load may be slow. A loaded engine runs any number of sessions, one at a time. A session raises any number of
    partial results and segment finals, then exactly one of OnSessionEnded and OnFailure. A cancelled session raises
    nothing more. The Do methods enforce this, so a late result needs no check in the engine. }
  TSpeechEngine = Class
  Private
    FLastError: String;
    FOptions: TSpeechEngineOptions;
    FSessionActive: Boolean;
    FOnPartial: TSpeechTextEvent;
    FOnSegmentFinal: TSpeechTextEvent;
    FOnSessionEnded: TNotifyEvent;
    FOnFailure: TSpeechFailureEvent;
  Protected
    Procedure SetLastError(Const Reason: String);
    Procedure DoPartial(Const SpokenText: String);
    Procedure DoSegmentFinal(Const SpokenText: String);
    Procedure DoSessionEnded;
    Procedure DoFailure(Const Reason: String);
    Procedure StartSession(SampleRate: Integer); Virtual; Abstract;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Virtual; Abstract;
    Procedure FinishSession; Virtual; Abstract;
    Procedure CancelSession; Virtual; Abstract;
  Public
    Constructor Create(Const NewOptions: TSpeechEngineOptions); Virtual;
    Class Function Kind: TSpeechEngineKind; Virtual; Abstract;
    /// True when the engine records the microphone itself. The host then opens no audio device and sends no audio.
    Class Function CapturesOwnAudio: Boolean; Virtual;
    /// Quick check for the files or services the engine needs. Loads no model and opens no microphone.
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Virtual; Abstract;
    /// False leaves the reason in LastError.
    Function Load: Boolean; Virtual; Abstract;
    /// SampleRate is the rate of the 16-bit mono audio that follows. An engine that captures its own audio ignores it.
    Procedure Start(SampleRate: Integer);
    Procedure AcceptAudio(Samples: PSmallInt; SampleCount: Integer);
    /// Called regularly during a session, so an engine can raise results that arrived by another route.
    Procedure Poll; Virtual;
    /// No more audio. The last segment final and OnSessionEnded follow, now or from a later Poll.
    Procedure Finish;
    Procedure Cancel;
    Property Options: TSpeechEngineOptions Read FOptions;
    Property LastError: String Read FLastError;
    Property SessionActive: Boolean Read FSessionActive;
    Property OnPartial: TSpeechTextEvent Read FOnPartial Write FOnPartial;
    Property OnSegmentFinal: TSpeechTextEvent Read FOnSegmentFinal Write FOnSegmentFinal;
    Property OnSessionEnded: TNotifyEvent Read FOnSessionEnded Write FOnSessionEnded;
    Property OnFailure: TSpeechFailureEvent Read FOnFailure Write FOnFailure;
  End;

  TSpeechEngineClass = Class Of TSpeechEngine;

Const
  { The same on every platform. It does not depend on which engine units are linked or on their order. }
  DefaultSpeechEngineKind = spkVosk;
  { The rate asked of the microphone. A device that refuses it gives another, which is passed to Start. }
  SpeechSampleRate = 16000;

Function EmptySpeechEngineOptions: TSpeechEngineOptions;

/// The text saved in settings.
Function SpeechEngineKindToText(Kind: TSpeechEngineKind): String;
/// Empty text gives the default engine. Unknown text gives False, spkNone and a reason, never another engine.
Function TextToSpeechEngineKind(Const Value: String; Out Kind: TSpeechEngineKind; Out Reason: String): Boolean;
/// The name shown to the user.
Function SpeechEngineDisplayName(Kind: TSpeechEngineKind): String;

/// Called from an engine unit's Initialization. A second class of the same kind replaces the first.
Procedure RegisterSpeechEngine(EngineClass: TSpeechEngineClass);
Function RegisteredSpeechEngines: TSpeechEngineKindArray;
/// Nil and a reason when the kind is not registered on this platform. No other engine is substituted.
Function FindSpeechEngine(Kind: TSpeechEngineKind; Out Reason: String): TSpeechEngineClass;
Function SpeechEngineAvailable(Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions; Out Reason: String): Boolean;
/// The caller owns the engine. Nil and a reason when the kind is not registered on this platform.
Function CreateSpeechEngine(Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions; Out Reason: String): TSpeechEngine;

Implementation

Const
  KindTexts: Array[TSpeechEngineKind] Of String = ('none', 'vosk', 'sherpa-onnx', 'windows', 'macos');
  KindDisplayNames: Array[TSpeechEngineKind] Of String = ('None', 'Vosk', 'sherpa-onnx', 'Windows speech recognition',
    'macOS speech recognition');

Var
  EngineClasses: Array[TSpeechEngineKind] Of TSpeechEngineClass;

Function EmptySpeechEngineOptions: TSpeechEngineOptions;
Begin
  Result := Default(TSpeechEngineOptions);
End;

Function SpeechEngineKindToText(Kind: TSpeechEngineKind): String;
Begin
  Result := KindTexts[Kind];
End;

Function TextToSpeechEngineKind(Const Value: String; Out Kind: TSpeechEngineKind; Out Reason: String): Boolean;
Var
  KindText: String;
  Candidate: TSpeechEngineKind;
Begin
  Result := True;
  Reason := '';
  Kind := DefaultSpeechEngineKind;
  KindText := LowerCase(Trim(Value));
  If KindText = '' Then
    Exit;
  For Candidate := Low(TSpeechEngineKind) To High(TSpeechEngineKind) Do
    If KindTexts[Candidate] = KindText Then
      Begin
        Kind := Candidate;
        Exit;
      End;
  Result := False;
  Kind := spkNone;
  Reason := 'The saved speech engine "' + Trim(Value) + '" is not known. Choose another engine in Settings.';
End;

Function SpeechEngineDisplayName(Kind: TSpeechEngineKind): String;
Begin
  Result := KindDisplayNames[Kind];
End;

Procedure RegisterSpeechEngine(EngineClass: TSpeechEngineClass);
Begin
  If Not Assigned(EngineClass) Then
    Exit;
  If EngineClass.Kind = spkNone Then
    Exit;
  EngineClasses[EngineClass.Kind] := EngineClass;
End;

Function RegisteredSpeechEngines: TSpeechEngineKindArray;
Var
  Candidate: TSpeechEngineKind;
Begin
  Result := Nil;
  For Candidate := Low(TSpeechEngineKind) To High(TSpeechEngineKind) Do
    If Assigned(EngineClasses[Candidate]) Then
      Begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := Candidate;
      End;
End;

Function FindSpeechEngine(Kind: TSpeechEngineKind; Out Reason: String): TSpeechEngineClass;
Begin
  Reason := '';
  Result := EngineClasses[Kind];
  If Assigned(Result) Then
    Exit;
  If Kind = spkNone Then
    Reason := 'No speech engine is selected.'
  Else
    Reason := 'The selected speech engine, ' + SpeechEngineDisplayName(Kind) + ', is not available on this platform. ' +
      'Choose another engine in Settings.';
End;

Function SpeechEngineAvailable(Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions; Out Reason: String): Boolean;
Var
  EngineClass: TSpeechEngineClass;
Begin
  EngineClass := FindSpeechEngine(Kind, Reason);
  Result := Assigned(EngineClass);
  If Result Then
    Result := EngineClass.CheckAvailable(Options, Reason);
End;

Function CreateSpeechEngine(Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions; Out Reason: String): TSpeechEngine;
Var
  EngineClass: TSpeechEngineClass;
Begin
  Result := Nil;
  EngineClass := FindSpeechEngine(Kind, Reason);
  If Assigned(EngineClass) Then
    Result := EngineClass.Create(Options);
End;

Constructor TSpeechEngine.Create(Const NewOptions: TSpeechEngineOptions);
Begin
  Inherited Create;
  FOptions := NewOptions;
End;

Class Function TSpeechEngine.CapturesOwnAudio: Boolean;
Begin
  Result := False;
End;

Procedure TSpeechEngine.SetLastError(Const Reason: String);
Begin
  FLastError := Reason;
End;

Procedure TSpeechEngine.Start(SampleRate: Integer);
Begin
  If FSessionActive Then
    Cancel;
  FLastError := '';
  FSessionActive := True;
  StartSession(SampleRate);
End;

Procedure TSpeechEngine.AcceptAudio(Samples: PSmallInt; SampleCount: Integer);
Begin
  If FSessionActive And Assigned(Samples) And (SampleCount > 0) Then
    AcceptSamples(Samples, SampleCount);
End;

Procedure TSpeechEngine.Poll;
Begin
End;

Procedure TSpeechEngine.Finish;
Begin
  If FSessionActive Then
    FinishSession;
End;

Procedure TSpeechEngine.Cancel;
Begin
  If Not FSessionActive Then
    Exit;
  FSessionActive := False;
  CancelSession;
End;

Procedure TSpeechEngine.DoPartial(Const SpokenText: String);
Begin
  If FSessionActive And Assigned(FOnPartial) Then
    FOnPartial(Self, SpokenText);
End;

Procedure TSpeechEngine.DoSegmentFinal(Const SpokenText: String);
Begin
  If FSessionActive And Assigned(FOnSegmentFinal) Then
    FOnSegmentFinal(Self, SpokenText);
End;

Procedure TSpeechEngine.DoSessionEnded;
Begin
  If Not FSessionActive Then
    Exit;
  FSessionActive := False;
  If Assigned(FOnSessionEnded) Then
    FOnSessionEnded(Self);
End;

Procedure TSpeechEngine.DoFailure(Const Reason: String);
Begin
  If Not FSessionActive Then
    Exit;
  FSessionActive := False;
  FLastError := Reason;
  If Assigned(FOnFailure) Then
    FOnFailure(Self, Reason);
End;

End.
