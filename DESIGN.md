# NoBrainer design notes

Status: 4.4.0 is released (tag `v4.4.0`, 2026-12-19, GitHub only), together with BetterBrainer 1.3.0 with the same shared code.
No shipped file has changed since the tag. ModID `NoBrainer`.
Verified static and offline (Tests). Seen in game as a client of a mission server (Runtime status): Symbols reroll, Search transition skip, the Drill opening, the Search opening, the Balance centre hold, the servo skull command and the 2026-11-08 input fixes.
Not confirmed in game: the Frequency pipeline and the other lines of In-game tests still open.
Never enable NoBrainer and BetterBrainer together: both automate the same input.

## Structure
- NoBrainer is BetterBrainer plus the Skitarius servo-skull command, Symbols reroll (with exact lookahead from the terminal's seed) and Search transition skip (user decision, 2026-10-25).
- Everything else, the Drill seed-predicted opening and the Balance centre hold included, is shared with BetterBrainer. The rest of the shared solver design is in `mods/active/BetterBrainer/DESIGN.md`.
- This file covers what differs (the reopen controller, the two features that use it, the servo skull) and the two shared parts that were built here first: the Drill opening and the Balance centre hold.

## Shared code and the sync tool
- Shared code stays the same through the workspace sync tool (`tools/mod-sync.json`; `docs/validation.md`, Sync groups).
- A change to a shared solver or highlight goes into both mods: `python -I tools\sync-mods.py propagate --mod <Mod>`.
- A release fails while the shared code differs (user requirement 2026-11-08: the two mods never ship different solver code).
- A change made here first goes to BetterBrainer the same way: `propagate --mod NoBrainer` copies the identical files at once.
- A change in `symbols.lua`, `search.lua`, `NoBrainer.lua` or the data files is shared only when named (`--files <path>`), because it may be NoBrainer-only (reroll, transition skip, servo skull).
  - `record --accept` then keeps it here alone. Until one of the two is done, validation warns and a release fails.

## Files
- `NoBrainer.lua`: BetterBrainer's core (`BetterBrainer.lua`) plus the reopen controller, the client seed counter (`ctx.initial_seed`, used by Symbols and Drill) and the entry-frame lookup of the minigame being entered. It also has the ModID, path and data-file names changed, a one-time migration of 3.1-era speed settings (`_speed_schema_v2`), and the servo skull module, which `mod.update` calls every frame while the mod is enabled.
- `frequency.lua`, `scan.lua`, `balance.lua`, `drill.lua` and `NoBrainer.mod`: identical to BetterBrainer's (the sync tool's `identical` class). The Balance centre hold and the Drill opening were built here first and copied to BetterBrainer after their in-game checks (2026-10-28).
- `symbols.lua`, `search.lua`, `NoBrainer.lua`, the data and localization files: BetterBrainer's plus NoBrainer's additions (the `delta` class); `propagate` merges a BetterBrainer change into them.
- `servo_skull.lua`: NoBrainer's servo-skull command as a core module (`return function(ctx) ... end` with `update(dt, t)`, `reset`, `settings_changed`). It reads `ctx.settings`; its logic is unchanged from 3.2.0, except that it skips the scan of tagged units while the player has no companion, since the native companion hack tag needs one (`cryptic_double_tag_settings.lua:5-10`; 2026-11-08).
- `NoBrainer_data.lua`, `NoBrainer_localization.lua`: BetterBrainer's options and strings plus `decode_reroll_limit`, `enable_expedition_reopen` and the servo skull group, with NoBrainer's name and description.
- `tests/`: offline LuaJIT harnesses (Tests). `DESIGN-HISTORY.md`: older statuses, test rounds and replaced decisions moved out of this file; not kept current.

## Decisions

- 2026-10-14 (user): replace every NoBrainer solver with BetterBrainer's current version. Keep the servo skull feature.
  - Removed with the old solvers: NoBrainer's Smart Seed Reroll, its own Frequency, Scan and Balance solvers, the legacy input route and its restart recovery.
  - Setting ids are shared with BetterBrainer, so saved values carry over; `enable_decode_smart_reroll` is no longer read.
