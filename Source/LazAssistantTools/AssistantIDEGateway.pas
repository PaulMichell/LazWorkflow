Unit AssistantIDEGateway;

{ Run-scoped IDE tool dispatch for interactive turns (c) 2026 Michell Computing.

  OpenRouter and other worker turns must run editor and compiler calls on the
  IDE thread. Calling them from the worker raised Access violation and ended
  the turn with that message alone. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, AssistantTurnContracts, AssistantTurnCoordinator, AssistantToolBroker;

Function OpenIDEGateway(Const Input: TAssistantTurnInput; Var Options: TAssistantTurnOptions; Broker: TAssistantToolBroker): IAssistantRunGateway;
{ Runs Method on the IDE thread and waits. Already on that thread, it calls Method directly.
  False means the call was abandoned or did not start; ErrorText says why. }
Function RunAssistantIdeCall(Method: TThreadMethod; Out ErrorText: String): Boolean;

Implementation

Uses
  SysUtils, AssistantCapabilities, AssistantConversation, AssistantTools, AssistantToolGateway, AssistantWorkTarget,
  AssistantMCPProtocol, WorkflowLog;

Const
  IdeCallPickupMs = 30000;
  IdeCallStopGraceMs = 5000;

Type
  TIDEGateway = Class;

  { One queued IDE call. The waiter and the callback each hold a reference, so a timeout cannot free it
    under the callback. }
  TIdeCall = Class
  Private
    Lock: TRTLCriticalSection;
    RefCount: Integer;
    Done: Boolean;
    Started: Boolean;
    Abandoned: Boolean;
    Method: TThreadMethod;
    ErrorText: String;
    Procedure Release;
    Procedure MarkFinished(Const Problem: String);
  Public
    Constructor Create(CallMethod: TThreadMethod);
    Destructor Destroy; Override;
    Procedure ExecuteOnMain;
    Function WaitUntilDone: Boolean;
  End;

  TIDEGateway = Class(TInterfacedObject, IAssistantRunGateway, IAssistantMediaTools)
  Private
    Policy: IAssistantToolGateway;
    Broker: TAssistantToolBroker;
    BrokerId: String;
    Function ExecuteOnIde(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String; Out Media: TTurnMedia): Boolean;
  Public
    Procedure Revoke(Const RunId: String);
    Procedure CancelApprovals(Const RunId: String);
    Function Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
    Function ExecuteMedia(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String; Out Media: TTurnMedia): Boolean;
  End;

  TGatewayBody = Class
    Owner: TIDEGateway;
    RunId, CallId, Tool, Arguments, Output: String;
    Media: TTurnMedia;
    Ok: Boolean;
    Procedure Run;
  End;

Constructor TIdeCall.Create(CallMethod: TThreadMethod);
Begin
  Inherited Create;
  InitCriticalSection(Lock);
  Method := CallMethod;
  { Waiter + queued callback. The last Release frees. }
  RefCount := 2;
End;

Destructor TIdeCall.Destroy;
Begin
  DoneCriticalSection(Lock);
  Inherited Destroy;
End;

Procedure TIdeCall.Release;
Var
  DoFree: Boolean;
Begin
  EnterCriticalSection(Lock);
  Try
    Dec(RefCount);
    DoFree := RefCount <= 0;
  Finally
    LeaveCriticalSection(Lock);
  End;
  If DoFree Then
    Free;
End;

Procedure TIdeCall.MarkFinished(Const Problem: String);
Begin
  EnterCriticalSection(Lock);
  Try
    If Problem <> '' Then
      ErrorText := Problem;
    Done := True;
  Finally
    LeaveCriticalSection(Lock);
  End;
End;

Procedure TIdeCall.ExecuteOnMain;
Var
  Skip: Boolean;
Begin
  Try
    Skip := False;
    EnterCriticalSection(Lock);
    Try
      If Abandoned Or Done Then
        Skip := True
      Else
        Started := True;
    Finally
      LeaveCriticalSection(Lock);
    End;
    If Skip Then
      MarkFinished('The IDE call did not start.')
    Else
      Try
        If Assigned(Method) Then
          Method;
        MarkFinished('');
      Except
        On E: Exception Do
          Begin
            ReportPluginException('RunAssistantIdeCall', E);
            MarkFinished('IDE call failed: ' + E.ClassName + ': ' + E.Message);
          End;
      End;
  Except
    On E: Exception Do
      Begin
        ReportPluginException('TIdeCall.ExecuteOnMain', E);
        MarkFinished('IDE call failed: ' + E.ClassName + ': ' + E.Message);
      End;
  End;
  Release;
End;

Function TIdeCall.WaitUntilDone: Boolean;
Var
  StartTick, StopTick, NowTick: QWord;
Begin
  Result := False;
  StartTick := GetTickCount64;
  StopTick := 0;
  Repeat
    NowTick := GetTickCount64;
    EnterCriticalSection(Lock);
    Try
      If Done Then
        Exit(ErrorText = '');
      If Not Started Then
        Begin
          If ToolsShouldStop Or (NowTick - StartTick >= IdeCallPickupMs) Then
            Begin
              Abandoned := True;
              Exit(False);
            End;
        End
      Else If ToolsShouldStop Or (NowTick - StartTick >= AssistantToolMaxCompileMs + 15000) Then
        Begin
          If StopTick = 0 Then
            StopTick := NowTick
          Else If NowTick - StopTick >= IdeCallStopGraceMs Then
            Begin
              Abandoned := True;
              Exit(False);
            End;
        End;
    Finally
      LeaveCriticalSection(Lock);
    End;
    Sleep(15);
  Until False;
End;

Function RunAssistantIdeCall(Method: TThreadMethod; Out ErrorText: String): Boolean;
Var
  Call: TIdeCall;
Begin
  ErrorText := '';
  If GetCurrentThreadID = MainThreadID Then
    Begin
      Try
        If Assigned(Method) Then
          Method;
        Result := True;
      Except
        On E: Exception Do
          Begin
            ReportPluginException('RunAssistantIdeCall', E);
            ErrorText := 'IDE call failed: ' + E.ClassName + ': ' + E.Message;
            Result := False;
          End;
      End;
      Exit;
    End;
  Call := TIdeCall.Create(Method);
  Try
    Try
      TThread.Queue(Nil, @Call.ExecuteOnMain);
    Except
      On E: Exception Do
        Begin
          Call.Release;
          ErrorText := 'Could not queue the IDE call: ' + E.Message;
          Exit(False);
        End;
    End;
    Result := Call.WaitUntilDone;
    If Not Result Then
      Begin
        EnterCriticalSection(Call.Lock);
        Try
          ErrorText := Call.ErrorText;
        Finally
          LeaveCriticalSection(Call.Lock);
        End;
        If ErrorText = '' Then
          If ToolsShouldStop Then
            ErrorText := 'Cancelled.'
          Else
            ErrorText := 'The IDE call did not finish.';
      End;
  Finally
    Call.Release;
  End;
End;

Function OpenIDEGateway(Const Input: TAssistantTurnInput; Var Options: TAssistantTurnOptions; Broker: TAssistantToolBroker): IAssistantRunGateway;
Var
  Channel: TIDEGateway;
  Scope: TAssistantWriteScope;
Begin
  Channel := TIDEGateway.Create;
  Result := Channel;
  Scope := AssistantWriteScopeForMode(Input.Mode);
  If Scope = awsNone Then Options.Catalogue := '[]'
  Else If Assigned(Broker) Then
    Begin
      Channel.Broker := Broker;
      Channel.BrokerId := Broker.BeginRun(Scope, Input.Mode);
      Options.Catalogue := Broker.ToolsJSON;
    End
  Else If Options.Offer.Subagents Then
    Options.Catalogue := AssistantParentToolsJson(Input.Mode)
  Else
    Options.Catalogue := BuildAssistantToolsJsonForMode(Input.Mode);
  If Options.Catalogue = '' Then Options.Catalogue := '[]';
  Channel.Policy := NewToolGateway(Input.RunId, Input.Target, Options.Catalogue, Input.Mode, Scope);
End;

Procedure TIDEGateway.Revoke(Const RunId: String);
Begin
  If RunId = Policy.RunId Then Policy.Revoke;
End;

Procedure TIDEGateway.CancelApprovals(Const RunId: String);
Begin
  If RunId <> Policy.RunId Then Exit;
  If Assigned(Broker) And (Broker.RunId = BrokerId) Then Broker.Cancel;
  Broker := Nil;
End;

Function TIDEGateway.Execute(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String): Boolean;
Var
  Media: TTurnMedia;
Begin
  Result := ExecuteMedia(RunId, CallId, ToolName, ArgumentsJSON, Output, Media);
End;

Procedure TGatewayBody.Run;
Begin
  Try
    Ok := Owner.ExecuteOnIde(RunId, CallId, Tool, Arguments, Output, Media);
  Except
    On E: Exception Do
      Begin
        ReportPluginException('TIDEGateway.ExecuteOnIde', E);
        Ok := False;
        Output := 'Tool failed: ' + E.ClassName + ': ' + E.Message;
        Media := Default(TTurnMedia);
      End;
  End;
End;

Function TIDEGateway.ExecuteOnIde(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String; Out Media: TTurnMedia): Boolean;
Var
  Failure: String;
  Pictures: TMCPToolImages;
  Index: Integer;
Begin
  Media := Default(TTurnMedia);
  Output := '';
  If Not Policy.Submit(RunId, CallId, ToolName, ArgumentsJSON, AssistantTarget.Identity, Output) Then Exit(False);
  If BrokerId <> '' Then
    Begin
      If Not Assigned(Broker) Or (Broker.RunId <> BrokerId) Then
        Begin
          Output := 'Inactive IDE broker run.';
          Exit(False);
        End;
      Result := Broker.ExecuteCall(BrokerId, CallId, ToolName, ArgumentsJSON, Output, Failure, Pictures);
      If Result Then
        Begin
          SetLength(Media.Images, Length(Pictures));
          For Index := 0 To High(Pictures) Do
            Begin
              Media.Images[Index].MimeType := Pictures[Index].MimeType;
              Media.Images[Index].Data := Pictures[Index].Data;
            End;
        End;
    End
  Else
    Result := ExecuteAssistantToolForMode(ToolName, ArgumentsJSON, CallId, Policy.Mode, Output, Failure, Media.Refs, False, Policy);
  If Not Result Then Output := Failure;
End;

Function TIDEGateway.ExecuteMedia(Const RunId, CallId, ToolName, ArgumentsJSON: String; Out Output: String; Out Media: TTurnMedia): Boolean;
Var
  Body: TGatewayBody;
  HopError: String;
Begin
  Media := Default(TTurnMedia);
  Output := '';
  Body := TGatewayBody.Create;
  Try
    Body.Owner := Self;
    Body.RunId := RunId;
    Body.CallId := CallId;
    Body.Tool := ToolName;
    Body.Arguments := ArgumentsJSON;
    If Not RunAssistantIdeCall(@Body.Run, HopError) Then
      Begin
        Output := HopError;
        Exit(False);
      End;
    Result := Body.Ok;
    Output := Body.Output;
    Media := Body.Media;
  Finally
    Body.Free;
  End;
End;

End.
