----------------------------- MODULE LunaOkCard -----------------------------
(* Chart of the "ChatGPT asks your OK for a Mac action" flow: the verified model
   LunaTurnClock (.cursor/skills/verify-luna-turn-clock/LunaTurnClock.tla) with a
   bound that keeps the chart under 500 states. The bound drops: a second Mac
   action in request 2, the clock running out in request 1, request 2 when
   request 1 asked for no OK, and a tool call still unstarted after its request
   ended. Each bug path of the full model before the F1/F2 fix fitted inside it. *)
EXTENDS LunaTurnClock

ChartLimit ==
  /\ pc[<<2, 2>>] = "idle"
  /\ ~(expiring /\ started = 1)
  /\ ~(started = 2 /\ pc[<<1, 1>>] = "idle")
  /\ ~(live = 0 /\ \E c \in Calls : pc[c] = "spawned")
=============================================================================
