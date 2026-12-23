Unit AssistantOpenRouterSettings;

{ OpenRouter connection settings page. A child of the Generic Endpoint page.
  (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes, AssistantSettingsPages;

Implementation

Uses
  SysUtils, AssistantConnections, AssistantCompatibleSettings, AssistantSettingsForm;

Type
  TOpenRouterSettingsPage = Class(TCompatibleSettingsPage)
    Function BackendId: String; Override;
    Function KindCaption: String; Override;
    Function SummaryText: String; Override;
    Function PanelName: String; Override;
    Procedure Load(Host: TComponent; Item: TAssistantConnection); Override;
    Procedure Store(Host: TComponent; Item: TAssistantConnection); Override;
    Procedure ApplyNew(Host: TComponent; Item: TAssistantConnection); Override;
    Function ModelText(Host: TComponent): String; Override;
    Procedure RestoreModelText(Host: TComponent; Const Text: String; Index: Integer); Override;
  End;

Function TOpenRouterSettingsPage.BackendId: String;
Begin
  Result := 'openrouter';
End;

Function TOpenRouterSettingsPage.KindCaption: String;
Begin
  Result := 'OpenRouter Endpoint';
End;

Function TOpenRouterSettingsPage.SummaryText: String;
Begin
  Result := 'OpenRouter catalogue and credits over the chat completions API';
End;

Function TOpenRouterSettingsPage.PanelName: String;
Begin
  Result := 'OpenRouterPanel';
End;

Procedure TOpenRouterSettingsPage.Load(Host: TComponent; Item: TAssistantConnection);
Begin
  TAssistantSettingsForm(Host).LoadOpenRouterConnection(Item);
End;

Procedure TOpenRouterSettingsPage.Store(Host: TComponent; Item: TAssistantConnection);
Begin
  TAssistantSettingsForm(Host).StoreOpenRouterConnection(Item);
End;

Procedure TOpenRouterSettingsPage.ApplyNew(Host: TComponent; Item: TAssistantConnection);
Begin
  If Not Assigned(Item) Then
    Exit;
  Item.Preset := '';
  Item.ApiBase := AssistantOpenRouterApiBase;
  Item.KeySource := 'env';
  Item.KeyEnv := AssistantOpenRouterKeyEnv;
  Item.WireApi := AssistantWireChatCompletions;
End;

Function TOpenRouterSettingsPage.ModelText(Host: TComponent): String;
Begin
  Result := TAssistantSettingsForm(Host).OpenRouterSelectedModel;
End;

Procedure TOpenRouterSettingsPage.RestoreModelText(Host: TComponent; Const Text: String; Index: Integer);
Begin
  TAssistantSettingsForm(Host).RestoreOpenRouterModel(Text, Index);
End;

Initialization

RegisterAssistantSettingsPage(TOpenRouterSettingsPage.Create);

End.
