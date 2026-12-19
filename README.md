# nanolocal

AI chat that runs on your iPhone. No account, no server, no cloud: the model runs on the phone, and so do
listening and speaking. Nothing leaves the phone, except web searches when you turn web tools on, and your own mail
server's traffic when you connect email.

nanolocal is the iPhone companion of [nanocode](https://github.com/car-mrazomor/nanocode-agent) (the agent for desktops
and servers) and shares its look: the same themes, icons, Markdown and chat design.

## What it does

**Models on the phone**
- Qwen4-35B-A3B through the TensorFold engine, streamed from storage.
- Any GGUF model from Hugging Face through [llama.cpp](https://github.com/ggml-org/llama.cpp): search as you type
  (trending models before you type), pick a file with how it fits your iPhone's memory, download. Downloads resume,
  keep going in the background and are checked against their sha256.
- Cookbook (as nanocode's; in the sidebar, the model menu and Models): the iPhone's chip, memory and what iOS lets
  the app use, and good small models ranked for it: the memory each needs at your context (halved down to 4K when
  that's what it takes), how it fits (perfect, good, marginal, too tight), the expected speed from the chip's memory
  bandwidth, and a score. Filter by use (general, coding, reasoning), quant, context and "fits"; search; sort by
  score, speed, memory or newest. **Update list** adds the trending GGUF models of Hugging Face's model makers (once a
  day when it opens). A repo or a link downloads directly. Each file shows what it needs here, the recommended one is
  marked, and **Download & use** switches the chat to it (with the context it was sized for) once it's in.

**Chat**
- Saved chats in a sidebar, grouped by day: open, rename, export as Markdown, delete, search.
- Under your messages: edit, delete, resend, copy. Under replies: copy, regenerate, rewrite shorter, explain
  simpler, edit, fork, delete.
- A reply lights up when it's done; the chat opens at its newest message.
- While a reply is being written, older chats open to read; Back returns to the one answering.
- When the model's context is full, the chat goes on: the model starts over with it in short, and with what its
  tools already returned.
- Nobody chat (nanocode's temporary chat): the pill on the welcome screen starts one. It has no memory or skills
  and is never saved or listed; "Nobody will remember this." The eye in the top bar ends it (asking first when
  it has messages); a new chat or another chat ends it too, and it's gone for good.
- The brain button (next to attach, as in nanocode): how hard the model thinks, off, low, medium or high. The
  thinking itself isn't shown, only "Thinking…" until the answer starts.

**Agent tools**
- `web_search` and `read_page`: the model looks things up by itself when a question needs it, and writes a report
  with sources when you ask for research. Each step shows in the chat.
- `notes`: the model can read and write your notes ("add milk to my shopping list").
- `read`, `write` and `edit` (as in nanocode): the model makes files for you, such as documents, tables (CSV),
  code, and PDFs (written in Markdown or HTML and laid out as A4 pages). Each one shows in the chat with Open
  (Quick Look) and Share (Save to Files, AirDrop, Messages, Mail…); all of them are in Files in the sidebar. They
  stay in the app's own folder, and the model can't reach anything outside it.
- `remember`: the model remembers what you tell it about yourself and knows it in every chat after (on by
  default). Settings → Agent → Memory… shows what it remembers, to edit or forget.
- `map`: "where is China?" shows the place on a map in the chat: countries, states and provinces, about 7,000
  cities, and mountain ranges, deserts and seas, all offline. Tap it for a full-screen map to zoom and move.
- `calculate`: exact maths, dates and conversions, as JavaScript run on the phone (stopped after 5 seconds).
- `calendar`, `reminders` and `contacts`: the phone's own Calendar, Reminders and Contacts (each asks for access
  the first time). What the model adds shows as a card with Open and Undo.
- `clipboard`: read what you copied (iOS asks you each time), or copy text for you.
- `timer` and `schedule`: timers and reminder notifications; tasks for later, once or every day, weekday or week.
  At the time you get a notification, and opening it runs the task in a new chat. Settings → Agent →
  Scheduled… lists them to cancel.
- `skill` and `save_skill`: skills, instructions for kinds of tasks. Six are built in (trip planner, CV writer,
  daily brief, meal planner, email triage, study coach); the model can save new ones, and you can write, change or
  turn off any of them in Settings → Agent → Skills….
- Each group of tools has a switch in Settings → Agent → Tools…, with how much of the model's context their
  descriptions take. With a small context (4K, as Qwen4's), the tools used less often are only named, and the
  model loads their descriptions when it needs one.
- Siri and Shortcuts: "Ask nanolocal" asks a question in a new chat; "Remember with nanolocal" saves a fact.
- In the background: iOS doesn't let apps use the GPU there, so an answer being written pauses when you leave the
  app and goes on by itself when you're back. On iOS 26, on iPhones that allow it, it keeps going in the
  background instead, and a notification says when the answer is ready.
- Email (when connected): `email_list`, `email_search`, `email_read`, `email_folders`, `email_tag`,
  `email_draft` and `email_send`, as in nanocode. An email the model writes to send waits in the chat as a card (Send,
  Edit, Save as draft, Discard): nothing goes out until you press Send. The model can attach the files it made.

**Email**
- As in nanocode's web UI: an Email window with folders, unread badge, filters (unread, starred, attachments),
  search, select several (read, star, archive, move, delete), and messages by day.
- Reading: details, attachments (Quick Look), earlier messages and the signature folded away. HTML-only mail is
  shown with nothing in it run and nothing loaded from the internet (remote pictures are blocked).
- Reply, Reply all, Forward, New email, drafts; "AI reply" asks the model to write it for you.
- Connect in Settings → Email: Gmail, iCloud, Outlook, Yahoo and Fastmail are known, any other IMAP/SMTP server
  works too. Use an app password; it's kept in the iPhone's Keychain. The mail goes straight between the phone
  and your mail server.

**Attachments**
- Files (PDFs, text, code, Markdown, CSV…), pictures and videos, several at once.
- A long paste becomes a "Pasted text" chip instead of filling the message box.
- Anything too big for the model's context is still read in full: a part at a time, with notes on what matters for
  your question, then answered from all the notes.
- The models read text: a picture's text is read on the phone; for a video, its length, size and the text in a few
  frames.
- Everything sent opens in a gallery: swipe through it, zoom, play, share.

**Notes**
- Cards, checklists, colors, pins, archive, and reminders as notifications. Kept on the phone.

**Look**
- Every nanocode theme, with a Theme window to browse and customize them.
- The cicada: a logo per theme and an app icon per theme.
- Optional: a random theme each time the app starts fresh.

## Build

Needs Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and the
[nanocode](https://github.com/car-mrazomor/nanocode-agent) repo **next to this one**: the shared design files are built
in from `../nanocode` (see `project.yml`).

```sh
git clone https://github.com/car-mrazomor/nanocode-agent.git nanocode   # the folder must be named nanocode
git clone <this repo> nanocode-local
cd nanocode-local
```

```sh
# llama.cpp for GGUF models (iPhone)
gh release download b13171 --repo ggml-org/llama.cpp -p 'llama-b13171-xcframework.zip'
unzip -q llama-b13171-xcframework.zip
mkdir -p vendor/ios && cp -R build-apple/llama.xcframework/ios-arm64/llama.framework vendor/ios/

xcodegen && open NanocodeLocal.xcodeproj
```

For Qwen4 on the TensorFold engine, build its library from a TensorFold checkout first (`zig build
qwen4-app-lib`, Zig 0.17.0; the pinned commit is in `ENGINE_PINS.json`), then:

```sh
QWEN_REPO=../TensorFold BUNDLE_ID=your.bundle.id scripts/build_ios.sh OUT_DIR
```

Qwen4 needs an iPhone with 8 GB of RAM and a paid Apple Developer account (the `increased-memory-limit`
entitlement). GGUF models run on any recent iPhone that has the memory for them.

**Simulator:** models don't run there; launch with `TF_SIM_STANDIN=1` and a stand-in answers, so the screens can be
tried. Debug builds also read `NANOCODE_DEV_OPEN`, `NANOCODE_DEV_SEND`, `NANOCODE_DEV_THEME` and similar settings
to open a screen or send a message at launch (see `Sources/UI/ChatScreen.swift`).

## Credits

nanolocal is inspired by and built on [LocalFrontier](https://github.com/ThinkOffApp/tensorfold-iphone) by
ThinkOff: the TensorFold engine bridge, model download, voice and chat logic started there. It's an independent
project, not made or endorsed by ThinkOff; their names and logos are theirs (see `TRADEMARKS.md`).

Also: [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT) for GGUF models, the TensorFold engine (see
`Resources/Acknowledgements`), and [Natural Earth](https://www.naturalearthdata.com) (public domain) for the
offline map.

## License

AGPL-3.0, see [LICENSE](LICENSE). If you share a changed version, share its source too.