- 2026-10-25 (user, after reviewing NoBrainer pull request 1 by Robert, Evasion3356): the Symbols reroll decides from the exact upcoming boards when the terminal's seed is known (Robert's Smart Seed Reroll, adapted without a new setting). Built in BetterBrainer first (65bc9c2, 918e161, d1883d0), then moved here.
- 2026-10-25 (user: "jag vill återgå i betterbrainer till 1.0.4 ... de är för starka"): Symbols reroll and Search transition skip are NoBrainer-only. BetterBrainer is back to 1.0.4 plus the Frequency pipeline.
- 2026-10-25 (user): both on by default in NoBrainer: `decode_reroll_limit` 8 (range 0-8) and `enable_expedition_reopen` on (it acts at expedition speed 5 only).
- Every reopen feature has a kill switch for the rest of the mission after any failure, like the Search pre-send and Drill holding. Failures cost time, never a wrong press.
- 2026-10-28 (user: "Ja, bygg det", after a read-only analysis of the Drill speed floor the same day): build the Drill seed-predicted opening. Built in NoBrainer first; BetterBrainer got it unchanged the same day (user: "ja").
  - BetterBrainer had rejected it on 2026-10-14 because a client could not yet reproduce a minigame's seed; the Symbols seed counter has done that in game since 2026-10-25.
  - The analysis found the rest of Drill at speed 5 within a few frames of the server's timers (0.5 s search, 0.6 s transition).
  - Network forging is impossible: the server registers only `rpc_minigame_sync_frequency_test_frequency` from clients (`minigame_system.lua:8-43`).
- 2026-10-28: the Drill fast exit waits for this session's receipts (`drill.completed`). Found while building the opening: on a re-hack of the same terminal (a decoder needs one after every interrupt) the client still shows the solved stage until the new setup's receipt, so the fast exit cancelled the new session as soon as the scanner view was open (offline harness; not seen in game). BetterBrainer got the same fix the same day (user: "Ja, rätta den").
- 2026-10-28 (user: "bygg den i nobrainer först, och fungerar den bra lägger vi in den i betterbrainer också"): Balance holds the point as close to the centre as the server allows.
- 2026-12-17 (user: "jag skulle bara vilja ha det på hastighet 5", then a before/after measurement in game): the Search seed-predicted opening, speed 5 only. Built in NoBrainer first; after the in-game checks BetterBrainer got the same code the same day (user: "synkronisera det in i betterbrainer också").
  - Built in NoBrainer first; after the in-game passes the same day BetterBrainer got the same `balance.lua` (user: "Ja, BetterBrainer").
- 2026-10-25: NoBrainer keeps no debug-only APIs. `NoBrainerDebug` (it read the 3.2 solvers through `mod._frame_snapshot()`) is retired to `mods/archived/`; runtime diagnosis follows `darktide-nobrainer-runtime-diagnostics`.

## Balance centre hold (`balance.lua`)
- For forecasts beyond 100 ms, the push can flip if the predicted path crosses the centre on the wrong side. During replay only, scale it down linearly inside a radius of `2 * balance_push_ratio * elapsed²` (tuned offline). Steering still cancels the full push at the forecast position. Edge braking, receipt freshness and restart gates are unchanged.
- Offline, 11/11 Balance cases pass. At 300 ms with two extra ticks of input delay, peak distance fell from 0.516 to 0.491 radii and RMS from 0.174 to 0.165. At 400 ms with nominal timing, peak fell from 0.623 to 0.515 and RMS from 0.215 to 0.200. The change limits large excursions. It cannot anticipate random kicks or guarantee a quieter hold between them.
- Exactly centred is impossible. The server owns the position. Every 2.5 s while progressing it adds a 0.6 velocity kick in one of seven integer-radian directions, 0-6, from its own `math.random(0, math.pi * 2)` (the engine's random returns 0-6, seen live 2026-12-17; LuaJIT's own returns 0-7), and input can only accelerate it at 4.2 per axis (`minigame_balance.lua:89-187`, `minigame_settings.lua:8-13`). Online the solver sees a kick half a round trip late, and its reply runs half a round trip plus a tick later. The outward push (1.08 at the centre) points along the position, so the centre is a discontinuity a lagged hold wobbles around.
- The 1.0.4 controller scaled a critically damped command by 0.35, so it also only cancelled 35 % of the push. It settled about 0.13 radii off centre and swung out to about 0.3.
- Now: the push is cancelled in full, and the steering follows a velocity target toward the centre (rate 3 per second near it, a 3/s² braking curve further out, gain 8). A saturated input keeps its direction. Samples blend 0.8 of the position residual and 0.5 of the velocity residual (was 0.65 and 0.20), so a kick is learned within a tick or two. The edge-braking fallback is unchanged.
- Kick direction cannot be predicted: it comes from the server's global random stream, which other systems draw from between kicks and a client cannot follow. Classifying a kick from its first sample (snap the residual to the nearest of the seven directions and take the whole 0.6 step) was tried offline on 2026-12-17 and dropped. Max and RMS stayed within 0.01 of this solver, because the 0.5 velocity blend already learns a kick within a tick or two and the round trip sets the peaks. It also picked the wrong direction for 1-3 of 13 kicks, since one tick of kick (about 0.012 radii) is no larger than the prediction residual.
- Before forecast damping (`tests/balance_spec.lua`): RMS distance 0.023 radii as host, 0.037 at 30 ms, 0.053 at 80 ms and 0.081 at 150 ms (1.0.4: 0.18-0.21). Worst kick peaks 0.07, 0.13, 0.18 and 0.25 (1.0.4: 0.29-0.35). The hold without kicks is 0.002 as host and 0.02-0.03 at 30-80 ms. In-game observations for that version are under Runtime status, 2026-10-28.

