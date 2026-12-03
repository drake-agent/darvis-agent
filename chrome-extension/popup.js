const connect = document.querySelector("#connect");
const disconnect = document.querySelector("#disconnect");
const mission = document.querySelector("#mission");
let missionPending = false;
function render(state) {
  document.querySelector("#title").textContent = state.title;
  document.querySelector("#status").textContent = state.detail;
  document.querySelector("#indicator").classList.toggle("on", state.connected);
  document.querySelector("#link").textContent = state.connected ? "Mac 연결됨" : "Mac 꺼짐";
  connect.textContent = state.connected && state.tab ? "이 탭으로 다시 연결" : "이 탭 연결하기";
  const stale = state.active === undefined;
  disconnect.disabled = !(stale ? state.connected || state.tab : state.active);
  if (stale) document.querySelector("#status").textContent = "Darvis가 업데이트됐어요. chrome://extensions에서 Darvis 확장의 새로고침(↻)을 눌러 주세요.";
  if (!missionPending) mission.checked = state.missionAllowed === true;
}
async function update(type = "status", extra = {}) {
  try {
    const state = await chrome.runtime.sendMessage({type, ...extra});
    if (type === "mission") missionPending = false;
    render(state);
  } catch { document.querySelector("#status").textContent = "연결 상태를 확인하지 못했어요. 확장을 다시 열어 주세요."; }
}
connect.addEventListener("click", async () => { connect.disabled = true; await update("connect"); connect.disabled = false; });
disconnect.addEventListener("click", () => update("disconnect"));
mission.addEventListener("change", async () => {
  missionPending = true;
  mission.disabled = true;
  await update("mission", {allowed: mission.checked});
  missionPending = false;
  mission.disabled = false;
});
update("wake");
setInterval(() => update(), 750);
