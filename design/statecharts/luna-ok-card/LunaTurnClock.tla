---------------------------- MODULE LunaTurnClock ----------------------------
(* The ChatGPT turn clock and the on-screen confirmation lock of one
   CodexConversationServer (src/Sources/DarvisHost/CodexConversationServer.swift),
   with the clock values of TurnDeadline (src/Sources/DarvisHost/TurnDeadline.swift).

   One model step = one actor-isolated run of server code between two awaits.
   Times are abstract: "running" = TurnDeadline.State.running(end:) with the
   deadlineTimer Task armed, "paused" = .paused(remaining:), "none" = .none.
   extendDeadline(toTotal:) is left out: it never changes which of the three
   cases the clock is in while a turn is live. *)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS NTurns,   \* turns sent one after another (turn() -> acquireTurn())
          K         \* tool calls per turn that each need an on-screen confirmation

Turns == 1..NTurns
Calls == Turns \X (1..K)          \* <<turn, n>>: the n-th confirmed tool call of a turn

VARIABLES
  live,        \* the turn whose `result` continuation is set (0 = result == nil)
  started,     \* how many turns have run startTurn so far (turns go in order)
  clock,       \* deadline.state: "none" | "running" | "paused"
  expiring,    \* timedOut of the live turn: its timeout() woke (finish() resets it)
  hasID,       \* the live turn has its turn id (the turn/start reply came; finish() clears turnID)
  grace,       \* pending timeout() sleeps: <<turn it began in, that turn had an id>>. Nothing cancels
               \* the sleep, so it outlives finish() and may end after the next turn started
  staleEnd,    \* a grace ended a turn other than the one it began in
  confirming,  \* the `confirming` flag (acquireConfirmation / releaseConfirmation)
  queue,       \* confirmationQueue: waiting continuations, oldest first
  pc,          \* each tool call's place in perform() / confirmComputer()
               \* ("woken" = finish() resumed its waiter with false: it was never handed the lock;
               \* "ranLate" = a yes on its card ran the action although its turn had ended or was ending)
  cancelled,   \* finish() cancelled the call's tool Task (toolTasks)
  cutWhileAsking \* the last turn's end was the clock ending it while its confirmation was on screen

vars == <<live, started, clock, expiring, hasID, grace, staleEnd, confirming, queue, pc, cancelled, cutWhileAsking>>

PCs == {"idle", "spawned", "queued", "granted", "woken", "asking", "done", "ranLate"}

TypeOK ==
  /\ live \in 0..NTurns /\ started \in 0..NTurns
  /\ clock \in {"none", "running", "paused"}
  /\ expiring \in BOOLEAN /\ hasID \in BOOLEAN /\ confirming \in BOOLEAN
  /\ grace \subseteq (Turns \X BOOLEAN) /\ staleEnd \in BOOLEAN
  /\ queue \in Seq(Calls)
  /\ pc \in [Calls -> PCs] /\ cancelled \in [Calls -> BOOLEAN]
  /\ cutWhileAsking \in BOOLEAN

Init ==
  /\ live = 0 /\ started = 0 /\ clock = "none" /\ expiring = FALSE
  /\ hasID = FALSE /\ grace = {} /\ staleEnd = FALSE
  /\ confirming = FALSE /\ queue = <<>>
  /\ pc = [c \in Calls |-> "idle"] /\ cancelled = [c \in Calls |-> FALSE]
  /\ cutWhileAsking = FALSE

\* releaseConfirmation(), run only by the lock holder: the oldest waiter is handed the
\* lock (resume(returning: true)), or the lock is freed.
Release(pc1) ==
  IF queue = <<>>
  THEN /\ confirming' = FALSE /\ queue' = queue /\ pc' = pc1
  ELSE /\ confirming' = confirming /\ queue' = Tail(queue)
       /\ pc' = [pc1 EXCEPT ![Head(queue)] = "granted"]

\* The code right after `guard await acquireConfirmation()` (granted) in perform()/confirmComputer():
\* `try Task.checkCancellation()`, `guard result != nil, !timedOut`, `let token = turnToken`,
\* `pauseDeadline()`, then `await confirm(approval)` (the card is on screen).
\* A throw runs `defer { releaseConfirmation() }` (this call holds the lock).
AskBody(c) ==
  IF cancelled[c] \/ live = 0 \/ expiring
  THEN /\ Release([pc EXCEPT ![c] = "done"])
       /\ UNCHANGED clock
  ELSE /\ pc' = [pc EXCEPT ![c] = "asking"]
       \* pauseDeadline(): guard result != nil, deadline.pause() (only .running pauses)
       /\ clock' = IF clock = "running" THEN "paused" ELSE clock
       /\ UNCHANGED <<confirming, queue>>

