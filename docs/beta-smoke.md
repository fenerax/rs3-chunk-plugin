# Beta smoke test: Bundles 1 and 2

What only the game client can show for the changes in #33 (Bundle 1: panel, Home page,
toast, Tasks) and #34 (Bundle 2: hops, beta setting, item journals, Settings). There is no
release tag yet, so this covers everything merged after #32. The logic already has tests,
including a run against real local pickers (`tests/scratch-sync.mjs`).

## Before you start

- Install the current `main` build on the beta client, with PrettyUI from the Hub.
- Use two characters, A and B, each with its own key from your picker.
- On A, open Settings, tick **I'm playing on the beta world**, paste A's key and press
  **Save & connect**.
- Run the list once in **Classic** interface mode and once in **Modern**. Note which mode
  each failure was in.

**For any failure, send:** the step number, the interface mode, a screenshot, and the
Diagnostics lines (Home page > **Diagnostics** > **Print to console**, then copy the
console). Diagnostics never contain your key.

## Steps

1. **Panel at login.** Log in on A.
   - Expect: one panel near the top-left. Line 1 is `Chunk name · state`. Line 2 is
     `N unlocked · N rollable`. **Tasks** and **Settings** sit on one row. No text is cut off.
   - If not: say which line is missing, cut off or overlapping.
2. **Collapse.** Press **-** on the panel, then **+**.
   - Expect: a thin bar showing `name · state`, then the full panel again in the same place.
   - If not: send a screenshot of the bar.
3. **Border flip.** Walk from an unlocked chunk into a locked one and back.
   - Expect: line 1 and the shading change as you cross, with no `Checking…` in
     between. A one-line toast appears at the top centre on unlocked → locked only, and
     goes after about 5 seconds. Walking back, or between two locked chunks, shows no toast.
   - If not: name the two chunks and say what showed (`Checking…`, a late flip, a toast
     at the wrong time).
4. **Home page.** Open the plugin's ribbon page.
   - Expect: the chunk, its state, the counts and any roll or partner line. Buttons:
     **Hide panel**, **Tasks**, **Settings**, **Sync now** and **Diagnostics** (with
     **Back**). **Hide panel** hides the panel and becomes **Show panel**.
   - If not: list the missing buttons or the button that did nothing.
5. **Sync now.** Press **Sync now** on the Home page. Then press **Sync now** in Settings
   twice in a row.
   - Expect: Home shows `Syncing…`, which clears within a few seconds. The second press in
     Settings says `Already syncing; try again in a few seconds`.
   - If not: send the line it stayed on.
6. **Tasks window.** Press **Tasks**.
   - Expect: it opens beside the panel. **Here**, **All** and **Completed** mark the
     active one with `•`. Rows start with the level, as in `[5] Skills · Mine copper`.
     **Prev** and **Next** appear only with more than one page. Beta reports tick nothing,
     so no task changes state.
   - If not: send a screenshot of the window.
7. **Settings, both views.** Open the plugin's page in the game's plugin settings, then
   **Open in a bigger window**. Untick and re-tick **Send my levels** in the window.
   - Expect: the hub page shows the same tick. **Test connection** says
     `Connected as <your picker name>`. **Use key on this character** is not shown.
     **Reset look** says `Look reset to the defaults`, and the borders change back.
   - If not: say which view was out of step, and what Test connection said.
8. **Small window.** Shrink the game window to its smallest, then restore it.
   - Expect: the panel, Tasks and the settings window move back on screen without
     closing. Every line stays readable at the small size.
   - If not: name the window that went off screen or the text that became unreadable.
9. **World hop.** Hop to another beta world.
   - Expect: during the hop the panel says `Reconnecting…` and keeps its place. Back in
     game it shows the new chunk within a few seconds and never shows the old world's
     reply. Nothing needs pressing.
   - If not: send the line the panel stayed on and how long it waited.
10. **Loading screen.** Teleport (lodestone).
    - Expect: `Loading…` during the load, then the new chunk. It recovers within about
      15 seconds even if the game misses the end of the load.
    - If not: say how long `Loading…` stayed.
11. **Relog keeps settings.** Change the border colour and collapse the panel, then log
    out to the lobby and back in.
    - Expect: the same colour, still collapsed, same position. Settings still shows
      `Personal key: saved, ends …` and the beta box still ticked.
    - If not: list what reset.
12. **Character switch.** Log out, then log in on B without pasting a key.
    - Expect: the panel says `Key saved on another character; save this character's own
      key in Settings`. Nothing of A's (chunk, partners, roll) shows. Paste B's key and
      **Save & connect**: `Connected as <B's picker name>`.
    - If not: send what B's panel showed before and after the save.
13. **Items per character.** On B, equip an item. Log back in on A and equip a different one.
    - Expect: on the picker's plugin page, each item appears only under its own
      character, tagged as beta.
    - If not: name the item and the character it showed under.

Then switch interface mode and run steps 1 to 8 again. Steps 9 to 13 only need one mode
unless something looked different.

Keep **I'm playing on the beta world** ticked throughout: an unticked box on beta would
report beta progress as live. A picker that goes away and comes back, and a late reply
from before a hop or a character switch, are covered by `tests/scratch-sync.mjs`, so they
are not on this list.
