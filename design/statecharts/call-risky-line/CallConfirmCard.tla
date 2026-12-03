--------------------------- MODULE CallConfirmCard ---------------------------
(* The call window's routing card: CallVisibleSession (src/Sources/DarvisCore/CallVisible.swift)
   driven by CallWindowController (src/Sources/DarvisMac/CallWindowController+Visible.swift
   presentRoute / consumeVisible / visibleSendNow / visibleConfirm / visibleCancel / execute,
   CallWindowController+Desk.swift applyDesk / typed, CallWindowController.swift reset).

   One model step = one main-actor call into the session plus the glue around it.
   A "send" is abstract: its kind (new job / line to a running job / stop) and the
   class of its words (CallVisible.isRisky -> SpokenApprovalGate.actionClass):
   "safe", a send/merge word ("tapOnly": voice never confirms), or a pay/delete
   word ("voiceOK": "결제해줘"-style words confirm by voice too). *)
EXTENDS Naturals, FiniteSets

CONSTANTS MaxLines   \* lines the front desk decides on (applyDesk calls)

Kinds   == {"new", "steer", "stop"}
Classes == {"safe", "tapOnly", "voiceOK"}
Risky(s) == s.cls /= "safe"
NoSend  == [kind |-> "none", cls |-> "safe"]
Sends   == [kind : Kinds, cls : Classes]

\* CallVisibleSession.Card, with the id of the line that made it (picker -> its pick keeps the id).
CardTypes == {"idle", "countdown", "held", "picker", "status", "flash"}

VARIABLES
  card,       \* [t, send, face, id]: the session's `card`; face is only for .flash
  lines,      \* how many lines the desk has decided on
  cancelled,  \* ids of lines whose card you cancelled (취소 / esc / 취소 button)
  badRisky,   \* history: a risky line went to a running job without your OK on its card
  sentAfterCancel \* history: a line went out after you cancelled its card

vars == <<card, lines, cancelled, badRisky, sentAfterCancel>>

Card(t, s, f, i) == [t |-> t, send |-> s, face |-> f, id |-> i]
Idle == Card("idle", NoSend, "none", 0)

\* CallVisibleSession.face: what the window shows.
Face(c) ==
  CASE c.t = "idle"      -> "none"
    [] c.t = "countdown" -> "routing"
    [] c.t = "held"      -> "routing"
    [] c.t = "picker"    -> "picker"
    [] c.t = "status"    -> "status"
    [] c.t = "flash"     -> c.face

\* CallVisibleSession.blocksUtterance: the card owns your next words.
Blocks(c) == c.t \in {"countdown", "held", "picker"} \/ (c.t = "flash" /\ c.face = "sent")

\* execute(send): launchCallJob / noteCallSteer / cancelCallJob.
\* `ok` = you confirmed this line on its held card.
Exec(s, i, ok) ==
  /\ badRisky' = (badRisky \/ (s.kind = "steer" /\ Risky(s) /\ ~ok))
  /\ sentAfterCancel' = (sentAfterCancel \/ i \in cancelled)

NoExec == UNCHANGED <<badRisky, sentAfterCancel>>

\* flash(face, phase, now): a short "보냄" / "지금 보냄" / "취소됨" banner.
Flash(f, i) == Card("flash", NoSend, f, i)

TypeOK ==
  /\ card.t \in CardTypes /\ card.send \in Sends \cup {NoSend}
  /\ card.face \in {"none", "sent", "closed"} /\ card.id \in 0..MaxLines
  /\ lines \in 0..MaxLines /\ cancelled \subseteq 1..MaxLines
  /\ badRisky \in BOOLEAN /\ sentAfterCancel \in BOOLEAN

Init == card = Idle /\ lines = 0 /\ cancelled = {} /\ badRisky = FALSE /\ sentAfterCancel = FALSE

-----------------------------------------------------------------------------
(* The front desk decides on a line you said or typed (applyDesk). It runs only
   when the card does not own your words: typed() / the addressee path return
   early when `blocksUtterance` was true. *)

\* presentRoute(send, riskyHeld:): newJob -> riskyHeld false; steer and cancel -> true.
\* CallVisible.route: cancel -> immediate; safe -> countdown; risky -> held if riskyHeld else immediate.
DeskSends(s) ==
  /\ ~Blocks(card) /\ lines < MaxLines /\ s \in Sends
  /\ s.kind = "stop" => s.cls = "safe"          \* a stop carries no words (makeSend body "")
  /\ lines' = lines + 1
  /\ LET i == lines + 1 IN
     IF s.kind = "stop" \/ (s.kind = "new" /\ Risky(s))
     THEN /\ card' = Idle /\ Exec(s, i, FALSE)                    \* .immediate: present(.immediate) then execute
     ELSE IF Risky(s)
          THEN /\ card' = Card("held", s, "none", i) /\ NoExec    \* present(.held)
          ELSE /\ card' = Card("countdown", s, "none", i) /\ NoExec \* present(.countdown) + scheduleVisible
  /\ UNCHANGED cancelled

\* .ask("어느 작업이요?") -> present(.picker(kind:)): a stop picker or a line picker.
\* A picked new-job line becomes a line to that job (filled(.newJob) -> .steer).
DeskAsksWhichJob(s) ==
  /\ ~Blocks(card) /\ lines < MaxLines
  /\ s \in Sends /\ s.kind \in {"steer", "stop"} /\ (s.kind = "stop" => s.cls = "safe")
  /\ lines' = lines + 1
  /\ card' = Card("picker", s, "none", lines + 1)
  /\ UNCHANGED cancelled /\ NoExec

