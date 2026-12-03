--------------------------- MODULE SteerAfterDone ---------------------------
(* 끝나고 하기: one waiting note on one Codex task, handed over at most once after
   the task completes.
   HostClient (src/Sources/DarvisHost/HostClient.swift): steerAfterDone, deliverSteerAfter,
     notifyChanged (spawns Task { deliverSteerAfter }), cancel (`if steerAfterWaiting.contains`);
   HostClient+Events.swift handle(_:record:) (defer: Task { deliverSteerAfter } on a terminal event);
   TaskStore (src/Sources/DarvisCore/TaskStore.swift): claimSteerAfter, startSteerAfter,
     finishSteerAfter, and the load-time recovery in init (restart).

   One model step = one actor-isolated run between awaits: a TaskStore method is
   one step (the store is an actor and persists before it returns), a HostClient
   segment between two awaits is one step. *)
EXTENDS Naturals

CONSTANTS Runs,        \* deliverSteerAfter runs that can be in flight at once
          MaxRestarts  \* app restarts in one behaviour

Terminal == {"completed", "failed", "cancelled", "unknown"}

VARIABLES
  status,     \* the task's TaskRecord.status: "running" (queued/running/awaiting*) or a terminal one
  note,       \* the note in the store: "none" | "waiting" | "sent" | "dropped" | "restart" | "unconfirmed" | "failed"
  started,    \* deliveryStartedAt != nil
  inSet,      \* id \in HostClient.steerAfterWaiting (memory only)
  claimPc,    \* steerAfterDone: "idle" | "claimed" (claimSteerAfter returned true, insert pending) | "done"
  pending,    \* a Task { deliverSteerAfter } was spawned and has not started
  pc,         \* each deliverSteerAfter run: "idle" | "ready" | "getting" | "got" | "dropping" | "starting" | "handing" | "finishing"
  snap,       \* the record that run's `await store.get(id)` returned: [status, waiting]
  childOK,    \* the follow-up of a "finishing" run was accepted (child) or threw (failure)
  handOvers,  \* history: follow-up turns submitted with this note's words
  badTime,    \* history: a hand-over while the task had not completed
  restarts

vars == <<status, note, started, inSet, claimPc, pending, pc, snap, childOK, handOvers, badTime, restarts>>

Waiting == note = "waiting"   \* SteerNote.isWaiting: afterDone, no sentAt, no failure

TypeOK ==
  /\ status \in {"running"} \cup Terminal
  /\ note \in {"none", "waiting", "sent", "dropped", "restart", "unconfirmed", "failed"}
  /\ started \in BOOLEAN /\ inSet \in BOOLEAN /\ pending \in BOOLEAN
  /\ claimPc \in {"idle", "claimed", "done"}
  /\ pc \in [Runs -> {"idle", "ready", "getting", "got", "dropping", "starting", "handing", "finishing"}]
  /\ handOvers \in 0..3 /\ badTime \in BOOLEAN /\ restarts \in 0..MaxRestarts

Init ==
  /\ status = "running" /\ note = "none" /\ started = FALSE
  /\ inSet = FALSE /\ claimPc = "idle" /\ pending = FALSE
  /\ pc = [r \in Runs |-> "idle"]
  /\ snap = [r \in Runs |-> [status |-> "running", waiting |-> FALSE]]
  /\ childOK = [r \in Runs |-> FALSE]
  /\ handOvers = 0 /\ badTime = FALSE /\ restarts = 0

\* notifyChanged(): `if !steerAfterWaiting.isEmpty { Task { deliverSteerAfter() } }`.
Notify(set) == pending' = (pending \/ set)

-----------------------------------------------------------------------------
(* You hold words for after the task (steerAfterDone). *)

\* store.claimSteerAfter: record.canSteerAfter (queued/running/awaiting*) and no waiting note.
YouHoldWords ==
  /\ claimPc = "idle" /\ status = "running" /\ note = "none"
  /\ note' = "waiting" /\ claimPc' = "claimed"
  /\ UNCHANGED <<status, started, inSet, pending, pc, snap, childOK, handOvers, badTime, restarts>>

