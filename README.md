# RS3 Chunk Picker plugin

A RuneScape 3 plugin, written for the official [RuneScape plugin API](https://developer.runescape.com/rs/),
that connects the game to a running [Chunk Picker for RS3](https://github.com/fenerax/chunk-picker-rs3).
It shows which chunk you are standing in, shades locked chunks on the ground,
lists your chunk tasks in game, and reports your levels, quests, completed
achievements and items (worn, backpack, coin pouch, tool belt and bank) to the picker.

**Status: beta.** Unreviewed plugins only run on the RuneScape beta world. This
plugin has not been submitted to the Plugin Hub. It automates no gameplay and
never runs game commands.

This is a fan project. It is not made, endorsed or supported by Jagex.
RuneScape is a trademark of Jagex Ltd.

## What it does

- **Panel:** a small window in the top-left corner with the chunk you're in and
  whether the picker has it **Unlocked**, **Locked**, **Locked · rollable next**
  or **Not on map**. The panel changes as soon as you cross a chunk border,
  using the picker's answer for the chunks around you. Below that are your
  unlocked and rollable counts, then a waiting roll, anything the connection
  needs and your partners' chunks. Drag the title bar; **- / +** collapses it to
  one line. **Tasks** and **Settings** open from the panel.
- **Home page:** the plugin's page in the ribbon repeats the panel's reading. It
  has buttons to show or hide the panel, open Tasks and Settings, **Sync now**
  (send a fresh reading straight away instead of waiting for you to move or for
  the minute timer) and **Diagnostics**. **Sync now** is in Settings too.
- **Chunk shading:** a red line where a locked chunk meets one you can walk in
  (amber for chunks you can pick next), fainter lines on the rest of the chunk
  grid nearby, and a dark haze over locked chunks. Colours, fills and optional
  glow walls are in Settings, and a look can be shared as a short code.
- **Toasts:** a short one-line notice at the top of the screen when you step
  from an unlocked chunk into a locked one, and when a roll is waiting. Logging
  in, hopping worlds, walking on through locked chunks or undoing an unlock in
  the picker while you stand still stays quiet.
- **Chunk tasks window:** **Here** lists the active tasks in your current chunk,
  **All** lists every active task, and **Completed** lists the tasks you finished
  in the last 7 days. **Here** stays empty inside an instance the plugin can't
  map back to a real chunk. Rows start with the level, and **Prev** / **Next**
  page through long lists.
- **Progress reports:** skill levels and XP, finished or started quests, and
  completed achievements (Achievement Diaries included), sent to the picker. The
  picker decides what to do with them; the plugin never unlocks a chunk or ticks
  a task itself. Achievements go only to a picker that says it accepts them.
- **Item evidence:** what you wear and carry in your backpack (item id, count,
  slot and name), your coin pouch, the tools on your tool belt and your bank.
  On a live world the picker ticks best-in-slot gear goals for items you own
  and counts your coins; other item tasks wait for your review there. Beta
  worlds never tick. Items go only to a picker that says it accepts them, and
  the coin pouch, tool belt and bank each only to a picker that lists them too.
- **Bank:** the game only shows the plugin your bank after you open it once
  each login, and only sees changes while it is open, so a deposit box or porter
  can change it unseen. The picker shows how long ago the bank was last seen.
- **Tool belt:** there is no tool belt container, so the plugin reads the
  game's per-tool variables (`TOOLBELT_*`).

## Install from the Plugin Hub

Not available yet: this section applies once Jagex approves the plugin.

1. In RuneScape, open the Plugin Hub, find **Chunk Picker** and install it. It
   needs **PrettyUI**; install that too if the Hub doesn't add it for you.
2. Allow the plugin's web access when the game asks. It only reaches
   `https://chunkpicker.ca`.
3. On [chunkpicker.ca](https://chunkpicker.ca), open **More → Game plugin** and
   create a plugin key.
4. In the game, open **Chunk Picker** in the Plugin Hub's Settings, paste the key,
   click **Save**, then **Test connection**.

## Install (beta world)

1. Install **PrettyUI** from the Plugin Hub (plugin ID `6398181`). See the
   [PrettyUI documentation](https://prettyui.j3.gg).
2. Join the beta world and open the console with Alt + the key under Esc.
3. Run `plugins_setpath <path to this repo>\plugins`.
4. Run `prf`, then `pon chunk-picker`.
5. Allow web access. The beta currently has a known issue with permission
   changes, so use the console and run these one at a time:

   ```text
   prl chunk-picker
   ppr chunk-picker
   ppe chunk-picker httpAccess
   prl chunk-picker
   ```

   `ppr` may show nothing; run it anyway. Grants may need repeating after the
   client restarts. **Diagnostics** (on the plugin's Home page) shows `http=true`
   once it worked.
6. In the picker, open **More → Game plugin** and create a plugin key. In the
   game, open **Chunk Picker** in the Plugin Hub's Settings, choose the server
   (**production** is the shared picker at `https://chunkpicker.ca`; **home** is a
   picker on `127.0.0.1:8789`), tick **I'm playing on the beta world** so the
   picker ticks nothing from your beta character, paste the key and click **Save**,
   then **Test connection**. Each server keeps its own key, so choosing another
   server brings back the key saved for it, or asks for one.

Reload with `prl chunk-picker`; turn it off with `poff chunk-picker`. Without a
key, the panel still shows your chunk (Lumbridge is **12850**, Nardah **13613**).

The plugin can only reach the servers listed under `urls` in
`plugins/chunk-picker/plugin.json`: `production` and two loopback addresses for
testing. To use a picker on another port, add it there. The Plugin Hub version
lists only `production`.

## Privacy

The full notice, including what the hosted picker keeps and how to have it
deleted, is in [PRIVACY.md](PRIVACY.md).

- The plugin sends only your position, levels, XP, quest names, your
  completed achievements (id, name and category), your worn, backpack and coin
  pouch items (id, count, slot and name), your tool belt tools and your bank
  (id and count), plus a few diagnostic lines about what the plugin could read.
  Levels, quests, achievements and items each have their own switch in
  Settings; the items switch covers the pouch, tool belt and bank. Position goes
  with every report. It sends no account name, character name or world number.
- The key is kept in the plugin's local storage, which the game does not document
  as encrypted. **Forget key** removes the selected server's key; revoke it in
  the picker as well.
- That storage is shared by every character on the PC, so each server's key
  remembers the character it was saved on. On any other character the plugin stops sending
  and says so; paste that character's own key and Save. A key already saved for another
  character is refused, never moved. **Use key on this character** appears only for a
  key that no character owns yet (one saved before keys remembered their character). The
  character name stays on your PC. A normalized RuneScape-name change in the
  picker revokes existing keys: create a new key and pair again, even after Undo.
- Pending equipment journals persist on disk and may enter your PC's backups.
  The picker also retains journal evidence, including beta/unknown observations,
  in its backups, including an encrypted cloud backup in the United States.
- Diagnostics show which settings are present, never their values.
  **Do not share screenshots of Settings.**

## Development

### Tests

The tests run the Lua code in [Fengari](https://github.com/fengari-lua/fengari)
(Lua 5.3; the game uses 5.4) against a mock of the game API. The repo has no
dependencies of its own: install Fengari somewhere else and point `FENGARI_HOME`
at that folder.

```bash
npm install --prefix ../lua-harness fengari
FENGARI_HOME=../lua-harness node tests/run.cjs
```

`tests/run.cjs` syntax-checks every Lua file, then runs the core, progress,
shading, tasks, achievements, items and event-lifecycle tests. Given a file path, it also writes the
HTTP requests `net.lua` would send. `tests/scratch-http.mjs` replays those
requests against a throwaway picker started from a local picker checkout
(`PICKER_SOURCE`); it never attaches to a running picker.
`tests/scratch-sync.mjs` runs the plugin itself under Fengari against two such
pickers on 127.0.0.1 (ports 8950 and 8951, or `SCRATCH_HTTP_PORT` and the next
one), through a world hop, a character switch and a timeout, each with a late
reply landing while the next request is out; a picker restart, with and without a
plugin reload, for an item worn only while it was down; and beta and unknown-world
reports, against a save where the same live evidence ticks an item goal:

```bash
PICKER_SOURCE=../picker FENGARI_HOME=../lua-harness node tests/scratch-sync.mjs
```

Before a beta session, [docs/beta-smoke.md](docs/beta-smoke.md) lists what only
the game client can check.

### Picker API

The plugin talks to the picker's plugin API v1 with a bearer key:

- `POST /api/plugin/v1/report` sends position, skills and quests, and, when
  the status lists `achievements`, `items`, `pouch`, `toolbelt` or `bank` under
  `accepts`, completed achievements, items, the coin pouch, the tool belt and
  bank parts.
- `GET /api/plugin/v1/status` returns the current chunk's state, nearby chunk
  states, partners and any waiting roll.
- `GET /api/plugin/v1/tasks` returns the saved task list.

The picker's `docs/plugin-api.md` is the reference. All JSON and HTTP handling
lives in `plugins/chunk-picker/net.lua`. Requests run one at a time, back off up
to five minutes after failures, respect `Retry-After`, and stop on a 401 until
the settings change. Quest lists are sent whole, never split. Completed
achievements are read at login, a few seconds after a completion, and every ten
minutes. They go in numbered parts of at most 12 KB, one part per report and
nothing else in it. The picker's status says how many parts it holds, so the
plugin starts over after a picker restart (at most once a minute) and backs off
for half an hour if the picker refuses them.

Worn and backpack items are read at login, two seconds after an inventory
change and every minute. They go after any achievement part, alone in a report,
when the reading or the worn journal changed. A container the plugin can't read
is sent as `null`, never as empty. Items worn while the picker wasn't listening
wait in local storage until the destination acknowledges delivery. Journals are
separate for each character, manifest server and key binding, and each plugin
session writes only its own journal under its own storage key, so two game
clients on one PC never rewrite or renumber each other's journal. A later
session sends the journals an earlier one left first, and deletes each once the
picker holds all of it. The store holds up to eight journals, 32 events each,
within 64 KiB; a full journal is followed by a new one when there is room. Only
empty, acknowledged journals are removed; pending journals are never evicted.
At capacity, a new destination's observations stay in memory only and
Diagnostics says the journal storage is full. They can be lost on closing the
plugin. A journal that can't be read, or that a newer plugin wrote, is left as
it is: storage is tried again every ten seconds, and new observations stay in
memory meanwhile. Journals from the older shared store move to their own keys
only once the copy reads back, and unacknowledged events are never dropped on
the way. The old single-slot journal migrates with its recorded owner and
waits for that owner's selected key before it can be sent. Old slots did not record a destination, so the first
selected key belonging to that owner supplies the migration binding. Key
fingerprints identify destinations without storing another copy of the key.
Forgetting a key or disabling item reports does not erase pending journals.
A refused items report waits half an hour.

The coin pouch (container 623) and tool belt ride in the items report when the
picker's status lists `pouch` and `toolbelt` under `accepts`. Tool belt rows are
`[name, value]` for each nonzero `TOOLBELT_<TOOL>` varbit; the list of varbits
is found once per login. The bank (container 95) is read once it holds items,
two seconds after an inventory change and every minute. It goes, for a picker
that lists `bank`, as `[id, count]` rows in up to eight parts of at most 700
rows and 12 KB, one part per report and nothing else in it, with `age`: seconds
since the plugin last saw the bank open or changed. Once the status names the
set under `bank`, it isn't sent again unless it changes, the picker forgets it,
or the bank is seen again ten minutes after the time the picker holds.

### Beta dev tools, replay and the release zip

`dev/` holds testing tools that never ship: a separate beta-only plugin whose
buttons run Jagex's dev cheat commands (teleport to a chunk, step one chunk
over, give an item, open the bank), a replay tool that posts recorded reports to
a picker without the game, and `tools/build-release.mjs`, which builds the
Plugin Hub zip. It refuses probe, test and dev files and cheat commands, and
leaves loopback server URLs out of the zipped manifest. See [dev/README.md](dev/README.md), including the warning
that Jagex logs cheat commands. `node --test tests/build-release.test.mjs
tests/replay.test.mjs` tests the two Node tools.

### Notes

`docs/api-notes.md` collects what we learned about the plugin API on the beta
world: events, permissions, PrettyUI internals and Plugin Hub rules.

`plugins/chunk-picker-test` is the first, minimal experiment: a read-only box
with your chunk and coordinates. It sends nothing.

## Credits

- [PrettyUI](https://github.com/J3sven/prettyui) by J3sven provides the windows
  and controls.
- Chunk IDs follow the RuneScape map-square grid (64 × 64 tiles).

## License

MIT. See [LICENSE](LICENSE).

**AI tools are welcome.** You may give this repository's code and documentation to
AI models and coding tools (Claude Code, Codex, ChatGPT and similar) to read,
explain, change or build on. Jagex's plugin guidelines require the author's
explicit permission before another developer's plugin is used with AI, and this
is that permission. Anything you copy is still under the MIT licence, so keep
the copyright notice.
