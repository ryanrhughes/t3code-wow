# Contributing

Contributions are welcome. This is an early, experimental release, so bug reports from real use are just as valuable as code.

The supported setup is **Omarchy 4.5.0**, **T3 Code Nightly** and **World of Warcraft: Forever** under Proton. macOS with the native client and CachyOS with KDE Plasma are also supported, with less testing. Windows 10 and 11 with the native client is the newest setup and the least tested. Changes that make other setups work are welcome, as long as they don't break those.

## Issues

Open an issue for a bug you can reproduce, or for a specific idea. Keep it detailed but straightforward: say what happened, plainly, and leave out the essay.

For a bug, include:

- **Versions**: Omarchy (`omarchy-version`), macOS (`sw_vers`) or Windows (`winver`), T3 Code Nightly (`t3 --version`), t3code-wow (`t3code-wow status`), and your controller if it's involved.
- **What you did, what you expected, what happened instead.** Steps to reproduce if you have them.
- **`t3code-wow status --log`** output, and the text from `/t3 report` in game.
- **A screenshot or short video** for anything you can see: a layout problem, a wrong state, a notice that didn't appear. It's often the fastest way to explain the problem.

One problem per issue. If you're not sure it's a bug, say so and describe what you saw.

## Pull requests

- **One problem per PR.** Small, focused changes get reviewed and merged faster.
- **Say what changes and why**, in plain terms. Link the issue if there is one.
- **Say how you verified it**: the tests you ran and what you checked in game, with what you saw. Mention anything you couldn't check. "Tests pass" alone isn't enough.
- **Show UI changes.** Anything you can see in game needs before and after screenshots, and a short recording when motion, timing, controller navigation or interaction is part of the change. Drag them into the PR description so GitHub hosts them; never commit screenshots or recordings to the repo. If nothing visible changes, one line saying why is enough.
- **Commits** should be atomic, with short messages that describe the change.
- AI-assisted contributions are fine. You're responsible for having read, run and checked the result, the same as any other change.

## Development

```bash
git clone https://github.com/ryanrhughes/t3code-wow
cd t3code-wow
./install.sh                 # installs the addon and the bridge from your checkout
```

On Windows, run `powershell -ExecutionPolicy Bypass -File install.ps1` in the clone instead of `./install.sh`.

After editing, run `./install.sh` from your checkout, then `/reload` in game. It copies your checkout over the installed copy, puts the addon into the game and restarts the bridge. (`t3code-wow sync` only re-copies the *installed* addon, so it won't pick up your edits.) New files inside the addon load on `/reload`; new addon folders (such as live-update slots) need a full game restart.

Tests:

```bash
cd bridge && npm test                                        # bridge, protocol, crypto, Lua/Node agreement
node tools/snapshot.mjs /tmp/t3snap.lua                      # a real snapshot from your running T3 Code
lua5.1 tools/smoke.lua addon/T3Code /tmp/t3snap.lua "$(cat /tmp/t3snap.view)"   # drive the addon headlessly
luajit tools/smoke.lua addon/T3Code /tmp/t3snap.lua "$(cat /tmp/t3snap.view)"   # same, with signed bit ops
T3_STUB_FLAVOR=classic_era lua5.1 tools/smoke.lua addon/T3Code /tmp/t3snap.lua "$(cat /tmp/t3snap.view)"   # as WoW Classic Era, without Forever's newer templates, events and fonts
```

On macOS, Homebrew doesn't package Lua 5.1: `brew install luajit` covers the LuaJIT runs, and the `lua5.1` ones need Lua 5.1 built from source.

On Windows, `npm test` skips the tests that need `lua5.1` when it isn't installed, and says so. It registers a logon task under a throwaway name for about 15 seconds and removes it again. Two tests draw a small window on the real screen, one to read a strip off it and one that stops responding for 8 seconds. They only run when you say where the window goes: `$env:T3WOW_SCREEN_TEST = '100,100'; npm test` in PowerShell.

`tools/wowstub.lua` stands in for the WoW API. Its widget methods come from the client's own API documentation, so calling a method that doesn't exist fails in tests the way it would in game.

For a live image check, use a thread in this checkout with `![Color check](tools/texture-check.png)` in a message. The picture should show three round white circles on red, green and blue, with no empty strip along the bottom or right. Enlarge it, close it, resize the window and scroll away and back. Check the same conversation in the classic and modern designs. A table should retain its column alignment or switch to labeled rows at a narrow width.

For Markdown, compare a draft with the temporary sending row and the delivered prompt. Try a reference link, escaped pipes, nested tasks and a long fence. In an agent reply, jump to a heading inside closed details, copy a table as Markdown and CSV, and switch a fenced Markdown example between source and preview. Select a sentence with an inline equation and check that copying and citing keep the TeX. Repeat with a narrow window and a controller. Open a Markdown attachment and switch between formatted text and source with Y. Try both a document title and a file citation. Each should open the reader on one click. Right-click to copy, drag across a title to cite it, and press B during loading to check that the viewer stays closed.

For HTML, open a thread with a published T3 page containing a toggle and enough content to scroll. Check that a small repeating CSS translation moves inline without pressing Play. Drag a horizontal slider twice in quick succession and confirm the thumb tracks the pointer and the last value sticks. Click the toggle inline, enlarge the page and check that the new state remains visible. Page down, page up, reset and close. Repeat with a controller. The bridge suite also exercises real CSS, scripts, clicks and scrolling when it finds T3's Chrome Headless Shell.

For message actions, use a test thread with several pages of replies. Find a word in an earlier message, select a passage containing an accented character and a literal pipe, and cite it. Check that Source finds the correct occurrence, a comment stays with the quote, and the desktop client recognizes the quote after sending. Select a multiline reply and copy it. Only the selected words should be highlighted, with the toolbar and game unobscured. Switch between Main chat and Side chat with a draft in each, then reopen the side chat from its tab. Check that editing a copy, recalling a prompt and paging back to Latest leave the thread intact. Repeat selection and dismissal on a controller.

For previews, check a narrow window and both designs. Preview an unsent table, a fenced Mermaid graph and a displayed equation. Zoom and pan a picture, mark two areas, undo one and attach the copy. Open a PDF with the sidebar showing. Check **Fit width**, scroll, switch back to **Fit page** and turn to page two. Resize the pane, then press Esc to return to the same draft. Scroll a Word document to the end and back. Test an audio or video clip, a card with a text field and slider, and a card loop. Close each viewer and confirm playback and controller focus stop with it. Use a full game restart if WoW has not indexed the new sound files.

Before changing how the addon and bridge talk, read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [AGENTS.md](AGENTS.md): several things that look like workarounds are deliberate, measured limits of the game client.

## Style

- Lua: tabs. JavaScript: two spaces, ES modules, no dependencies beyond Node itself.
- Text people see (in game, in the CLI, in docs) is plain and specific: say what happened and what to do, without jargon.

## Security

If you find a security problem, such as a way to send commands to someone's agents or read what they're sending, please report it privately through [GitHub's security advisories](https://github.com/ryanrhughes/t3code-wow/security/advisories/new) rather than a public issue.