\* turn() takes the turn (acquireTurn) and startTurn() runs scheduleDeadline(60 or 150).
StartTurn ==
  /\ live = 0 /\ started < NTurns
  /\ started' = started + 1 /\ live' = started + 1
  /\ clock' = "running"
  /\ cutWhileAsking' = FALSE
  /\ UNCHANGED <<expiring, hasID, grace, staleEnd, confirming, queue, pc, cancelled>>

\* startTurn(): the turn/start reply sets turnID (`if turnID == nil { turnID = ... }`).
GotTurnId ==
  /\ live /= 0 /\ ~hasID
  /\ hasID' = TRUE
  /\ UNCHANGED <<live, started, clock, expiring, grace, staleEnd, confirming, queue, pc, cancelled, cutWhileAsking>>

\* requestTool(): a tool call of the live turn; toolTasks[key] = Task { perform }.
ToolRequest(c) ==
  /\ live = c[1] /\ pc[c] = "idle"
  /\ pc' = [pc EXCEPT ![c] = "spawned"]
  /\ UNCHANGED <<live, started, clock, expiring, hasID, grace, staleEnd, confirming, queue, cancelled, cutWhileAsking>>

\* The tool Task runs: `await acquireConfirmation()` takes the free lock (returns true)
\* and runs on in the same step (AskBody), or appends to confirmationQueue and waits.
AcquireConfirmation(c) ==
  /\ pc[c] = "spawned"
  /\ IF ~confirming
     THEN IF cancelled[c] \/ live = 0 \/ expiring
          THEN \* throws at once; the defer frees the lock it just took (queue is empty)
               /\ pc' = [pc EXCEPT ![c] = "done"]
               /\ UNCHANGED <<confirming, clock, queue>>
          ELSE /\ confirming' = TRUE
               /\ pc' = [pc EXCEPT ![c] = "asking"]
               /\ clock' = IF clock = "running" THEN "paused" ELSE clock
               /\ UNCHANGED queue
     ELSE /\ queue' = Append(queue, c) /\ pc' = [pc EXCEPT ![c] = "queued"]
          /\ UNCHANGED <<confirming, clock>>
  /\ UNCHANGED <<live, started, expiring, hasID, grace, staleEnd, cancelled, cutWhileAsking>>

\* A waiter that releaseConfirmation() handed the lock to runs on.
Granted(c) ==
  /\ pc[c] = "granted"
  /\ AskBody(c)
  /\ UNCHANGED <<live, started, expiring, hasID, grace, staleEnd, cancelled, cutWhileAsking>>

\* A waiter that finish() resumed with false: `guard await acquireConfirmation() else
\* { throw CancellationError() }`. It never held the lock, so it does not release it.
Woken(c) ==
  /\ pc[c] = "woken"
  /\ pc' = [pc EXCEPT ![c] = "done"]
  /\ UNCHANGED <<live, started, clock, expiring, hasID, grace, staleEnd, confirming, queue, cancelled, cutWhileAsking>>

\* `confirm(approval)` returns: the user answered, the approval expired, or the
\* cancellation handler settled it. Both branches run resumeDeadline(token:) (guard
\* turnToken == token, result != nil: only the card's own live turn; deadline.resume()
\* restarts only a paused clock), then the defer releaseConfirmation().
\* A yes runs the action (click, key, delete_routine, delete_trigger) only past the guard
\* after the await: `guard !Task.isCancelled, turnToken == token, result != nil, !timedOut`.
\* "ranLate" records what the guard let through: a yes run for a turn that ended or is ending.
ConfirmReturns(c) ==
  /\ pc[c] = "asking"
  /\ clock' = IF live = c[1] /\ clock = "paused" THEN "running" ELSE clock
  /\ \E yes \in BOOLEAN :
       LET runs == yes /\ ~cancelled[c] /\ live = c[1] /\ ~expiring
           late == cancelled[c] \/ live /= c[1] \/ expiring
       IN Release([pc EXCEPT ![c] = IF runs /\ late THEN "ranLate" ELSE "done"])
  /\ UNCHANGED <<live, started, expiring, hasID, grace, staleEnd, cancelled, cutWhileAsking>>

