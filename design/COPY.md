# Darvis UI copy (Korean)

Copy standard v3, approved by Alex 2026-11-05 (option "A 낱말").
Every Korean string on a Darvis screen (Mac app, notch, call window, iPhone app, widget) follows this page.
It is checked by `darvis-selftest --copy-lint` (part of the default `darvis-selftest` run in CI).

**The Alex-facing 해요체 chat rule never applies to app strings.** That rule is for agents writing to Alex in chat.
App copy follows this page.

## 1. Two voices

| Voice | Where | Form |
|---|---|---|
| **Chrome** | buttons, menus, rows, titles, settings hints, states, toasts, errors, empty states, inputs | words and labels: no sentence endings |
| **Darvis's own speech** | what Darvis says in a conversation turn or a call (spoken answers, chat replies, the greeting in 처음 설정) | 해요체 |
| **Confirm questions** | the one question on a confirm sheet ("지울까요?", "Claude Code에 Darvis 연결을 추가할까요?") | 해요체 question |

Only the second and third rows keep 해요체. A screen that explains itself in sentences is chrome written as speech:
rewrite it as labels.

In code, a line that is Darvis's speech carries `// copy:voice` so the lint skips it. A line of sample data that
only renders in a demo, preview or fixture (never in front of a real person) carries `// copy:fixture`. A line whose
Korean text is never shown as chrome carries `// copy:prompt`: text sent to a model or agent (prompts, instructions,
tool results), or a value code compares, parses, matches or stores. A literal that is both shown and compared or sent
to a model keeps its text and carries `// copy:prompt`; rewording it would break the feature silently.

## 2. Parts

| Part | Rule | Example |
|---|---|---|
| Button | action noun, ≤ 8 characters. Never 확인 / 예 / 아니요 | 보내기 · 다시 보내기 · 연결 · 가이드 보기 |
| Menu item, row, title | noun | 통화 창 모양 · 실행 정보 |
| Settings hint | one grey line, the effect only, no reason or back-story | 답 첫 문장 4초 · 끄면 들린 말 모두 보냄 |
| Status | a lexicon word (§4), ≤ 10 characters | 연결됨 · 끊김 · 보내는 중 |
| Progress | object + ~하는 중 | 메일 읽는 중 · 단계 나누는 중… |
| Toast | object + past word, then 되돌리기 when it can be undone | 할 일에 추가됨 [되돌리기] |
| Error | object + 실패 / 없음, plus a button that fixes it | 보내기 실패 [다시 보내기] · 화면 캡처 실패 |
| Empty state | "~ 없음" + one button | 대화 없음 [새 대화] · 메모 없음 |
| Confirm | the exact action as a question + that action's buttons | 녹음을 버릴까요? [버리기] [취소] · 기억할까요? [기억하기] [기억 안 하기] |
| Input | an example value, never an instruction | 09:30 · 답 · 주소 |

Use `·` to join two short facts on one line ("Claude 구독 · 실패하면 GPT"). Use `→` for a settings path
("설정 → 음성 → 듣기").

## 3. Never

- builder words: 서버 · 기기 · 등록 · 봇 · 토큰 · 요청 · 조회 · 반영. Say what the person sees: 주소, Mac, iPhone, 연결, 말, 맡기기, 확인, 적용.
- "~해 주세요": make it a button instead ("다시 말하기", not "한 번 더 말해 주세요").
- "~할 수 있어요": say the effect or the place ("설정 → 일반에서 다시 보기").
- back-story ("…라서", "Claude 앱도 ⌥ 두 번을 써서…") and apology (죄송 · 미안).
- the clipped "~함 / ~못함" form ("만들지 못함"): use noun + state word ("파일 만들기 실패").
- an instruction in an input field ("답변을 입력하세요", "~처럼 적어 주세요").

## 4. Lexicon (one concept = one word)

Task and agent state words come from `StatusWord` / `TaskStatus.title` (`src/Sources/DarvisCore/TaskStatus.swift`); a screen reads them there and never spells its own.

