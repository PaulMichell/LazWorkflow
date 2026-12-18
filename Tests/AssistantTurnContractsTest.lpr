Program AssistantTurnContractsTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, SysUtils, AssistantCapabilities, AssistantCompatibleBackend, AssistantEvents,
  AssistantConversation, AssistantImages, AssistantTurnContracts;

Type
  TRecorder = Class(TInterfacedObject, IAssistantTurnEvents, IAssistantTurnTools)
  Public
    PublishedRun, FinishedRun, ToolRun: String;
    Procedure Publish(Const RunId: String; Const Event: TAssistantEvent);
    Procedure Finish(Const RunId: String; Const Snapshot: TAssistantTurnSnapshot);
    Function Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
  End;

  TFakeBackend = Class(TAssistantTurnBackend)
  Protected
    Procedure DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin); Override;
    Procedure DoResume(Const Request: TAssistantTurnRequest); Override;
  Public
    Procedure Start(Const Request: TAssistantTurnRequest); Override;
    Procedure Cancel(Const RunId: String); Override;
  End;

Procedure Check(Value: Boolean; Const Description: String);
Begin
  If Not Value Then
    Raise Exception.Create(Description);
  WriteLn('ok   ', Description);
End;

Procedure TRecorder.Publish(Const RunId: String; Const Event: TAssistantEvent);
Begin
  If (Event.Kind = aekSteerQueued) And (Event.PromptOrigin = poManual) And (Event.Text = 'more') Then
    PublishedRun := RunId;
End;

Procedure TRecorder.Finish(Const RunId: String; Const Snapshot: TAssistantTurnSnapshot);
Begin
  If Snapshot.Done And (Snapshot.Fault = afkCancelled) Then
    FinishedRun := RunId;
End;

Function TRecorder.Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
Begin
  ToolRun := RunId;
  Output := 'answer';
  Result := (CallId = 'call') And (ToolName = 'read_file') And (ArgumentsJSON = '{}');
End;

Procedure TFakeBackend.Start(Const Request: TAssistantTurnRequest);
Var
  Value: TAssistantTurnInput;
  Output: String;
Begin
  Value := Request.Snapshot;
  Check(Value.PromptOrigin = poHarness, 'harness origin survives the request snapshot');
  Check((Value.Attachments[0].Id = 'image') And (Value.ModelInput = 'input'), 'attachment and text snapshot');
  Check(Tools.Execute(Value.RunId, 'call', Value.Tools[0].Name, '{}', Output) And (Output = 'answer'), 'tool snapshot and gateway');
End;

Procedure TFakeBackend.Cancel(Const RunId: String);
Var
  Snapshot: TAssistantTurnSnapshot;
Begin
  Snapshot := Default(TAssistantTurnSnapshot);
  Snapshot.Done := True;
  Snapshot.Fault := afkCancelled;
  Events.Finish(RunId, Snapshot);
End;

Procedure TFakeBackend.DoSteer(Const RunId, MessageText: String; Const Attachments: TAssistantImageRefArray; Origin: TAssistantPromptOrigin);
Var
  Event: TAssistantEvent;
Begin
  Event := Default(TAssistantEvent);
  Event.Kind := aekSteerQueued;
  Event.PromptOrigin := Origin;
  Event.Text := MessageText;
  Events.Publish(RunId, Event);
End;

Procedure TFakeBackend.DoResume(Const Request: TAssistantTurnRequest);
Begin
  Start(Request);
End;

Procedure RegisterFake(Const Id: String; Managed: Boolean);
Var
  Info: TAssistantBackendInfo;
Begin
  Info := Default(TAssistantBackendInfo);
  Info.Id := Id;
  Info.DisplayName := Id;
  Info.ReadyKind := erSignedIn;
  Info.Support := AbsentCapabilitySet;
  If Managed Then
    Begin
      Info.Support[acSteer] := asNative;
      Info.Continuity := acoRuntimeSession;
    End;
  RegisterAssistantBackend(Info);
  RegisterAssistantTurnFactory(Id, TFakeBackend);
