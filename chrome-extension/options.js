import {cleanPatterns, DEFAULT_MY_APPS} from "./ambient.js";

const field = document.querySelector("#apps");
const status = document.querySelector("#status");

function show(list) { field.value = list.join("\n"); }

async function load() {
  try {
    const stored = await chrome.storage.local.get({ambientApps: DEFAULT_MY_APPS});
    show(Array.isArray(stored.ambientApps) ? cleanPatterns(stored.ambientApps) : DEFAULT_MY_APPS);
  } catch { show(DEFAULT_MY_APPS); }
}

export async function save(text) {
  const lines = text.split("\n").map(line => line.trim()).filter(Boolean);
  const kept = cleanPatterns(lines);
  await chrome.storage.local.set({ambientApps: kept});
  show(kept);
  const dropped = lines.length - kept.length;
  status.textContent = dropped > 0 ? `저장했어요. 형식이 맞지 않는 ${dropped}줄은 뺐어요.` : "저장했어요.";
}

document.querySelector("#save").addEventListener("click", () => { save(field.value).catch(() => { status.textContent = "저장하지 못했어요."; }); });
document.querySelector("#reset").addEventListener("click", () => { show(DEFAULT_MY_APPS); status.textContent = "기본값을 넣었어요. 저장을 눌러 주세요."; });
load();