| Concept | Word | Not |
|---|---|---|
| connected | 연결됨 | 연결돼 있어요 · 연결되었어요 · 도착했어요 |
| not connected / lost | 끊김 | 연결 안 됨 · 연결되지 않았어요 · 연결 끊김 · 끊겼어요 · 오프라인 |
| ready | 준비됨 | 준비가 돼 있어요 |
| off | 꺼짐 | 꺼져 있어요 |
| agent or task working | 일하는 중 | 일하는 중이에요 · 진행 중 · 작업 중 · 하는 중 |
| agent waiting for an answer | 답 기다리는 중 | 답을 기다려요 · 대기 중 · 답변 필요 · 질문 도착 · 답 기다림 |
| agent waiting for you to allow a command or file change | 허용 기다리는 중 | 실행 확인 필요 · 확인 기다리는 중 · 허용 필요 · 확인 |
| agent or task queued, its turn not yet come | 기다리는 중 | 대기 중 · 대기 · 접수됨 · 기다려요 |
| agent ask waiting for your send OK | 보낼지 확인 중 | 보낼지 물어봐요 |
| agent idle | 쉬는 중 | |
| agent or task finished | 완료 | 끝남 · 끝 · 끝났어요 · 마쳤어요 |
| agent or task stopped by you | 멈춤 | 중단됨 · 중단 |
| sending | 보내는 중 | 전달 중 · 전달하고 있어요 · 전송 중 |
| sent | 보냄 | 전달했어요 |
| saved | 저장됨 | 저장했어요 · 저장돼요 |
| not saved yet | 아직 저장 안 됨 | 아직 저장하지 않았어요 |
| failed | (object) 실패 | ~하지 못했어요 · ~못함 |
| nothing there | (object) 없음 | ~가 없어요 |
| needed | (object) 필요 | ~가 필요해요 |
| timed out | 시간 지남 | 시간이 지났어요 |
| cancelled | 취소됨 | 취소함 |
| approval tiers | 자동 · 먼저 확인 · 늘 확인 | 혼자 해요 · 먼저 물어요 · 늘 물어요 |
| approval buttons | 허용 · 거절 · 멈추기 | 예 · 아니요 |
| handing work to someone | 맡기기 | 요청하기 · 요청 보내기 |
| what the person said | 말 / 내 말 | 요청 / 내 요청 |
| new conversation | 새로 쓰기 · 새 대화 | 새 요청 쓰기 |
| a Dasks card waits on your choice (notification title) | 결정 필요 · (card title) | 결정해 주세요 · 질문 도착 |
| the suggested choice | 추천: (key) · (reason) | 권장 · 추천드려요 |
| the choice that picks no option | 둘 다 아님 | 없음 · 아니요 |
| open the card in Darvis | 열기 | 보기 · 확인 |
| away from the Mac: pings wait until it is off (menu bar switch) | 외출 | 외출 중 · 방해 금지 · 부재 |
| team run steps on a coding card (`TeamRun`) | 공격 · 만들기 · 리뷰 · 고치기 · 재리뷰 | 검토 · 수정 · 재검토 · 반박 |
| a step that did not run | 건너뜀 | 생략 · 스킵 · 안 함 |

## 5. Length

Width is counted in Hangul glyphs: a Hangul or other wide character is 1, an ASCII letter, digit, space or mark is ½
(so "Claude Code 받기" is 8). Interpolations are not counted. A confirm question (`…요?`) gets the one-line limit (40)
wherever it sits.

| Part | Max width |
|---|---|
| Button | 8 |
| Status | 10 |
| Title | 20 |
| Label / toggle / picker | 24 |
| Hint, error, other text | 40 (one iPhone line) |

## 6. The lint

`darvis-selftest --copy-lint` (source: `src/Sources/DarvisSelfTest/CopyLintCheck.swift`) checks each Korean literal
it reads for: a 해요체 ending, at the end or closing a clause mid-text ("보냈어요, …", "…했어요. …", "…있어요 · …")
(`yo`; a `…요?` question and the nouns 필요 · 중요 pass), `please` (주세요), `can`
(수 있어요), `clipped` (…못함), `word:<builder word>` and `len>N`. It never reads tests, `*RenderCheck.swift` /
`*Render.swift` offscreen renderers, comment lines, settings search `keywords:`, or lines marked `copy:voice`,
`copy:fixture` or `copy:prompt` (§1). What it reads:

| Where | Lines read | Limit |
|---|---|---|
| `src/Sources/DarvisMac`, `src/Sources/DarvisUI`, `src/iOS` | a visible control (`Text(`, `Button(`, `Label(`, `Toggle(`, `Picker(`, `Menu(`, `Link(`, `TextField(`, `Section(`, `.help(`, `.alert(`, `ProgressView(`, `title:`, `detail:`, `hint:`, `label:`, `placeholder:` …) | by part (§5) |
| same | VoiceOver: `.accessibilityLabel(`, `.accessibilityHint(`, `.accessibilityValue(` | 40 |
| same | strings built in code: every literal after `return`, after `let` / `var` `name [: Type] =`, and after a reassignment `name =` / `a.b +=` on the same line (ternaries, interpolations and `+` joins included) | 40 |
| `UsageGuide.swift`, `PhoneUsageGuide.swift` | every Korean literal; a page `body:` is checked per `\n` line | 40 per line |
| `src/Sources/DarvisHost`, `src/Sources/DarvisCore` | thrown errors `DarvisError.<case>("…")` (shown in the app's error rows, the notch and the phone) and `fail("…")` notices (route and mission notices on the agent board) | 40 |

A literal belongs to the nearest token before it on its line. Multi-line `"""` literals, implicit returns
(`case .x: "…"`, `{ "…" }`) and a literal on a continuation line without its own token are not read.

The baseline `design/copy-baseline.tsv` started at 125 lines on 2026-11-05 and is now empty. **It may only shrink.**
A new violation fails the selftest. A baseline line that no longer matches also fails, so a fix removes its line:
run `darvis-selftest --copy-lint-write-baseline` after fixing copy and commit the smaller file. Never add lines by hand
to make a new string pass; fix the string, mark real Darvis speech with `// copy:voice`, or mark text that is never
shown as chrome with `// copy:prompt`. The marker goes on the literal's own line, never file-wide.

Not read (out of scope): `DarvisRelayCore` operator text for `darvis-relay` (pairing, CLI errors) and English strings.
