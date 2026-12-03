export const title = "Call: a risky line to a running job waits for your OK";

export const state = (v) => {
  const c = v.card;
  switch (c.t) {
    case "idle":
    case "status": return "Darvis listens (no card or a status card)";
    case "countdown": return "Safe line: goes in 2 s";
    case "held": return "Risky line: waits for 1 · 보내기";
    case "picker": return "Which job? list";
    case "flash": return c.face === "sent" ? "지금 보냄 banner (words still held)" : "Darvis listens (no card or a status card)";
  }
  return c.t;
};

export const group = (v) =>
  ["countdown", "held", "picker"].includes(v.card.t) ? "owns" : v.card.t === "flash" && v.card.face === "sent" ? "banner" : "quiet";
export const colors = { quiet: "tan", owns: "teal", banner: "blue" };

export const step = (action, from, to) => {
  switch (action) {
    case "DeskSends":
      if (to.card.t === "held") return "you say a risky line for a running job";
      if (to.card.t === "countdown") return "you say a safe line";
      return "you say a new job or 멈춰 (goes at once)";
    case "DeskAsksWhichJob": return "Darvis asks which job";
    case "DeskAnswers": return to.card.t === "status" ? "Darvis shows a status card" : "Darvis just answers";
    case "YouSayCancel":
    case "YouTapCancel": return "you say or tap 취소";
    case "YouSaySendNow":
    case "YouTapSendNow": return "you say or tap 지금 보내기";
    case "YouType1":
    case "YouTapConfirm": return "you tap 1 · 보내기 (or type 1)";
    case "YouSay1": return "you say 결제해줘 / 삭제해줘 (pay, delete only)";
    case "YouPickAJob":
      if (to.card.t === "held") return "you pick a job [for a risky line]";
      if (to.card.t === "countdown") return "you pick a job [for a safe line]";
      return "you pick a job [to stop it]: it stops at once";
    case "CountdownEnds": return "2 s pass: the line goes";
    case "TimePasses": return from.card.t === "picker" ? "8 s pass: the list closes" : "the banner fades";
    case "CallEnds": return "the call ends";
    case "Done": return null;
  }
  return action;
};