\* Back on HostClient: steerAfterWaiting.insert(id); notifyChanged().
ClaimRecorded ==
  /\ claimPc = "claimed"
  /\ claimPc' = "done" /\ inSet' = TRUE /\ Notify(TRUE)
  /\ UNCHANGED <<status, note, started, pc, snap, childOK, handOvers, badTime, restarts>>

-----------------------------------------------------------------------------
(* The task ends. Each path persists the status, then spawns a delivery run. *)

\* handle(_:record:) on .completed / .failed / .interrupted: store.update, then the defer's
\* Task { deliverSteerAfter }.
TaskEnds(s) ==
  /\ status = "running" /\ s \in {"completed", "failed", "cancelled"}
  /\ status' = s /\ pending' = TRUE
  /\ UNCHANGED <<note, started, inSet, claimPc, pc, snap, childOK, handOvers, badTime, restarts>>

\* cancel(_:): the record is marked cancelled/unknown, then `if steerAfterWaiting.contains(id)
\* { await deliverSteerAfter() }` (modelled as a spawned run).
YouStopTheTask ==
  /\ status = "running"
  /\ status' \in {"cancelled", "unknown"}
  /\ Notify(inSet)
  /\ UNCHANGED <<note, started, inSet, claimPc, pc, snap, childOK, handOvers, badTime, restarts>>

-----------------------------------------------------------------------------
(* deliverSteerAfter(), one run r. *)

StartRun(r) ==
  /\ pending /\ pc[r] = "idle"
  /\ pending' = FALSE /\ pc' = [pc EXCEPT ![r] = "ready"]
  /\ UNCHANGED <<status, note, started, inSet, claimPc, snap, childOK, handOvers, badTime, restarts>>

\* `for id in steerAfterWaiting` (a copy taken when the loop starts).
LoopStarts(r) ==
  /\ pc[r] = "ready"
  /\ pc' = [pc EXCEPT ![r] = IF inSet THEN "getting" ELSE "idle"]
  /\ UNCHANGED <<status, note, started, inSet, claimPc, pending, snap, childOK, handOvers, badTime, restarts>>

\* `await store.get(id)`: the store's record at this moment.
ReadRecord(r) ==
  /\ pc[r] = "getting"
  /\ snap' = [snap EXCEPT ![r] = [status |-> status, waiting |-> Waiting]]
  /\ pc' = [pc EXCEPT ![r] = "got"]
  /\ UNCHANGED <<status, note, started, inSet, claimPc, pending, childOK, handOvers, badTime, restarts>>

\* Back on HostClient with that record: `guard isTerminal else continue`; remove(id);
\* `guard let note = first(where: isWaiting) else continue`; then finishSteerAfter(dropped)
\* when not completed, else startSteerAfter.
UseRecord(r) ==
  /\ pc[r] = "got"
  /\ IF ~(snap[r].status \in Terminal)
     THEN /\ pc' = [pc EXCEPT ![r] = "idle"] /\ UNCHANGED inSet
     ELSE /\ inSet' = FALSE
          /\ pc' = [pc EXCEPT ![r] = IF ~snap[r].waiting THEN "idle"
                                     ELSE IF snap[r].status /= "completed" THEN "dropping"
                                     ELSE "starting"]
  /\ UNCHANGED <<status, note, started, claimPc, pending, snap, childOK, handOvers, badTime, restarts>>

\* store.finishSteerAfter(failure: afterDoneDropped): only a note still waiting; then notifyChanged().
DropNote(r) ==
  /\ pc[r] = "dropping"
  /\ note' = IF Waiting THEN "dropped" ELSE note
  /\ pc' = [pc EXCEPT ![r] = "idle"] /\ Notify(inSet)
  /\ UNCHANGED <<status, started, inSet, claimPc, snap, childOK, handOvers, badTime, restarts>>

