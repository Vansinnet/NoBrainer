-- Run from the workspace root with tools/luajit/luajit.exe (see README.md).
-- Reopen-based speed-ups (DESIGN.md): Search transition skip and Symbols reroll, plus the entry-frame features
-- (Frequency pipeline, Drill seed-predicted opening), through a model of the character
-- state machine around the real minigame state: cancel exits, a `decoding` interaction re-enters on the next frame
-- and the new state initializes the minigame before consuming that frame's input
-- (player_character_state_minigame.lua:138-148,206,270-342,376-402; decoding_interaction.lua:11-34). The server
-- runs client frame n in tick n + 3 and applies the decoder's 0.1 s gate (decoder_device_extension.lua:292-305).
assert(jit and jit.version, "LuaJIT required")
local H = dofile("mods/active/NoBrainer/tests/fixture.lua")
local baseline = arg[1] == "--baseline"
assert(arg[1] == nil or baseline, "usage: reopen_spec.lua [--baseline]")
local fixture = H.factory()
local eq = H.eq
local passed, failed = 0, 0
local function test(name, body)
    local ok, err = xpcall(body, debug.traceback)
    if ok then passed = passed + 1; print("PASS " .. name)
    else failed = failed + 1; print("FAIL " .. name .. "\n" .. err) end
end
local function mean(list) local s = 0; for _, v in ipairs(list) do s = s + v end; return #list > 0 and s / #list or 0 end

print("NoBrainer reopen tests | " .. jit.version .. " | source " .. (FIXTURE_SOURCE_VERSION or "darktide-source") .. " | "
    .. (baseline and "BASELINE expectations" or "CURRENT runtime"))

local GATE, LAG, STEP = 0.1, 3, 0.02