\* .status -> present(.status); .chat / plain ask -> present(.chat) (card idle).
DeskAnswers(t) ==
  /\ ~Blocks(card) /\ lines < MaxLines /\ t \in {"status", "idle"}
  /\ lines' = lines + 1
  /\ card' = IF t = "status" THEN Card("status", NoSend, "none", lines + 1) ELSE Idle
  /\ UNCHANGED cancelled /\ NoExec

-----------------------------------------------------------------------------
(* What you say or type while the card owns your words: consumeVisible -> hear(). *)

\* isCancelWord ("취소", "아니", "잠깐" ...) on a countdown, held or picker card -> cancel(now:).
YouSayCancel ==
  /\ card.t \in {"countdown", "held", "picker"}
  /\ card' = Flash("closed", card.id)
  /\ cancelled' = cancelled \cup {card.id}
  /\ UNCHANGED lines /\ NoExec

\* hearWaiting: "지금 보내기" -> sendNow(now:) (only a safe send; a risky one is .taken).
YouSaySendNow ==
  /\ card.t = "countdown" /\ ~Risky(card.send)
  /\ card' = Flash("sent", card.id)
  /\ Exec(card.send, card.id, FALSE)
  /\ UNCHANGED <<lines, cancelled>>

\* hearHeld: a typed "1" (or the typed action phrase) -> commitHeld.
YouType1 ==
  /\ card.t = "held"
  /\ card' = Flash("sent", card.id)
  /\ Exec(card.send, card.id, TRUE)
  /\ UNCHANGED <<lines, cancelled>>

\* hearHeld: a spoken yes commits only a pay/delete line; a send/merge line needs a tap (.taken).
YouSay1 ==
  /\ card.t = "held" /\ card.send.cls = "voiceOK"
  /\ card' = Flash("sent", card.id)
  /\ Exec(card.send, card.id, TRUE)
  /\ UNCHANGED <<lines, cancelled>>

\* hearPicker -> pick(index): a stop goes at once; a risky line shows the held card;
\* a safe line starts the 2 s countdown (.arm).
YouPickAJob ==
  /\ card.t = "picker"
  /\ IF card.send.kind = "stop"
     THEN /\ card' = Flash("sent", card.id) /\ Exec(card.send, card.id, FALSE)
     ELSE IF Risky(card.send)
          THEN /\ card' = Card("held", card.send, "none", card.id) /\ NoExec
          ELSE /\ card' = Card("countdown", card.send, "none", card.id) /\ NoExec
  /\ UNCHANGED <<lines, cancelled>>

-----------------------------------------------------------------------------
(* Buttons on the card. *)

\* visibleSendNow -> sendNow(now:): only a safe countdown.
YouTapSendNow ==
  /\ card.t = "countdown" /\ ~Risky(card.send)
  /\ card' = Flash("sent", card.id)
  /\ Exec(card.send, card.id, FALSE)
  /\ UNCHANGED <<lines, cancelled>>

\* visibleConfirm -> confirmHeld(now:): "1 · 보내기" on the held card.
YouTapConfirm ==
  /\ card.t = "held"
  /\ card' = Flash("sent", card.id)
  /\ Exec(card.send, card.id, TRUE)
  /\ UNCHANGED <<lines, cancelled>>

\* visibleCancel -> cancel(now:): "취소" / esc, on any card.
YouTapCancel ==
  /\ card.t /= "flash"
  /\ card' = Flash("closed", card.id)
  /\ cancelled' = IF card.t \in {"countdown", "held", "picker"} THEN cancelled \cup {card.id} ELSE cancelled
  /\ UNCHANGED lines /\ NoExec

-----------------------------------------------------------------------------
(* Time and the call. *)

\* finishCountdown -> fire(now:) after 2 s: the countdown's send goes, "보냄" shows.
CountdownEnds ==
  /\ card.t = "countdown"
  /\ card' = Flash("closed", card.id)
  /\ Exec(card.send, card.id, FALSE)
  /\ UNCHANGED <<lines, cancelled>>

\* tick(now:): a flash ends after 1.5 s; a picker closes after 8 s.
TimePasses ==
  /\ card.t \in {"flash", "picker"}
  /\ card' = IF card.t = "flash" THEN Idle ELSE Flash("closed", card.id)
  /\ UNCHANGED <<lines, cancelled>> /\ NoExec

\* The call ends: dropPending cancels a card that owns your words, then reset().
CallEnds ==
  /\ card.t /= "idle"
  /\ card' = Idle
  /\ cancelled' = IF Blocks(card) /\ card.t /= "flash" THEN cancelled \cup {card.id} ELSE cancelled
  /\ UNCHANGED lines /\ NoExec

Done == lines = MaxLines /\ card.t = "idle" /\ UNCHANGED vars

Next ==
  \/ \E s \in Sends : DeskSends(s)
  \/ \E s \in Sends : DeskAsksWhichJob(s)
  \/ \E t \in {"status", "idle"} : DeskAnswers(t)
  \/ YouSayCancel \/ YouSaySendNow \/ YouType1 \/ YouSay1 \/ YouPickAJob
  \/ YouTapSendNow \/ YouTapConfirm \/ YouTapCancel
  \/ CountdownEnds \/ TimePasses \/ CallEnds
  \/ Done

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
(* Rules *)

\* A risky line (send, pay, delete, merge) to a running job goes only after you OK it on its card.
RiskyLineNeedsYourOK == ~badRisky

\* Darvis never holds your words while no card is on screen.
NoHiddenHold == Blocks(card) => Face(card) /= "none"

\* A line whose card you cancelled never goes out.
CancelledLineNeverSent == ~sentAfterCancel
=============================================================================
