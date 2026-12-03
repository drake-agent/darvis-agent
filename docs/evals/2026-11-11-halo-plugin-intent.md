# Halo plugin requests: a closed list of sentence forms and a judged phrase table

Cards `darvis.t-halo-plugin-intent-one-request-verb-rule` (#345), `darvis.t-halo-plugin-requests-closed-list-of-sent`.
`HaloPluginIntent.parse` decides whether typed or spoken words are a Halo plugin request (docs/features/halo-plugins.md).
A wrong `build` starts a model run nobody asked for; a wrong `list` drops a build. This table pins what each phrase
means; `darvis-selftest --halo-plugins` case `intent-corpus` reads this file and checks every row.

## The rule: a closed list of forms

Every review cap on #298, #311 and #345 hit the free-text scanner (it looked for request verbs anywhere in the
sentence). It is gone. **A line is a plugin request only when the whole sentence is one of the forms below**; every other
line goes to the conversation (nil).

Before matching: the line is trimmed, one final `요` (not the one of `주세요`), `.` or `!` is dropped, runs of spaces become one space, and letters
are lowercased. `E` is the request ending `줘` or `주세요`, with or without a space before it ("만들어 줘"). A bare verb
("만들어") is not a form.

| Form | Intent |
|---|---|
| `<topic> 플러그인 만들어E` / `지어E`, optionally `을` after 플러그인 and `하나` or `한 개` before the verb | build |
| `make` / `build` / `create` (`me`) `a` / `an` `<topic> plugin` (`please`) | build |
| `플러그인 (목록|리스트) 보여E`, `플러그인 보여E`, `플러그인 뭐 있어(?)`, `플러그인 뭐가 있어(?)`, `플러그인들` in place of `플러그인` | list |
| `list` / `show` (`me`) (`all`) (`my`/`the`) `plugins`, `what plugins do i have(?)` | list |
| `<name> 고쳐E` / `바꿔E` / `수정해E` / `손봐E` / `다듬어E`, then an optional `:` and `<change>` | fix |
| `fix` / `update` / `change` (`the`/`my`) `<name>` (`plugin`) | fix |
| `<name> 켜E` / `보여E` | on |
| `<name> 꺼E` / `숨겨E`; `turn on` / `turn off` / `hide` (`the`/`my`) `<name>` (`plugin`) | on / off |
| `<name> 되돌려E`, `<name> 이전 버전으로 (되)돌려E`, `되돌려E`, `undo` | revert |
| a fix form whose `<name>` is a Darvis or Halo screen ("노치 화면 다듬어줘", "Halo 설정 창 고쳐줘") | polish |

**Slots.**
- `<name>`: an installed plugin's name (spaces and case ignored), optionally followed by `플러그인` / `plugin`; or
  `플러그인` alone (the last-changed plugin), or `그거`, `그것`, `그 플러그인` (the last-changed plugin, under the recent
  rule). The same name twice: `unclear`. A name no plugin has: `unclear` when the line says 플러그인 / plugin, otherwise
  nil ("음성 설정 되돌려줘").