-- Wrap an opened fixture with both sides' state machines. Options: refuse (the decoder refuses every interaction),
-- look_away (the interactor never finds the terminal), local_server.
local function machine(f, options)
    options = options or {}
    local unit = f.player.player_unit
    local sides = {}
    local function side(mg, player, state, is_server)
        local s = { mg = mg, player = player, state = state, mode = "minigame", active = true, last = f.t,
            is_server = is_server }
        mg._minigame_extension.set_active = function(_, on) s.active = on end
        sides[#sides + 1] = s
        return s
    end
    local C = side(f.client or f.server, f.player, f.local_state, not f.client)
    local S = f.client and side(f.server, f.remote, f.server_state, true) or nil
    local log = { reopens = 0, entries = 0, refused = 0, requests = 0 }
    f.reopen_log = log
    -- Count the solver's own reopen requests through DMF debug lines (off by default in game).
    f.debug_lines = {}
    f.mod.debug = function(_, message, ...)
        local line = string.format(message, ...)
        f.debug_lines[#f.debug_lines + 1] = line
        if line:find("^Reopen: requested") then log.requests = log.requests + 1 end
    end
    local function allowed(s, t)
        return not options.refuse and s.mode == "walking" and not s.active and t - s.last > GATE
    end
    local function install()
        local ext = f.extensions[unit]
        -- After the interaction the machine is in the minigame state before the state initializes its minigame
        -- (player_character_state_walking.lua:150-156, player_character_state_minigame.lua:138-148).
        local function current() return (C.mode == "minigame" or C.mode == "entering") and C.state or nil end
        ext.character_state_machine_system = {
            current_state = current,
            current_state_name = function() return current() and "minigame" or "walking" end,
        }
        ext.interactor_system = {
            is_interacting = function() return false end,
            _find_interaction_object = function()
                if options.look_away then return nil, 0, nil end
                if allowed(C, f.t) then return f.terminal, 0, nil end
                -- An expedition terminal on a chest: the chest is the focus while the minigame is active.
                if options.chest then return nil, 0, f.chest end
                return nil, 0, f.terminal -- focus only while the minigame is active
            end,
            can_interact = function(_, target, kind) return target == f.terminal and kind == "decoding" and allowed(C, f.t) end,
        }
    end
    f.extensions[f.terminal] = { interactee_system = { interaction_type = function() return "decoding" end },
        decoder_device_system = {}, minigame_system = C.mg._minigame_extension }
    if options.chest then
        -- A locked chest's block text fails can_interact (chest_extension.lua:21-33, interactee_extension.lua:137-177).
        f.chest = "chest"
        f.extensions[f.chest] = { interactee_system = { can_interact = function() return options.chest == "open" end } }
    end
    install()
    -- The interaction frame: the machine enters the minigame state, which initializes on the next frame.
    local function prepare(s)
        local state = f:state(s.mg, s.player)
        state._minigame, state._is_server = nil, s.is_server
        state._minigame_character_state_component = {
            interface_is_level_unit = true, interface_level_unit_id = 1, interface_game_object_id = -1 }
        s.state, s.mode = state, "entering"
        if s == C then f.local_state = state; install() else f.server_state = state end
    end
    local function enter(s)
        f.extensions[f.terminal].minigame_system = s.mg._minigame_extension
        s.mode = "minigame"
        assert(s.state:_check_initialize_minigame_from_unit(), "native initialization")
        -- The local peer's terminal unit carries the client's extension (Drill's entry frame resolves it).
        f.extensions[f.terminal].minigame_system = C.mg._minigame_extension
        if s == C then log.entries = log.entries + 1; if not s.manual then log.reopens = log.reopens + 1 end end
        s.manual = nil
    end
    local function step(s, n, t)
        if s.mode == "entering" then enter(s) end
        if s.mode == "minigame" then
            local cancel = f:consume(s.state, n, t)
            -- Cancel, or a minigame that ends itself on completion (minigame_base.lua:215-217).
            if cancel or s.mg:should_exit() then
                s.state:on_exit(s.player.player_unit, t, "walking")
                s.mode = "walking"
            end
        elseif s.mode == "walking" then
            local sample = f.frames[n]
            if sample and sample.interact_pressed then
                if allowed(s, t) then s.last = t; prepare(s)
                elseif s == C then log.refused = log.refused + 1 end
            end
        end
    end
    function f:ctick(n)
        self.t = self.t + STEP
        self.transport_t = self.t
        self:deliver()
        -- An inactive minigame extension is not updated (minigame_extension.lua:128-138).
        if (S or C).active then self.server:update(STEP, self.t) end
        self:sample(n)
        step(C, n, self.t)
        if S and n > LAG then
            local m = n - LAG
            step(S, m, self.t - LAG * STEP)
            if not self.drop_server_state then
                self.queue[#self.queue + 1] = { at = self.t + self.delay, to = "client",
                    name = "server_unit_data_state", args = H.pack(m, self.untimely ~= m) }
            end
        end
        self.mod.update(STEP)
    end
    -- The player presses interact for one frame; both sides see it at the same frame index.
    function f:press_interact()
        self.raw.interact_pressed = true
        local sample = self.sample
        self.sample = function(g, ...)
            local result = sample(g, ...)
            g.raw.interact_pressed, g.sample = false, sample
            return result
        end
    end
    -- The player cancels for one frame (player_character_state_minigame.lua:173-174,307-309).
    function f:press_cancel()
        self.raw.action_two_pressed = true
        local sample = self.sample
        self.sample = function(g, ...)
            local result = sample(g, ...)
            g.raw.action_two_pressed, g.sample = false, sample
            return result
        end
    end
    -- The player enters by hand (after a refused or abandoned reopen, or for another session).
    function f:manual_entry()
        for _, s in ipairs(sides) do
            if s.mode == "walking" then s.last, s.manual = self.t, true; prepare(s) end
        end
    end
    f.sides = { client = C, server = S }
    return f
end

local SPEED5 = { expedition_solve_speed = 5, enable_expedition_reopen = true, enable_scan = false, enable_auto_scan = false }

local function open_search(seed, values, delay, options)
    local f = fixture(values or SPEED5)
    local Search = f.env.MinigameDecodeSearch
    local init = Search.init
    Search.init = function(self, unit, is_server, _, context) return init(self, unit, is_server, 1000 + seed * 7, context) end
    f:open("decode_search", not (options and options.local_server), delay or 0.05)
    Search.init = init
    f.ping = 2 * (delay or 0.05) + 0.06
    return machine(f, options)
end

local function solve(f, limit, on_frame)
    local origin = f.t
    for n = 1, limit or 3000 do
        f:ctick(n)
        if on_frame then on_frame(f, n) end
        if f.server:is_completed() and (not f.client or f.client:is_completed()) then return f.t - origin end
    end
end

-- Server record of stage-advancing presses.
local function record(f)
    local log = { presses = {} }
    local press = f.server.on_action_pressed
    f.server.on_action_pressed = function(self, t)
        local before = self._current_stage
        local result = press(self, t)
        if self._current_stage > before then log.presses[#log.presses + 1] = t end
        return result
    end
    return log
end

for _, delay in ipairs({ 0.03, 0.165 }) do
    test("Search transition skip: faster, zero mistakes, two reopens per board, receipt delay=" .. delay, function()
        local with, without, reopens = {}, {}, 0
        for seed = 1, 40 do
            local f = open_search(seed, nil, delay)
            local elapsed = solve(f)
            assert(elapsed, "seed " .. seed .. ": stalled")
            eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
            with[#with + 1], reopens = elapsed, reopens + f.reopen_log.reopens
            local g = open_search(seed, { expedition_solve_speed = 5, enable_expedition_reopen = false,
                enable_scan = false, enable_auto_scan = false }, delay)
            local plain = solve(g)
            assert(plain, "seed " .. seed .. ": stalled without reopen")
            eq(g.server._mistakes, 0)
            eq(g.reopen_log.reopens, 0, "the setting turns reopening off")
            without[#without + 1] = plain
        end
        print(string.format("  mean solve %.3fs with reopen, %.3fs without; %d reopens on 40 boards",
            mean(with), mean(without), reopens))
        if not baseline then
            eq(reopens, 80, "two transitions skipped per board")
            assert(mean(with) < mean(without) - 0.25, "reopen saves at least 0.25 s per board")
        end
    end)
end

test("Search transition skip on a local server", function()
    local with, without = {}, {}
    for seed = 1, 20 do
        local f = open_search(seed, nil, nil, { local_server = true })
        local elapsed = solve(f)
        assert(elapsed, "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0)
        with[#with + 1] = elapsed
        local g = open_search(seed, { expedition_solve_speed = 5, enable_expedition_reopen = false,
            enable_scan = false, enable_auto_scan = false }, nil, { local_server = true })
        without[#without + 1] = assert(solve(g))
    end
    print(string.format("  mean solve %.3fs with reopen, %.3fs without", mean(with), mean(without)))
    if not baseline then assert(mean(with) < mean(without) - 0.2, "faster on a local server too") end
end)

test("Search not looking at the terminal: no reopen, native transition", function()
    for seed = 1, 10 do
        local f = open_search(seed, nil, 0.05, { look_away = true })
        assert(solve(f), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0)
        eq(f.reopen_log.reopens, 0)
    end
end)

-- Seen in game 2026-10-25 (expedition): inside the terminal the focus was the locked chest it sits on, so no stage
-- was skipped; outside, the interactor chose the terminal.
test("Search on a locked chest (expedition): transitions skipped; an openable chest in focus blocks the reopen", function()
    for seed = 1, 10 do
        local f = open_search(seed, nil, 0.05, { chest = "locked" })
        assert(solve(f), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        eq(f.reopen_log.reopens, 2, "seed " .. seed .. ": two transitions skipped")
        local g = open_search(seed, nil, 0.05, { chest = "open" })
        assert(solve(g), "seed " .. seed .. ": stalled")
        eq(g.server._mistakes, 0)
        eq(g.reopen_log.reopens, 0, "seed " .. seed .. ": the interact could reach the chest")
    end
end)

test("Search refused re-entry: reopening switches off, the player re-enters, no mistake", function()
    for seed = 1, 10 do
        local f = open_search(seed, nil, 0.05, { refuse = true })
        local entered = false
        local elapsed = solve(f, 6000, function(g)
            local C = g.sides.client
            if not entered and C.mode == "walking" and g.t - C.last > 1.5 then
                entered = true
                g:manual_entry()
            end
        end)
        -- The refusal model refuses every interaction, so the manual entry bypasses it.
        assert(elapsed, "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        eq(f.reopen_log.requests, 1, "one attempt, then switched off")
        eq(f.reopen_log.reopens, 0, "the refused attempt never entered")
    end
end)

test("Search press lost before the reopen: plans its stage again, no mistake", function()
    for seed = 1, 10 do
        local f = open_search(seed, nil, 0.08)
        local press, dropped = f.server.on_action_pressed, false
        f.server.on_action_pressed = function(self, t)
            if not dropped and self._current_stage == 1 then dropped = true; return end
            return press(self, t)
        end
        assert(solve(f, 6000), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
    end
end)

test("Search recentre receipt 0.5 s late (ordered channel): no mistake", function()
    for seed = 1, 10 do
        local f = open_search(seed, nil, 0.05)
        local send, floor = f.send, 0
        f.send = function(self, to, name, ...)
            send(self, to, name, ...)
            local item = self.queue[#self.queue]
            if not item or item.name ~= name then return end
            if name == "rpc_minigame_sync_decode_search_set_cursor" and self.server._cursor_position.x == 3
                and self.server._cursor_position.y == 2 and self.server._current_stage > 1 then
                item.at = item.at + 0.5
            end
            -- Reliable RPCs keep their order.
            item.at = math.max(item.at, floor); floor = item.at
        end
        assert(solve(f, 6000), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
    end
end)

local function open_symbols(seed, limit, delay, options)
    local f = fixture({ decode_reroll_limit = limit, enable_scan = false, enable_auto_scan = false })
    local Symbols = f.env.MinigameDecodeSymbols
    local init = Symbols.init
    Symbols.init = function(self, unit, is_server, _) return init(self, unit, is_server, 5000 + seed * 13) end
    f:open("decode_symbols", not (options and options.local_server), delay or 0.05)
    Symbols.init = init
    f.ping = 2 * (delay or 0.05) + 0.06
    return machine(f, options)
end

for _, delay in ipairs({ 0.03, 0.165 }) do
    test("Symbols reroll: faster on average, zero mistakes, at most four rerolls, receipt delay=" .. delay, function()
        local with, without, rerolls, most = {}, {}, 0, 0
        for seed = 1, 60 do
            local f = open_symbols(seed, 4, delay)
            local elapsed = solve(f, 6000)
            assert(elapsed, "seed " .. seed .. ": stalled")
            eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
            assert(f.reopen_log.reopens <= 4, "seed " .. seed .. ": more rerolls than the limit")
            with[#with + 1], rerolls = elapsed, rerolls + f.reopen_log.reopens
            most = math.max(most, f.reopen_log.reopens)
            local g = open_symbols(seed, 0, delay)
            without[#without + 1] = assert(solve(g, 6000), "seed " .. seed .. ": stalled without reroll")
            eq(g.server._mistakes, 0)
            eq(g.reopen_log.reopens, 0, "limit 0 turns rerolls off")
        end
        print(string.format("  mean solve %.3fs with rerolls (%.2f per hack, at most %d), %.3fs without",
            mean(with), rerolls / 60, most, mean(without)))
        if not baseline then assert(mean(with) < mean(without) - 0.5, "rerolls save at least 0.5 s on average") end
    end)
end

test("Symbols reroll on a local server", function()
    local with, without = {}, {}
    for seed = 1, 40 do
        local f = open_symbols(seed, 4, nil, { local_server = true })
        with[#with + 1] = assert(solve(f, 6000), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0)
        local g = open_symbols(seed, 0, nil, { local_server = true })
        without[#without + 1] = assert(solve(g, 6000))
    end
    print(string.format("  mean solve %.3fs with rerolls, %.3fs without", mean(with), mean(without)))
    if not baseline then assert(mean(with) < mean(without) - 0.5, "faster on a local server too") end
end)

test("Symbols reroll refused: one attempt, the player re-enters, no mistake", function()
    for seed = 1, 20 do
        local f = open_symbols(seed, 4, 0.05, { refuse = true })
        local entered = false
        local elapsed = solve(f, 8000, function(g)
            local C = g.sides.client
            if not entered and C.mode == "walking" and g.t - C.last > 1.5 then entered = true; g:manual_entry() end
        end)
        assert(elapsed, "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        assert(f.reopen_log.requests <= 1, "switched off after the refusal")
    end
end)

-- A client correction resimulates frames: after our cancel the corrected minigame state initializes the same terminal
-- again (player_character_state_minigame.lua:127-148), consumes a frame and exits again, before our interact. Seen in game 2026-10-25: "resumed 0.020s after the request" with no interact, then
-- "session ended 0.000s after the resume, reopening switched off".
test("Symbols reroll with the old session replayed before the interact: not a resume, reopening stays on", function()
    local rerolled = 0
    for seed = 1, 30 do
        local f = open_symbols(seed, 4, 0.05)
        local replayed = false
        local elapsed = solve(f, 6000, function(g, n)
            local C = g.sides.client
            local interacted = false
            for _, line in ipairs(g.debug_lines) do if line:find("^Reopen: interact") then interacted = true end end
            if not replayed and not interacted and g.reopen_log.requests > 0 and C.mode == "walking" then
                replayed = true
                local state = C.state
                state._minigame_character_state_component = {
                    interface_is_level_unit = true, interface_level_unit_id = 1, interface_game_object_id = -1 }
                local terminal = g.extensions[g.terminal]
                local previous = terminal.minigame_system
                terminal.minigame_system = C.mg._minigame_extension
                assert(state:_check_initialize_minigame_from_unit(), "corrected state initializes the terminal")
                terminal.minigame_system = previous
                eq(state._minigame, C.mg, "the client's own minigame")
                g:consume(state, n, g.t)
                state:on_exit(C.player.player_unit, g.t, "walking")
            end
        end)
        assert(elapsed, "seed " .. seed .. ": stalled\n" .. table.concat(f.debug_lines, "\n"))
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        local interacted = false
        for _, line in ipairs(f.debug_lines) do
            assert(not line:find("switched off"), "seed " .. seed .. ": " .. line)
            if line:find("^Reopen: requested") then interacted = false end
            if line:find("^Reopen: interact") then interacted = true end
            assert(not line:find("^Reopen: resumed") or interacted, "seed " .. seed .. ": resumed without an interact")
        end
        if replayed then rerolled = rerolled + 1; assert(f.reopen_log.reopens >= 1, "seed " .. seed .. ": no reopen") end
    end
    assert(rerolled >= 10, "too few rerolls to replay: " .. rerolled)
end)

-- Seen in game 2026-10-25: the player cancelled 0.69 s after a resume, reopening switched off, and later manual
-- entries got no rerolls. Only a session lost without on_exit (a server correction) counts as a refused entry.
test("Symbols: the player's own cancel right after a resume keeps reopening on for the next entry", function()
    local later = 0
    for seed = 1, 30 do
        local f = open_symbols(seed, 4, 0.05)
        local cancel_at, entered, requests_at_entry = nil, false, nil
        solve(f, 6000, function(g)
            local C = g.sides.client
            if not cancel_at then
                for _, line in ipairs(g.debug_lines) do
                    if line:find("^Reopen: resumed") then cancel_at = g.t + 0.3 end
                end
            elseif g.t >= cancel_at and g.t < cancel_at + STEP and C.mode == "minigame" then
                g:press_cancel()
            elseif not entered and C.mode == "walking" and g.t > cancel_at + 0.5 then
                entered, requests_at_entry = true, g.reopen_log.requests
                g:manual_entry()
            end
        end)
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        for _, line in ipairs(f.debug_lines) do assert(not line:find("switched off"), "seed " .. seed .. ": " .. line) end
        if requests_at_entry and f.reopen_log.requests > requests_at_entry then later = later + 1 end
    end
    assert(later >= 5, "too few rerolls after the manual entry: " .. later)
end)

test("Symbols: a resumed session lost without on_exit (server correction) that never comes back switches reopening off", function()
    local switched = 0
    for seed = 1, 20 do
        local f = open_symbols(seed, 4, 0.05)
        local lost = false
        solve(f, 400, function(g)
            local C = g.sides.client
            if lost then return end
            for _, line in ipairs(g.debug_lines) do
                if line:find("^Reopen: resumed") and C.mode == "minigame" then
                    -- The correction swaps the state machine to walking without on_exit (character_state_machine.lua:68-81).
                    lost, C.mode = true, "walking"
                    break
                end
            end
        end)
        for _, line in ipairs(f.debug_lines) do if line:find("did not come back, reopening switched off") then switched = switched + 1 end end
    end
    assert(switched >= 5, "too few corrections switched reopening off: " .. switched)
end)

-- Seen in game 2026-10-25 (expedition Search): 0.1 s after a resume a correction took the state away without on_exit
-- (the server entered a frame later), then the resimulated state entered the same minigame again. Reopening switched
-- off and Search resynchronized for 1.6 s. The corrected state initializes the terminal again
-- (player_character_state_minigame.lua:127-148) and the solver carries on.
local function correct_after_resume(g, n, state)
    local C = g.sides.client
    if state.done then return end
    if state.away then
        if n >= state.away then
            local terminal = g.extensions[g.terminal]
            local previous = terminal.minigame_system
            terminal.minigame_system = C.mg._minigame_extension
            C.mode = "minigame"
            assert(C.state:_check_initialize_minigame_from_unit(), "corrected state initializes the terminal")
            terminal.minigame_system = previous
            state.done = true
        end
        return
    end
    for _, line in ipairs(g.debug_lines) do
        if line:find("^Reopen: resumed") and C.mode == "minigame" then
            -- The correction swaps the state machine to walking without on_exit (character_state_machine.lua:68-81).
            -- The old session's stop receipt has already cleared the client owner (minigame_base.lua:172-181), so
            -- ownership falls back to the state machine's current state.
            C.mode, state.away = "walking", n + 3
            C.mg._player_session_id = nil
            return
        end
    end
end

for _, kind in ipairs({ "Search", "Symbols" }) do
    test(kind .. ": a corrected session that comes back keeps reopening on and the solver carries on", function()
        local corrected = 0
        for seed = 1, 20 do
            local f = kind == "Search" and open_search(seed, nil, 0.05) or open_symbols(seed, 4, 0.05)
            local state = {}
            local elapsed = solve(f, 6000, function(g, n) correct_after_resume(g, n, state) end)
            assert(elapsed, "seed " .. seed .. ": stalled\n" .. table.concat(f.debug_lines, "\n"))
            eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
            for _, line in ipairs(f.debug_lines) do
                assert(not line:find("switched off"), "seed " .. seed .. ": " .. line)
                assert(not line:find("^Search resync"), "seed " .. seed .. ": " .. line)
            end
            if state.done then
                corrected = corrected + 1
                local back = false
                for _, line in ipairs(f.debug_lines) do if line:find("lost session came back") then back = true end end
                assert(back, "seed " .. seed .. ": the corrected session was not taken back\n" .. table.concat(f.debug_lines, "\n"))
            end
        end
        assert(corrected >= 10, "too few corrections: " .. corrected)
    end)
end

-- A client counts MinigameSystem registrations from the level seed. The real init and on_add_extension run on
-- stubbed ExtensionSystemBase parents; the client terminal is the third extension.
local function register_client_seed(f, level_seed)
    local System, Base = f.env.CLASS.MinigameSystem, f.env.CLASS.ExtensionSystemBase
    local init, add = Base.init, Base.on_add_extension
    Base.init = function(self) self._is_server, self._unit_to_extension_map = false, {} end
    -- The map holds the client terminal's extension; the returned stand-in takes MinigameSystem's on_add_extension call.
    Base.on_add_extension = function(self, _, unit)
        self._unit_to_extension_map[unit] = unit == "terminal" and f.client._minigame_extension or {}
        return { on_add_extension = function() end }
    end
    local system = setmetatable({}, { __index = System })
    System.init(system, {}, { level_seed = level_seed, mission = {} })
    for _, unit in ipairs({ "a", "b", "terminal" }) do system:on_add_extension(nil, unit, "MinigameExtension", {}) end
    Base.init, Base.on_add_extension = init, add
end

local function seed_lines(f, source)
    local n = 0
    for _, line in ipairs(f.debug_lines) do if line:find("^Symbols .*%(" .. source .. "%)") then n = n + 1 end end
    return n
end

test("Symbols reroll from a rebuilt client seed: exact boards, zero mistakes, faster than the average board", function()
    local exact, average, decided, decided_average = {}, {}, 0, 0
    for seed = 1, 60 do
        local f = open_symbols(seed, 4, 0.03)
        f.client._minigame_extension = f.client._minigame_extension or {}
        register_client_seed(f, 5000 + seed * 13 - 2)
        exact[#exact + 1] = assert(solve(f, 6000), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        assert(f.reopen_log.reopens <= 4, "seed " .. seed .. ": more rerolls than the limit")
        eq(seed_lines(f, "average"), 0, "seed " .. seed .. ": seed not rebuilt")
        if seed_lines(f, "seed") > 0 then decided = decided + 1 end
        local g = open_symbols(seed, 4, 0.03)
        average[#average + 1] = assert(solve(g, 6000), "seed " .. seed .. ": stalled without a seed")
        eq(seed_lines(g, "seed"), 0, "seed " .. seed .. ": no seed, average board")
        if seed_lines(g, "average") > 0 then decided_average = decided_average + 1 end
    end
    print(string.format("  mean solve %.3fs from the rebuilt seed (%d of 60 decided), %.3fs from the average board (%d)",
        mean(exact), decided, mean(average), decided_average))
    assert(decided >= decided_average, "every hack the average board decides, the rebuilt seed decides")
    if not baseline then assert(mean(exact) < mean(average), "the exact boards are faster") end
end)

local FREQ5 = { frequency_solve_speed = 5, enable_scan = false, enable_auto_scan = false }

local function open_frequency(seed, delay, options)
    options = options or {}
    local f = fixture(FREQ5)
    local Frequency = f.env.MinigameFrequency
    local init = Frequency.init
    Frequency.init = function(self, unit, is_server, _, context) return init(self, unit, is_server, 7000 + seed * 11, context) end
    f:open("frequency", not options.local_server, delay or 0.05)
    Frequency.init = init
    f.ping = 2 * (delay or 0.05) + 0.06
    machine(f, options)
    -- The server's report of the opening frame (frame 0, where f:open initialized both sides).
    if f.client and not options.no_report then f:report_frame(0, not options.untimely_open) end
    return f
end

local function count(f, pattern)
    local n = 0
    for _, line in ipairs(f.debug_lines) do if line:find(pattern) then n = n + 1 end end
    return n
end

for _, delay in ipairs({ 0.03, 0.165 }) do
    test("Frequency pipeline: all three tests at once, zero mistakes, receipt delay=" .. delay, function()
        local with, without, pipelined = {}, {}, 0
        for seed = 1, 40 do
            local f = open_frequency(seed, delay)
            with[#with + 1] = assert(solve(f, 3000), "seed " .. seed .. ": stalled")
            eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
            -- A first target that two start positions explain with different later targets is not pipelined.
            pipelined = pipelined + count(f, "^Frequency pipeline: three tests sent")
            eq(f.rpc_count.rpc_minigame_sync_frequency_test_frequency, 3)
            -- Without any server input state there is no proof for the first frame: one test per receipt.
            local g = open_frequency(seed, delay, { no_report = true })
            g.drop_server_state = true
            without[#without + 1] = assert(solve(g, 3000), "seed " .. seed .. ": stalled without pipeline")
            eq(g.server._mistakes, 0)
            eq(count(g, "^Frequency pipeline: three tests sent"), 0)
        end
        print(string.format("  mean solve %.3fs (%d of 40 pipelined), %.3fs one test per receipt", mean(with), pipelined,
            mean(without)))
        if not baseline then
            assert(pipelined >= 28, "most boards pipeline")
            assert(mean(with) < mean(without) - 1.4 * delay, "pipelining saves most of two receipt round trips")
        end
    end)
end

test("Frequency first frame not run on its own input: no pipeline, no mistake", function()
    for seed = 1, 20 do
        local f = open_frequency(seed, 0.05, { untimely_open = true })
        assert(solve(f, 3000), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0)
        eq(count(f, "^Frequency pipeline: three tests sent"), 0)
    end
end)

test("Frequency wrong prediction: at most two mistakes, pipelining off, still solves", function()
    local checked = 0
    for seed = 1, 20 do
        local f = open_frequency(seed, 0.05)
        -- A server-side divergence the model cannot see: its seed moves one draw after the first target.
        f.server._seed = f.env.math.next_random(f.server._seed, 1, 2)
        assert(solve(f, 6000), "seed " .. seed .. ": stalled")
        assert(f.server._mistakes <= 2, "seed " .. seed .. ": " .. f.server._mistakes .. " mistakes")
        if count(f, "^Frequency pipeline: three tests sent") > 0 then
            checked = checked + 1
            eq(count(f, "pipelining switched off"), 1, "seed " .. seed .. ": switched off")
        end
    end
    assert(checked >= 10, "too few pipelined boards: " .. checked)
end)

-- A completed device re-entered by a client still shows completion until the new setup's receipts arrive, and the
-- native state machine leaves at once (minigame_base.lua:200-217); the server's correction re-enters it. This model
-- has no rollback, so the earlier session here is left unsolved: it still advances the server's seed.
test("Frequency later session on the same device, W held through the entry: no mistake, mostly pipelined", function()
    local pipelined = 0
    for seed = 1, 20 do
        local f = open_frequency(seed, 0.05)
        f.visible = false -- no scanner view: the solver leaves this session alone
        f.raw.action_two_pressed = true
        f:ctick(1)
        f.raw.action_two_pressed = false
        for n = 2, 10 do f:ctick(n) end
        eq(f.sides.client.mode, "walking", "left unsolved")
        eq(f.sides.server.mode, "walking")
        f.visible = true
        f.raw.move_forward, f.raw.move = 1, f.env.Vector3(0, 1, 0)
        f:press_interact()
        local done = false
        for n = 11, 3000 do
            f:ctick(n)
            if f.server:is_completed() and f.client:is_completed() then done = true; break end
        end
        assert(done, "seed " .. seed .. ": second session stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        pipelined = pipelined + count(f, "^Frequency pipeline: three tests sent")
    end
    print(string.format("  %d of 20 later sessions pipelined", pipelined))
    if not baseline then assert(pipelined >= 12, "most later sessions pipeline") end
end)

-- Drill seed-predicted opening (DESIGN.md): the first move on the entry frame, which the server runs right after its
-- setup (player_character_state_minigame.lua:138-148). f:open starts a session at frame 0; each case leaves or solves
-- it, then enters through the interaction.
local DRILL5 = { drill_solve_speed = 5, enable_scan = false, enable_auto_scan = false }

local function open_drill(seed, delay, options)
    options = options or {}
    local f = fixture(DRILL5)
    local Drill = f.env.MinigameDrill
    local init = Drill.init
    Drill.init = function(self, unit, is_server, _, context) return init(self, unit, is_server, 9000 + seed * 17, context) end
    f:open("drill", not options.local_server, delay or 0.05)
    Drill.init = init
    machine(f, options)
    if options.no_opening then f.modules.drill.entry_input = function() end end
    return f
end

-- A decoder needs a new hack after each interrupt (decoder_device_extension.lua:74-85,204-220): the server's
-- decode_interrupt returns the solved minigame to gameplay (minigame_base.lua:52-54,82-92). The client keeps the
-- solved stage until the new setup's receipt.
local function interrupt(f, n)
    f.server:decode_interrupt()
    for _ = 1, 10 do f:ctick(n); n = n + 1 end
    eq(f.client._current_stage, f.client._stage_amount + 1, "the client still shows the solved board")
    eq(f.client:is_completed(), true)
    return n
end

-- Tick from frame n until both sides walk, then `wait` seconds more; returns the next frame.
local function walk(f, n, wait)
    local C, S = f.sides.client, f.sides.server
    local limit = n + 3000
    while not (C.mode == "walking" and (not S or S.mode == "walking")) do
        assert(n < limit, "never left the session")
        f:ctick(n); n = n + 1
    end
    for _ = 1, math.ceil(wait / STEP) do f:ctick(n); n = n + 1 end
    return n
end

-- Leave the opened session unsolved: no scanner view, so the solver leaves it alone.
local function leave(f, wait)
    f.visible = false
    f:press_cancel()
    local n = walk(f, 1, wait)
    f.visible = true
    return n
end

-- Interact at frame n and solve the new session. Records the server's setup time and first accepted move.
local function enter(f, n, on_frame)
    local server, start, started = f.server, f.t, false
    local setup, axis = server.setup_game, server.on_axis_set
    f.setup_t, f.first_move = nil, nil
    server.setup_game = function(self) f.setup_t = f.t - LAG * STEP; return setup(self) end
    server.on_axis_set = function(self, t, x, y)
        local last = self._last_move
        local result = axis(self, t, x, y)
        if self._last_move ~= last and not f.first_move then f.first_move = t end
        return result
    end
    f:press_interact()
    for i = n, n + 3000 do
        f:ctick(i)
        if on_frame then on_frame(f, i - n) end
        if server._current_stage == 1 then started = true end
        if started and server:is_completed() and (not f.client or f.client:is_completed()) then
            server.setup_game, server.on_axis_set = nil, nil
            return f.t - start, i + 1
        end
    end
end

local function first_move_on_entry_frame(f)
    return f.first_move ~= nil and f.setup_t ~= nil and math.abs(f.first_move - f.setup_t) < 1e-9
end

for _, delay in ipairs({ 0.03, 0.165 }) do
    test("Drill opening on a kept board: entry-frame move, zero mistakes, saves the setup receipt, receipt delay=" .. delay,
        function()
        local with, without, opened = {}, {}, 0
        for seed = 1, 40 do
            local f = open_drill(seed, delay)
            local elapsed = assert(enter(f, leave(f, 0.4)), "seed " .. seed .. ": stalled")
            eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
            local lines = count(f, "^Drill opening: frame %d+, node %d+ toward %d+ %(kept board%)")
            assert(lines <= 1, "seed " .. seed .. ": one opening per entry")
            if lines == 1 then
                opened = opened + 1
                assert(first_move_on_entry_frame(f), "seed " .. seed .. ": the opening ran on the setup frame")
            end
            eq(count(f, "differs"), 0, "seed " .. seed .. ": kept board predicted")
            with[#with + 1] = elapsed
            local g = open_drill(seed, delay, { no_opening = true })
            without[#without + 1] = assert(enter(g, leave(g, 0.4)), "seed " .. seed .. ": stalled without opening")
            eq(g.server._mistakes, 0)
            assert(not first_move_on_entry_frame(g), "seed " .. seed .. ": without the opening the first move waits")
        end
        print(string.format("  mean solve %.3fs with the opening (%d of 40 opened), %.3fs without", mean(with), opened,
            mean(without)))
        if not baseline then
            assert(opened >= 36, "most boards open on the entry frame")
            assert(mean(with) < mean(without) - delay, "the opening saves at least one receipt delay")
        end
    end)
end

test("Drill re-hack after a decoder interrupt: no early exit, opening on the new board from the client's seed", function()
    local opened = 0
    for seed = 1, 30 do
        local f = open_drill(seed, 0.05)
        local n = walk(f, 1, 0.5)
        eq(f.server:is_completed(), true, "seed " .. seed .. ": first session solved")
        n = interrupt(f, n)
        local before = f.server._start_seed
        assert(enter(f, n), string.format("seed %d: second session stalled (client %s, stage %s, state %s; server "
            .. "stage %s, state %s)\n%s", seed, f.sides.client.mode, tostring(f.client._current_stage),
            tostring(f.client._current_state), tostring(f.server._current_stage), tostring(f.server._current_state),
            table.concat(f.debug_lines, "\n")))
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        assert(f.server._start_seed ~= before, "seed " .. seed .. ": the server generated a new board")
        eq(count(f, "differs"), 0, "seed " .. seed .. ": new board predicted")
        if count(f, "%(seed board%)") == 1 then
            opened = opened + 1
            assert(first_move_on_entry_frame(f), "seed " .. seed .. ": the opening ran on the setup frame")
        end
    end
    assert(opened >= 26, "too few seed openings: " .. opened)
end)

test("Drill opening on a terminal's first board from the rebuilt client seed", function()
    local opened = 0
    for seed = 1, 30 do
        local f = open_drill(seed, 0.05)
        local n = leave(f, 0.4)
        -- A terminal no client has seen a board of: the server deals from its extension seed, level seed + 2.
        local level_seed = 4000 + seed * 29
        for _, mg in ipairs({ f.server, f.client }) do f.env.table.clear(mg._correct_targets) end
        f.server._seed, f.client._seed = level_seed + 2, nil
        register_client_seed(f, level_seed)
        assert(enter(f, n), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        eq(f.server._start_seed, level_seed + 2, "seed " .. seed .. ": the server dealt from the extension seed")
        eq(count(f, "differs"), 0, "seed " .. seed .. ": first board predicted")
        if count(f, "%(first seed board%)") == 1 then
            opened = opened + 1
            assert(first_move_on_entry_frame(f), "seed " .. seed .. ": the opening ran on the setup frame")
        end
    end
    assert(opened >= 26, "too few first-seed openings: " .. opened)
end)

test("Drill opening on a wrong board: no mistake, planned aim stays on, later entries do not open", function()
    local checked, held = 0, 0
    for seed = 1, 30 do
        local f = open_drill(seed, 0.05)
        local n = interrupt(f, walk(f, 1, 0.5))
        -- A divergence the client cannot see: the server's seed moves one draw before the next board.
        f.server._seed = f.env.math.next_random(f.server._seed, 1, 2)
        local holds = count(f, "^Drill hold:")
        local _, after = enter(f, n)
        assert(after, "seed " .. seed .. ": stalled on the wrong board")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        if count(f, "^Drill opening: frame") == 1 then
            checked = checked + 1
            eq(count(f, "seeded openings switched off"), 1, "seed " .. seed .. ": switched off")
            eq(count(f, "unexplained"), 0, "seed " .. seed .. ": the board, not the aim model, was wrong")
            held = held + count(f, "^Drill hold:") - holds
            assert(enter(f, interrupt(f, walk(f, after, 0.5))), "seed " .. seed .. ": third session stalled")
            eq(f.server._mistakes, 0)
            eq(count(f, "^Drill opening: frame"), 1, "seed " .. seed .. ": no opening after the switch-off")
        end
    end
    assert(checked >= 20, "too few wrong boards opened: " .. checked)
    assert(held > 0, "planned holds continue after a wrong board")
end)

test("Drill quick re-entry within the server's repeat delay: no opening, no mistake", function()
    for seed = 1, 20 do
        local f = open_drill(seed, 0.05)
        -- The decoder allows the entry 0.1 s after the last one (decoder_device_extension.lua:292-305).
        assert(enter(f, leave(f, 0.1)), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        eq(count(f, "^Drill opening: frame"), 0, "seed " .. seed .. ": too soon after the stop")
    end
end)

test("Drill opening with W held through the entry, and on a local server", function()
    local opened, local_opened = 0, 0
    for seed = 1, 20 do
        local f = open_drill(seed, 0.05)
        local n = leave(f, 0.4)
        -- Walked up holding W, released two frames after the entry frame.
        f.raw.move_forward, f.raw.move = 1, f.env.Vector3(0, 1, 0)
        assert(enter(f, n, function(g, i)
            if i == 3 then g.raw.move_forward, g.raw.move = 0, g.env.Vector3.zero() end
        end), "seed " .. seed .. ": stalled with W held")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake with W held")
        if count(f, "^Drill opening: frame") == 1 then
            opened = opened + 1
            assert(first_move_on_entry_frame(f), "seed " .. seed .. ": W did not replace the opening")
        end
        local g = open_drill(seed, nil, { local_server = true })
        assert(enter(g, leave(g, 0.4)), "seed " .. seed .. ": stalled on a local server")
        eq(g.server._mistakes, 0, "seed " .. seed .. ": mistake on a local server")
        if count(g, "^Drill opening: frame") == 1 then local_opened = local_opened + 1 end
    end
    assert(opened >= 17 and local_opened >= 17, "openings with W held " .. opened .. ", local " .. local_opened)
end)

-- Before this session's own state arrives, a held direction would select a node the solver never sent and switch
-- planned aim off for the mission: on a terminal's first hack (the client minigame still in state none) and on a
-- re-hack after a decoder interrupt (the client still shows the solved board).
test("Drill with W held 0.6s into a first hack and a re-hack, with and without the opening: no unexplained node", function()
    for _, no_opening in ipairs({ false, true }) do
        for _, delay in ipairs({ 0.05, 0.3 }) do
            for _, rehack in ipairs({ false, true }) do
                for seed = 1, 10 do
                    local f = open_drill(seed, delay, { no_opening = no_opening })
                    local n
                    if rehack then
                        n = interrupt(f, walk(f, 1, 0.5))
                    else
                        n = leave(f, 0.4)
                        f.client._current_state = f.settings.game_states.none
                    end
                    f.raw.move_forward, f.raw.move = 1, f.env.Vector3(0, 1, 0)
                    local case = string.format("seed %d, delay %.2f, %s, %s", seed, delay,
                        no_opening and "no opening" or "opening", rehack and "re-hack" or "first hack")
                    assert(enter(f, n, function(g, i)
                        if i == 30 then g.raw.move_forward, g.raw.move = 0, g.env.Vector3.zero() end
                    end), case .. ": stalled")
                    eq(f.server._mistakes, 0, case .. ": mistake")
                    eq(count(f, "unexplained"), 0, case .. ": unexplained node")
                end
            end
        end
    end
end)

-- Search seed-predicted opening (DESIGN.md): the first step on the entry frame, from the recentred cursor the server's
-- setup leaves (minigame_decode_search.lua:68-86). Speed 5 only; transition skip off, as in BetterBrainer.
local SEARCH5 = { expedition_solve_speed = 5, enable_expedition_reopen = false, enable_scan = false, enable_auto_scan = false }

local function open_search_entry(seed, delay, options)
    options = options or {}
    local f = fixture(options.values or SEARCH5)
    local Search = f.env.MinigameDecodeSearch
    local init = Search.init
    Search.init = function(self, unit, is_server, _, context) return init(self, unit, is_server, 1000 + seed * 7, context) end
    f:open("decode_search", true, delay)
    Search.init = init
    f.ping = 2 * delay + 0.06
    machine(f, options)
    if options.no_opening then f.modules.search.entry_input = function() end end
    local n = leave(f, 0.4)
    if options.first_seed then
        -- A terminal no client has seen a board of: the server deals from its extension seed, level seed + 2.
        local level_seed = 4000 + seed * 29
        for _, mg in ipairs({ f.server, f.client }) do
            f.env.table.clear(mg._decode_targets)
            f.env.table.clear(mg._symbols)
        end
        f.server._seed, f.client._seed = level_seed + 2, nil
        -- wrong_seed: the client counts from another level seed (a registration order it cannot reproduce).
        register_client_seed(f, level_seed + (options.wrong_seed and 50 or 0))
    end
    return f, n
end

-- Interact at frame n and solve. Records the server's setup time and first cursor step.
local function enter_search(f, n)
    local server, start, started = f.server, f.t, false
    local setup, axis = server.setup_game, server.on_axis_set
    f.setup_t, f.first_move = nil, nil
    server.setup_game = function(self) f.setup_t = f.t - LAG * STEP; return setup(self) end
    server.on_axis_set = function(self, t, x, y)
        local cursor = self._cursor_position
        local cx, cy = cursor and cursor.x, cursor and cursor.y
        local result = axis(self, t, x, y)
        cursor = self._cursor_position
        if f.setup_t and not f.first_move and cursor and (cursor.x ~= cx or cursor.y ~= cy) then f.first_move = t end
        return result
    end
    f:press_interact()
    for i = n, n + 3000 do
        f:ctick(i)
        if f.setup_t then started = true end
        if started and server:is_completed() and (not f.client or f.client:is_completed()) then
            server.setup_game, server.on_axis_set = nil, nil
            return f.t - start, i + 1
        end
    end
end

for _, case in ipairs({ { "first board from the rebuilt client seed", true, "first seed" }, { "kept board", false, "kept" } }) do
    for _, delay in ipairs({ 0.03, 0.165 }) do
        test(string.format("Search opening on a %s: entry-frame step, zero mistakes, receipt delay=%.3f", case[1], delay),
            function()
            local with, without, opened = {}, {}, 0
            for seed = 1, 40 do
                local f, n = open_search_entry(seed, delay, { first_seed = case[2] })
                with[#with + 1] = assert(enter_search(f, n), "seed " .. seed .. ": stalled")
                eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
                local lines = count(f, "^Search opening: frame %d+, step to %d,%d toward %d,%d %(" .. case[3] .. " board%)")
                assert(lines <= 1, "seed " .. seed .. ": one opening per entry")
                if lines == 1 then
                    opened = opened + 1
                    eq(f.first_move, f.setup_t, "seed " .. seed .. ": the opening ran on the setup frame")
                end
                eq(count(f, "openings switched off"), 0, "seed " .. seed .. ": switched off")
                eq(count(f, "differs"), 0, "seed " .. seed .. ": board predicted")
                local g, m = open_search_entry(seed, delay, { first_seed = case[2], no_opening = true })
                without[#without + 1] = assert(enter_search(g, m), "seed " .. seed .. ": stalled without opening")
                eq(g.server._mistakes, 0)
                assert(g.first_move > g.setup_t, "seed " .. seed .. ": without the opening the first step waits")
            end
            print(string.format("  mean solve %.3fs with the opening (%d of 40 opened), %.3fs without", mean(with), opened,
                mean(without)))
            if not baseline then
                assert(opened >= 36, "most boards open on the entry frame")
                assert(mean(with) < mean(without) - 0.02, "the opening saves time")
                if case[2] then assert(mean(with) < mean(without) - delay, "a first board saves a receipt delay") end
            end
        end)
    end
end

test("Search opening the server does not run: no mistake, solves, openings switched off", function()
    local switched = 0
    for seed = 1, 20 do
        local f, n = open_search_entry(seed, 0.05, { first_seed = true })
        -- The server's repeat timer still runs from an earlier step (minigame_decode_search.lua:214-216).
        f.server._last_move = f.t
        assert(enter_search(f, n), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        if count(f, "^Search opening: frame") == 1 then switched = switched + count(f, "openings switched off") end
    end
    assert(switched >= 15, "too few switch-offs: " .. switched)
end)

test("Search opening on a wrong board: no mistake, openings off, the next terminal does not open", function()
    local switched = 0
    for seed = 1, 20 do
        local SWITCHED = "differs from the first seed prediction, openings switched off"
        local f, n = open_search_entry(seed, 0.05, { first_seed = true, wrong_seed = true })
        assert(enter_search(f, n), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0, "seed " .. seed .. ": mistake")
        if count(f, SWITCHED) == 1 then
            switched = switched + 1
            -- Leave a second session once the check has switched openings off; then enter another terminal's first
            -- board, which the server deals fresh and the client would still predict wrongly.
            local g, i = open_search_entry(seed, 0.05, { first_seed = true, wrong_seed = true })
            g:press_interact()
            for _ = 1, 400 do
                if count(g, SWITCHED) == 1 then break end
                g:ctick(i); i = i + 1
            end
            eq(count(g, SWITCHED), 1, "seed " .. seed .. ": switched off in the second session")
            g.visible = false
            g:press_cancel()
            i = walk(g, i, 0.4)
            g.visible = true
            for _, mg in ipairs({ g.server, g.client }) do
                g.env.table.clear(mg._decode_targets)
                g.env.table.clear(mg._symbols)
            end
            g.server._seed, g.client._seed = 7000 + seed * 13, nil
            assert(enter_search(g, i), "seed " .. seed .. ": stalled on the next entry")
            eq(g.server._mistakes, 0, "seed " .. seed .. ": mistake")
            eq(count(g, "^Search opening: frame"), 1, "seed " .. seed .. ": no opening after the switch-off")
        end
    end
    assert(switched >= 15, "too few switch-offs on a wrong board: " .. switched)
end)

test("Search opening only at speed 5", function()
    local values = { expedition_solve_speed = 4, enable_expedition_reopen = false, enable_scan = false, enable_auto_scan = false }
    for seed = 1, 10 do
        local f, n = open_search_entry(seed, 0.05, { first_seed = true, values = values })
        assert(enter_search(f, n), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0)
        eq(count(f, "^Search opening: frame"), 0, "seed " .. seed .. ": opened below speed 5")
    end
end)

test("Frequency on a local server: every stage in the first press frame", function()
    local times = {}
    for seed = 1, 20 do
        local f = open_frequency(seed, nil, { local_server = true })
        times[#times + 1] = assert(solve(f, 3000), "seed " .. seed .. ": stalled")
        eq(f.server._mistakes, 0)
    end
    print(string.format("  mean solve %.3fs", mean(times)))
    if not baseline then assert(mean(times) < 0.1, "one press") end
end)

print(string.format("RESULT %d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
