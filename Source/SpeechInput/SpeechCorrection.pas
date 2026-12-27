Unit SpeechCorrection;

{ Second recognition of each spoken segment by a slower and better recogniser (c) 2026 Michell Computing.

  The live engine shows words at once. When it ends a segment, the sound of that segment goes to a corrector on a thread of its
  own, and the corrector's text replaces the live text. If that fails, the live text is kept. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, SysUtils, SpeechEngine;

Type
  { Mono, from -1 to 1. }
  TSpeechSamples = Array Of Single;
  TSmallIntArray = Array Of SmallInt;

  { One recogniser, created, used and freed by one thread, which has masked floating point exceptions. Only Abort may be called
    by another thread. }
  TSpeechCorrector = Class
  Private
    FLastError: String;
    FOptions: TSpeechEngineOptions;
  Protected
    Procedure SetLastError(Const Reason: String);
  Public
    Constructor Create(Const NewOptions: TSpeechEngineOptions); Virtual;
    Class Function Kind: TSpeechCorrectorKind; Virtual; Abstract;
    /// Whether a file or folder looks like a model for this recogniser, going by its name and files only.
    Class Function IsModel(Const ModelPath: String): Boolean; Virtual; Abstract;
    /// Loads the library, but no model.
    Class Function CheckAvailable(Const NewOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Virtual; Abstract;
    /// False leaves the reason in LastError.
    Function Load: Boolean; Virtual; Abstract;
    /// Empty text means that nothing was heard. False leaves the reason in LastError.
    Function Recognise(Const Samples: TSpeechSamples; SampleRate: Integer; Out SpokenText: String): Boolean; Virtual; Abstract;
    /// Asks a running Recognise to return early, until Resume. Not every recogniser can.
    Procedure Abort; Virtual;
    Procedure Resume; Virtual;
    Property Options: TSpeechEngineOptions Read FOptions;
    Property LastError: String Read FLastError;
  End;

  TSpeechCorrectorClass = Class Of TSpeechCorrector;

  TCorrectionJob = Record
    Session: Integer;
    SampleRate: Integer;
    Samples: TSmallIntArray;
  End;

  TCorrectionResult = Record
    Session: Integer;
    Passed: Boolean;
    ResultText: String; { or the reason }
  End;

  { Used by TCorrectedSpeechEngine and TSpeechEngineSherpa. Results come in the order of the jobs. }
  TCorrectionThread = Class(TThread)
  Private
    CorrectorClass: TSpeechCorrectorClass;
    CorrectorOptions: TSpeechEngineOptions;
    WakeEvent, LoadedEvent: PRTLEvent;
    StateLock: TRTLCriticalSection;
    { The rest is guarded by StateLock. }
    Corrector: TSpeechCorrector; { created, used and freed by this thread; others may only call Abort }
    Jobs: Array Of TCorrectionJob;
    Results: Array Of TCorrectionResult;
    Loaded: Boolean;
    LoadReason: String;
    Procedure SetCorrector(NewCorrector: TSpeechCorrector);
    Procedure SetLoaded(NewLoaded: Boolean; Const Reason: String);
    Function TakeJob(Out Job: TCorrectionJob): Boolean;
    Procedure RunJob(Const Job: TCorrectionJob);
    Procedure RunJobs;
  Protected
    Procedure Execute; Override;
  Public
    Constructor Create(NewClass: TSpeechCorrectorClass; Const NewOptions: TSpeechEngineOptions);
    Destructor Destroy; Override;
    /// Waits until the model is loaded, or has failed to.
    Function WaitForLoad(Out Reason: String): Boolean;
    Procedure AddJob(Const Job: TCorrectionJob);
    Function TakeResult(Out NextResult: TCorrectionResult): Boolean;
    /// Forgets every job and result, and tells the running one to stop.
    Procedure Discard;
  End;

  { A live engine with a corrector behind it. Segments are raised in the order in which they were spoken. While one is being
    corrected, its live text is raised as partial text, with that of the segments after it. }
  TCorrectedSpeechEngine = Class(TSpeechEngine)
  Private
    Live: TSpeechEngine;
    Correction: TCorrectionThread;
    CorrectionSession: Integer;
    AudioRate: Integer;
    Audio: TSmallIntArray; { of the current segment; longer than what is used }
    AudioCount: Integer;
    Waiting: Array Of String; { the live text of each segment that is being corrected }
    LivePartial: String;
    ShownPartial: String;
    LiveEnded: Boolean;
    Finishing: Boolean;
    FinishTime: QWord;
    Procedure ResetSession;
    Procedure ShowPartial;
    Procedure KeepWaiting;
    Procedure Fail(Const Reason: String);
    Procedure EndWhenDone;
    Procedure LivePartialText(Sender: TObject; Const SpokenText: String);
    Procedure LiveSegmentFinal(Sender: TObject; Const SpokenText: String);
    Procedure LiveSessionEnded(Sender: TObject);
    Procedure LiveFailure(Sender: TObject; Const Reason: String);
  Protected
    Procedure StartSession(SampleRate: Integer); Override;
    Procedure AcceptSamples(Samples: PSmallInt; SampleCount: Integer); Override;
    Procedure FinishSession; Override;
    Procedure CancelSession; Override;
  Public
    /// Owns the live engine, which must not capture its own audio. The corrector starts to load at once.
    Constructor CreateFor(LiveEngine: TSpeechEngine; CorrectorClass: TSpeechCorrectorClass);
    Destructor Destroy; Override;
    Class Function Kind: TSpeechEngineKind; Override;
    Class Function CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean; Override;
    Function Load: Boolean; Override;
    Procedure Poll; Override;
  End;

Const
  { How long the corrections may take after the user stops. The live text is on the screen meanwhile. }
  SpeechCorrectionDeadlineMs = 30000;
  CorrectionLateMessage = 'The second pass took too long, so the first text was kept. Choose a smaller second-pass model in Settings.';

/// The text saved in settings.
Function SpeechCorrectorKindToText(Kind: TSpeechCorrectorKind): String;
/// Empty text gives none. Unknown text gives False, scoNone and a reason.
Function TextToSpeechCorrectorKind(Const Value: String; Out Kind: TSpeechCorrectorKind; Out Reason: String): Boolean;
Function SpeechCorrectorDisplayName(Kind: TSpeechCorrectorKind): String;

/// Called from a corrector unit's Initialization. A second class of the same kind replaces the first.
Procedure RegisterSpeechCorrector(CorrectorClass: TSpeechCorrectorClass);
/// Nil and a reason when there is none.
Function FindSpeechCorrector(Kind: TSpeechCorrectorKind; Out Reason: String): TSpeechCorrectorClass;
/// The names of the models of one kind inside a folder, sorted.
Function ListCorrectorModels(Kind: TSpeechCorrectorKind; Const Folder: String): TStringArray;

/// CreateSpeechEngine with the corrector that the options name. An engine that captures its own audio gets none, because its sound
/// never reaches this program. Neither does sherpa-onnx, which is as good as a second pass by itself.
Function CreateCorrectedEngine(Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions; Out Reason: String): TSpeechEngine;

/// Converts to floating point and makes quiet speech louder, because the large models hear it badly.
Function PrepareSamples(Const Samples: TSmallIntArray): TSpeechSamples;
Function ResampleSpeech(Const Samples: TSpeechSamples; SourceRate, TargetRate: Integer): TSpeechSamples;
/// Threads for one recognition: the processor's real cores, as far as they can be guessed, and at most eight.
Function CorrectionThreadCount: Integer;

Implementation

{ The two correctors, and the engine that is built on one of them, are used only so that they register themselves. }
Uses
  Math, SpeechDictation, SpeechCorrectorSherpa, SpeechCorrectorWhisper, SpeechEngineSherpa;

Const
  KindTexts: Array[TSpeechCorrectorKind] Of String = ('none', 'sherpa-onnx', 'whisper.cpp');
  KindDisplayNames: Array[TSpeechCorrectorKind] Of String = ('None', 'sherpa-onnx', 'whisper.cpp');

  FullScale = 32768;
  LoudPeak = 0.9;
  { More would only amplify the noise of an empty room. }
  MaxGain = 12;
  MaxThreads = 8;

Var
  { Not cleared at start-up by an Initialization section, because the correctors register before this unit's would run. }
  CorrectorClasses: Array[TSpeechCorrectorKind] Of TSpeechCorrectorClass;

Function SpeechCorrectorKindToText(Kind: TSpeechCorrectorKind): String;
Begin
  Result := KindTexts[Kind];
End;

Function TextToSpeechCorrectorKind(Const Value: String; Out Kind: TSpeechCorrectorKind; Out Reason: String): Boolean;
Var
  KindText: String;
  Candidate: TSpeechCorrectorKind;
Begin
  Result := True;
  Reason := '';
  Kind := scoNone;
  KindText := LowerCase(Trim(Value));
  If KindText = '' Then
    Exit;
  For Candidate := Low(TSpeechCorrectorKind) To High(TSpeechCorrectorKind) Do
    If KindTexts[Candidate] = KindText Then
      Begin
        Kind := Candidate;
        Exit;
      End;
  Result := False;
  Reason := 'The saved second pass "' + Trim(Value) + '" is not known. Choose another in Settings.';
End;

Function SpeechCorrectorDisplayName(Kind: TSpeechCorrectorKind): String;
Begin
  Result := KindDisplayNames[Kind];
End;

Procedure RegisterSpeechCorrector(CorrectorClass: TSpeechCorrectorClass);
Begin
  If Assigned(CorrectorClass) Then
    CorrectorClasses[CorrectorClass.Kind] := CorrectorClass;
End;

Function FindSpeechCorrector(Kind: TSpeechCorrectorKind; Out Reason: String): TSpeechCorrectorClass;
Begin
  Reason := '';
  Result := CorrectorClasses[Kind];
  If Not Assigned(Result) Then
    Reason := 'The second pass with ' + SpeechCorrectorDisplayName(Kind) + ' is not available.';
End;

Function ListCorrectorModels(Kind: TSpeechCorrectorKind; Const Folder: String): TStringArray;
Var
  Parent, Reason: String;
  CorrectorClass: TSpeechCorrectorClass;
  Search: TSearchRec;
  Names: TStringList;
Begin
  Result := Nil;
  CorrectorClass := FindSpeechCorrector(Kind, Reason);
  Parent := IncludeTrailingPathDelimiter(Folder);
  If Not Assigned(CorrectorClass) Or (FindFirst(Parent + AllFilesMask, faDirectory, Search) <> 0) Then
    Exit;
  Names := TStringList.Create;
  Try
    Repeat
      If (Search.Name <> '.') And (Search.Name <> '..') And CorrectorClass.IsModel(Parent + Search.Name) Then
        Names.Add(Search.Name);
    Until FindNext(Search) <> 0;
    Names.Sort;
    Result := Names.ToStringArray;
  Finally
    FindClose(Search);
    Names.Free;
  End;
End;

Function CreateCorrectedEngine(Kind: TSpeechEngineKind; Const Options: TSpeechEngineOptions; Out Reason: String): TSpeechEngine;
Var
  CorrectorClass: TSpeechCorrectorClass;
Begin
  Result := CreateSpeechEngine(Kind, Options, Reason);
  If Not Assigned(Result) Or (Options.Corrector = scoNone) Or (Kind = spkSherpa) Or Result.CapturesOwnAudio Then
    Exit;
  CorrectorClass := FindSpeechCorrector(Options.Corrector, Reason);
  If Assigned(CorrectorClass) Then
    Result := TCorrectedSpeechEngine.CreateFor(Result, CorrectorClass)
  Else
    FreeAndNil(Result);
End;

Function PrepareSamples(Const Samples: TSmallIntArray): TSpeechSamples;
Var
  Index, Peak: Integer;
  Gain: Single;
Begin
  Result := Nil;
  SetLength(Result, Length(Samples));
  Peak := 1;
  For Index := 0 To High(Samples) Do
    Peak := Max(Peak, Abs(Integer(Samples[Index])));
  { Never quieter than it was. }
  Gain := EnsureRange(LoudPeak * FullScale / Peak, 1, MaxGain) / FullScale;
  For Index := 0 To High(Samples) Do
    Result[Index] := Samples[Index] * Gain;
End;

{ A windowed sinc filter, which also removes what the lower rate cannot carry. }
Function ResampleSpeech(Const Samples: TSpeechSamples; SourceRate, TargetRate: Integer): TSpeechSamples;
Const
  Lobes = 8;
Var
  Index, SourceIndex, First, Last: Integer;
  Step, Cutoff, Reach, Centre, Distance, Angle, Weight, WeightSum, Sum: Double;
Begin
  If (SourceRate = TargetRate) Or (SourceRate <= 0) Or (TargetRate <= 0) Then
    Exit(Samples);
  Result := Nil;
  SetLength(Result, Int64(Length(Samples)) * TargetRate Div SourceRate);
  Step := SourceRate / TargetRate;
  Cutoff := Min(1, TargetRate / SourceRate);
  Reach := Lobes / Cutoff;
  For Index := 0 To High(Result) Do
    Begin
      Centre := Index * Step;
      First := Max(0, Ceil(Centre - Reach));
      Last := Min(High(Samples), Floor(Centre + Reach));
      Sum := 0;
      WeightSum := 0;
      For SourceIndex := First To Last Do
        Begin
          Distance := SourceIndex - Centre;
          Angle := Pi * Distance * Cutoff;
          Weight := 0.5 + 0.5 * Cos(Pi * Distance / Reach);
          If Abs(Angle) > 1E-9 Then
            Weight := Weight * Sin(Angle) / Angle;
          Sum := Sum + Samples[SourceIndex] * Weight;
          WeightSum := WeightSum + Weight;
        End;
      If Abs(WeightSum) > 1E-9 Then
        Result[Index] := Sum / WeightSum;
    End;
End;

Function CorrectionThreadCount: Integer;
Begin
  Result := TThread.ProcessorCount;
  { Two logical processors usually share one core, and using both makes these recognisers slower. }
  If Result > 2 Then
    Result := Result Div 2;
  Result := EnsureRange(Result, 1, MaxThreads);
End;

Constructor TSpeechCorrector.Create(Const NewOptions: TSpeechEngineOptions);
Begin
  Inherited Create;
  FOptions := NewOptions;
End;

Procedure TSpeechCorrector.SetLastError(Const Reason: String);
Begin
  FLastError := Reason;
End;

Procedure TSpeechCorrector.Abort;
Begin
End;

Procedure TSpeechCorrector.Resume;
Begin
End;

Constructor TCorrectionThread.Create(NewClass: TSpeechCorrectorClass; Const NewOptions: TSpeechEngineOptions);
Begin
  InitCriticalSection(StateLock);
  WakeEvent := RTLEventCreate;
  LoadedEvent := RTLEventCreate;
  CorrectorClass := NewClass;
  CorrectorOptions := NewOptions;
  FreeOnTerminate := False;
  Inherited Create(False);
End;

Destructor TCorrectionThread.Destroy;
Begin
  Terminate;
  Discard;
  RTLEventSetEvent(WakeEvent);
  WaitFor;
  RTLEventDestroy(LoadedEvent);
  RTLEventDestroy(WakeEvent);
  DoneCriticalSection(StateLock);
  Inherited Destroy;
End;

Procedure TCorrectionThread.SetCorrector(NewCorrector: TSpeechCorrector);
Begin
  EnterCriticalSection(StateLock);
  Try
    Corrector := NewCorrector;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Procedure TCorrectionThread.SetLoaded(NewLoaded: Boolean; Const Reason: String);
Begin
  EnterCriticalSection(StateLock);
  Try
    Loaded := NewLoaded;
    LoadReason := Reason;
  Finally
    LeaveCriticalSection(StateLock);
  End;
  RTLEventSetEvent(LoadedEvent);
End;

Function TCorrectionThread.WaitForLoad(Out Reason: String): Boolean;
Begin
  RTLEventWaitFor(LoadedEvent);
  { Kept set, so that a second call does not wait for ever. }
  RTLEventSetEvent(LoadedEvent);
  EnterCriticalSection(StateLock);
  Try
    Result := Loaded;
    Reason := LoadReason;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Procedure TCorrectionThread.AddJob(Const Job: TCorrectionJob);
Begin
  EnterCriticalSection(StateLock);
  Try
    SetLength(Jobs, Length(Jobs) + 1);
    Jobs[High(Jobs)] := Job;
  Finally
    LeaveCriticalSection(StateLock);
  End;
  RTLEventSetEvent(WakeEvent);
End;

Function TCorrectionThread.TakeJob(Out Job: TCorrectionJob): Boolean;
Begin
  Job := Default(TCorrectionJob);
  EnterCriticalSection(StateLock);
  Try
    Result := Length(Jobs) > 0;
    If Result Then
      Begin
        Job := Jobs[0];
        Delete(Jobs, 0, 1);
        { Under the lock, so that a Discard after this stops this job and one before it does not. }
        Corrector.Resume;
      End;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Function TCorrectionThread.TakeResult(Out NextResult: TCorrectionResult): Boolean;
Begin
  NextResult := Default(TCorrectionResult);
  EnterCriticalSection(StateLock);
  Try
    Result := Length(Results) > 0;
    If Result Then
      Begin
        NextResult := Results[0];
        Delete(Results, 0, 1);
      End;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Procedure TCorrectionThread.Discard;
Begin
  EnterCriticalSection(StateLock);
  Try
    Jobs := Nil;
    Results := Nil;
    If Assigned(Corrector) Then
      Corrector.Abort;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Procedure TCorrectionThread.RunJob(Const Job: TCorrectionJob);
Var
  JobResult: TCorrectionResult;
Begin
  JobResult := Default(TCorrectionResult);
  JobResult.Session := Job.Session;
  Try
    JobResult.Passed := Corrector.Recognise(PrepareSamples(Job.Samples), Job.SampleRate, JobResult.ResultText);
    If Not JobResult.Passed Then
      JobResult.ResultText := Corrector.LastError;
  Except
    On Error: Exception Do
      Begin
        JobResult.Passed := False;
        JobResult.ResultText := Error.Message;
      End;
  End;
  EnterCriticalSection(StateLock);
  Try
    SetLength(Results, Length(Results) + 1);
    Results[High(Results)] := JobResult;
  Finally
    LeaveCriticalSection(StateLock);
  End;
End;

Procedure TCorrectionThread.RunJobs;
Var
  Job: TCorrectionJob;
  NewCorrector: TSpeechCorrector;
  Passed: Boolean;
Begin
  NewCorrector := CorrectorClass.Create(CorrectorOptions);
  Try
    SetCorrector(NewCorrector);
    Passed := NewCorrector.Load;
    SetLoaded(Passed, NewCorrector.LastError);
    While Passed And Not Terminated Do
      If TakeJob(Job) Then
        RunJob(Job)
      Else
        RTLEventWaitFor(WakeEvent);
  Finally
    SetCorrector(Nil);
    NewCorrector.Free;
  End;
End;

Procedure TCorrectionThread.Execute;
Begin
  { C and C++ libraries do not expect the traps that Free Pascal enables. This is per thread. }
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  Try
    RunJobs;
  Except
    On Error: Exception Do
      SetLoaded(False, Error.Message);
  End;
End;

Constructor TCorrectedSpeechEngine.CreateFor(LiveEngine: TSpeechEngine; CorrectorClass: TSpeechCorrectorClass);
Begin
  Inherited Create(LiveEngine.Options);
  Live := LiveEngine;
  Live.OnPartial := @LivePartialText;
  Live.OnSegmentFinal := @LiveSegmentFinal;
  Live.OnSessionEnded := @LiveSessionEnded;
  Live.OnFailure := @LiveFailure;
  Correction := TCorrectionThread.Create(CorrectorClass, Options);
End;

Destructor TCorrectedSpeechEngine.Destroy;
Begin
  FreeAndNil(Correction);
  FreeAndNil(Live);
  Inherited Destroy;
End;

{ This class is not registered. CreateCorrectedEngine makes it. }
Class Function TCorrectedSpeechEngine.Kind: TSpeechEngineKind;
Begin
  Result := spkNone;
End;

Class Function TCorrectedSpeechEngine.CheckAvailable(Const EngineOptions: TSpeechEngineOptions; Out Reason: String): Boolean;
Var
  CorrectorClass: TSpeechCorrectorClass;
Begin
  CorrectorClass := FindSpeechCorrector(EngineOptions.Corrector, Reason);
  Result := Assigned(CorrectorClass) And CorrectorClass.CheckAvailable(EngineOptions, Reason);
End;

Function TCorrectedSpeechEngine.Load: Boolean;
Var
  Reason: String;
Begin
  SetLastError('');
  Result := Live.Load;
  If Not Result Then
    SetLastError(Live.LastError)
  Else
    Begin
      Result := Correction.WaitForLoad(Reason);
      SetLastError(Reason);
    End;
End;

Procedure TCorrectedSpeechEngine.ResetSession;
Begin
  { Results of an older session that are still to come carry its number. }
  Inc(CorrectionSession);
  Correction.Discard;
  Audio := Nil;
  AudioCount := 0;
  Waiting := Nil;
  LivePartial := '';
  ShownPartial := '';
  LiveEnded := False;
  Finishing := False;
End;

Procedure TCorrectedSpeechEngine.StartSession(SampleRate: Integer);
Begin
  ResetSession;
  AudioRate := SampleRate;
  Live.Start(SampleRate);
End;

Procedure TCorrectedSpeechEngine.AcceptSamples(Samples: PSmallInt; SampleCount: Integer);
Begin
  { First, because the live engine may end the segment inside its call. }
  If AudioCount + SampleCount > Length(Audio) Then
    SetLength(Audio, Max(AudioCount + SampleCount, Length(Audio) * 2));
  Move(Samples^, Audio[AudioCount], SampleCount * SizeOf(SmallInt));
  Inc(AudioCount, SampleCount);
  Live.AcceptAudio(Samples, SampleCount);
End;

Procedure TCorrectedSpeechEngine.FinishSession;
Begin
  Finishing := True;
  FinishTime := GetTickCount64;
  Live.Finish;
End;

Procedure TCorrectedSpeechEngine.CancelSession;
Begin
  Live.Cancel;
  ResetSession;
End;

Procedure TCorrectedSpeechEngine.ShowPartial;
Var
  Joined: String;
Begin
  Joined := String.Join(' ', Waiting);
  If LivePartial <> '' Then
    Joined := Trim(Joined + ' ' + LivePartial);
  If Joined = ShownPartial Then
    Exit;
  ShownPartial := Joined;
  { Text that has gone is withdrawn by an empty final. Empty partial text would change nothing. }
  If Joined = '' Then
    DoSegmentFinal('')
  Else
    DoPartial(Joined);
End;

{ Raises what is still being corrected as it is, one final for each segment. }
Procedure TCorrectedSpeechEngine.KeepWaiting;
Var
  LiveText: String;
Begin
  For LiveText In Waiting Do
    DoSegmentFinal(LiveText);
  Waiting := Nil;
  ShownPartial := '';
End;

Procedure TCorrectedSpeechEngine.Fail(Const Reason: String);
Begin
  KeepWaiting;
  { The words of a segment that has not ended yet stay on the screen. }
  ShowPartial;
  Live.Cancel;
  Correction.Discard;
  DoFailure(Reason);
End;

Procedure TCorrectedSpeechEngine.EndWhenDone;
Begin
  If LiveEnded And (Length(Waiting) = 0) Then
    DoSessionEnded;
End;

Procedure TCorrectedSpeechEngine.LivePartialText(Sender: TObject; Const SpokenText: String);
Begin
  LivePartial := Trim(SpokenText);
  ShowPartial;
End;

Procedure TCorrectedSpeechEngine.LiveSegmentFinal(Sender: TObject; Const SpokenText: String);
Var
  Job: TCorrectionJob;
Begin
  LivePartial := '';
  If Trim(SpokenText) <> '' Then
    Begin
      SetLength(Waiting, Length(Waiting) + 1);
      Waiting[High(Waiting)] := Trim(SpokenText);
      Job.Session := CorrectionSession;
      Job.SampleRate := AudioRate;
      Job.Samples := Copy(Audio, 0, AudioCount);
      Correction.AddJob(Job);
    End;
  AudioCount := 0;
  ShowPartial;
End;

Procedure TCorrectedSpeechEngine.LiveSessionEnded(Sender: TObject);
Begin
  LiveEnded := True;
  EndWhenDone;
End;

Procedure TCorrectedSpeechEngine.LiveFailure(Sender: TObject; Const Reason: String);
Begin
  Fail(Reason);
End;

Procedure TCorrectedSpeechEngine.Poll;
Var
  NextResult: TCorrectionResult;
  FinalText: String;
Begin
  If SessionActive Then
    Live.Poll;
  While SessionActive And Correction.TakeResult(NextResult) Do
    If (NextResult.Session = CorrectionSession) And (Length(Waiting) > 0) Then
      Begin
        If Not NextResult.Passed Then
          Begin
            Fail(NextResult.ResultText);
            Exit;
          End;
        FinalText := Trim(NextResult.ResultText);
        { The live engine did hear something, so silence is not believed. }
        If FinalText = '' Then
          FinalText := Waiting[0];
        Delete(Waiting, 0, 1);
        DoSegmentFinal(FinalText);
        ShownPartial := '';
        ShowPartial;
      End;
  If SessionActive Then
    EndWhenDone;
  If SessionActive And Finishing And (GetTickCount64 - FinishTime > SpeechCorrectionDeadlineMs) Then
    Fail(CorrectionLateMessage);
End;

End.