## Reopen controller (`NoBrainer.lua`)
- Why: a decoder terminal's `decoding` interaction takes 0 s (`interaction_templates.lua:36-43`) and is allowed again 0.1 s after the last success while the minigame is inactive (`decoder_device_extension.lua:292-305`). Every entry runs `setup_game` on the server before that frame's input (`player_character_state_minigame.lua:138-148,376-402`).
  - Search keeps its board and stage, recentres the cursor and is in gameplay at once (`minigame_decode_search.lua:68-86`; `minigame_base.lua:34-36,82-92`). Reopening therefore replaces the 0.25 s transition (`minigame_decode_search.lua:163-165`) with a few frames.
  - Symbols builds a new board on every setup (`minigame_decode_symbols.lua:93-144`).
  - Drill cannot use this, because its setup resets the stage to 1 (`minigame_drill.lua:71-94`).
- How: a solver calls `ctx.reopen_ready(mg, t)`, then `ctx.request_reopen(mg)`. The controller then:
  1. Injects the ordinary ephemeral cancel (`action_two_pressed`, `player_character_state_minigame.lua:206,307-309`).
  2. On the local `on_exit`, suspends the solver instead of resetting it.
  3. Injects `interact_pressed` (`base_interaction.lua:57-59`) once the interactor would pick the terminal (`InteractorExtension._find_interaction_object`, `interactor_extension.lua:567-588`), `can_interact(terminal, "decoding")` holds, and 0.15 s have passed since the session started. That is 0.05 s of margin over the native gate.
  4. When the new session of the same minigame starts, resumes the solver (`module.resume`). Only after its own interact: before it, the same minigame is the old session replayed by a client correction (`on_enter_server_corrected_state` initializes the terminal again, `player_character_state_minigame.lua:127-148`), and is ignored. Seen in game 2026-10-25: "resumed 0.020s after the request" with no interact, then "session ended 0.000s after the resume, reopening switched off".
  While the reopen is in flight every routed action is neutral, so a held fire or jump key cannot act in the walking state.