End;

Procedure TestContracts;
Var
  Recorder: TRecorder;
  Sink: IAssistantTurnEvents;
  Gateway: IAssistantTurnTools;
  Backend: IAssistantTurnBackend;
  Value: TAssistantTurnInput;
  Request: TAssistantTurnRequest;
  Info: TAssistantBackendInfo;
  Rejected: Boolean;
Begin
  Recorder := TRecorder.Create;
  Sink := Recorder;
  Gateway := Recorder;
  Check(FindAssistantBackend('openai-compatible', Info) And (Info.ReadyKind = erModel) And Not HasAssistantTurnFactory(Info.Id),
    'compatible factory is linked by its turn unit');
  Info := Default(TAssistantBackendInfo);
  Info.Id := 'noninteractive-test';
  Info.DisplayName := 'Noninteractive';
  Info.ReadyKind := erNone;
  Info.Support := AbsentCapabilitySet;
  RegisterAssistantBackend(Info);
  Rejected := False;
  Try
    RegisterAssistantTurnFactory('noninteractive-test', TFakeBackend);
  Except
    On E: EAssistantTurnUnavailable Do Rejected := True;
  End;
  Check(Rejected, 'noninteractive registration rejected');
  Rejected := False;
  Try
    Backend := CreateAssistantTurnBackend('missing', Sink, Gateway);
  Except
    On E: EAssistantTurnUnavailable Do Rejected := True;
  End;
  Check(Rejected, 'missing factory rejected');
  RegisterFake('local-test', False);
  RegisterFake('managed-test', True);
  Check(HasAssistantTurnFactory('managed-test'), 'registered factory available');
  Rejected := False;
  Try
    RegisterAssistantTurnFactory('managed-test', TFakeBackend);
  Except
    On E: EAssistantTurnUnavailable Do Rejected := True;
  End;
  Check(Rejected, 'duplicate factory rejected');

  Value := Default(TAssistantTurnInput);
  Value.RunId := 'first';
  Value.ModelInput := 'input';
  Value.PromptOrigin := poHarness;
  SetLength(Value.Attachments, 1);
  Value.Attachments[0].Id := 'image';
  SetLength(Value.Tools, 1);
  Value.Tools[0].Name := 'read_file';
  Request := TAssistantTurnRequest.Create(Value);
  Value.Attachments[0].Id := 'changed';
  Value.Tools[0].Name := 'changed';
  Value := Request.Snapshot;
  Value.Attachments[0].Id := 'changed again';
  Value.Tools[0].Name := 'changed again';
  Backend := CreateAssistantTurnBackend('local-test', Sink, Gateway);
  Backend.Start(Request);
  Check(Recorder.ToolRun = 'first', 'start routes run identity');
  Rejected := False;
  Try
    Backend.Steer('first', 'more', Nil, poManual);
  Except
    On E: EAssistantTurnUnavailable Do Rejected := True;
  End;
  Check(Rejected And (Recorder.PublishedRun = ''), 'steering gated');
  Rejected := False;
  Try
    Backend.Resume(Request);
  Except
    On E: EAssistantTurnUnavailable Do Rejected := True;
  End;
  Check(Rejected, 'resume gated');
  Backend.Cancel('first');
  Check(Recorder.FinishedRun = 'first', 'cancel reaches event sink');

  Backend := CreateAssistantTurnBackend('managed-test', Sink, Gateway);
  Value := Request.Snapshot;
  Value.RunId := 'second';
  Backend.Resume(TAssistantTurnRequest.Create(Value));
  Backend.Steer('second', 'more', Nil, poManual);
  Check((Recorder.ToolRun = 'second') And (Recorder.PublishedRun = 'second'), 'resume and steering delivered');
  Backend.Cancel('second');
End;

Begin
  TestContracts;
End.
