# Beta smoke test: Bundles 1 and 2

What only the game client can show for the changes in #33 (Bundle 1: panel, Home page,
toast, Tasks) and #34 (Bundle 2: hops, beta setting, item journals, Settings). There is no
release tag yet, so this covers everything merged after #32. The logic already has tests,
including a run against real local pickers (`tests/scratch-sync.mjs`).

The plugin reports on the first game tick after login with whatever key and server it has
saved, before you can open Settings. So the test runs against a disposable picker, with a
build that cannot reach any other picker, and fresh keys that have never been anywhere else.

## Before you start

Do steps 1 to 4 before the game client loads the new build.

1. **Disposable picker.** In a picker checkout, start a new game on the `scratch` port in a
   directory that doesn't exist yet, and leave the terminal running:

   ```sh
   npm start -- --port 8950 --data-dir var/beta-smoke-1
   ```

   Join it as the README describes and open **More → Game plugin**. Leave **Plugin testing
   mode** off for both players: this picker is the one that keeps evidence.
2. **Fresh keys.** Create one plugin key for Explorer 1 (key A) and one for Explorer 2
   (key B). Keep them in a text editor. They work only on this picker, so a slip sends
   nothing anywhere else.
3. **Nothing else reachable.** Stop any picker of your own on port 8789, then open
   `http://127.0.0.1:8789` in a browser: it must fail to load.
4. **Build without real servers.** From the plugin checkout:

   ```sh
   node tools/build-release.mjs <a folder outside the repo> --version <plugin.json version> --local-only
   ```

   It warns `loopback servers only (scratch, home); left out: production` and builds
   `chunk-picker-<version digits>-local-only.zip`. Install that zip on the beta client, with
   PrettyUI from the Hub; never one without `-local-only` in its name, which is the Hub
   build. A mistyped option is refused and builds nothing. A key saved by an earlier build
   now has nowhere to go: `production` is not in the manifest, `home` is down, and the new
   `scratch` picker refuses any old key.
5. **Beta first, then the key.** Log in on character A. Open the plugin's Settings, tick
   **I'm playing on the beta world**, press **scratch** if the server line says anything
   else, paste key A and press **Save & connect**.
   - Expect: `Connected as Explorer 1`. Line 1 of the panel names the chunk A stands in. If
     it says `Locked`, unlock that chunk for Explorer 1 in the picker (**Search**, **View**,
     **Unlock**), so step 3 has an unlocked chunk to walk out of.

Run the list once in **Classic** interface mode and once in **Modern**. Note which mode
each failure was in.

**For any failure, send:** the step number, the interface mode, the exact text of every
line that looked wrong (typed out, not a screenshot), and the Diagnostics lines (Home page >
**Diagnostics** > **Print to console**, then copy the console). Diagnostics never contain
your key. If a picture is the only way to show it, crop it to the panel or window that went
wrong, and black out the key field in Settings first: a failed **Save & connect** leaves the
key in the field, readable.

Never run this against a picker that holds real saves, even with its **Plugin testing
mode** on: testing mode discards each report before the picker records the position, so the
panel has no chunk state and most steps below can't pass.

## Steps

1. **Panel at login.** Log in on A.
   - Expect: one panel near the top-left. Line 1 is `Chunk name · state`. Line 2 is
     `N unlocked · N rollable`. **Tasks** and **Settings** sit on one row. No text is cut off.
   - If not: say which line is missing, cut off or overlapping.
2. **Collapse.** Press **-** on the panel, then **+**.
   - Expect: a thin bar showing `name · state`, then the full panel again in the same place.
   - If not: type out what the bar showed, and say where the panel came back.
3. **Border flip.** Walk from an unlocked chunk into a locked one and back.
   - Expect: line 1 and the shading change as you cross, with no `Checking…` in
     between. A one-line toast appears at the top centre on unlocked → locked only, and
     goes after about 5 seconds. Walking back, or between two locked chunks, shows no toast.
   - If not: name the two chunks and say what showed (`Checking…`, a late flip, a toast
     at the wrong time).
4. **Home page.** Open the plugin's ribbon page.
   - Expect: the chunk, its state, the counts and any roll or partner line. Buttons:
     **Hide panel**, **Tasks**, **Settings**, **Sync now** and **Diagnostics** (with
     **Back**). **Hide panel** hides the panel and becomes **Show panel**. Press
     **Show panel** before going on.
   - If not: list the missing buttons or the button that did nothing.
5. **Sync now.** Press **Sync now** on the Home page. Wait at least 10 seconds: presses on
   Home and in Settings share one 10-second gap. Then press **Sync now** in Settings twice
   in a row.
   - Expect: Home shows `Syncing…`, which clears within a few seconds. The first press in
     Settings says `Syncing now…`; the second says
     `Already syncing; try again in a few seconds`.
   - If not: send the line it stayed on, and how long you waited before the Settings presses.