- Precondition at request: the terminal is a `decoding` interactee with a decoder device, and the interactor already finds it as chosen or focus target. During the minigame it is only a focus target, because `interaction_allowed` is false while the minigame is active. A focus target the player cannot interact with also passes when nothing is chosen: an expedition terminal sits on a locked chest, which takes the focus but whose block text fails `can_interact` (`chest_extension.lua:21-33`, `interactee_extension.lua:137-177`). Seen in game 2026-10-25 with dt-cli: inside the terminal focus = the chest, so no stage was skipped; after a cancel, without moving, the interactor chose the terminal and could interact. Re-entry still waits until the terminal itself is chosen.
- Timing: the client's interactor runs before the character state machine in a fixed frame (`extension_system_configuration.lua:361,397`), and the interaction completes in the frame it starts (`interactor_extension.lua:325-397`). The sequence is: cancel frame, interact frame (the CSM enters minigame in the same frame), setup frame (that frame's input already counts). The server runs the same frames in order, so the client does not wait for any receipt.
- Failure: reopening switches off until the next mission when no new session starts within 1 s of the request, or when a session lost within 1 s of a resume does not come back within 1 s (rollback after a server rejection).
  - A lost session usually comes back. Seen in game 2026-10-25 (expedition Search): a correction 0.1 s after the resume took the state away, the server had taken the entry a frame later, and the resimulated state entered the same minigame again.
  - The controller keeps the solver while the session is lost and attaches it again unchanged when the same minigame returns (same server session, so no `resume`). Before this, reopening switched off and Search resynchronized for 1.6 s.
  - "Lost" means without on_exit: a server correction swaps the state machine's state directly (`character_state_machine.lua:68-81`).
  - The player's own cancel, dodge or look-away exits through on_exit (`character_state_machine.lua:133-148`) and keeps reopening on.
  - Reason for that split, 2026-10-25: a manual cancel 0.69 s after a resume had switched reopening off in game, so later manual entries got no rerolls.
  - A solver still in its old session gets `reopen_failed()`; a suspended one is reset.