\* finish(): clearDeadline(); every tool Task cancelled; every queued waiter resumed
\* with false (confirmationQueue emptied, `confirming` untouched: the holder still
\* releases it); result = nil.
FinishBody ==
  /\ live' = 0 /\ clock' = "none" /\ expiring' = FALSE /\ hasID' = FALSE
  /\ queue' = <<>>
  /\ pc' = [c \in Calls |-> IF pc[c] = "queued" THEN "woken" ELSE pc[c]]
  /\ cancelled' = [c \in Calls |-> cancelled[c] \/ (c[1] = live /\ pc[c] \in {"spawned", "queued", "granted", "asking"})]
  /\ UNCHANGED <<started, confirming>>

\* The turn ends by itself or is stopped: turn/completed, cancelTurn(chain:), a failure.
TurnEnds ==
  /\ live /= 0
  /\ FinishBody
  /\ UNCHANGED <<grace, cutWhileAsking, staleEnd>>

\* The deadlineTimer Task wakes (not cancelled by a pause): timeout() sets
\* deadlineTimer = nil and deadline.clear() (no later pause, resume or extend can cut
\* the grace or start a clock), sets timedOut, takes `let token = turnToken`, interrupts,
\* sleeps 5 s. Nothing cancels that sleep (it is no longer the deadlineTimer).
ClockRunsOut ==
  /\ live /= 0 /\ clock = "running" /\ ~expiring
  /\ expiring' = TRUE /\ clock' = "none"
  /\ grace' = grace \cup {<<live, hasID>>}
  /\ UNCHANGED <<live, started, hasID, staleEnd, confirming, queue, pc, cancelled, cutWhileAsking>>

\* The 5 s sleep of the grace g ends, whatever happened meanwhile:
\* `guard token == turnToken, result != nil` (each turn() takes a new turnToken), finish(.failure).
\* (The old guard `turnID == expiredTurn` compared a nullable id: a grace that began before
\* its turn had an id also matched a next turn with no id yet.)
GraceEnds(g) ==
  /\ g \in grace
  /\ grace' = grace \ {g}
  /\ IF live /= 0 /\ g[1] = live
     THEN /\ FinishBody
          /\ cutWhileAsking' = (cutWhileAsking \/ \E c \in Calls : c[1] = live /\ pc[c] = "asking")
          /\ staleEnd' = (staleEnd \/ g[1] /= live)   \* records what the guard let through
     ELSE UNCHANGED <<live, started, clock, expiring, hasID, staleEnd, confirming, queue, pc, cancelled, cutWhileAsking>>

Done ==
  /\ live = 0 /\ started = NTurns /\ grace = {} /\ \A c \in Calls : pc[c] \in {"idle", "done", "ranLate"}
  /\ UNCHANGED vars

Next ==
  \/ StartTurn
  \/ GotTurnId
  \/ \E c \in Calls : ToolRequest(c)
  \/ \E c \in Calls : AcquireConfirmation(c)
  \/ \E c \in Calls : Granted(c)
  \/ \E c \in Calls : Woken(c)
  \/ \E c \in Calls : ConfirmReturns(c)
  \/ TurnEnds
  \/ ClockRunsOut
  \/ \E g \in grace : GraceEnds(g)
  \/ Done

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
(* Rules *)

\* While the live turn's confirmation is on screen, its clock is stopped.
ClockStoppedWhileAsking ==
  \A c \in Calls : (pc[c] = "asking" /\ c[1] = live) => clock /= "running"

\* No turn is live -> no clock is left (no paused time for the next turn).
NoLeftoverClock == live = 0 => clock = "none"

\* One on-screen confirmation at a time (the `confirming` lock).
OneConfirmationAtATime == Cardinality({c \in Calls : pc[c] = "asking"}) <= 1

\* The clock never ends a turn while that turn's confirmation is on screen.
NotCutOffWhileAsking == ~cutWhileAsking

\* A time-out's grace ends only the turn it began in, never a turn started after it.
GraceEndsOnlyItsTurn == ~staleEnd

\* No confirmed action runs after its turn ended (a yes to a stale card runs nothing).
NoRunAfterTurnEnd == \A c \in Calls : pc[c] /= "ranLate"
=============================================================================