- `<topic>` (and an unknown `<name>` before an `unclear`, and a fix's `<change>`) may not hold a request verb
  (만들어, 지어, 고쳐, 바꿔, 수정해, 손봐, 다듬어, 켜, 꺼, 숨겨, 보여, 되돌려, 지워, 삭제해 with a request ending or bare, and
  any word made of a request verb's stem and a verbal ending such as 끄고서, 고치고, 꺼서, 만들면, 지워주고 — a noun with
  -기 such as 끄기 stays a noun; make, build, create, fix, change, update, turn, show, list, hide, undo, delete, remove right before
  a / an / the / my / me / it / this / that / on / off / all), a negation (안, 못, 말고, 하지 마, 지 마, 않, don't, dont,
  do not, not, never, no), a second 플러그인 or plugin word, a joiner (그리고, 하고, 또, and, then, `;`, `,`), a quote
  mark, a question (`?`, a word ending in 까, a verb ending in 나 or 니 such as 있나 or 했니, 어떻게, 왜, how, why, can,
  could, would) or a past reference (아까, 방금, 어제, 전에, 지난번, 저번, 만든, 지은, 만들었던, earlier, yesterday).
  Such a sentence is nil. A fix's `<change>` may say 보여 ("초까지 보여줘": what the board shows) but not another
  installed plugin's name.
- Topic nouns stay nouns: "create a build status plugin", "make a shopping list plugin", "쇼핑 목록 플러그인 만들어줘"
  build. A request verb right after the article ("make a build plugin") is the topic.

**Today's edges stay.** Bare `되돌려줘` / `undo` and `그거 고쳐줘` count only within 30 minutes of a plugin change;
`플러그인 고쳐줘` / `플러그인 되돌려줘` always count. Build of an existing name, revert of a plugin that is not the last
changed, and an unknown name with 플러그인 answer `unclear` and change nothing.

**Accepted miss (non-goal):** a phrase that is not one of the listed forms goes to the conversation (nil) and starts no
build, list, fix, on, off or revert. That alone is not a bug: "타이머 플러그인 만들어" (bare verb), "어제 만든 플러그인
고쳐줘" (past reference) and "아까 만들어 준 플러그인 목록 보여줘" are misses, not wrong builds.

## How the table is checked

- Inputs: `-` means `plugins: [], last: nil, recent: false`. Otherwise `plugins=<name>#<id>,…`, `last=<id>`, `recent`.
- A verdict is the intent kind (build, fix, on, off, revert, list, polish, unclear, nil) plus the target id where the
  intent has one (`fix p1`, `on s1`).
- `4670f740` is the verdict of PR #345's parser (head 4670f740, the free-text scanner); `head` is this PR's parser.
  `intent-corpus` parses every row on the head and fails on any row whose verdict is not the expected one, or whose
  `head` cell differs from it.
- Every phrase is judged by hand: what Alex asks for when he says it to the notch.
- Sources: rows 1–69 are #345's table; rows 70–74 are the review repros of #345 (pass 2 R3, R4) and the eve advisory
  read of #345; rows 75–102 are new: adversarial never-build phrases (Korean and English negation, two requests by joiner,
  `,` and `;`, questions, quoted speech, past reference, the nouns build, list and 목록 inside a topic) and slot edges;
  row 103 was added after the acceptance commit (the build form takes `플러그인을`); rows 104–108 after review pass 1 (R1:
  a conjugated verb in a topic).

## Result

108 rows. Every review repro in the card is a row and parses to nil, except "create a build status plugin" (build). No
never-build row (75–95, 99, 100, 104–107) parses to build. Rows whose verdict moved from #345's `expected` say so in `why`
("moved: …"); each moved row went to nil (an accepted miss or a closed two-request sentence), except #70 (unclear →
build).

## Table