- Session ownership (`ctx.session_valid`, `NoBrainer.lua:362-380`): while the client's minigame names the local player as its owner, the session counts as the player's own without a look at the state machine.
  - The owner is `_player_session_id`, set by the local `start` (`minigame_base.lua:56-57`) and cleared only by a `stop` (`minigame_base.lua:184`).
  - A corrected state swap runs no `on_exit`, so nothing stops the client's minigame and the owner stays set.
  - Client ownership falls back to the state machine (is `csm:current_state()` still the mod's minigame state?) only once the old session's stop receipt has cleared `_player_session_id`.
  - So that receipt is when a lost session is noticed: `ctx.session_valid` fails and the session ends as `ownership_changed`.
- The owner gets the server's stop receipt too: `rpc_minigame_sync_stop` for the old session goes to every client, the owner included, and can arrive after the new local start.
  - `MinigameBase.stop(self, is_automatic)` leaves the owner's channel out only when `is_automatic` is falsy (`minigame_base.lua:145,172-181`).
  - The character state always passes the player as that argument: `minigame:stop(self._player)` (`player_character_state_minigame.lua:408`, in `_deinitialize_minigame`). A state exit therefore never takes the branch that excludes the owner.
  - On the client the receipt runs `minigame:stop()` (`minigame_system.lua:92-98`): it clears `_player_session_id` and `_action_held` and sets the extension inactive (`minigame_base.lua:172-185`).
  - The missing-owner path of `ctx.session_valid` covers the cleared owner, and every solver releases before pressing again.
- Other side effect: teammates see the auspex close and reopen.

## Search transition skip (`search.lua`)
- At speed 5, with `enable_expedition_reopen`, a stage-advancing press below the last stage requests a reopen. Its cursor was confirmed as usual.
- On resume the solver plans the next stage from the centre at once. Until the stage receipt it uses the predicted stage, and it treats the displayed transition state as gameplay. The displayed cursor is ignored until the recentre receipt (`recentred[mg]`, set by the existing `set_cursor_position` hook), with the usual ack timeout.
- Presses still need the receipt stage, a confirmed cursor and the server input-state proof, so a prediction can never cause a wrong press.
- If the press is proven lost (the server ran later timely input and the stage did not advance), it plans the old stage again.
- Recentring also shortens the next path: 4.09 instead of 5.43 steps per board, and no 3-4 step paths (scratch simulation 2026-10-14).

## Symbols reroll (`symbols.lua`)
- At the first moment a fresh board can be pressed (stage 1, complete receipts), the solver computes its own time to the last press. The model is the press rule of `input()`: hit window less 30 ms, frame grid, two frames between presses, a third press waits for the first receipt.
- It rerolls while that time exceeds the reopen delay plus the optimal value of a fresh board with one reroll fewer, plus 0.15 s. The fresh-board value is a finite-horizon optimal stopping value over all 1512 equally likely target sequences, at the measured decision phase and receipt delay.
- The reopen delay starts at ping + 0.15 s and is then measured. The cap is `decode_reroll_limit` per hack.
- The scratch model with ping 0.06-0.2 s gives a mean board of 5.1 s, 4.0-4.2 s at cap 4 (1.5 rerolls on average) and 3.8-4.0 s at cap 8.
- Exact lookahead (from Robert's Smart Seed Reroll): every board a terminal deals follows from its seed (`minigame_decode_symbols.lua:103-140`, `table.lua:781-797`). When that seed is known, the solver deals the next `limit - rerolls` boards itself and values them backwards with the same keep-or-reroll rule, instead of the fresh-board value. Debug lines say `(seed)` or `(average)`.
  - Host: the minigame's `_seed` after setup is the next board's seed.
  - Client: no seed is synced. The server hands extension n `level_seed + n` (`minigame_system.lua:30-71`); safe hooks on `MinigameSystem.init` and `on_add_extension` count the client's own registrations from the `level_seed` in its init data (`gameplay_init_step_extensions.lua:133-136`). Level units register in `Level.units` order on both peers. The solver deals up to 256 boards from the terminal's first seed until one matches the received symbols and targets, so earlier openings by anyone are covered.
  - Unknown seed (no match, hooks registered mid-mission, minigame units spawned at runtime, hot reload): the average board decides, as before.

## Drill seed-predicted opening (`drill.lua`, `NoBrainer.lua`)
- Why: without it the first move waits for the setup receipts (`fresh`), about one receipt delay plus input lag after the entry. The entry frame is sampled before the state initializes the minigame, and the server runs that frame's input right after its own setup (`player_character_state_minigame.lua:138-148,376-402`), so a move planned on the right board selects on the setup frame. The server keeps the stage-1 board while targets remain and otherwise generates one from the minigame's seed (`minigame_drill.lua:71-94,125-166`).
- How: on the entry frame the core resolves the minigame from the state's `minigame_character_state` component, as the state's own initialization does, and asks `drill.entry_input`. At speed 5, with planned aim trusted and seeded openings on, Drill predicts the board and sends the planned aim from the origin when it has a robust winner (`aim`, the same planner as every move):
  - Kept board: the client's own targets (`source kept`).
  - New board: `MinigameDrill.generate_targets` on a scratch table from the client's `_seed`, which the client's last received board left equal to the server's (`seed`), or before any board from the terminal's first seed, `ctx.initial_seed` (`first seed`).
  - On the session start the solver adopts the move as its pending first move. Once the setup receipts arrive it compares the received stage-1 board with the prediction.
- Re-entry: the server's repeat timer survives sessions (`minigame_drill.lua:274`), so no opening within 0.3 s of the terminal's last stop. That is a local stop, or another player's stop received; the server's later argumentless echo of our own stop is ignored.
- Failure: a different board switches seeded openings off for the mission. The move then ran on the received board from the origin, so the solver expects what the native rule selects there, and planned aim and holding stay on. Presses still need this session's receipts, so a wrong prediction costs at most a repeat delay, never a wrong press. A lost entry frame takes the ordinary lost-move path (2.5 s).
- Fast exit: a re-entered terminal shows its last session's completion until this session's receipts arrive, so the Drill fast exit requires them (`drill.completed`).
- Offline (`tests/reopen_spec.lua`, 2026-10-28): kept board 39 of 40 opened on the entry frame; mean solve from the interact 3.045 s against 3.143 s without the opening at 30 ms receipts, 3.224 s against 3.458 s at 165 ms. A re-hack after a decoder interrupt opens from the client's seed with no early exit; this case stalled before the fast-exit fix. Also covered: the first board from a rebuilt seed, a wrong board (switch-off, no mistake, holds continue, no later opening), a quick re-entry (no opening), W held through the entry, and a local server.

Drill's floor at speed 5 is the server's timers (Decisions, 2026-10-28): about 2.77 s from entry to the last press, which no client-side change can beat.

## Search seed-predicted opening (`search.lua`, `NoBrainer.lua`)
- Why: without it the first step waits for the setup receipts (board, stage, recentre), about one round trip after the entry. A Search setup goes straight to gameplay (`minigame_base.lua:82-92`), recentres the cursor and keeps the board and stage while it has targets, else deals a board from the minigame's seed (`minigame_decode_search.lua:68-86`), and the server runs the entry frame's input right after it (`player_character_state_minigame.lua:138-148,376-402`).
- How: on the entry frame the core asks `search.entry_input` after `drill.entry_input`. At speed 5 with auto-solve on, Search predicts the target nearest the centre and sends one step toward it:
  - Kept board: the client's own symbols and `_decode_targets` at its current stage (`kept`).
  - First board: `MinigameDecodeSearch.generate_board` on a scratch table from the terminal's first seed, `ctx.initial_seed` (`first seed`). The server deals each Search terminal's board once, so a later entry always has a kept board.
  - On the session start the solver adopts the step as pending from the centre. When the recentre and the step land in one frame, the recentre hook (`recentred`) ends the stale-cursor wait.
- A step never scores, so a wrong board costs a step, never a mistake. Two checks switch openings off for the mission: the session's first board must hold the current target at the predicted position (a wrong seed would otherwise cost a step at every terminal), and the server must run the step as sent (no cursor change in time, or another cursor, ends in the ordinary resync). No opening within 0.3 s of the terminal's last local stop (the server's repeat timer, `minigame_decode_search.lua:214-216`). After a mod reload mid-mission the first seeds are unknown, so a new terminal does not open until the next mission.
- Offline (`tests/reopen_spec.lua`, 2026-12-17, transition skip off): first board 40 of 40 opened, mean solve 1.280 s against 1.359 s at 30 ms receipts, 2.154 s against 2.394 s at 165 ms; kept board 1.271 against 1.311 s and 2.207 against 2.247 s (without the opening the solver already moves two frames after a kept entry). Also covered: a step the server does not run (no mistake, switch-off), a wrong first-seed board (no mistake, switch-off, the next terminal does not open; fails without the board check) and no opening below speed 5.

## Source contracts
| Use | Source path:line |
|---|---|
| Entry runs setup before input | `scripts/extension_systems/character_state_machine/character_states/player_character_state_minigame.lua:138-148,183-216,376-402` |
| Cancel and exit | `player_character_state_minigame.lua:206,270-342` (walking on cancel), `:87-125` (on_exit stops the minigame) |
| Re-entry | `scripts/extension_systems/character_state_machine/character_states/player_character_state_walking.lua:150-156`; `scripts/extension_systems/interaction/interactions/decoding_interaction.lua:11-34` |
| Interaction gate | `scripts/extension_systems/decoder_device/decoder_device_extension.lua:292-305`; `scripts/settings/interaction/interaction_templates.lua:36-43` |
| Interactor | `scripts/extension_systems/interaction/interactor_extension.lua:160-244,290-405,567-588,753-787`; `interactee_extension.lua:137-176`; `scripts/utilities/attack/player_unit_status.lua:40-44,276-285` |
| Search setup keeps stage | `scripts/extension_systems/minigame/minigames/minigame_decode_search.lua:68-86,150-166,203-257` |
| Symbols setup builds a board | `minigame_decode_symbols.lua:93-144,183-211` |
| RNG | `math.next_random`, `types/darktide/core.lua` (LCG identified in game, `types/SOURCES.md`) |
| Balance server physics | `scripts/extension_systems/minigame/minigames/minigame_balance.lua:89-187`; `scripts/settings/minigame/minigame_settings.lua:8-13`; input reaches the server as four `float_input` directions (`input_handler_settings.lua:68-79`, `human_unit_input.lua:21-29`) |
| Minigame seeds | `scripts/extension_systems/minigame/minigame_system.lua:30-71`; `scripts/foundation/managers/extension/extension_system_base.lua:94-114`; `gameplay_init_step_extensions.lua:133-136`; `scripts/game_states/game/state_gameplay.lua:29`; `minigame_base.lua:7-32` |

## Tests
Offline evidence, not in-game results; `tests/harness.json` says how they run.
- Counts at 4.3.0 (2026-11-08): speed 85/85, search 25/25, drill 36/36, reopen 32/32, balance 7/7, scan markers 4/4, servo skull 5/5. Since 2026-12-17 reopen 39/39 (seven Search opening cases).
- `speed_spec.lua`, `search_spec.lua`, `drill_spec.lua`, `balance_spec.lua`, `scan_marker_spec.lua`: the same files as BetterBrainer's (its `DESIGN.md`, Tests).
  - They include the 12 lifecycle cases and the 4 held-key and click Search cases of 2026-11-08; the Search cases fail without the fix.
- `reopen_spec.lua`, 39 cases in four groups:
  - 24 reopen and pipeline cases (2026-10-25), listed in the next two lines.
  - A corrected session that comes back (Search and Symbols, fail without the fix); an expedition terminal on a locked chest (fails without the fix; an openable chest in focus still blocks the reopen); Search transition skip.
  - Symbols reroll (average board and exact boards from the server or a rebuilt client seed); a replayed old session before the re-entry; the player's own cancel right after a re-entry; a session lost without on_exit; the Frequency pipeline.
  - Seven Drill opening cases (Drill seed-predicted opening, Offline).
  - One Drill case with W held into a first hack and a re-hack; it fails without the 2026-11-08 input fix.
  - Seven Search opening cases (Search seed-predicted opening, Offline).
- `servo_skull_spec.lua`, 5 cases: one is the no-companion case (no scan, no order), which fails without the companion gate.
- Results and cases of the BetterBrainer builds that had the reopen features are in `mods/active/BetterBrainer/tests/README.md` history (before b67e52a).

## Runtime status
Every row is a client of a mission server with only NoBrainer enabled. The 2026-11-09 rows ran the 2026-11-08 build, which shipped as 4.3.0. Full records: `DESIGN-HISTORY.md`.
- Search input fix, `fm_cargo`, speed 5, 2026-11-09: three hacks with W held and left-clicks throughout, three presses each, no mistake, about 1.0-1.3 s per hack (report `tools/auspex/captures/report-20261109-215445`).
- Drill re-entries, `cm_habs`, speed 1 and 5, 2026-11-09: repeated cancel and re-entry with W held; every move and hold selected the predicted node, openings from the `kept board` on their entry frame, no session closed by itself.
- Search opening with the board check, a947a2b, Consignment Yard HL-17-36 (`fm_cargo`), speed 5, about 45 ms ping, 2026-12-17: both Search hacks logged `Search opening ... (first seed board)` on the right target, first press 0.12 s after the session start; no `differs`, `switched off`, resync or repeated press. The first was entered with W held (the player confirmed): the cursor moved only as the opening sent it.
- Search seed-predicted opening, Power Matrix HL-17-36 (`lm_cooling`), speed 5, transition skip off, about 45 ms ping, 2026-12-17 (Auspex traces `search-before`, `search-before-2`, `search-after`, `search-after-2`): before, two hacks without the opening (the 4.3.0 build, and the new build after a mid-mission reload, which has no first seeds), the first step's receipt came 0.190 s after the client's start, with the setup receipts at 0.091; after, in a new mission, both hacks logged `Search opening ... (first seed board)` on the right target and their step arrived with the setup receipts, 0.092 and 0.084 s after the start. About 0.1 s saved per first hack at that ping; hacks 1.67 and 1.41 s before, 1.25 and 1.24 s after (board-dependent); no mistake, no switch-off, no resync. 45 hook targets through DMF, `MinigameDecodeSearch.stop` new, no origin conflicts.
- Drill seed-predicted opening and fast-exit receipt check, `cm_habs`, speed 5, f2a125b, 2026-10-28: openings from the `(first seed board)`, the `(seed board)` after decoder interrupts and the `(kept board)`, each registered on its entry frame; holds at press + 0.635 s; no `differs` or `unexplained`.
  - Neither re-hack closed by itself; no A/B against 1.0.5's fast exit. A re-hack after an interrupt with the solved board still shown is offline only.
- Symbols reroll with exact lookahead, `km_station`, limit 8: 2026-10-27 (4.1.1) 21 rerolls and 5 kept boards, all `(seed)`, resumes 0.075-0.178 s after the request; 2026-11-09 one reroll and a kept board, `(seed)`, resume after 0.174 s. No switch-off.
- Search transition skip, expedition speed 5: 2026-10-25 (c16af1e, terminal on a locked chest) and 2026-10-27 (4.1.1, `exp_wastes`): every transition skipped; each reopen followed by a correction (session lost 0.050-0.067 s after the resume, back within 0.025 s); no resync, no switch-off.
  - About 0.8 s from the session start to the last press, against 1.1 s without skips.
- Servo skull with the companion gate, `op_train`, Skitarius with two companions, 2026-11-09: two orders 14 s apart, the skull flew to the terminal and hacked it (trace `tools/auspex/captures/servo-skull-1109`). The no-companion branch is offline only.
- Balance centre hold, 2026-10-28 (traces `balance-centre-hold`, `balance-centre-hold-300ms`), 10 s solves, four kicks each, 52 Hz server:
  - Normal ping: within 0.01-0.02 radii between kicks, kick peaks 0.11-0.14, RMS 0.047 after the first second; 41 of 518 inputs saturated.
  - 311 ms ping: within 0.03-0.04 radii, peaks 0.28-0.41, never at the edge, RMS 0.142 (offline at 300 ms: 0.157, 1.0.4: 0.252); 91 of 518 saturated.
  - The real link quantizes positions to 0.00293 (3/1023) and the vertical input to 1/128, both finer than the harness's 0.004 step.
- Hooks (`auspex hooks --mod NoBrainer`): 48 targets, all hooked through DMF, no origin conflicts (2026-10-28); the five view targets hook lazily once a terminal opens (2026-11-09).
- Both-enabled warning, 2026-11-09: each mod logged it once with the other's name at game start, and from `on_enabled` when NoBrainer was toggled on later.
- On this PC DMF sends mod warnings to the log only, so the both-enabled warning never shows in chat here.

## In-game tests still open

What has been built and not yet seen in the game, one line per test (format in `docs/testing.md`; `python -I tools\mod-status.py --open-tests` lists every mod's). Remove a line when its test has been run and record the result under Runtime status. Older "untested" notes elsewhere in this file are history: this list is the current one.

- [special] As a mission client near 300 ms with only NoBrainer automating Balance, run an auto-balance terminal through several kicks -> the point returns near centre, progress continues and steering stops on exit. (unreleased; open since 2026-12-20)
- [special] In cm_habs, re-hack a decoder after an interrupt, walking in with W held -> the Drill solves without closing by itself and the log has no `Drill: unexplained node` line. (released; open since 2026-11-08)
- [special] Hot join a cm_habs mission in progress and hack a decoder at Drill speed 5 -> it solves with no mistake; the log has an opening or one `differs` line, never `unexplained`. (released; open since 2026-10-28)
- [special] Hot join a km_station mission in progress and hack a Symbols terminal, reroll limit 8 -> decisions log `(seed)` or `(average)`, the hack solves, no `reopening switched off` line. (released; open since 2026-10-25)
- [mission] As a character without a companion, auto-hack on, stand near a hackable terminal while tracing `SmartTagSystem.set_contextual_unit_tag` -> no order and no NoBrainer error. (released; open since 2026-11-08)
- [mission] Disable the mod in Mod Options with a hack terminal open, enable it, then reopen the terminal -> no press or held key while disabled, no fail sound, and the reopened hack solves. (released; open since 2026-11-08)

## In-game tests written off
Written off 2026-11-22: the user judged these to confirm features that already work for players; only tests that could reveal a hidden problem (a log error, something left on screen or in memory, a stuck input) stay open. Never run; kept as a record of what was not seen in game.

- [special] Hack a Frequency device (communications-hack event) at speed 5, DMF debug log on -> the log has `Frequency pipeline: three tests sent` and no `differed` line; the hack solves.
- [special] In cm_habs at Drill speed 5, right-click the moment a Drill opens and press E again at once -> the re-entry logs no `Drill opening` line and still solves.
- [special] At an Expedition Search terminal at speed 5, look away from the terminal (inside the view limit) during a stage -> no close-and-reopen for that stage, and the hack still solves.
- [special] In a mission with a scan objective, scan the three objects -> each highlight stays on while aiming away and goes out right after its own scan completes.
- [special] At about 300 ms ping in cm_habs, solve Drill decoders at speed 5 with the DMF debug log on -> count the `Drill press: waited` lines after confirmed holds (wanted before a decision).

## Open items
- None of NoBrainer's own.
- The open items of the shared code are in `mods/active/BetterBrainer/DESIGN.md`, Open items: Frequency receipts of a previous session after a quick re-entry, the scanner-view frame, and two measurements wanted before a decision.
