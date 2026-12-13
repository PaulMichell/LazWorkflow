Program AssistantToolGatewayTest;

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Classes, SysUtils, AssistantToolGateway, AssistantToolBroker, AssistantToolSpecs, AssistantToolWire,
  AssistantTools, AssistantConversation, AssistantConfig, AssistantImages, AssistantWorkTarget,
  AssistantIDEWorkspace, AssistantMCPProtocol, AssistantMCPBridge;

Type
  TDecision = (dcAllow, dcReject, dcSwitch, dcCancel);
  TReviewer = Class
    Function Approve(Const Tool, Path, OldText, NewText: String): Boolean;
  End;

Const
  Move = '{"path":"source.txt","new_path":"destination.txt"}';
  ReadSource = '{"path":"source.txt","limit":2}';

Var
  Workspace: TAssistantIDEWorkspace;
  Broker: TAssistantToolBroker;
  Bridge: TMCPBrokerBridge;
  Reviewer: TReviewer;
  Gateway: IAssistantToolGateway;
  Decision: TDecision;
  Calls: Integer;
  Kind: TAssistantToolWireKind;
  Root, Other, Reply, Problem, RunId: String;

Procedure Check(Value: Boolean; Const Description: String);
Begin
  If Not Value Then Raise Exception.Create('FAIL ' + Description + ' ' + Problem + ' ' + Reply);
  WriteLn('ok   ', Kind, ' ', Description);
End;

Function Decide(Const Id: String): Boolean;
Var
  ErrorText: String;
Begin
  Inc(Calls);
  If Id = '' Then Raise Exception.Create('missing approval ID');
  Case Decision Of
    dcReject: Exit(False);
    dcSwitch: Check(AssistantTarget.SelectFolder(Other, ErrorText), 'switch inside approval');
    dcCancel:
      If Kind = twkMCP Then Bridge.Cancel Else Gateway.Revoke;
  Else
  End;
  Result := True;
End;

Function TReviewer.Approve(Const Tool, Path, OldText, NewText: String): Boolean;
Begin
  Result := Decide(Broker.ApprovalCallId);
End;

Function Review(Const ToolName, ToolId, ArgumentsJson: String; Aborting: TAssistantApprovalAbort; Out ErrorText: String; Out Handled: Boolean): Boolean;
Begin
  ErrorText := '';
  Handled := True;
  Result := Decide(ToolId);
End;

Procedure BeginRun(Mode: TAssistantMode);
Var
  Names: TStringList;
  Catalogue: String;
Begin
  Check(AssistantTarget.SelectFolder(Root, Problem), 'select target');
  If Kind = twkMCP Then
    RunId := Bridge.BeginRun(AssistantWriteScopeForMode(Mode), Mode)
  Else
    Begin
      Names := TStringList.Create;
      Try
        Names.Add('read_file');
        Names.Add('rename_path');
        Names.Add('write_file');
        Catalogue := RenderAssistantToolNames(Names, Kind, False, EmptyToolRenderNotes);
      Finally
        Names.Free;
      End;
      RunId := NewMonitorConversationId;
      Gateway := NewToolGateway(RunId, AssistantTarget.Identity, Catalogue, Mode, AssistantWriteScopeForMode(Mode));
    End;
  Calls := 0;
End;

Function Invoke(Const Id, CallId, Name, Arguments: String): Boolean;
Var
  Images: TMCPToolImages;
  Refs: TAssistantImageRefArray;
Begin
  Reply := '';
  Problem := '';
  If Kind = twkMCP Then
    Exit(Broker.ExecuteCall(Id, CallId, Name, Arguments, Reply, Problem, Images));
  Result := Gateway.Submit(Id, CallId, Name, Arguments, AssistantTarget.Identity, Problem) And
    ExecuteAssistantToolForMode(Name, Arguments, CallId, Gateway.Mode, Reply, Problem, Refs, False, Gateway);
End;

Function Unchanged: Boolean;
Begin
  Result := FileExists(Root + 'source.txt') And Not FileExists(Root + 'destination.txt') And
    Not FileExists(Other + 'destination.txt') And Not FileExists(Root + 'extra.txt');
End;

Procedure Exercise;
Var
  Old: String;
  Lines: TStringList;
Begin
  Lines := TStringList.Create;
  Try
    Lines.Add('fixture');
    Lines.SaveToFile(Root + 'source.txt');
  Finally
    Lines.Free;
  End;
  Decision := dcAllow;
  BeginRun(amInspect);
  Check(Invoke(RunId, 'read', 'read_file', ReadSource) And (Pos('fixture', Reply) > 0), 'read');
  Check(Not Invoke(RunId, 'write', 'write_file', '{"path":"extra.txt","content":"forbidden"}') And
    (Problem <> '') And Unchanged And (Calls = 0), 'forbidden write');
  Old := RunId;
  BeginRun(amBuild);
  Check(Not Invoke(Old, 'stale', 'rename_path', Move) And Unchanged And (Calls = 0), 'stale run');
  Check(Not Invoke(RunId, 'bad', 'rename_path', '{"path":2,"new_path":"x"}') And Unchanged And (Calls = 0), 'invalid arguments');
  Decision := dcReject;
  Check(Not Invoke(RunId, 'reject', 'rename_path', Move) And Unchanged And (Calls = 1), 'approval rejected');
  Decision := dcAllow;
  Check(Not Invoke(RunId, 'reject', 'rename_path', Move) And Unchanged And (Calls = 1), 'denial cannot be replayed');
  Decision := dcSwitch;
  Check(Not Invoke(RunId, 'switch', 'rename_path', Move) And Unchanged And (Calls = 2), 'switched during approval');
  BeginRun(amBuild);
  Decision := dcCancel;
  Check(Not Invoke(RunId, 'cancel', 'rename_path', Move) And Unchanged And (Calls = 1), 'cancelled during approval');
  BeginRun(amBuild);
  Decision := dcAllow;
  Check(Invoke(RunId, 'once', 'rename_path', Move) And (Calls = 1) And FileExists(Root + 'destination.txt') And
    Not FileExists(Root + 'source.txt'), 'approved once');
  Check(Not Invoke(RunId, 'once', 'rename_path', '{"path":"destination.txt","new_path":"source.txt"}') And
    (Pos('Duplicate', Problem) > 0) And (Calls = 1) And FileExists(Root + 'destination.txt'), 'duplicate blocked before approval');
  DeleteFile(Root + 'destination.txt');
End;

Var
  SavedMode: String;
Begin
  Root := IncludeTrailingPathDelimiter(ExpandFileName('Temporary/Gateway-' + NewMonitorConversationId));
  Other := Root + 'second' + PathDelim;
  ForceDirectories(Other);
  Workspace := TAssistantIDEWorkspace.Create;
  Broker := TAssistantToolBroker.Create(Workspace);
  Bridge := TMCPBrokerBridge.Create(Broker);
  Reviewer := TReviewer.Create;
  SavedMode := AssistantChatConfig.ApprovalMode;
  Try
    AssistantChatConfig.ApprovalMode := 'ask';
    SetAssistantRemoteApproval(@Review);
    Broker.OnApproval := @Reviewer.Approve;
    For Kind := Low(TAssistantToolWireKind) To High(TAssistantToolWireKind) Do Exercise;
  Finally
    SetAssistantRemoteApproval(Nil);
    AssistantChatConfig.ApprovalMode := SavedMode;
    Bridge.Free;
    Broker.Free;
    Reviewer.Free;
    Workspace.Free;
    AssistantTarget.SelectProject;
    RemoveDir(Other);
    RemoveDir(Root);
  End;
End.