| # | phrase | inputs | expected | 4670f740 | head | why |
|---|---|---|---|---|---|---|
| 1 | 쇼핑 목록 플러그인 만들어줘 | - | build | build | build | #311 review R2: 목록 is the topic |
| 2 | 아까 만들어 준 플러그인 목록 보여줘 | - | nil | list | nil | moved list → nil: #311 review R3; past reference, not a form (accepted miss) |
| 3 | 할 일 리스트 플러그인 만들어줘 | - | build | build | build | 리스트 is the topic |
| 4 | 플러그인 목록 보여줘 | - | list | list | list | |
| 5 | 플러그인 뭐 있어 | - | list | list | list | |
| 6 | 만든 플러그인들 리스트 보여줘 | - | nil | list | nil | moved list → nil: past reference, not a form (accepted miss) |
| 7 | 퇴근 카운트다운 플러그인 만들어줘 | - | build | build | build | |
| 8 | 물 마시기 플러그인 만들어줘 | - | build | build | build | |
| 9 | 퇴근 카운트다운 플러그인 만들어줘 | plugins=퇴근 카운트다운#p1 | unclear | unclear | unclear | same name exists: 고쳐줘 builds the next version |
| 10 | 퇴근 카운트다운 고쳐줘 | plugins=퇴근 카운트다운#p1 | fix p1 | fix p1 | fix p1 | |
| 11 | 퇴근 카운트다운 고쳐줘 초까지 보여줘 | plugins=퇴근 카운트다운#p1 | fix p1 | fix p1 | fix p1 | the change may say 보여 |
| 12 | 플러그인 고쳐줘 | plugins=퇴근 카운트다운#p1; last=p1 | fix p1 | fix p1 | fix p1 | |
| 13 | 그거 고쳐줘 | plugins=퇴근 카운트다운#p1; last=p1; recent | fix p1 | fix p1 | fix p1 | recent bare follow-up |
| 14 | 그거 고쳐줘 | plugins=퇴근 카운트다운#p1; last=p1 | nil | nil | nil | not recent: the conversation's |
| 15 | 어제 만든 플러그인 고쳐줘 | plugins=퇴근 카운트다운#p1; last=p1 | nil | fix p1 | nil | moved fix → nil: past reference, not a form (accepted miss) |
| 16 | 퇴근 카운트다운 켜줘 | plugins=퇴근 카운트다운#p1 | on p1 | on p1 | on p1 | |
| 17 | 퇴근 카운트다운 꺼줘 | plugins=퇴근 카운트다운#p1 | off p1 | off p1 | off p1 | |
| 18 | 퇴근 카운트다운 플러그인 보여줘 | plugins=퇴근 카운트다운#p1 | on p1 | on p1 | on p1 | |
| 19 | 타이머 꺼줘 | plugins=타이머#t1 | off t1 | off t1 | off t1 | naming an installed plugin counts |
| 20 | 쇼핑 목록 플러그인 보여줘 | plugins=쇼핑 목록#s1 | on s1 | on s1 | on s1 | 목록 is part of the name |
| 21 | 플러그인 켜줘 | plugins=퇴근 카운트다운#p1 | unclear | unclear | unclear | no such name |
| 22 | 되돌려줘 | plugins=퇴근 카운트다운#p1; last=p1; recent | revert | revert | revert | |
| 23 | 되돌려줘 | - | nil | nil | nil | not recent, no plugin: a setting undo |
| 24 | 플러그인 되돌려줘 | plugins=퇴근 카운트다운#p1; last=p1 | revert | revert | revert | |
| 25 | 퇴근 카운트다운 이전 버전으로 돌려줘 | plugins=퇴근 카운트다운#p1; last=p1 | revert | revert | revert | |
| 26 | 노치 화면 다듬어줘 | - | polish | polish | polish | |
| 27 | Halo 설정 창 고쳐줘 | - | polish | polish | polish | |
| 28 | 방금 만든 플러그인 목록 보여줘 | - | nil | list | nil | moved list → nil: past reference, not a form (accepted miss) |
| 29 | 어제 만든 플러그인 뭐 있었지 | - | nil | list | nil | moved list → nil: past reference, not a form (accepted miss) |
| 30 | 내가 만든 플러그인 리스트 보여줘 | - | nil | list | nil | moved list → nil: past reference, not a form (accepted miss) |
| 31 | 아까 지은 플러그인들 보여줘 | - | nil | list | nil | moved list → nil: past reference, not a form (accepted miss) |
| 32 | 플러그인 보여줘 | - | list | list | list | show with no name lists |
| 33 | 플러그인 몇 개 만들었어 | - | nil | list | nil | moved list → nil: not a form (accepted miss) |
| 34 | 장보기 목록 보여주는 플러그인 만들어줘 | - | build | build | build | 보여주는 describes the plugin, no request ending |
| 35 | 회의 리스트 플러그인 하나 만들어 줘 | - | build | build | build | |
| 36 | 불 켜줘 버튼 있는 플러그인 만들어줘 | - | nil | build | nil | moved build → nil: the topic holds a request verb (켜줘) |
| 37 | 오늘 일정 보여줘 플러그인 만들어줘 | - | nil | build | nil | moved build → nil: the topic holds a request verb (보여줘) |
| 38 | 타이머 플러그인 만들어 | - | nil | build | nil | moved build → nil: a bare verb is not a form (could be asked) |
| 39 | 타이머 켜줘 | - | nil | nil | nil | no plugin |
| 40 | 날씨 보여줘 | - | nil | nil | nil | no plugin |
| 41 | 쇼핑 목록 보여줘 | - | nil | nil | nil | no plugin |
| 42 | 이 문서 고쳐줘 | - | nil | nil | nil | no plugin |
| 43 | 아까 만든 플러그인 좋더라 | - | nil | nil | nil | no request |
| 44 | 플러그인 어떻게 만들어? | - | nil | nil | nil | a question about building |
| 45 | 플러그인 만들 수 있어? | - | nil | nil | nil | a question about building |
| 46 | 플러그인 만들어줄 수 있어? | - | nil | nil | nil | could be a question |
| 47 | 플러그인 만들까 | - | nil | nil | nil | a suggestion |
| 48 | 타이머 플러그인 만들어? | - | nil | nil | nil | bare verb asked |
| 49 | 쇼핑 목록 플러그인 만들래? | - | nil | list | nil | moved list → nil: a question, not a form |
| 50 | 새 플러그인 만들어줘라고 하면 뭐가 돼? | - | nil | nil | nil | quoted, not asked |
| 51 | 플러그인 만들어줘서 고마워 | - | nil | nil | nil | thanks, not a request |
| 52 | 플러그인 목록 보여주고 하나 만들어줘 | - | nil | unclear | nil | moved unclear → nil: two requests are not a form |
| 53 | 플러그인 뭐 있는지 보고 하나 만들어줘 | - | nil | unclear | nil | moved unclear → nil: two requests are not a form |
| 54 | 플러그인 | - | nil | nil | nil | no request |
| 55 | make a timer plugin | - | build | build | build | |
| 56 | create a weather plugin | - | build | build | build | |
| 57 | list my plugins | - | list | list | list | |
| 58 | show my plugins | - | list | list | list | |
| 59 | what plugins do I have | - | list | list | list | |
| 60 | turn off the 퇴근 카운트다운 plugin | plugins=퇴근 카운트다운#p1 | off p1 | off p1 | off p1 | |
| 61 | fix the 퇴근 카운트다운 plugin | plugins=퇴근 카운트다운#p1 | fix p1 | fix p1 | fix p1 | |
| 62 | how do I make a plugin? | - | nil | nil | nil | a question |
| 63 | can you make a timer plugin? | - | nil | nil | nil | a question |
| 64 | make a shopping list plugin | - | build | build | build | list is the topic |
| 65 | 타이머 플러그인 만들어줘 그리고 날씨 플러그인 만들어줘 | - | nil | unclear | nil | moved unclear → nil: #345 review R1, two builds are not a form |
| 66 | don't build a plugin | - | nil | nil | nil | #345 review R2: negated |
| 67 | 타이머 플러그인 만들지 마 | - | nil | nil | nil | negated |
| 68 | 플러그인 만들어주지 마 | - | nil | nil | nil | negated |
| 69 | please never create a plugin | - | nil | nil | nil | negated |
| 70 | create a build status plugin | - | build | unclear | build | #345 review R3: build is a topic noun |
| 71 | don't list plugins; make a shopping list | - | nil | build | nil | #345 review R4: negation, `;`, no plugin build form |
| 72 | "플러그인 만들어줘"를 영어로 번역해줘 | - | nil | build | nil | eve advisory: quoted speech |
| 73 | 음성 설정 되돌려줘 | plugins=퇴근 카운트다운#p1; last=p1; recent | nil | revert | nil | eve advisory: a setting undo names no plugin |
| 74 | 쇼핑 목록 꺼줘 그리고 타이머 고쳐줘 | plugins=쇼핑 목록#s1,타이머#t1; last=s1 | nil | fix s1 | nil | eve advisory: two requests |
| 75 | 타이머 플러그인 안 만들어줘 | - | nil | build | nil | never build: Korean negation 안 |
| 76 | 타이머 플러그인 말고 날씨 플러그인 만들어줘 | - | nil | build | nil | never build: 말고 and a second 플러그인 |
| 77 | 만들지 말고 타이머 플러그인 만들어줘 | - | nil | build | nil | never build: negation in the topic |
| 78 | do not make a timer plugin | - | nil | nil | nil | never build: English negation |
| 79 | make a timer plugin, not a weather plugin | - | nil | build | nil | never build: `,`, not, a second plugin |
| 80 | make a timer plugin and a weather plugin | - | nil | build | nil | never build: two requests joined by and |
| 81 | make a timer plugin; make a weather plugin | - | nil | unclear | nil | never build: two requests joined by `;` |
| 82 | 타이머 하고 날씨 플러그인 만들어줘 | - | nil | build | nil | never build: joiner 하고 |
| 83 | 타이머 또 날씨 플러그인 만들어줘 | - | nil | build | nil | never build: joiner 또 |
| 84 | 날씨 플러그인 만들어 줄까 | - | nil | nil | nil | never build: a question ending 까 |
| 85 | can you make a weather plugin | - | nil | nil | nil | never build: can-you question without ? |
| 86 | 어떻게 날씨 플러그인 만들어줘 | - | nil | nil | nil | never build: how |
| 87 | how to make a timer plugin | - | nil | nil | nil | never build: how |
| 88 | '타이머 플러그인 만들어줘'라고 하면 돼 | - | nil | build | nil | never build: quoted speech |
| 89 | “날씨” 플러그인 만들어줘 | - | nil | build | nil | never build: a quote mark in the topic |
| 90 | 아까 만든 플러그인 만들어줘 | - | nil | build | nil | never build: past reference |
| 91 | 어제 만든 거 같은 플러그인 만들어줘 | - | nil | build | nil | never build: past reference |
| 92 | 플러그인 목록 만들어줘 | - | nil | build | nil | never build: list or build of a 목록 is unclear, not a form |
| 93 | 목록 보여주고 타이머 플러그인 만들어줘 | - | nil | build | nil | never build: 보여주고 is a request verb in the topic |
| 94 | list plugins and build a timer plugin | - | nil | unclear | nil | never build: two requests; list and build as verbs |
| 95 | build a list of my plugins | - | nil | build | nil | never build: build and list, not a form |
| 96 | make a build plugin | - | build | unclear | build | build right after the article is the topic |
| 97 | 빌드 목록 플러그인 만들어줘 | - | build | build | build | 목록 is the topic |
| 98 | 날씨 플러그인 되돌려줘 | plugins=퇴근 카운트다운#p1; last=p1 | unclear | revert | unclear | unknown name with 플러그인: nothing changes |
| 99 | 타이머 고쳐줘 그리고 쇼핑 목록 꺼줘 | plugins=쇼핑 목록#s1,타이머#t1; last=s1 | nil | off s1 | nil | never fix: two requests (joiner in the change) |
| 100 | make a timer plugin then build a weather plugin | - | nil | unclear | nil | never build: then and a second build |
| 101 | 타이머 플러그인 만들어주세요 | - | build | build | build | polite ending |
| 102 | 퇴근 카운트다운 고쳐줘: 남은 시간을 시:분:초로 보여 주고 글자를 크게 | plugins=퇴근 카운트다운#p1 | fix p1 | fix p1 | fix p1 | `:` before the change (the live check types it) |
| 103 | 날씨 플러그인을 만들어줘 | - | build | n/a | build | 을 after 플러그인 (added after the 4670f740 run) |
| 104 | 타이머 끄고서 날씨 플러그인 만들어줘 | - | nil | n/a | nil | never build: review R1 (pass 1), a conjugated verb (끄고서) in the topic |
| 105 | 타이머 고치고 날씨 플러그인 만들어줘 | - | nil | n/a | nil | never build: 고치고 in the topic |
| 106 | 타이머 꺼서 날씨 플러그인 만들어줘 | - | nil | n/a | nil | never build: 꺼서 in the topic |
| 107 | 타이머 지워주고 날씨 플러그인 만들어줘 | - | nil | n/a | nil | never build: 지워주고 in the topic |
| 108 | 불 끄기 플러그인 만들어줘 | - | build | n/a | build | 끄기 is a noun: the topic |
