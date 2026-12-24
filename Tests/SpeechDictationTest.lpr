Program SpeechDictationTest;

{ Dictation session, spacing, limit and deadline checks. Needs no memo, microphone or engine (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE OBJFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  SysUtils, SpeechDictation;

Type
  { Follows each step as TSpellMemo's provisional span does: the selection stays until the first text is shown, and
    showing empty text puts it back. }
  TFakeMemo = Class
    Dictation: TSpeechDictation;
    BeforeText, SelectedText, SpanText, AfterText: String;
    Session, Commits, Cancels: Integer;
    Constructor Create(Const NewBefore, NewSelected, NewAfter: String);
    Destructor Destroy; Override;
    Procedure Listen;
    Procedure Apply(Const Step: TDictationStep);
    Procedure Hear(Const SpokenText: String);
    Procedure Finish(Const SpokenText: String);
    Function Shown: String;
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

Procedure CheckText(Const Name, Expected, Actual: String);
Begin
  Check(Name, Expected = Actual);
  If Expected <> Actual Then
    WriteLn('     expected "', Expected, '", got "', Actual, '"');
End;

Constructor TFakeMemo.Create(Const NewBefore, NewSelected, NewAfter: String);
Begin
  Inherited Create;
  Dictation := TSpeechDictation.Create;
  BeforeText := NewBefore;
  SelectedText := NewSelected;
  AfterText := NewAfter;
  Listen;
End;

Destructor TFakeMemo.Destroy;
Begin
  FreeAndNil(Dictation);
  Inherited Destroy;
End;

Procedure TFakeMemo.Listen;
Begin
  Session := Dictation.Start(BeforeText, AfterText);
  Dictation.Ready(Session);
End;

Procedure TFakeMemo.Apply(Const Step: TDictationStep);
Begin
  If Step.ShowSpan Then
    SpanText := Step.SpanText;
  If Step.CommitSpan Then
    Begin
      If SpanText <> '' Then
        Begin
          BeforeText := BeforeText + SpanText;
          Inc(Commits);
        End
      Else
        BeforeText := BeforeText + SelectedText;
      SpanText := '';
      SelectedText := '';
    End;
  If Step.CancelEngine Then
    Inc(Cancels);
End;

Procedure TFakeMemo.Hear(Const SpokenText: String);
Begin
  Apply(Dictation.PartialResult(Session, SpokenText));
End;

Procedure TFakeMemo.Finish(Const SpokenText: String);
Begin
  Apply(Dictation.SegmentFinal(Session, SpokenText));
End;

Function TFakeMemo.Shown: String;
Begin
  If SpanText <> '' Then
    Result := BeforeText + SpanText + AfterText
  Else
    Result := BeforeText + SelectedText + AfterText;
End;

Procedure CheckSpacing(Const Name, NewBefore, NewSelected, NewAfter, Expected: String);
Var
  Memo: TFakeMemo;
Begin
  Memo := TFakeMemo.Create(NewBefore, NewSelected, NewAfter);
  Try
    Memo.Finish(' there ');
    CheckText(Name, Expected, Memo.Shown);
  Finally
    Memo.Free;
  End;
End;

Procedure TestSpacing;
Begin
  CheckSpacing('empty memo gets no spaces', '', '', '', 'there');
  CheckSpacing('caret after a space', 'Hello ', '', 'world', 'Hello there world');
  CheckSpacing('caret before a space', 'Hello', '', ' world', 'Hello there world');
  CheckSpacing('caret between spaces', 'Hello ', '', ' world', 'Hello there world');
  CheckSpacing('caret inside text', 'Hello', '', 'world', 'Hello there world');
  CheckSpacing('selection is replaced', 'Hello ', 'big', ' world', 'Hello there world');
  CheckSpacing('line breaks count as spaces', 'Hello' + LineEnding, '', LineEnding + 'world',
    'Hello' + LineEnding + 'there' + LineEnding + 'world');
  CheckSpacing('no-break spaces count as spaces', 'Hello'#$C2#$A0, '', #$C2#$A0'world', 'Hello'#$C2#$A0'there'#$C2#$A0'world');
  CheckSpacing('accented letters are not spaces', 'à', '', 'à', 'à there à');
End;

Procedure TestPhases;
Var
  Dictation: TSpeechDictation;
  Session: Integer;
  Step: TDictationStep;
Begin
  Dictation := TSpeechDictation.Create;
  Try
    Check('starts idle', (Dictation.Phase = dpIdle) And (Dictation.StatusText = ''));
    Session := Dictation.Start('', '');
    Check('start loads', (Session > 0) And (Dictation.Phase = dpLoading) And (Dictation.StatusText = DictationLoadingMessage));
    Check('a second start is refused', (Dictation.Start('', '') = 0) And (Dictation.Session = Session));
    Dictation.Ready(Session - 1);
    Check('an old ready is ignored', Dictation.Phase = dpLoading);
    Dictation.Ready(Session);
    Check('ready listens', (Dictation.Phase = dpListening) And (Dictation.StatusText = DictationListeningMessage));
    Step := Dictation.Stop(0);
    Check('stop waits for the final', (Dictation.Phase = dpAwaitingFinal) And (Dictation.StatusText = DictationFinishingMessage) And
      Not (Step.ShowSpan Or Step.CommitSpan Or Step.CancelEngine));
    Dictation.Ready(Session);
    Check('ready does not undo a stop', Dictation.Phase = dpAwaitingFinal);
    Dictation.SessionEnded(Session);

    Session := Dictation.Start('', '');
    Step := Dictation.Stop(0);
    Check('stop while loading closes at once', (Dictation.Phase = dpIdle) And Step.CancelEngine And (Dictation.StatusText = ''));
    Dictation.Ready(Session);
    Check('a late ready does not reopen it', Dictation.Phase = dpIdle);

    Session := Dictation.Start('', '');
    Dictation.Failed(Session, 'No model.');
    Check('failure while loading gives its reason', (Dictation.Phase = dpIdle) And (Dictation.StatusText = 'No model.'));
    Dictation.Start('', '');
    Check('start clears the old message', Dictation.Message = '');
  Finally
    Dictation.Free;
  End;
End;

Procedure TestSegments;
Var
  Memo: TFakeMemo;
Begin
  Memo := TFakeMemo.Create('Keep', '', 'end');
  Try
    Memo.Hear('Hel');
    CheckText('partial is shown', 'Keep Hel end', Memo.Shown);
    Memo.Hear('Hello');
    CheckText('partial replaces the last one', 'Keep Hello end', Memo.Shown);
    Check('partials commit nothing', Memo.Commits = 0);
    Memo.Finish('Hello there');
    CheckText('final replaces the partial', 'Keep Hello there end', Memo.Shown);
    Check('final keeps listening', (Memo.Commits = 1) And (Memo.Dictation.Phase = dpListening));
    Memo.Hear('big');
    CheckText('second segment has single spaces', 'Keep Hello there big end', Memo.Shown);
    Memo.Finish('big wide');
    Memo.Finish('world');
    CheckText('three segments', 'Keep Hello there big wide world end', Memo.Shown);
    Check('one commit for each segment', Memo.Commits = 3);
    Memo.Apply(Memo.Dictation.Stop(0));
    Memo.Finish('');
    Memo.Apply(Memo.Dictation.SessionEnded(Memo.Session));
    Check('an empty last segment is not an error', (Memo.Dictation.Phase = dpIdle) And (Memo.Dictation.Message = ''));
    CheckText('ending changes no text', 'Keep Hello there big wide world end', Memo.Shown);
  Finally
    Memo.Free;
  End;

  Memo := TFakeMemo.Create('Hello', '', '');
  Try
    Memo.Finish('there');
    Memo.Finish('world');
    CheckText('segments at the end of the text', 'Hello there world', Memo.Shown);
    Memo.Hear('again');
    Memo.Apply(Memo.Dictation.SessionEnded(Memo.Session));
    CheckText('an end without a final keeps the partial', 'Hello there world again', Memo.Shown);
    Check('an end the user did not ask for is reported', Memo.Dictation.Message = DictationStoppedMessage);
  Finally
    Memo.Free;
  End;
End;

Procedure TestEmptyFinals;
Var
  Memo: TFakeMemo;
Begin
  Memo := TFakeMemo.Create('Hello ', 'brave', ' world');
  Try
    CheckText('listening leaves the selection', 'Hello brave world', Memo.Shown);
    Memo.Hear('  ');
    Memo.Finish('');
    CheckText('silence leaves the selection', 'Hello brave world', Memo.Shown);
    Check('silence keeps listening', Memo.Dictation.Phase = dpListening);
    Memo.Hear('bold');
    Memo.Hear(' ');
    CheckText('a blank partial keeps the last one', 'Hello bold world', Memo.Shown);
    Memo.Finish('  ');
    CheckText('an empty final withdraws the partial', 'Hello brave world', Memo.Shown);
    Memo.Finish('new');
    CheckText('the next segment still replaces the selection', 'Hello new world', Memo.Shown);
  Finally
    Memo.Free;
  End;

  Memo := TFakeMemo.Create('Hello ', 'brave', ' world');
  Try
    Memo.Apply(Memo.Dictation.Stop(0));
    Memo.Finish('');
    Memo.Apply(Memo.Dictation.SessionEnded(Memo.Session));
    CheckText('stop before any speech restores the text', 'Hello brave world', Memo.Shown);
    Check('stop before any speech says so', (Memo.Dictation.Phase = dpIdle) And (Memo.Dictation.Message = DictationNoSpeechMessage));
    Check('nothing was committed', Memo.Commits = 0);
  Finally
    Memo.Free;
  End;
End;

Procedure TestStaleResults;
Var
  Memo: TFakeMemo;
  OldSession: Integer;
Begin
  Memo := TFakeMemo.Create('Keep', '', '');
  Try
    Memo.Hear('Hello');
    OldSession := Memo.Session;
    Memo.Apply(Memo.Dictation.KeepAndClose);
    CheckText('closing keeps the partial', 'Keep Hello', Memo.Shown);
    Check('closing cancels the engine without a message', (Memo.Cancels = 1) And (Memo.Dictation.StatusText = ''));
    Memo.Hear('late');
    Memo.Finish('late');
    Memo.Apply(Memo.Dictation.SessionEnded(OldSession));
    Memo.Apply(Memo.Dictation.Failed(OldSession, 'late'));
    Memo.Apply(Memo.Dictation.KeepAndClose);
    CheckText('results after closing are ignored', 'Keep Hello', Memo.Shown);
    Check('and leave no message', (Memo.Dictation.Message = '') And (Memo.Cancels = 1));

    Memo.Listen;
    Check('each session has a new number', Memo.Session > OldSession);
    Memo.Apply(Memo.Dictation.PartialResult(OldSession, 'stale'));
    Memo.Apply(Memo.Dictation.SegmentFinal(OldSession, 'stale'));
    Memo.Apply(Memo.Dictation.SessionEnded(OldSession));
    Memo.Apply(Memo.Dictation.Failed(OldSession, 'stale'));
    CheckText('an old session cannot change a new one', 'Keep Hello', Memo.Shown);
    Check('the new session still listens', Memo.Dictation.Phase = dpListening);
    Memo.Finish('again');
    CheckText('the new session works', 'Keep Hello again', Memo.Shown);

    Memo.Hear('waiting');
    Memo.Apply(Memo.Dictation.Stop(0));
    Memo.Apply(Memo.Dictation.KeepAndClose);
    Check('closing does not wait for the final', Memo.Dictation.Phase = dpIdle);
    Memo.Finish('other words');
    CheckText('a final after closing is ignored', 'Keep Hello again waiting', Memo.Shown);
  Finally
    Memo.Free;
  End;
End;

Procedure TestDeadline;
Const
  StopTime = 1000;
Var
  Memo: TFakeMemo;
Begin
  Memo := TFakeMemo.Create('Keep', '', '');
  Try
    Memo.Hear('Hello');
    Memo.Apply(Memo.Dictation.CheckDeadline(High(QWord)));
    Check('no deadline while listening', Memo.Dictation.Phase = dpListening);
    Memo.Apply(Memo.Dictation.Stop(StopTime));
    CheckText('stop keeps the partial', 'Keep Hello', Memo.Shown);
    Memo.Apply(Memo.Dictation.Stop(StopTime + 3000));
    Memo.Apply(Memo.Dictation.CheckDeadline(StopTime + 3999));
    Check('still waiting just before the deadline', Memo.Dictation.Phase = dpAwaitingFinal);
    Memo.Finish('Hello there');
    CheckText('a late final before the deadline is used', 'Keep Hello there', Memo.Shown);
    Memo.Apply(Memo.Dictation.SessionEnded(Memo.Session));
    Memo.Apply(Memo.Dictation.CheckDeadline(StopTime + 9000));
    Check('no deadline after the end', (Memo.Dictation.Message = '') And (Memo.Cancels = 0));

    Memo.Listen;
    Memo.Hear('friend');
    Memo.Apply(Memo.Dictation.Stop(StopTime));
    Memo.Apply(Memo.Dictation.Stop(StopTime + 3000));
    Memo.Apply(Memo.Dictation.CheckDeadline(StopTime + 4000));
    Check('a second stop does not extend the deadline', Memo.Dictation.Phase = dpIdle);
    Check('expiry cancels and is reported', (Memo.Cancels = 1) And (Memo.Dictation.StatusText = DictationExpiredMessage));
    Memo.Finish('other words');
    CheckText('expiry keeps the partial and ignores the final', 'Keep Hello there friend', Memo.Shown);
    Check('the message stays', Memo.Dictation.Message = DictationExpiredMessage);
  Finally
    Memo.Free;
  End;
End;

Procedure TestFailure;
Var
  Memo: TFakeMemo;
Begin
  Memo := TFakeMemo.Create('Keep ', 'this', ' text.');
  Try
    Memo.Apply(Memo.Dictation.Failed(Memo.Session, DictationMicrophoneMessage));
    CheckText('failure without speech restores the text', 'Keep this text.', Memo.Shown);
    Check('failure gives its reason', (Memo.Dictation.Phase = dpIdle) And (Memo.Dictation.StatusText = DictationMicrophoneMessage));
    Memo.Finish('other words');
    CheckText('a final after failure is ignored', 'Keep this text.', Memo.Shown);
  Finally
    Memo.Free;
  End;

  Memo := TFakeMemo.Create('Keep ', 'this', ' text.');
  Try
    Memo.Hear('that');
    Memo.Apply(Memo.Dictation.Failed(Memo.Session, ' '));
    CheckText('failure keeps partial text', 'Keep that text.', Memo.Shown);
    Check('failure commits it once', Memo.Commits = 1);
    Check('failure without a reason has a message', Memo.Dictation.Message = DictationFailedMessage);
  Finally
    Memo.Free;
  End;
End;

Procedure TestLimit;
Var
  Memo: TFakeMemo;
  Existing: String;
Begin
  Check('the message states the limit', Pos(IntToStr(DictationTextLimit), DictationTooLongMessage) > 0);
  Existing := StringOfChar('a', DictationTextLimit);
  Memo := TFakeMemo.Create(Existing, '', '');
  Try
    Memo.Hear('more');
    Check('a full memo does not grow', Memo.Shown = Existing);
    Check('the limit ends the session', (Memo.Dictation.Phase = dpIdle) And (Memo.Cancels = 1) And
      (Memo.Dictation.Message = DictationTooLongMessage));
    Memo.Finish('still more');
    Check('a final after the limit is ignored', Memo.Shown = Existing);
  Finally
    Memo.Free;
  End;

  { Room for a space and four characters, then for nothing. The accented letters are two bytes each. }
  Existing := StringOfChar('a', DictationTextLimit - 5);
  Memo := TFakeMemo.Create(Existing, '', '');
  Try
    Memo.Hear('éééé');
    Check('text may reach the limit, counted in characters', Memo.Shown = Existing + ' éééé');
    Memo.Hear('ééééé');
    Check('one more withdraws the segment', (Memo.Shown = Existing) And (Memo.Dictation.Message = DictationTooLongMessage));
    Memo.Listen;
    Memo.Finish('éééé');
    Memo.Finish('b');
    Check('earlier segments count and are kept', (Memo.Shown = Existing + ' éééé') And (Memo.Dictation.Phase = dpIdle));
  Finally
    Memo.Free;
  End;

  Memo := TFakeMemo.Create('', StringOfChar('a', DictationTextLimit), '');
  Try
    Memo.Finish('short');
    CheckText('a replaced selection does not count', 'short', Memo.Shown);
  Finally
    Memo.Free;
  End;
End;

Begin
  Failures := 0;
  TestSpacing;
  TestPhases;
  TestSegments;
  TestEmptyFinals;
  TestStaleResults;
  TestDeadline;
  TestFailure;
  TestLimit;
  WriteLn(Failures, ' failure(s).');
  If Failures <> 0 Then
    Halt(1);
End.
