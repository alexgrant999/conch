# Voice control notes

What works and what does not when voice control drives the Mac. Add to it after real use: the date, what was said, what happened, and the cause once it is known. Say "probably" until someone has checked. Move an item to Fixed when a build with the fix has been tried. No private details, this folder is copied to the public repo.

## Does not work

Nothing open that is known.

## Changed, not tried in real use yet

- 2026-12-24. The panel at the bottom is now a pill at the top, with a name for the task and a button that stops only the task. Before, X turned voice off and nothing said what the request was taken to be. Results can go on screen in a card, with a text size you can change. In a check with real Claude, a table was on screen 2.5 seconds after the request. Not tried: with the microphone, in full screen apps, on a second display, and resizing the card by hand.
- 2026-12-24. Showing a Conch session left Chrome in front, and the tool still answered "Showing ...". `NSApp.activate()` is only a request: Apple's header says it does not guarantee the app comes forward. Conch now also asks through NSWorkspace, waits, and tells Claude and the panel when another app is still in front (`VoiceTools.bringConchForward`). No check covers this, because a test run never takes focus.
- 2026-12-24. "Conch" was heard as "Concat". The name was already first in the hints given to the speech model, so hints are not enough. "Concat" now counts as Conch when it opens a command or names the app, and Claude is told the same. Typing and dictation are left alone, since concat is a real word in code. Other mishearings are not covered until someone sees one.
- 2026-12-24. Lessons were not remembered between conversations. Claude can now keep short lessons in `Voice/lessons.txt` in Conch's Application Support folder, and every new conversation starts with them. One you did not ask for out loud waits for a yes, since a web page could have suggested it. Claude does not read this notes file.
- 2026-12-24. A suggested prompt was reported as unsent text, which blocked `sessions send`. Claude Code 2.1.357 draws hints in grey (95, 95, 95), not dim, when it uses full color, and Conch only knew dim. This hit every hint, so Compact and the review actions were blocked too. Seen in the startup hint. A suggestion after a reply has not been captured and is assumed to look the same.
- 2026-12-24. The Mac's own reader (Speak Selection) kept reading an article after Esc twice. It is a system process, AXVisualSupportAgent, that Conch does not own. "Stop reading" and Esc now end it while voice is on (`MacReader`). Esc has worked on `say` since, but not tried on this reader yet. Not known: what started it.
- 2026-12-24. Voice sometimes did nothing: the words showed under "Listening" and stayed there. Reproduced with audio files by talking the moment voice starts. The microphone opens with an instant of pure silence, Conch took that as the room's level, and normal room noise then counted as more talking, so the phrase did not end. That silence is now ignored. A phrase also ends when its words have not changed for 3 seconds, and a speech model that stops answering no longer blocks everything after it. Whether this was the cause every time is not known.
- 2026-12-24. When Claude decided a phrase was not meant for it, the panel went back to "Listening" as if nothing was said. It now says so.
- 2026-12-24. The switch for listening to this Mac's sound, and giving other commands while something is being read aloud, are built but not tried in the app.
- 2026-12-24. "Stop reading" and similar did nothing. More ways of saying stop now count.
- 2026-12-24. Dictation started without saying so when macOS was not letting Conch see Esc. The panel now says it.

## Known limits

- With voice off, Conch does not see Esc, so it cannot stop the reader. Option+Esc is the macOS shortcut.
- Only the Mac's own reader and `say` are covered. Reading by Safari, Chrome or another app has to be stopped there.

## Works

- 2026-12-24. Starting voice with a quick tap. In the builds with the sound filter it closed itself about a second and a half after starting: the microphone took over a second to start, Conch was busy all that time, and the tap was counted as a hold. Going by the times on the key events (PR 42) did not help. Now another thread looks at whether the key is still down after half a second (PR 44). Tried in the installed build and voice stayed open. Not known how many times it was tried.
- 2026-12-24. Hearing the speaker and not the Mac. Before this, an article read aloud was heard as if it were spoken to Conch, and a plain "stop" was lost under it. With macOS voice processing on the microphone, a live test on the built-in speakers at half volume heard "scroll down", "stop", "stop reading" and "open Safari" correctly, the last three over a reader, and nothing of the article. With it off, nearly the whole article came through. One run, with a test tool that uses the app's listening code. Louder volume, external speakers and music not tried.
- 2026-12-24. Esc ends the `say` command, which is how a Claude session reads aloud, while voice is on. Tried in the installed build. It had failed in the build before, when Conch only knew the Mac's own reader. Readers that play a sound file some other way are still not covered.

The smoke checks cover the rules, live typing, speech and the tools.
