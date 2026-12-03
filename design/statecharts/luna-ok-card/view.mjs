const calls = (v) => Object.entries(v.pc).map(([k, pc]) => ({ turn: JSON.parse(k)["1"], pc }));
const mine = (v) => calls(v).some((c) => c.pc === "asking" && c.turn === v.live);
const old = (v) => calls(v).some((c) => c.pc === "asking" && c.turn !== v.live);

export const title = "ChatGPT asks your OK for a Mac action (Codex turn clock)";

export const state = (v) => {
  const req = v.live === 0 ? null : "Request";
  if (!req) return old(v) ? "No request · an old OK card still open" : "No request";
  if (v.expiring) return mine(v) ? `${req}: time is up, OK card on screen` : `${req}: time is up, ending in 5 s`;
  const clock = v.clock === "running" ? "clock running" : "clock stopped";
  if (mine(v) && old(v)) return `${req}: two OK cards on screen, ${clock}`;
  if (mine(v)) return `${req}: your OK card on screen, ${clock}`;
  if (old(v)) return `${req}: ChatGPT working, an old OK card still open`;
  return v.clock === "running" ? `${req}: ChatGPT working` : `${req}: ChatGPT working, clock stopped`;
};

export const group = (v) => {
  if (v.live === 0) return old(v) ? "asking" : "idle";
  if (v.expiring) return "ending";
  return mine(v) || old(v) ? "asking" : "working";
};
export const colors = { idle: "tan", working: "blue", asking: "teal", ending: "orange" };

export const step = (action, from, to) => {
  switch (action) {
    case "StartTurn": return "you send a request";
    case "ToolRequest": return "ChatGPT wants to act on the Mac";
    case "AcquireConfirmation":
    case "Granted": {
      const k = Object.keys(to.pc).find((key) => to.pc[key] !== from.pc[key]);
      if (to.pc[k] === "asking") return "an OK card appears";
      if (to.pc[k] === "queued") return "another action waits behind the card";
      return "a stopped action gives up";
    }
    case "Woken": return "a stopped action gives up";
    case "ConfirmReturns": {
      const closed = Object.keys(from.pc).find((k) => from.pc[k] === "asking" && to.pc[k] === "done");
      return closed && JSON.parse(closed)["1"] === from.live ? "you answer the OK card" : "the old OK card closes";
    }
    case "TurnEnds": return "you stop the request, or it ends";
    case "ClockRunsOut": return "the clock runs out";
    case "GraceEnds": return to.live === 0 && from.live !== 0 ? "ChatGPT gives up (응답 시간 지남)" : "an old time-out's wait ends, nothing changes";
    case "GotTurnId": return null;
    case "Done": return null;
    default: return action;
  }
};
