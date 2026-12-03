# Darvis statecharts (2026-11-10)

Three user flows, each checked with TLC and drawn as a Mermaid statechart. Each folder
holds the spec, its config, the view module (the reader's words), `chart.mmd` and `report.md`. The specs are the models
of the verify skills in `.cursor/skills/` (same files; a chart adds only a bound to stay under 500 states).
Code at `20dcebba` (main). Model and effort of this run: claude-opus-5-5, medium.
`luna-ok-card` was redrawn on 2026-11-11 after the F1/F2 fix (card darvis.t-luna-turn-clock-f1-f2-fix; claude-opus-5-5,
medium): all its rules hold now.

| Flow | Folder | Verify skill | Rules (reader's words) | Result |
|---|---|---|---|---|
| ChatGPT asks your OK for a Mac action | `luna-ok-card/` | `verify-luna-turn-clock` | While your OK card is on screen, the request's clock is stopped. Only one OK card is on screen at a time. The clock never ends a request while its OK card is on screen. When no request runs, no clock is left over. | all hold (3 broke before the 2026-11-11 fix) |
| Call: a risky line to a running job waits for your OK | `call-risky-line/` | `verify-call-confirm-card` | A risky line (send, pay, delete, merge) to a running job goes only after you OK it on its card. Darvis never holds your words while no card is on screen. A line whose card you cancelled never goes out. | all hold |
| 끝나고 하기: words you hold for a running Codex task | `steer-after-done/` | `verify-steer-after-done` | Your held words go at most once. They go only after the task completed. A note shown as sent was really handed over. A waiting note of an ended task is never forgotten. | all hold |

## Bug lines (luna-ok-card)

None since the 2026-11-11 fix: `report.md` lists every rule under "Rules that hold". Before the fix (code at `20dcebba`)
three rules broke: `OneConfirmationAtATime` and `ClockStoppedWhileAsking` (a stopped request's waiting action freed the
card lock, so the next request's card showed beside the old one, and the old card's close restarted the new request's
clock) and `NotCutOffWhileAsking` (a card shown after the clock ran out cancelled the 5 s grace and the request ended
under it). The fixed chart shows the old card instead holding the next request's card back ("Request: ChatGPT working, an
old OK card still open" -> "the old OK card closes").

## Chart bounds and hidden steps

- `luna-ok-card`: `NTurns = 2`, `K = 2` and `ChartLimit` (in `LunaOkCard.tla`): no second action in request 2, no
  time-out in request 1, request 2 only after request 1 asked an OK, no unstarted tool call after its request ended.
  234 states; 6 chart states, 13 arrows. Hidden: `Done` (the end state's no-op). A stopped request's waiting action
  giving up (`Woken`, `Granted` that throws) stays inside one label and is not drawn.
- `call-risky-line`: `MaxLines = 3`. 114 states; 5 chart states, 12 arrows. "No card", "status card" and the short
  보냄 / 취소됨 banner share one label (Darvis listens), so steps between them (a new job or 멈춰 that goes at once,
  a chat answer, a banner fading) stay inside it and are not drawn. Hidden: `Done`.
- `steer-after-done`: `Runs = {1, 2}`, `MaxRestarts = 1` and `ChartLimit` (in `SteerAfterChart.tla`): the second
  delivery run starts only while the first is past reading the record. 248 states; 12 chart states, 14 arrows.
  Hidden: the delivery run's own bookkeeping steps (`ClaimRecorded`, `StartRun`, `LoopStarts`, `ReadRecord`,
  `UseRecord`) and `Quiet`; none changes what you see.

## What the models leave out

- ChatGPT: real times (three clock cases), `extendDeadline` (240 s screen work), `stop()` / `stopEpoch`, the cancel
  fallback's 1-5 s timing, server restarts; the confirm closure may return at any moment.
- Call: the words (three classes), job ids and picker rows, `pinContinue`, lines routed past the card
  (`callLineNeedsRouting`), the countdown's early-wake retry, latency.
- 끝나고 하기: note text and request-id conflicts, the 50-note cap, `followUp`'s inner steps, persistence errors,
  recovery of an unknown task after a restart, more than two concurrent delivery runs.

## Make the files again

With TLA2TOOLS and JAVA set, in a scratch copy of a folder, run the chart command on the spec with a new
`--out` folder, e.g. `statechart LunaOkCard.tla --config LunaOkCard.cfg --view view.mjs --out out-new`
(`CallConfirmCard.tla` / `SteerAfterChart.tla` likewise).

## Bug replay

Each bug path of `luna-ok-card` was replayed on the real `CodexConversationServer` (built from `src/` at `20dcebba` in a
temp package) with a fake app server, one step per model action:
`.cursor/skills/verify-luna-turn-clock/replay/run-replay.sh` (output: `luna-ok-card/replay-20261110.log`).
After the fix (2026-11-11, `luna-ok-card/replay-20261111.log`) none of the three reproduces: in path A turn B's card
shows only when turn A's card closes (one card on screen at a time) and B stays open 80 s under its card with its 60 s
clock stopped, then answers; in path C the late tool call shows no card and the request ends "ChatGPT 응답 시간 지남" by
itself. The table below is the record before the fix.

| Rule | Reproduced | What happened |
|---|---|---|
| `OneConfirmationAtATime` | yes | Request A asked two Mac actions; card 1 on screen, the second queued. You stop A (0.90 s); A's queued action gives up and frees the lock; request B asks; card 2 shows at 0.91 s while card 1 is still open: two cards on screen. |
| `ClockStoppedWhileAsking` | yes | Card 1 (request A's) closes at 0.97 s; its `resumeDeadline()` restarts request B's paused clock. B's card stays open and B ends with "ChatGPT 응답 시간 지남" at 60.99 s. |
| `NotCutOffWhileAsking` | yes | B's 60 s clock runs out; a tool call arriving 61 s after the start shows card 1 at 61.33 s; its `pauseDeadline()` cancels the timer Task that is sleeping inside `timeout()`, so the request ends at 61.38 s with the card on screen. |

How far the first two reach in the app: the replay's confirm returns when the harness says so. The app's own confirm
(`HostClient.confirmConversation`) settles as soon as the stopped request's tool Task is cancelled, so in the app the old
card must close after request B started and asked its own OK. That needs HostClient to be slow for that long; it was not
shown live. The third one needs no such timing: any tool call that reaches `perform` within 5 s after the clock ran out
takes it.
