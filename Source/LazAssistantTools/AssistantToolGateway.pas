Unit AssistantToolGateway;

{ Run-scoped admission for Lazarus tool calls (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  AssistantConversation;

Type
  { One immutable grant per turn. A queued call holds this reference even when
    the owner has moved on. Revoke before cancelling the execution queue. }
  IAssistantToolGateway = Interface
    Function RunId: String;
    Function Mode: TAssistantMode;
    Function Submit(Const Id, CallId, Tool, Arguments, LiveTarget: String; Out ErrorText: String): Boolean;
    Function Check(Const Id, LiveTarget: String; Out ErrorText: String): Boolean;
    Procedure Revoke;
  End;

Function NewToolGateway(Const Id, Target, Catalogue: String; Mode: TAssistantMode; Scope: TAssistantWriteScope): IAssistantToolGateway;

Implementation

Uses
  Classes, SysUtils, fpjson, jsonparser, AssistantToolSpecs, AssistantToolWire;

Type
  TToolGateway = Class(TInterfacedObject, IAssistantToolGateway)
  Private
    Identity, TargetIdentity: String;
    TurnMode: TAssistantMode;
    WriteScope: TAssistantWriteScope;
    Offered, Claimed: TStringList;
    Revoked: LongInt;
    Lock: TRTLCriticalSection;
  Public
    Constructor Create(Const Id, Target, Catalogue: String; ActiveMode: TAssistantMode; Scope: TAssistantWriteScope);
    Destructor Destroy; Override;
    Function RunId: String;
    Function Mode: TAssistantMode;
    Function Submit(Const Id, CallId, Tool, Arguments, LiveTarget: String; Out ErrorText: String): Boolean;
    Function Check(Const Id, LiveTarget: String; Out ErrorText: String): Boolean;
    Procedure Revoke;
  End;

Function NewToolGateway(Const Id, Target, Catalogue: String; Mode: TAssistantMode; Scope: TAssistantWriteScope): IAssistantToolGateway;
Begin
  Result := TToolGateway.Create(Id, Target, Catalogue, Mode, Scope);
End;

Constructor TToolGateway.Create(Const Id, Target, Catalogue: String; ActiveMode: TAssistantMode; Scope: TAssistantWriteScope);
Begin
  Inherited Create;
  InitCriticalSection(Lock);
  Identity := Id;
  TargetIdentity := Target;
  TurnMode := ActiveMode;
  WriteScope := Scope;
  Offered := TStringList.Create;
  Offered.CaseSensitive := True;
  Claimed := TStringList.Create;
  Claimed.CaseSensitive := True;
  Claimed.Sorted := True;
  ReadAssistantToolNames(Catalogue, Offered);
End;

Destructor TToolGateway.Destroy;
Begin
  FreeAndNil(Offered);
  FreeAndNil(Claimed);
  DoneCriticalSection(Lock);
  Inherited Destroy;
End;

Function TToolGateway.RunId: String;
Begin
  Result := Identity;
End;

Function TToolGateway.Mode: TAssistantMode;
Begin
  Result := TurnMode;
End;

Procedure TToolGateway.Revoke;
Begin
  InterlockedExchange(Revoked, 1);
End;

Function TToolGateway.Check(Const Id, LiveTarget: String; Out ErrorText: String): Boolean;
Begin
  ErrorText := '';
  Result := (Id <> '') And (Id = Identity) And (LiveTarget = TargetIdentity) And
    (InterlockedCompareExchange(Revoked, 0, 0) = 0);
  If Not Result Then ErrorText := 'Workspace/run changed or was cancelled; start a new run.';
End;

Function ValidArguments(Const Spec: TAssistantToolSpec; Const Arguments: String; Out ErrorText: String): Boolean;
Var
  Data, Schema, Required, Field, Value: TJSONData;
  Index: Integer;
  Key, Kind: String;
Begin
  Result := False;
  ErrorText := 'Expected object arguments.';
  If Length(Arguments) > 1024*1024 + 65536 Then
    Begin
      ErrorText := 'Tool arguments exceed the buffer limit.';
      Exit;
    End;
  Data := Nil;
  Schema := Nil;
  Try
    Try
      Data := GetJSON(Arguments);
      If Not (Data Is TJSONObject) Then Exit;
      If Spec.Schema <> '' Then
        Begin
          Schema := GetJSON(Spec.Schema);
          Required := Schema.FindPath('required');
          If Required Is TJSONArray Then
            For Index := 0 To Required.Count - 1 Do
              Begin
                Key := Required.Items[Index].AsString;
                If Assigned(TJSONObject(Data).Find(Key)) Then Continue;
                If (Spec.Name = 'write_file') And (Key = 'content') And Assigned(TJSONObject(Data).Find('text')) Then Continue;
                If (Spec.Name = 'todo_write') And (Key = 'todos') Then
                  ErrorText := 'todo_write requires a todos array.'
                Else If (Spec.Name = 'command_status') And (Key = 'job_id') Then
                  ErrorText := 'job_id must be a nonempty string.'
                Else
                  ErrorText := 'Missing tool argument: ' + Key;
                Exit;
              End;
          For Index := 0 To Data.Count - 1 Do
            Begin
              Key := TJSONObject(Data).Names[Index];
              Value := Data.Items[Index];
              Field := Schema.FindPath('properties.' + Key + '.type');
              If Not Assigned(Field) Then Continue;
              Kind := Field.AsString;
              If ((Kind = 'string') And (Value.JSONType <> jtString)) Or
                ((Kind = 'boolean') And (Value.JSONType <> jtBoolean)) Or
                ((Kind = 'array') And (Value.JSONType <> jtArray)) Or
                ((Kind = 'object') And (Value.JSONType <> jtObject)) Or
                ((Kind = 'integer') And ((Value.JSONType <> jtNumber) Or (Value.AsFloat <> Trunc(Value.AsFloat)))) Then
                Begin
                  ErrorText := 'Invalid tool argument: ' + Key;
                  Exit;
                End;
            End;
        End;
      ErrorText := '';
      Result := True;
    Except
      On E: Exception Do ErrorText := 'Invalid tool arguments: ' + E.Message;
    End;
  Finally
    Schema.Free;
    Data.Free;
  End;
End;

Function TToolGateway.Submit(Const Id, CallId, Tool, Arguments, LiveTarget: String; Out ErrorText: String): Boolean;
Var
  Spec: TAssistantToolSpec;
Begin
  Result := False;
  If Not Check(Id, LiveTarget, ErrorText) Then Exit;
  If Trim(CallId) = '' Then
    Begin
      ErrorText := 'Missing tool call identity.';
      Exit;
    End;
  { Reserve before Ask, including denials. Modal approval can re-enter the broker. }
  EnterCriticalSection(Lock);
  Try
    If Claimed.IndexOf(CallId) >= 0 Then
      Begin
        ErrorText := 'Duplicate tool call.';
        Exit;
      End;
    Claimed.Add(CallId);
  Finally
    LeaveCriticalSection(Lock);
  End;
  If (WriteScope = awsNone) Or (WriteScope <> AssistantWriteScopeForMode(TurnMode)) Or
    (Offered.IndexOf(Tool) < 0) Or Not FindAssistantToolSpec(Tool, Spec) Or
    ((Spec.Modes <> []) And Not (TurnMode In Spec.Modes)) Then
    Begin
      If Tool = 'todo_write' Then
        ErrorText := 'todo_write requires Plan or Build mode.'
      Else If (Tool = 'run_command') Or (Tool = 'command_status') Then
        ErrorText := 'Running a command requires Build mode.'
      Else
        ErrorText := Format('Tool "%s" is not available in %s mode.', [Tool, AssistantModeToStr(TurnMode)]);
      Exit;
    End;
  Result := ValidArguments(Spec, Arguments, ErrorText) And Check(Id, LiveTarget, ErrorText);
End;

End.
