# Stories tab: status

Branch `stories`, [PR 1](https://github.com/lukeslp/Mirage/pull/1). Updated 2026-12-07.

## Done in this pass

The Dec 3 review of PR 1 found eight bugs. All eight are fixed, plus the Mirage gap from the Dec 7 clothing audit.

- **The packaged app no longer crashes when a story starts.** `Scripts/build.sh` copies `Mirage_Mirage.bundle` into `Contents/Resources` (commit `1aa40c0`). The story scripts are found without `Bundle.module`, so a missing bundle shows an error instead of a crash. The build also runs the story self-test from the packaged app before it reports success.
- **A story with no scenes can always be continued.** After Stop, after undoing the only scene, after a refused start or after a relaunch, the reader shows **Write the Opening**.
- **Illustrate every scene works.** The picture is queued after the turn finishes, and the New Story toggle now counts too.
- **People who leave drop out of NOW.** The narrator's "With you" row uses `present` alone, like the Now panel.
- **Undo Turn keeps a rename.**
- **A failed save no longer deletes a picture.** Undo Turn and Illustrate Again save the story first, then remove the old file. If the save fails, the new copy is removed and the old picture stays.
- **Chat and Stories no longer cut each other off.** Neither starts a reply while the other is writing. Loading the narrator no longer changes Chat's selected model.
- **The self-test only cleans up a story it created.**
- **A thinking model no longer fails the turn.** With Chat's thinking on, Qwen3.6-35B-A3B Heretic spent the narrator's whole budget reasoning and wrote no scene. The narrator now retries once with thinking off when that happens.
- **Choices keep their dialogue.** A choice such as `"Come with me," you say. "I can get you something dry."` keeps its quotes, a choice wrapped in parentheses loses them, and long choices are cut at a word near 200 characters instead of mid-word at 140.
- **Clothing is tracked.** The scribe records the protagonist's and other people's whole outfits when a scene changes or first describes them, working from a WEARING NOW list. Outfits live in the NOW block (not in a layer that can be dropped), returnees carry "last seen wearing" in the lorebook, and illustrations use the outfits replayed to that scene.

`Mirage --selftest story` covers each fix. Four of the new checks fail against the old code. The packaged app passes it from a copy outside the build folder. On io, `Mirage --selftest story` played three live turns on Qwen3.6-35B-A3B Heretic with Chat's thinking on, about 40 seconds a turn. The scribe recorded both outfits from the prose and kept them across all three turns.

## Still open

- **I have not checked the window by hand.** That means the Write the Opening card, the Now panel's clothing rows, and the Chat and Stories messages. The two stories the live test left in the library are useful for that check. "You are a night-shift…" has no scenes and should show Write the Opening; the other has three scenes with outfits. Delete them when done.
- **Automatic illustration has no automated test.** It needs the image queue. Check it by hand: turn on Illustrate every scene, play a turn, and see one picture queued after the scene.
- **The Chat/Stories lock is not a queue.** A blocked request shows a message and needs a second press. It does not run on its own when the other finishes.
- **Clothing is one line of text per person.** There are no garment-level operations, such as a single coat moving from one person to another.
- **The pinned story scripts are about 235 commits behind their source** (see `story-contract-pin.json`). The Dec 7 audit's other clothing bugs are in the web engine. I have not rechecked parity since the pin.
- **Main has its own Dec 3 findings, not addressed here.** See `REVIEW-Mirage.md` in the review folder: gallery history lost with a disconnected drive, and installed models deleted when a download is canceled after a cache switch.
