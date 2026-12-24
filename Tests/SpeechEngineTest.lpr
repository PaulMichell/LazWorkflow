Program SpeechEngineTest;

{ Speech engine registry and session event checks with a fake engine. Needs no microphone or speech library.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  Classes, SysUtils, SpeechEngine;

Type
  TFakeEngine = Class(TSpeechEngine)
  Protected
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    Class Function Kind: TSpeechEngineKind; Override;
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Procedure Fail;
    Procedure LateResults;
  End;

  TFakeWindowsEngine = Class(TFakeEngine)
  Public
    Class Function Kind: TSpeechEngineKind; Override;
    Class Function CapturesOwnAudio: Boolean; Override;
  End;

  TRecorder = Class
    Events: String;
    Procedure Partial(Sender: TObject; Const SpokenText: String);
    Procedure SegmentFinal(Sender: TObject; Const SpokenText: String);
    Procedure SessionEnded(Sender: TObject);
    Procedure Failure(Sender: TObject; Const Reason: String);
  End;

Var
  Failures: Integer;

Procedure Check(Const Name: String; Condition: Boolean);
Begin
  If Condition Then
    WriteLn('ok   ', Name)
  Else
    Begin
      Inc(Failures);
      WriteLn('FAIL ', Name);
    End;
End;

Procedure TFakeEngine.StartSession(SampleRate: Integer);
Begin
  DoPartial('rate ' + IntToStr(SampleRate));
End;

Procedure TFakeEngine.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
  DoSegmentFinal(IntToStr(SampleCount) + ' from ' + IntToStr(Samples^));
End;

Procedure TFakeEngine.FinishSession;
Begin
  DoSegmentFinal('last');
  DoSessionEnded;
End;

Procedure TFakeEngine.CancelSession;
Begin
  LateResults;
End;

Class Function TFakeEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkVosk;
End;

Class Function TFakeEngine.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Begin
  Reason := '';
  Result := EngineOptions.ModelFolder <> '';
  If Not Result Then
    Reason := 'no model';
End;

Function TFakeEngine.Load: Boolean;
Begin
  Result := Options.ModelFolder <> '';
  If Not Result Then
    SetLastError('no model');
End;

Procedure TFakeEngine.Fail;
Begin
  DoFailure('broken');
End;

Procedure TFakeEngine.LateResults;
Begin
  DoPartial('late');
  DoSegmentFinal('late');
  DoSessionEnded;
  DoFailure('late');
End;

Class Function TFakeWindowsEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkWindows;
End;

Class Function TFakeWindowsEngine.CapturesOwnAudio: Boolean;
Begin
  Result := True;
End;

Procedure TRecorder.Partial(Sender: TObject; Const SpokenText: String);
Begin
  Events := Events + 'partial:' + SpokenText + ';';
End;

Procedure TRecorder.SegmentFinal(Sender: TObject; Const SpokenText: String);
Begin
  Events := Events + 'final:' + SpokenText + ';';
End;

Procedure TRecorder.SessionEnded(Sender: TObject);
Begin
  Events := Events + 'ended;';
End;

Procedure TRecorder.Failure(Sender: TObject; Const Reason: String);
Begin
  Events := Events + 'failed:' + Reason + ';';
End;

Procedure TestKindText;
Var
  Kind, Parsed: TSpeechEngineKind;
  Reason: String;
Begin
  Check('default engine is Vosk', DefaultSpeechEngineKind = spkVosk);
  For Kind := Low(TSpeechEngineKind) To High(TSpeechEngineKind) Do
    Check('saved text round trip: ' + SpeechEngineKindToText(Kind),
      TextToSpeechEngineKind(SpeechEngineKindToText(Kind), Parsed, Reason) And (Parsed = Kind) And (Reason = ''));
  Check('empty text is the default', TextToSpeechEngineKind(' ', Parsed, Reason) And (Parsed = spkVosk));
  Check('unknown text is refused by name',
    (Not TextToSpeechEngineKind('Whisper', Parsed, Reason)) And (Parsed = spkNone) And (Pos('Whisper', Reason) > 0));
End;

Procedure TestRegistry;
Var
  Kinds: TSpeechEngineKindArray;
  Options: TSpeechEngineOptions;
  Engine: TSpeechEngine;
  Reason: String;
Begin
  Options := EmptySpeechEngineOptions;
  Check('nothing is registered by the base unit', Length(RegisteredSpeechEngines) = 0);
  Check('default is not available without its unit', (Not SpeechEngineAvailable(spkVosk, Options, Reason)) And (Pos('Vosk', Reason) > 0));
  { The native engine registers first, as an unlucky uses clause could make it. }
  RegisterSpeechEngine(TFakeWindowsEngine);
  RegisterSpeechEngine(TFakeEngine);
  RegisterSpeechEngine(TFakeEngine);
  Kinds := RegisteredSpeechEngines;
  Check('Vosk is listed first, once', (Length(Kinds) = 2) And (Kinds[0] = spkVosk) And (Kinds[1] = spkWindows));

  Engine := CreateSpeechEngine(spkMacOS, Options, Reason);
  Check('unregistered engine is not replaced', Not Assigned(Engine));
  Check('unregistered engine is named in the reason', Pos('macOS', Reason) > 0);
  Check('unregistered engine is unavailable', (Not SpeechEngineAvailable(spkMacOS, Options, Reason)) And (Pos('macOS', Reason) > 0));
  Check('no engine has a reason', (FindSpeechEngine(spkNone, Reason) = Nil) And (Reason <> ''));

  Check('availability reason comes from the engine', (Not SpeechEngineAvailable(spkVosk, Options, Reason)) And (Reason = 'no model'));
  Options.ModelFolder := 'model';
  Check('available with its options', SpeechEngineAvailable(spkVosk, Options, Reason) And (Reason = ''));
  Engine := CreateSpeechEngine(spkWindows, Options, Reason);
  Try
    Check('the requested class is created', Engine Is TFakeWindowsEngine);
    Check('options reach the engine', Engine.Options.ModelFolder = 'model');
  Finally
    Engine.Free;
  End;
  Check('only the native engine captures its own audio',
    FindSpeechEngine(spkWindows, Reason).CapturesOwnAudio And Not FindSpeechEngine(spkVosk, Reason).CapturesOwnAudio);
End;

Procedure TestSession;
Var
  Engine: TFakeEngine;
  Recorder: TRecorder;
  Samples: Array[0..1] Of SmallInt = (7, 8);
Begin
  Recorder := TRecorder.Create;
  Engine := TFakeEngine.Create(EmptySpeechEngineOptions);
  Try
    Engine.OnPartial := @Recorder.Partial;
    Engine.OnSegmentFinal := @Recorder.SegmentFinal;
    Engine.OnSessionEnded := @Recorder.SessionEnded;
    Engine.OnFailure := @Recorder.Failure;
    Check('failed load leaves its reason', (Not Engine.Load) And (Engine.LastError = 'no model'));

    Engine.AcceptAudio(@Samples[0], 2);
    Engine.Finish;
    Check('nothing happens before start', Recorder.Events = '');

    Engine.Start(16000);
    Engine.AcceptAudio(@Samples[0], 2);
    Engine.AcceptAudio(Nil, 2);
    Engine.Finish;
    Engine.LateResults;
    Check('a session ends once', Recorder.Events = 'partial:rate 16000;final:2 from 7;final:last;ended;');

    Recorder.Events := '';
    Engine.Start(8000);
    Engine.Cancel;
    Check('a cancelled session raises nothing more', (Recorder.Events = 'partial:rate 8000;') And Not Engine.SessionActive);

    Recorder.Events := '';
    Engine.Start(8000);
    Engine.Fail;
    Engine.Finish;
    Engine.LateResults;
    Check('a failure ends the session once', (Recorder.Events = 'partial:rate 8000;failed:broken;') And (Engine.LastError = 'broken'));
  Finally
    Engine.Free;
    Recorder.Free;
  End;
End;

Begin
  Failures := 0;
  TestKindText;
  TestRegistry;
  TestSession;
  WriteLn(Failures, ' failure(s).');
  If Failures <> 0 Then
    Halt(1);
End.
