# nanolocal

AI chat that runs on your iPhone. No account, no server, no cloud: the model runs on the phone, and so do
listening and speaking. Nothing leaves the phone, except web searches when you turn web tools on.

nanolocal is the iPhone companion of [nanocode](https://github.com/car-mrazomor/nanocode-agent) (the agent for desktops
and servers) and shares its look: the same themes, icons, Markdown and chat design.

## What it does

**Models on the phone**
- Qwen4-35B-A3B through the TensorFold engine, streamed from storage.
- Any GGUF model from Hugging Face through [llama.cpp](https://github.com/ggml-org/llama.cpp): search as you type
  (trending models before you type), pick a file with how it fits your iPhone's memory, download. Downloads resume,
  keep going in the background and are checked against their sha256.

**Chat**
- Saved chats in a sidebar, grouped by day: open, rename, export as Markdown, delete, search.
- Under your messages: edit, delete, resend, copy. Under replies: copy, regenerate, rewrite shorter, explain
  simpler, edit, fork, delete.
- A reply lights up when it's done; the chat opens at its newest message.
- The brain button (next to attach, as in nanocode): how hard the model thinks, off, low, medium or high. The
  thinking itself isn't shown, only "Thinking…" until the answer starts.

**Agent tools**
- `web_search` and `read_page`: the model looks things up by itself when a question needs it, and writes a report
  with sources when you ask for research. Each step shows in the chat.
- `notes`: the model can read and write your notes ("add milk to my shopping list").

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

Also: [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT) for GGUF models, and the TensorFold engine (see
`Resources/Acknowledgements`).

## License

AGPL-3.0, see [LICENSE](LICENSE). If you share a changed version, share its source too.
