Unit SpeechEngineSherpa;

{ Speech recognition on this computer with sherpa-onnx alone, in every language of its model (c) 2026 Michell Computing.

  The models recognise a whole sentence, not a stream. So the sentence that is being spoken is recognised again and again, which
  gives the live text, and once more when a pause ends it. All of that runs on a thread of its own, because the thread that calls
  this engine must keep emptying the microphone. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, SpeechEngine, SpeechCorrection;

Type
  { EngineLibrary and ModelFolder name the library and the model. The model decides the language, so that option is not used. }
  TSpeechEngineSherpa = Class(TSpeechEngine)
  Private
    Recognition: TCorrectionThread;
    RecognitionSession: Integer;
    AudioRate: Integer;
    FrameLength: Integer; { in samples }
    { The sound that has not been sent for its last recognition. Both arrays are longer than what is used. }
    Audio: TSmallIntArray;
    AudioCount: Integer;
    Levels: Array Of Double; { the loudness of each whole frame of Audio }
    LevelCount: Integer;
    NoiseLevel: Double;
    LoudFrames, QuietFrames: Integer; { at the end of Audio, one after another }
    Speaking: Boolean;
    Pending: Array Of Boolean; { each recognition that is awaited: whether it is the last one of its segment }
    PartialCount: Integer; { how much of Audio the newest live recognition had }
    PartialTime, NextPartialTime: QWord;
    LastPartial: String;
    Finishing: Boolean;
    FinishTime: QWord;
    Procedure ResetSession;
    Function FrameLevel(FrameIndex: Integer): Double;
    Procedure RemoveFrames(FrameCount: Integer);
    Procedure AddFrame;
    Function QuietestFrame: Integer;
    Procedure SendAudio(SampleCount: Integer; EndsSegment: Boolean);
    Procedure EndSegment(FrameCount: Integer);
    Procedure SendPartial;
    Function TakeText(Const NextResult: TCorrectionResult): Boolean;
    Procedure EndWhenDone;
  Protected
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    Destructor Destroy; Override;
    Class Function Kind: TSpeechEngineKind; Override;
    /// Loads the library, but no model.
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Procedure Poll; Override;
  End;

Const
  RecognitionLateMessage = 'Recognition took too long, so the last words may be wrong or missing. Choose a smaller model in Settings.';

Implementation

Uses
  Math;

Const
  FrameMs = 30;
  { Two frames, so that a click does not count as speech. }
  StartFrames = 2;
  { Kept from before the first loud frame, because many words begin quietly. }
  LeadFrames = 17;
  { About 0.7 seconds. Shorter ones occur inside a sentence. }
  PauseFrames = 24;
  { About 20 seconds. Longer segments make each live recognition slow. One that reaches this is divided at the quietest place in its
    last part. }
  MaxFrames = 667;
  DivideFrames = 167;
  PartialIntervalMs = 700;

  { Levels are those of 16-bit samples. Speech is this much louder than the noise of the room, and never quieter than the minimum. }
  SpeechRatio = 3;
  MinSpeechLevel = 40;
  { The noise level drops at once and rises by 4 dB a second. Speech has short gaps, which bring it down again. }
  NoiseRise = 1.014;
  { Low, so that somebody who speaks at once is heard. In a noisy room, some noise is then recognised at first, as nothing. }
  FirstNoiseLevel = 15;

{ The options as the recogniser expects them, which is written as a second pass. }
Function RecogniserOptions(Const EngineOptions: TSpeechEngineOptions): TSpeechEngineOptions;
Begin
  Result := EngineOptions;
  Result.Corrector := scoSherpa;
  Result.CorrectorLibrary := EngineOptions.EngineLibrary;
  Result.CorrectorModel := EngineOptions.ModelFolder;
End;

Class Function TSpeechEngineSherpa.Kind: TSpeechEngineKind;
Begin
  Result := spkSherpa;
End;

Class Function TSpeechEngineSherpa.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Var
  RecogniserClass: TSpeechCorrectorClass;
  OldMask: TFPUExceptionMask;
Begin
  RecogniserClass := FindSpeechCorrector(scoSherpa, Reason);
  Result := Assigned(RecogniserClass);
  If Not Result Then
    Exit;
  { The library runs code of its own as it loads. This may be the main thread, where the traps must come back afterwards. }
  OldMask := GetExceptionMask;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  Try
    Result := RecogniserClass.CheckAvailable(RecogniserOptions(EngineOptions), Reason);
  Finally
    ClearExceptions(False);
    SetExceptionMask(OldMask);
  End;
End;

Destructor TSpeechEngineSherpa.Destroy;
Begin
  FreeAndNil(Recognition);
  Inherited Destroy;
End;

Function TSpeechEngineSherpa.Load: Boolean;
Var
  RecogniserClass: TSpeechCorrectorClass;
  Reason: String;
Begin
  Result := Assigned(Recognition);
  If Result Then
    Exit;
  RecogniserClass := FindSpeechCorrector(scoSherpa, Reason);
  If Assigned(RecogniserClass) Then
    Begin
      Recognition := TCorrectionThread.Create(RecogniserClass, RecogniserOptions(Options));
      Result := Recognition.WaitForLoad(Reason);
      If Not Result Then
        FreeAndNil(Recognition);
    End;
  SetLastError(Reason);
End;

Procedure TSpeechEngineSherpa.ResetSession;
Begin
  { Results of an older session that are still to come carry its number. }
  Inc(RecognitionSession);
  If Assigned(Recognition) Then
    Recognition.Discard;
  Audio := Nil;
  AudioCount := 0;
  Levels := Nil;
  LevelCount := 0;
  NoiseLevel := FirstNoiseLevel;
  LoudFrames := 0;
  QuietFrames := 0;
  Speaking := False;
  Pending := Nil;
  PartialCount := 0;
  NextPartialTime := 0;
  LastPartial := '';
  Finishing := False;
End;

Procedure TSpeechEngineSherpa.StartSession(SampleRate: Integer);
Begin
  ResetSession;
  AudioRate := SampleRate;
  FrameLength := Max(1, SampleRate * FrameMs Div 1000);
  If Not Assigned(Recognition) Then
    DoFailure('The sherpa-onnx model is not loaded.');
End;

Function TSpeechEngineSherpa.FrameLevel(FrameIndex: Integer): Double;
Var
  Index: Integer;
Begin
  Result := 0;
  For Index := FrameIndex * FrameLength To (FrameIndex + 1) * FrameLength - 1 Do
    Result := Result + Sqr(Double(Audio[Index]));
  Result := Sqrt(Result / FrameLength);
End;

Procedure TSpeechEngineSherpa.RemoveFrames(FrameCount: Integer);
Begin
  AudioCount := AudioCount - FrameCount * FrameLength;
  If AudioCount > 0 Then
    Move(Audio[FrameCount * FrameLength], Audio[0], AudioCount * SizeOf(SmallInt));
  LevelCount := LevelCount - FrameCount;
  If LevelCount > 0 Then
    Move(Levels[FrameCount], Levels[0], LevelCount * SizeOf(Double));
End;

Procedure TSpeechEngineSherpa.SendAudio(SampleCount: Integer; EndsSegment: Boolean);
Var
  Job: TCorrectionJob;
Begin
  Job.Session := RecognitionSession;
  Job.SampleRate := AudioRate;
  Job.Samples := Copy(Audio, 0, SampleCount);
  SetLength(Pending, Length(Pending) + 1);
  Pending[High(Pending)] := EndsSegment;
  Recognition.AddJob(Job);
End;

Procedure TSpeechEngineSherpa.EndSegment(FrameCount: Integer);
Begin
  SendAudio(FrameCount * FrameLength, True);
  RemoveFrames(FrameCount);
  { After a division, the rest is the start of the next segment. }
  Speaking := LevelCount > 0;
  LoudFrames := 0;
  QuietFrames := 0;
  PartialCount := 0;
End;

{ How many frames there are up to the quietest one in the last part. }
Function TSpeechEngineSherpa.QuietestFrame: Integer;
Var
  Index: Integer;
Begin
  Result := LevelCount - DivideFrames;
  For Index := Result To LevelCount - 1 Do
    If Levels[Index] < Levels[Result - 1] Then
      Result := Index + 1;
End;

Procedure TSpeechEngineSherpa.AddFrame;
Var
  Level: Double;
Begin
  Level := FrameLevel(LevelCount);
  If LevelCount = Length(Levels) Then
    SetLength(Levels, Max(64, Length(Levels) * 2));
  Levels[LevelCount] := Level;
  Inc(LevelCount);
  { Not zero, from which it could not rise. }
  NoiseLevel := Max(1, Min(Level, NoiseLevel * NoiseRise));
  If Level > Max(MinSpeechLevel, NoiseLevel * SpeechRatio) Then
    Begin
      Inc(LoudFrames);
      QuietFrames := 0;
    End
  Else
    Begin
      Inc(QuietFrames);
      LoudFrames := 0;
    End;
  If Speaking Then
    Begin
      If QuietFrames >= PauseFrames Then
        EndSegment(LevelCount)
      Else If LevelCount >= MaxFrames Then
        EndSegment(QuietestFrame);
    End
  Else If LoudFrames >= StartFrames Then
    Speaking := True
  Else If LevelCount > LeadFrames Then
    RemoveFrames(LevelCount - LeadFrames);
End;

Procedure TSpeechEngineSherpa.SendPartial;
Begin
  { One at a time, so a slow computer shows the live text less often, and does not fall behind. }
  If Not Speaking Or (Length(Pending) > 0) Or (GetTickCount64 < NextPartialTime) Or
    (AudioCount - PartialCount < Int64(AudioRate) * PartialIntervalMs Div 1000) Then
    Exit;
  PartialCount := AudioCount;
  PartialTime := GetTickCount64;
  SendAudio(AudioCount, False);
End;

Procedure TSpeechEngineSherpa.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
  If AudioCount + SampleCount > Length(Audio) Then
    SetLength(Audio, Max(AudioCount + SampleCount, Length(Audio) * 2));
  Move(Samples^, Audio[AudioCount], SampleCount * SizeOf(SmallInt));
  Inc(AudioCount, SampleCount);
  While (LevelCount + 1) * FrameLength <= AudioCount Do
    AddFrame;
  SendPartial;
End;

Procedure TSpeechEngineSherpa.FinishSession;
Begin
  Finishing := True;
  FinishTime := GetTickCount64;
  If Speaking Or (LoudFrames > 0) Then
    SendAudio(AudioCount, True);
  EndWhenDone;
End;

Procedure TSpeechEngineSherpa.CancelSession;
Begin
  ResetSession;
End;

Procedure TSpeechEngineSherpa.EndWhenDone;
Begin
  If Finishing And (Length(Pending) = 0) Then
    DoSessionEnded;
End;

{ False when the session has failed. }
Function TSpeechEngineSherpa.TakeText(Const NextResult: TCorrectionResult): Boolean;
Var
  EndsSegment: Boolean;
  SpokenText: String;
Begin
  Result := NextResult.Passed;
  If Not Result Then
    Begin
      ResetSession;
      DoFailure(NextResult.ResultText);
      Exit;
    End;
  EndsSegment := Pending[0];
  Delete(Pending, 0, 1);
  SpokenText := Trim(NextResult.ResultText);
  If EndsSegment Then
    Begin
      LastPartial := '';
      { An empty one is passed on, because it withdraws the live text before it. }
      DoSegmentFinal(SpokenText);
      Exit;
    End;
  { At least half of the time is left to the other programs. }
  NextPartialTime := GetTickCount64 + (GetTickCount64 - PartialTime);
  If (SpokenText <> '') And (SpokenText <> LastPartial) Then
    Begin
      LastPartial := SpokenText;
      DoPartial(SpokenText);
    End;
End;

Procedure TSpeechEngineSherpa.Poll;
Var
  NextResult: TCorrectionResult;
Begin
  While SessionActive And Recognition.TakeResult(NextResult) Do
    If (NextResult.Session = RecognitionSession) And (Length(Pending) > 0) And Not TakeText(NextResult) Then
      Exit;
  If SessionActive Then
    EndWhenDone;
  If SessionActive And Finishing And (GetTickCount64 - FinishTime > SpeechCorrectionDeadlineMs) Then
    Begin
      ResetSession;
      DoFailure(RecognitionLateMessage);
    End;
End;

Initialization

RegisterSpeechEngine(TSpeechEngineSherpa);

End.