6. **Tasks window.** Press **Tasks**.
   - Expect: it opens beside the panel. **Here**, **All** and **Completed** mark the
     active one with `•`. Rows start with the level, as in `[5] Skills · Mine copper`.
     **Prev** and **Next** appear only with more than one page. Beta reports tick nothing,
     so no task changes state.
   - If not: type out the header row and the first row.
7. **Settings, both views.** Open the plugin's page in the game's plugin settings, then
   **Open in a bigger window**. Untick and re-tick **Send my levels** in the window.
   - Expect: the hub page shows the same tick. **Test connection** says
     `Connected as Explorer 1`. **Use key on this character** is not shown.
     **Reset look** says `Look reset to the defaults`, and the borders change back.
   - If not: say which view was out of step, and what Test connection said.
8. **Small window.** Shrink the game window to its smallest, then restore it.
   - Expect: the panel, Tasks and the settings window move back on screen without
     closing. Every line stays readable at the small size.
   - If not: name the window that went off screen or the text that became unreadable.
9. **Permission during a sync.** Press **Sync now**, and straight away turn off the
   plugin's web access in the game's plugin permissions. After a few seconds turn it back on.
   - Expect: while it is off, the panel says
     `Allow web access in the plugin's permissions to connect`, and Home stops showing
     `Syncing…`. Back on, the panel returns to the chunk within a few seconds, with nothing to
     press. Diagnostics shows `changes=httpAccess=false,httpAccess=true`.
   - If not: send the line the panel stayed on and the Diagnostics `Permissions now` line.
10. **World hop.** Hop to another beta world.
    - Expect: during the hop the panel says `Reconnecting…` and keeps its place. Back in
      game it shows the new chunk within a few seconds and never shows the old world's
      reply. Nothing needs pressing.
    - If not: send the line the panel stayed on and how long it waited.
11. **Loading screen.** Teleport (lodestone).
    - Expect: `Loading…` during the load, then the new chunk. It recovers within about
      15 seconds even if the game misses the end of the load.
    - If not: say how long `Loading…` stayed.
12. **Picker restart.** Stop the disposable picker (Ctrl+C in its terminal). While it is
    down, equip an item you weren't wearing and keep it on for at least 70 seconds: the
    plugin is only sure to read worn items once a minute, and an item taken off before a
    read leaves nothing to report. Then take it off, and start the picker again with the
    same command.
    - Expect: while it is down the panel says `Can't reach the picker; retrying`. After the
      restart it returns to the chunk within about 3 minutes, with nothing to press. The
      item shows in Explorer 1's review on the picker's plugin page, although you are no
      longer wearing it. It is listed under **Items**, either as a match or under
      `Not matched to tasks yet`, and the review is marked as beta (the tag can sit on the
      review heading rather than beside the item).
    - If not: say what the panel showed, how long it took, and whether the item arrived.
13. **Relog keeps settings.** Change the border colour and collapse the panel, then log
    out to the lobby and back in.
    - Expect: the same colour, still collapsed, same position. Settings still shows
      `Personal key: saved, ends …` and the beta box still ticked.
    - If not: list what reset.
14. **Character switch.** Log out, then log in on B without pasting a key. The panel is
    still collapsed from step 13 and shows only `!`: press **+** to expand it.
    - Expect: the expanded panel says `Key saved on another character; save this character's own
      key in Settings`. Nothing of A's (chunk, partners, roll) shows. The beta box is still
      ticked. Paste key B and **Save & connect**: `Connected as Explorer 2`.
    - If not: type out what B's panel showed before and after the save.
15. **Items per character.** On B, equip an item and keep it on for at least 70 seconds
    (as in step 12). Log out, and log back in on A. Saving key B replaced A's key, so the
    panel says `Key saved on another character; save this character's own key in Settings`:
    paste key A, press **Save & connect** and wait for `Connected as Explorer 1`. Then equip
    a different item and keep it on.
    - Expect: within about 2 minutes, on the picker's plugin page, each item appears only
      in its own character's review (B's under Explorer 2, A's under Explorer 1), as a match
      or under `Not matched to tasks yet`, and each review is marked as beta. Nothing is
      ticked.
    - If not: name the item and the character it showed under.

## Second pass

Switch interface mode, then put things back as they were at step 1:

- Log in on A. Press **+** first if the panel is collapsed, so you can read it. If it says
  `Key saved on another character`, paste key A, press
  **Save & connect** and wait for `Connected as Explorer 1` before going on.
- Press **Show panel** on the Home page if it is hidden.

Run steps 1 to 9 again. Steps 10 to 15 only need one mode unless something looked
different.

Keep **I'm playing on the beta world** ticked throughout: an unticked box on beta would
report beta progress as live. A late reply from before a hop or a character switch is
covered by `tests/scratch-sync.mjs`, so it is not on this list. When you are done, stop
the disposable picker and delete its folder; its keys die with it.
