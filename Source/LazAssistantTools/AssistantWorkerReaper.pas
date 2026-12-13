Unit AssistantWorkerReaper;

{ Join detached assistant workers outside the IDE thread (c) 2026 Michell Computing. }

{$IFDEF FPC}
  {$MODE ObjFPC}
  {$LONGSTRINGS ON}
{$ENDIF}

Interface

Uses
  Classes;

/// Transfer ownership of a started worker after requesting cancellation.
Procedure ReapAssistantWorker(Worker: TThread);

Implementation

Type
  TWorkerReaper = Class(TThread)
    Worker: TThread;
    Procedure Execute; Override;
  End;

Procedure TWorkerReaper.Execute;
Begin
  Worker.WaitFor;
  Worker.Free;
End;

Procedure ReapAssistantWorker(Worker: TThread);
Var
  Reaper: TWorkerReaper;
Begin
  If Not Assigned(Worker) Then Exit;
  Reaper := TWorkerReaper.Create(True);
  Reaper.FreeOnTerminate := True;
  Reaper.Worker := Worker;
  Reaper.Start;
End;

End.
