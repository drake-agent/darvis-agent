export const title = "끝나고 하기: words you hold for a running Codex task";

const ended = (v) => v.status !== "running";

export const state = (v) => {
  switch (v.note) {
    case "none": return ended(v) ? "Task ended (no words held)" : "Task running";
    case "waiting":
      if (!ended(v)) return "Task running · your words wait (대기)";
      if (v.status !== "completed") return "Task stopped · your words still waiting";
      if (!v.started) return "Task done · your words about to go";
      return v.handOvers > 0 ? "Task done · words sent, not yet recorded" : "Task done · sending your words (보내는 중)";
    case "sent": return "Your words went once, as a follow-up";
    case "dropped": return "Kept, not sent (작업 멈춤 · 안 보냄)";
    case "restart": return "Kept, not sent (앱 다시 시작 · 안 보냄)";
    case "unconfirmed": return "Restarted mid-send (전달 확인 필요 · not resent)";
    case "failed": return "The follow-up failed (not resent)";
  }
  return v.note;
};

export const group = (v) =>
  v.note === "sent" ? "sent" : ["dropped", "restart", "unconfirmed", "failed"].includes(v.note) ? "kept" : v.note === "waiting" ? "waiting" : "plain";
export const colors = { plain: "tan", waiting: "teal", sent: "blue", kept: "orange" };

export const step = (action, from, to) => {
  if (action.startsWith("YouHoldWords")) return "you tap 끝나고 하기";
  if (action.startsWith("TaskEnds")) return to.status === "completed" ? "the task completes" : "the task fails or is interrupted";
  if (action.startsWith("YouStopTheTask")) return "you stop the task";
  if (action.startsWith("MarkStarted")) return "Darvis starts the hand-over";
  if (action.startsWith("HandOver")) return "Darvis sends your words as a follow-up";
  if (action.startsWith("FinishNote")) return to.note === "sent" ? "the follow-up is accepted" : "the follow-up fails";
  if (action.startsWith("DropNote")) return "Darvis keeps your words unsent";
  if (action.startsWith("Restart")) return "Darvis restarts";
  return null;
};