\* store.startSteerAfter: `guard note.isWaiting, note.deliveryStartedAt == nil else { return false }`.
MarkStarted(r) ==
  /\ pc[r] = "starting"
  /\ IF Waiting /\ ~started
     THEN /\ started' = TRUE /\ pc' = [pc EXCEPT ![r] = "handing"]
     ELSE /\ UNCHANGED started /\ pc' = [pc EXCEPT ![r] = "idle"]
  /\ UNCHANGED <<status, note, inSet, claimPc, pending, snap, childOK, handOvers, badTime, restarts>>

\* followUp(id, text: note.text, requestID: note.id): the follow-up turn with your words.
HandOver(r) ==
  /\ pc[r] = "handing"
  /\ handOvers' = IF handOvers < 3 THEN handOvers + 1 ELSE 3
  /\ badTime' = (badTime \/ status /= "completed")
  /\ \E ok \in BOOLEAN : childOK' = [childOK EXCEPT ![r] = ok]
  /\ pc' = [pc EXCEPT ![r] = "finishing"]
  /\ UNCHANGED <<status, note, started, inSet, claimPc, pending, snap, restarts>>

\* store.finishSteerAfter(followUp: child, failure:): only a note still waiting; then notifyChanged().
FinishNote(r) ==
  /\ pc[r] = "finishing"
  /\ note' = IF Waiting THEN (IF childOK[r] THEN "sent" ELSE "failed") ELSE note
  /\ pc' = [pc EXCEPT ![r] = "idle"] /\ Notify(inSet)
  /\ UNCHANGED <<status, started, inSet, claimPc, snap, childOK, handOvers, badTime, restarts>>

-----------------------------------------------------------------------------
(* Darvis quits and starts again: memory is gone; TaskStore.init marks a running
   task unknown, a waiting note "앱 다시 시작 · 안 보냄", a started one "전달 확인 필요". *)
Restart ==
  /\ restarts < MaxRestarts
  /\ restarts' = restarts + 1
  /\ status' = IF status = "running" THEN "unknown" ELSE status
  /\ note' = IF Waiting THEN (IF started THEN "unconfirmed" ELSE "restart") ELSE note
  /\ inSet' = FALSE /\ pending' = FALSE
  /\ claimPc' = IF claimPc = "idle" THEN "idle" ELSE "done"
  /\ pc' = [r \in Runs |-> "idle"]
  /\ UNCHANGED <<started, snap, childOK, handOvers, badTime>>

Quiet ==
  /\ pending = FALSE /\ claimPc /= "claimed" /\ \A r \in Runs : pc[r] = "idle"
  /\ (status \in Terminal \/ restarts = MaxRestarts)
  /\ UNCHANGED vars

Next ==
  \/ YouHoldWords \/ ClaimRecorded
  \/ \E s \in {"completed", "failed", "cancelled"} : TaskEnds(s)
  \/ YouStopTheTask
  \/ \E r \in Runs : StartRun(r) \/ LoopStarts(r) \/ ReadRecord(r) \/ UseRecord(r)
                     \/ DropNote(r) \/ MarkStarted(r) \/ HandOver(r) \/ FinishNote(r)
  \/ Restart
  \/ Quiet

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
(* Rules *)

\* Your held words go to Codex at most once.
AtMostOnce == handOvers <= 1

\* Your held words go only after the task completed (never after a stop, a failure or a restart).
OnlyAfterCompleted == ~badTime

\* A note shown as sent was really handed over.
SentMeansHandedOver == note = "sent" => handOvers >= 1

\* A waiting note of an ended task is never forgotten: a delivery run is on its way.
NoForgottenNote ==
  (Waiting /\ status \in Terminal) =>
    (pending \/ claimPc = "claimed" \/ \E r \in Runs : pc[r] /= "idle")
=============================================================================
