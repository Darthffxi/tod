--[[
* Addons - Copyright (c) 2026 Ashita Development Team
* Contact: https://www.ashitaxi.com/
* Contact: https://discord.gg/Ashita
*
* This file is part of Ashita.
*
* Ashita is free software: you can redistribute it and/or modify
* it under the terms of the GNU General Public License as published by
* the Free Software Foundation, either version 3 of the License, or
* (at your option) any later version.
*
* Ashita is distributed in the hope that it will be useful,
* but WITHOUT ANY WARRANTY; without even the implied warranty of
* MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
* GNU General Public License for more details.
*
* You should have received a copy of the GNU General Public License
* along with Ashita.  If not, see <https://www.gnu.org/licenses/>.
*
* Inspired by Aesk's CampBuddy, https://github.com/JamesAnBo/CampBuddy.
--]]

addon.name    = 'tod';
addon.author  = 'AddonsXI';
addon.version = '1.0.0';
addon.link    = 'https://github.com/AddonsXI';
addon.desc    = 'Respawn timers for placeholders, notorious monsters and tracked mobs.';

require('common');
local bit = require('bit');
local chat = require('chat');
local cfglib = require('settings');
local struct = require('struct');

local compat = require('compat');
local farm = require('farm');
local mobs = require('mobs');
local timers = require('timers');
local track = require('track');
local ui = require('ui');
local hud = require('hud');
local plates = require('plates');

local SAVE_DELAY = 1500;
local PLATE_INTERVAL = 200;

local ARRIVAL_MAX = 5;
local ARRIVAL_SETTLE = 2000;
local SOUND_THROTTLE = 2;
local MAX_CUSTOM = 200;

local LEARN_SLACK = 45;
local LEARN_NEAR  = 30;
local LEARN_STILL = 2;
local LEARN_HOLD  = 90;
local LEARN_GIVE_UP = 7200;
local LEARN_CEILING = 1200;

-- Synthesized, so nothing in the folder belongs to anybody else.
local SOUNDS = {
    'none', 'chime.wav', 'soft.wav', 'rise.wav', 'low.wav', 'glass.wav',
};

local function valid_sound(name)
    for _, s in ipairs(SOUNDS) do
        if (s == name) then return name; end
    end
    return SOUNDS[2];
end

-- A function, not a shared table: the settings library merges a missing key by
-- reference, which would write one character's camps into the next character's file.
local function fresh_defaults()
    return T{
        tracked   = T{},
        custom    = T{},
        overrides = T{},
        extraPh   = T{},
        phEdits   = T{},
        camp      = T{},
        tally     = T{},
        active    = T{},
        farm      = T{},
        farmActive = T{},
        autoTrackZone = true,
        announceZone = false,
        announceSpawn = false,
        era       = 'all',
        learn     = true,
        alerts = T{
            onOpen       = true,
            soundOpen    = 'chime.wav',
            onPop        = true,
            soundPop     = 'soft.wav',
            onSpotted    = true,
            soundSpotted = 'rise.wav',
            onCount      = true,
            soundCount   = 'low.wav',
            onFarm       = true,
            soundFarm    = 'glass.wav',
        },
        plates = T{
            visible = true,
            vivid   = 'cyan',
            farm    = true,
            farmVivid = 'orange',
        },
        hud = T{
            visible = true,
            locked  = false,
            x       = 30,
            y       = 300,
            rows    = 8,
            scale   = 1.0,
            showZone = false,
            onlyThisZone = true,
            farm    = true,
        },
    };
end

local config = cfglib.load(fresh_defaults());

local state = {
    timers   = {},
    farmTimers = {},
    farmIndex = {},
    farmKeys = {},
    armed    = {},
    watchNames = {},
    watchIndex = {},
    sharers = {},
    campNames = {},
    zone     = nil,
    zoneName = '',
    nextScan = 0,
    nextPlate = 0,
    arriveAt = 0,
    present  = {},
    learning = {},
    player   = nil,
    prompt   = nil,
    dismissed = {},
    saveAt   = nil,
    lastSound = 0,
    charKey  = nil,
    loaded   = false,
};

-- No grey: the chat panel is semi transparent over the world and DimGrey read as
-- invisible, commas included.
local PALETTE = chat.colors or {};
local TINT = {
    zone = PALETTE.Lime or '',
    name = PALETTE.LightCyan or '',
    note = PALETTE.Moccasin or '',
};

local function say(text)
    print(chat.header(addon.name):append(chat.message(text)));
end

local function queue_save()
    state.saveAt = ashita.time.get_tick() + SAVE_DELAY;
end

local function sound_path(file)
    local root = addon.path:gsub('[\\/]+$', '');
    return root .. '\\sounds\\' .. file;
end

local function play(file)
    if (file == nil) or (file == 'none') then return; end
    local now = os.time();
    if ((now - state.lastSound) < SOUND_THROTTLE) then return; end
    state.lastSound = now;
    pcall(ashita.misc.play_sound, sound_path(file));
end

local function current_zone()
    local party = AshitaCore:GetMemoryManager():GetParty();
    local okRead, zone = pcall(party.GetMemberZone, party, 0);
    if (not okRead) or (not track.IsNumber(zone)) then return nil; end
    return zone;
end

local zoneNames = {};

local function zone_name(zone)
    if (zone == nil) then return ''; end
    if (zoneNames[zone] ~= nil) then return zoneNames[zone]; end
    local okRead, name = pcall(function ()
        return AshitaCore:GetResourceManager():GetString('zones.names', zone);
    end);
    if (okRead) and (type(name) == 'string') and (name ~= '') then
        zoneNames[zone] = name;
        return name;
    end
    return 'Zone ' .. tostring(zone);
end

-- A camp with no zone of its own is read against the one you stand in.
local function short_id(zone, index)
    if (zone == nil) or (zone == mobs.NO_ZONE) then zone = state.zone; end
    return track.ShortId(zone, index);
end

local function here(zone)
    return (zone == nil) or (zone == mobs.NO_ZONE) or (zone == state.zone);
end

local function char_key()
    local party = AshitaCore:GetMemoryManager():GetParty();
    local okRead, name = pcall(party.GetMemberName, party, 0);
    if (not okRead) or (type(name) ~= 'string') or (name == '') then return nil; end
    return name:lower();
end

-- overrides holds the window and the kill count, phEdits a shipped placeholder's
-- respawn or removal, extraPh the ones added. Reset to shipped clears all three.
local function window_for(rec)
    local override = config.overrides[rec.key];
    if (override ~= nil) and (override.min ~= nil) then
        return timers.ClampWindow(override.min, override.max);
    end
    if (rec.min == nil) then return nil, nil; end
    return timers.ClampWindow(rec.min, rec.max or rec.min);
end

local function pops_for(rec)
    local override = config.overrides[rec.key];
    if (override ~= nil) and (override.pops ~= nil) then
        if (override.pops <= 0) then return nil, nil; end
        return override.pops, override.counts or rec.counts or {};
    end
    if (rec.pops == nil) or (rec.counts == nil) then return nil, nil; end
    return rec.pops, rec.counts;
end

local function ph_for(rec)
    local edits = config.phEdits[rec.key];
    local extra = config.extraPh[rec.key];
    if (edits == nil) and ((extra == nil) or (#extra == 0)) then return rec.ph or {}; end
    local out = {};
    for _, p in ipairs(rec.ph or {}) do
        local edit = nil;
        if (edits ~= nil) then edit = edits[tostring(p[1])]; end
        if (edit == nil) then
            out[#out + 1] = p;
        elseif (edit ~= false) then
            out[#out + 1] = { p[1], edit };
        end
    end
    for _, p in ipairs(extra or {}) do
        local dup = false;
        for _, had in ipairs(out) do if (had[1] == p[1]) then dup = true; end end
        if (not dup) then out[#out + 1] = p; end
    end
    return out;
end

local function ph_view(rec)
    local shipped = {};
    for _, p in ipairs(rec.ph or {}) do shipped[p[1]] = p[2]; end
    local out = {};
    for _, p in ipairs(ph_for(rec)) do
        out[#out + 1] = {
            index = p[1], secs = p[2],
            added = shipped[p[1]] == nil,
            changed = (shipped[p[1]] ~= nil) and (shipped[p[1]] ~= p[2]),
        };
    end
    return out;
end

-- Ordered by release, and everything past the chosen one goes. Untagged is the base
-- game and the early expansions, so it is always shown.
local ERA_ORDER = { WOTG = 1, ABYSSEA = 2, ROV = 3, TVR = 4 };
local ERA_LIMIT = { all = 99, tvr = 4, rov = 3, abyssea = 2, wotg = 1, toau = 0 };

local ERAS = { 'all', 'tvr', 'rov', 'abyssea', 'wotg', 'toau' };

local function in_era(rec)
    if (rec.era == nil) then return true; end
    local limit = ERA_LIMIT[config.era] or 99;
    return (ERA_ORDER[rec.era] or 99) <= limit;
end

local function all_records()
    local out = {};
    for _, rec in ipairs(mobs.All()) do
        if (in_era(rec)) then out[#out + 1] = rec; end
    end
    for _, rec in ipairs(config.custom) do
        if (type(rec) == 'table') and (type(rec.key) == 'string') then out[#out + 1] = rec; end
    end
    return out;
end

local function record_for(key)
    local rec = mobs.Get(key);
    -- Still answers for a hidden camp: a timer already running keeps its name.
    if (rec ~= nil) then return rec; end
    for _, custom in ipairs(config.custom) do
        if (type(custom) == 'table') and (custom.key == key) then return custom; end
    end
    return nil;
end

-- One armed entry per thing that can die. Kills match by index and by name only in
-- the zone you stand in, since every tracked zone is armed and both are reused.
local function rebuild_watch()
    state.armed = {};
    state.watchNames = {};
    state.watchIndex = {};
    state.sharers = {};
    state.campNames = {};
    state.countIndex = {};
    state.popsFor = {};
    state.mobList = nil;

    for _, rec in ipairs(all_records()) do
        if (config.tracked[rec.key]) then
            local near = here(rec.zone);
            if (near) then state.campNames[rec.name:upper()] = rec.key; end
            local min, max = window_for(rec);
            if (min ~= nil) then
                state.armed[rec.key] = {
                    key = rec.key, label = rec.name, zone = rec.zone,
                    min = min, max = max, parent = rec.key,
                    kind = timers.NOTORIOUS, lottery = #ph_for(rec) > 0,
                };
                if (near) then state.watchNames[rec.name:upper()] = rec.key; end
            end

            for _, ph in ipairs(ph_for(rec)) do
                local index, secs = ph[1], ph[2];
                if (track.ValidIndex(index)) then
                    local key = mobs.PlaceholderKey(rec, index);
                    local pmin, pmax = timers.ClampWindow(secs, secs);
                    state.armed[key] = {
                        key = key, label = ('%s %s'):format(rec.name, short_id(rec.zone, index)), zone = rec.zone,
                        min = pmin, max = pmax, parent = rec.key, index = index,
                        kind = timers.PLACEHOLDER,
                    };
                    -- Outer Horutoto's balloons each roll for three monsters. One
                    -- camp owns the spot and the rest ride on it.
                    if (near) then
                        if (state.watchIndex[index] == nil) then
                            state.watchIndex[index] = key;
                            state.sharers[index] = { rec.key };
                        else
                            local list = state.sharers[index];
                            list[#list + 1] = rec.key;
                        end
                    end
                end
            end

            local pops, counts = pops_for(rec);
            if (pops ~= nil) then
                state.popsFor[rec.key] = pops;
                for _, index in ipairs(counts) do
                    if (near) and (track.ValidIndex(index)) then state.countIndex[index] = rec.key; end
                end
            end
        end
    end

    for index, list in pairs(state.sharers) do
        local spec = state.armed[state.watchIndex[index]];
        if (spec ~= nil) and (#list > 1) then spec.shared = list; end
    end
end

local function shared_with(key)
    local out = {};
    for index, list in pairs(state.sharers) do
        for _, k in ipairs(list) do
            if (k == key) then out[#out + 1] = index; end
        end
    end
    return out;
end

local function join_names(keys)
    local names = {};
    for _, k in ipairs(keys) do
        local rec = record_for(k);
        names[#names + 1] = rec and rec.name or k;
    end
    if (#names <= 1) then return names[1] or ''; end
    return table.concat(names, ', ', 1, #names - 1) .. ' or ' .. names[#names];
end

local function persist_timers()
    config.active = timers.Serialize(state.timers);
    queue_save();
end

local function start_timer(spec, now, killed)
    local rec = timers.Find(state.timers, spec.key);
    if (rec == nil) then
        rec = timers.New(spec, now);
        rec.parent = spec.parent;
        rec.index = spec.index;
        if (killed) then rec.kills = 1; end
        state.timers[#state.timers + 1] = rec;
    else
        rec.label = spec.label;
        rec.index = spec.index;
        rec.min, rec.max = spec.min, spec.max;
        rec.lottery = spec.lottery == true;
        timers.Kill(rec, now);
    end
    rec.shared = spec.shared;
    rec.alerted = nil;
    persist_timers();
    return rec;
end

-- Only this zone's slots are armed: every zone reuses the same indices. A mob switched
-- off stays on the list but is not armed, so someone else's kill starts nothing.
local function rebuild_farm()
    state.farmIndex = {};
    state.farmKeys = {};
    if (state.zone == nil) then return; end
    for _, e in ipairs(config.farm) do
        if (e.zone == state.zone) and (not e.off) then
            state.farmIndex[e.index] = e;
            state.farmKeys[farm.Key(e.zone, e.index)] = e;
        end
    end
end

local function persist_farm()
    config.farmActive = timers.Serialize(state.farmTimers);
    queue_save();
end

local function start_farm_timer(entry, now, killed)
    local key = farm.Key(entry.zone, entry.index);
    local rec = timers.Find(state.farmTimers, key);
    if (rec == nil) then
        rec = timers.New({ key = key, label = farm.Label(entry), zone = entry.zone,
                           min = entry.min, max = entry.max }, now);
        if (killed) then rec.kills = 1; end
        state.farmTimers[#state.farmTimers + 1] = rec;
    else
        rec.label = farm.Label(entry);
        rec.min, rec.max = timers.ClampWindow(entry.min, entry.max);
        if (killed) then timers.Kill(rec, now); else timers.Reset(rec, now); end
    end
    rec.alerted = nil;
    persist_farm();
    return rec;
end

-- The settings library saves and re-reads around each zone line, not only on a
-- character switch.
local function ensure_import()
    local key = char_key();
    if (key == nil) or (key == state.charKey) then return; end
    state.charKey = key;

    local now = os.time();
    local restored, dropped = timers.Restore(config.active, now);
    state.timers = restored;
    for _, rec in ipairs(state.timers) do
        local spec = state.armed[rec.key];
        rec.parent = spec and spec.parent or rec.key;
        rec.index = spec and spec.index or nil;
        rec.lottery = spec ~= nil and spec.lottery == true;
        -- A window that opened while the addon was unloaded is not news.
        rec.alerted = (timers.State(rec, now) ~= timers.WAITING) or nil;
    end
    if (dropped > 0) then
        persist_timers();
    end

    local farmed, farmDropped = timers.Restore(config.farmActive, now);
    state.farmTimers = farmed;
    for _, rec in ipairs(state.farmTimers) do
        rec.alerted = (timers.State(rec, now) ~= timers.WAITING) or nil;
    end
    for _, e in ipairs(config.farm) do
        local rec = timers.Find(state.farmTimers, farm.Key(e.zone, e.index));
        if (rec ~= nil) then rec.label = farm.Label(e); end
    end
    if (farmDropped > 0) then
        persist_farm();
    end
end

local function camp_note(key)
    local note = config.camp[key];
    if (note == nil) then
        note = T{};
        config.camp[key] = note;
    end
    return note;
end

-- The placeholder's name is learned here: the shipped list stores a slot number, and
-- 126 tells nobody it is a Forest Hare.
local function count_try(key, name, index)
    local note = camp_note(key);
    note.tries = (note.tries or 0) + 1;
    if (name ~= nil) then
        note.ph = name;
        note.phId = index;
    end
    queue_save();
end

-- It showed up, so the tries that bought it are spent.
local function clear_tries(key)
    local note = config.camp[key];
    if (note ~= nil) and (note.tries ~= nil) then
        note.tries = nil;
        queue_save();
    end
end

local function clear_tally(key)
    if (config.tally[key] ~= nil) then
        config.tally[key] = nil;
        state.mobList = nil;
        queue_save();
    end
end

-- Hiding other zones hides their alerts with them.
local function on_screen(zone)
    if (not config.hud.onlyThisZone) or (state.zone == nil) then return true; end
    return here(zone);
end

local function count_kill(key)
    local pops = state.popsFor[key];
    if (pops == nil) then return; end
    local n = (config.tally[key] or 0) + 1;
    if (n >= pops) then
        config.tally[key] = nil;
        if (config.alerts.onCount) then
            play(config.alerts.soundCount);
        end
    else
        config.tally[key] = n;
    end
    state.mobList = nil;
    queue_save();
end

-- The kill is remembered here rather than read off the running timer, which the
-- player can drop while the mob is still out.
local function learn_kill(spec, rec, now, name)
    if (spec == nil) or (spec.index == nil) then return; end

    -- Two camps are three deep, the placeholder itself a lottery monster. Its number
    -- is the earliest it can return, not when it will.
    if (name ~= nil) and (state.watchNames[name:upper()] ~= nil) then return; end

    state.learning[spec.index] = {
        key = spec.parent, timer = spec.key, shipped = rec.min, at = now,
    };
end

-- Dead is status 2 or 3, and a despawned slot keeps its last name, so the render
-- flag is what says the mob is actually standing there.
local function standing(entity, index)
    if (track.EntityName(entity, index) == nil) then return false; end
    if (not track.IsAlive(entity, index)) then return false; end
    local okS, status = pcall(entity.GetStatus, entity, index);
    if (not okS) or (status == 2) or (status == 3) then return false; end
    local okR, flags = pcall(entity.GetRenderFlags0, entity, index);
    if (not okR) or (type(flags) ~= 'number') or (bit.band(flags, 0x200) ~= 0x200) then return false; end
    return true;
end

-- The monster dying frees its placeholder's spot, so every placeholder it shares
-- starts over. Whatever was being measured is not a respawn any more.
local function monster_down(key, now)
    if (key == nil) then return; end
    local touched = false;
    for _, index in ipairs(shared_with(key)) do
        state.learning[index] = nil;
        local rec = timers.Find(state.timers, state.watchIndex[index]);
        if (rec ~= nil) then
            timers.Kill(rec, now);
            rec.alerted = nil;
            touched = true;
        end
        for _, k in ipairs(state.sharers[index] or {}) do clear_tries(k); end
    end
    if (touched) then persist_timers(); end
end

local function on_death(index, name)
    ensure_import();
    local now = os.time();

    local counted = state.countIndex[index];
    if (counted ~= nil) then count_kill(counted); end

    -- The name has to agree as well, or a pet passing through a reused slot would
    -- restart the timer.
    local farmed = state.farmIndex[index];
    if (farmed ~= nil) and ((name == nil) or farm.SameName(name, farmed.name)) then
        start_farm_timer(farmed, now, true);
    end

    local byIndex = state.watchIndex[index];
    if (byIndex ~= nil) then
        local spec = state.armed[byIndex];
        for _, k in ipairs(state.sharers[index] or {}) do count_try(k, name, index); end
        learn_kill(spec, start_timer(spec, now, true), now, name);
        if (config.alerts.onPop) then
            play(config.alerts.soundPop);
        end
    end

    if (name ~= nil) then
        local byName = state.watchNames[name:upper()];
        if (byName ~= nil) and (byName ~= byIndex) then
            clear_tally(byName);
            clear_tries(byName);
            start_timer(state.armed[byName], now, true);
            if (config.alerts.onPop) then
                play(config.alerts.soundPop);
            end
        end
        monster_down(state.campNames[name:upper()], now);
    end
end

local function track_zone_camps()
    if (state.zone == nil) then return 0; end
    local added = 0;
    for _, rec in ipairs(mobs.InZone(state.zone)) do
        if (not config.tracked[rec.key]) then
            config.tracked[rec.key] = true;
            added = added + 1;
        end
    end
    if (added > 0) then
        rebuild_watch();
        queue_save();
    end
    return added;
end

local function entity_manager()
    return AshitaCore:GetMemoryManager():GetEntity();
end

-- Colors the nameplate of every placeholder standing idle and unclaimed.
-- A lottery monster on its lockout cannot come back, so its placeholders stop being
-- colored and read HOLD. Dropping its timer on the Camp tab clears the lockout.
local function locked_camps(now)
    local out = {};
    for _, rec in ipairs(state.timers) do
        if (rec.lottery) and (timers.KindOf(rec) == timers.NOTORIOUS)
            and (timers.State(rec, now) == timers.WAITING) then
            out[rec.key] = true;
        end
    end
    return out;
end

-- Soonest first rather than alphabetical. A camp with no lockout of its own sorts to
-- zero, since it pops off its placeholders whenever they die.
local function announce_zone(now)
    if (not config.announceZone) or (state.zone == nil) then return; end

    local here_now = {};
    for _, rec in ipairs(all_records()) do
        if (config.tracked[rec.key]) and (rec.zone == state.zone) then
            here_now[#here_now + 1] = { name = rec.name, wait = window_for(rec) or 0 };
        end
    end
    if (#here_now == 0) then return; end

    table.sort(here_now, function (a, b)
        if (a.wait ~= b.wait) then return a.wait < b.wait; end
        return a.name < b.name;
    end);

    local shown = {};
    for i = 1, math.min(#here_now, ARRIVAL_MAX) do shown[#shown + 1] = here_now[i].name; end

    local line = ('%s%s:  %s%s'):format(TINT.zone, state.zoneName, TINT.name, table.concat(shown, ', '));
    if (#here_now > ARRIVAL_MAX) then
        line = ('%s%s  +%d more'):format(line, TINT.note, #here_now - ARRIVAL_MAX);
    end

    say(line);
end

local function paint_plates()
    local tick = ashita.time.get_tick();
    if (tick < state.nextPlate) then return; end
    state.nextPlate = tick + PLATE_INTERVAL;

    local entity = entity_manager();
    if (not config.plates.visible) and (not config.plates.farm) then
        plates.ReleaseAll(entity);
        plates.RestoreAll();
        return;
    end

    -- Farming first, so a slot that is also a placeholder takes the placeholder's color.
    local wanted = {};
    if (config.plates.farm) then
        local slot = plates.SlotFor('farm', config.plates.farmVivid);
        for index in pairs(state.farmIndex) do wanted[index] = slot; end
    else
        plates.RestoreSlot('farm');
    end
    if (config.plates.visible) then
        local slot = plates.SlotFor('placeholder', config.plates.vivid);
        local locked = locked_camps(os.time());
        for index, key in pairs(state.watchIndex) do
            local spec = state.armed[key];
            if (spec == nil) or (not locked[spec.parent]) then wanted[index] = slot; end
        end
    else
        plates.RestoreSlot('placeholder');
    end
    plates.Apply(entity, wanted);
end

local function on_zone_change(zone)
    -- The same indices belong to different monsters over there.
    plates.Forget();
    state.present = {};
    state.learning = {};
    state.player = nil;
    state.prompt = nil;
    state.zone = zone;
    state.zoneName = zone_name(zone);
    if (config.autoTrackZone) then
        track_zone_camps();
    end
    rebuild_watch();
    rebuild_farm();
    -- The zone packet and the party memory disagree while a zone line is being
    -- crossed, and one arrival printed three lines. Waiting for it to hold still also
    -- gives the settings library time to put the running timers back.
    state.arriveAt = ashita.time.get_tick();
    state.pendingArrival = true;
end

local function spot_of(entity, index)
    local okX, x = pcall(entity.GetLocalPositionX, entity, index);
    local okZ, z = pcall(entity.GetLocalPositionZ, entity, index);
    if (not okX) or (not okZ) or (type(x) ~= 'number') or (type(z) ~= 'number') then return nil; end
    return { x = x, z = z };
end

local function yalms_apart(a, b)
    local dx, dz = a.x - b.x, a.z - b.z;
    return math.sqrt(dx * dx + dz * dz);
end

local function watch_returns(entity, now)
    if (state.prompt ~= nil) and ((now - state.prompt.at) > LEARN_HOLD) then
        state.prompt = nil;
    end
    if (next(state.learning) == nil) then return; end

    -- The monster standing in view means the placeholder is not on its clock.
    local wanted = {};
    for index in pairs(state.learning) do
        for _, k in ipairs(state.sharers[index] or {}) do
            local rec = record_for(k);
            if (rec ~= nil) then wanted[rec.name:upper()] = k; end
        end
    end
    if (next(wanted) ~= nil) then
        track.ScanNames(entity, wanted, function (key)
            for _, index in ipairs(shared_with(key)) do state.learning[index] = nil; end
        end);
        if (next(state.learning) == nil) then return; end
    end

    local me = AshitaCore:GetMemoryManager():GetParty():GetMemberTargetIndex(0);
    local spot = (type(me) == 'number') and (me > 0) and spot_of(entity, me) or nil;
    local was = state.player;
    state.player = spot;
    local still = (spot ~= nil) and (was ~= nil) and (yalms_apart(spot, was) <= LEARN_STILL);

    for index, watch in pairs(state.learning) do
        if ((now - watch.at) > LEARN_GIVE_UP) then
            state.learning[index] = nil;
        else
            local back = standing(entity, index);
            local before = state.present[index];
            state.present[index] = back;

            -- One measurement per kill: the first time it is back, however it reads.
            if (back) and (before == false) then
                state.learning[index] = nil;
                local seen = now - watch.at;
                local there = still and spot_of(entity, index);
                local apart = (there and spot) and yalms_apart(there, spot) or nil;
                if (config.learn) and (state.prompt == nil) and (not state.dismissed[watch.timer])
                    and (there) and (apart <= LEARN_NEAR) and (seen <= LEARN_CEILING)
                    and (math.abs(seen - watch.shipped) > LEARN_SLACK) then
                    state.prompt = { key = watch.key, index = index, timer = watch.timer,
                                     shipped = watch.shipped, seen = seen, at = now };
                end
            end
        end
    end
end

-- Checked by slot rather than by name: the point is telling apart mobs that share one.
local function scan_farm(entity, now)
    for _, rec in ipairs(state.farmTimers) do
        local e = state.farmKeys[rec.key];
        if (e ~= nil) and standing(entity, e.index)
            and farm.SameName(track.EntityName(entity, e.index), e.name) then
            timers.MarkSeen(rec, now);
        end
    end
end

local function scan_for_spawns(now)
    local tick = ashita.time.get_tick();
    if (tick < state.nextScan) then return; end
    state.nextScan = tick + track.SCAN_INTERVAL;

    -- A zone is nudged by its packet, so this is the backstop for a missed one.
    local zone = current_zone();
    if (zone ~= nil) and (zone ~= state.zone) then on_zone_change(zone); end

    watch_returns(entity_manager(), now);
    scan_farm(entity_manager(), now);

    local wanted = {};
    local any = false;
    for _, rec in ipairs(state.timers) do
        local spec = state.armed[rec.key];
        if (spec ~= nil) and (spec.parent == rec.key) and here(spec.zone) then
            wanted[rec.label:upper()] = rec.key;
            any = true;
        end
    end
    if (not any) then return; end

    local entity = AshitaCore:GetMemoryManager():GetEntity();
    track.ScanNames(entity, wanted, function (key)
        local rec = timers.Find(state.timers, key);
        if (rec == nil) then return; end
        if (rec.seenAt == nil) and (config.alerts.onSpotted) then
            play(config.alerts.soundSpotted);
        end
        if (rec.seenAt == nil) then clear_tally(key); clear_tries(key); end
        timers.MarkSeen(rec, now);
    end);
end

-- A sighting has its own message, so being up is not also announced as a window.
--[[
* What is standing there when a timer runs out, said honestly.
*
* A placeholder's spot repops as the placeholder or as the monster it rolls for, and
* nothing can tell which without looking, so the line names both. The exception is a
* monster already on its own lockout: it cannot pop, so there is only one answer.
*
* A camp with a window of its own has not spawned anything, it has become possible,
* and a lottery monster coming off its lockout has not either. Those two say what
* changed rather than claiming a mob is up.
--]]
local function announce_spawn(rec, now)
    if (not config.announceSpawn) or (not on_screen(rec.zone)) then return; end

    local parent = rec.parent;
    if (parent ~= nil) and (parent ~= rec.key) then
        local note = config.camp[parent] or {};
        local who = rec.label;
        if (rec.index ~= nil) then
            local id = short_id(rec.zone, rec.index);
            who = (note.ph ~= nil) and ('%s %s'):format(note.ph, id) or id;
        end
        local camp = record_for(parent);
        if (camp == nil) or (locked_camps(now)[parent] == true) then
            say(('%s%s%s has spawned'):format(TINT.name, who, TINT.note));
        else
            local names = (rec.shared ~= nil) and join_names(rec.shared) or camp.name;
            say(('%s%s%s or %s%s%s has spawned'):format(
                TINT.name, who, TINT.note, TINT.name, names, TINT.note));
        end
        return;
    end

    local what = 'has spawned';
    if (rec.lottery) then
        what = 'can pop again';
    elseif (not timers.IsFixed(rec)) then
        what = 'window is open';
    end
    local label = rec.label;
    if (rec.key:find('^farm:')) then
        for _, e in ipairs(config.farm) do
            if (e.note ~= nil) and (farm.Key(e.zone, e.index) == rec.key) then
                label = ('%s (%s)'):format(label, e.note);
            end
        end
    end
    say(('%s%s%s %s'):format(TINT.name, label, TINT.note, what));
end

local function check_list(list, now, onKey, soundKey)
    local expired = false;
    for i = #list, 1, -1 do
        local rec = list[i];
        if (timers.Expired(rec, now)) then
            table.remove(list, i);
            expired = true;
        else
            local phase = timers.State(rec, now);
            if (phase == timers.WAITING) then
                rec.alerted = nil;
            elseif (phase ~= timers.UP) and (rec.alerted == nil) then
                rec.alerted = true;
                announce_spawn(rec, now);
                if (config.alerts[onKey]) and (on_screen(rec.zone)) then
                    play(config.alerts[soundKey]);
                end
            end
        end
    end
    return expired;
end

local function check_windows(now)
    if (check_list(state.timers, now, 'onOpen', 'soundOpen')) then persist_timers(); end
    if (check_list(state.farmTimers, now, 'onFarm', 'soundFarm')) then persist_farm(); end
end

local actions = {};

function actions.SetTracked(key, on)
    config.tracked[key] = on and true or nil;
    if (not on) then
        local rec = record_for(key);
        timers.Remove(state.timers, key);
        for _, ph in ipairs(rec and ph_for(rec) or {}) do
            timers.Remove(state.timers, mobs.PlaceholderKey(rec, ph[1]));
        end
        persist_timers();
    end
    rebuild_watch();
    queue_save();
end

local function override_for(key)
    local o = config.overrides[key];
    if (o == nil) then
        o = T{};
        config.overrides[key] = o;
    end
    return o;
end

local function tidy_override(key)
    local o = config.overrides[key];
    if (o ~= nil) and (next(o) == nil) then config.overrides[key] = nil; end
end

-- The counted list is copied before its first edit, so a shipped list is never
-- changed in place.
local function own_counts(o, rec)
    if (o.counts ~= nil) then return o.counts; end
    o.counts = T{};
    for _, i in ipairs(rec.counts or {}) do o.counts[#o.counts + 1] = i; end
    return o.counts;
end

function actions.SetWindow(key, min, max)
    local o = override_for(key);
    o.min, o.max = min, max;
    local rec = timers.Find(state.timers, key);
    if (rec ~= nil) then
        rec.min, rec.max = timers.ClampWindow(min, max);
        persist_timers();
    end
    rebuild_watch();
    queue_save();
end

-- Attaches a placeholder to a camp that already exists, shipped or not.
function actions.AddPlaceholder(key, index, secs)
    if (key == nil) then return false, 'pick a camp'; end
    local rec = record_for(key);
    if (rec == nil) then return false, 'no such camp'; end
    if (not track.ValidIndex(index)) then return false, 'type an ID or target a mob'; end
    if (not here(rec.zone)) then return false, 'that camp is in another zone'; end
    local lo = timers.ClampWindow(secs, secs);
    if (lo <= 0) then return false, 'give it a respawn time'; end

    for _, p in ipairs(ph_for(rec)) do
        if (p[1] == index) then return false, 'already a placeholder here'; end
    end

    -- A shipped placeholder that was removed comes back as itself rather than as
    -- a second copy.
    local edits = config.phEdits[key];
    if (edits ~= nil) and (edits[tostring(index)] == false) then
        edits[tostring(index)] = lo;
        rebuild_watch();
        queue_save();
        return true;
    end

    local list = config.extraPh[key] or T{};
    list[#list + 1] = { index, lo };
    config.extraPh[key] = list;
    rebuild_watch();
    queue_save();
    return true;
end

function actions.SetPlaceholderRespawn(key, index, secs)
    local rec = record_for(key);
    if (rec == nil) then return false, 'no such camp'; end
    local lo = timers.ClampWindow(secs, secs);
    if (lo <= 0) then return false, 'give it a respawn time'; end

    for _, p in ipairs(rec.ph or {}) do
        if (p[1] == index) then
            local edits = config.phEdits[key] or T{};
            if (lo == p[2]) then
                edits[tostring(index)] = nil;
            else
                edits[tostring(index)] = lo;
            end
            if (next(edits) == nil) then edits = nil; end
            config.phEdits[key] = edits;
            rebuild_watch();
            queue_save();
            return true;
        end
    end
    for _, p in ipairs(config.extraPh[key] or {}) do
        if (p[1] == index) then
            p[2] = lo;
            rebuild_watch();
            queue_save();
            return true;
        end
    end
    return false, 'no such placeholder';
end

-- The same edit the panel makes, so Reset to shipped undoes it. The running timer
-- takes it at once.
function actions.AcceptLearned()
    local p = state.prompt;
    if (p == nil) then return false; end
    state.prompt = nil;
    local done, why = actions.SetPlaceholderRespawn(p.key, p.index, p.seen);
    if (done) then
        for _, k in ipairs(state.sharers[p.index] or {}) do
            if (k ~= p.key) then actions.SetPlaceholderRespawn(k, p.index, p.seen); end
        end
        local rec = timers.Find(state.timers, p.timer);
        if (rec ~= nil) then
            rec.min, rec.max = p.seen, p.seen;
            persist_timers();
        end
    end
    return done, why;
end

-- Keeping the shipped time is an answer, so it is not asked again until a reload.
function actions.DismissLearned()
    local p = state.prompt;
    if (p == nil) then return false; end
    state.dismissed[p.timer] = true;
    state.prompt = nil;
    return true;
end

function actions.DropPlaceholder(key, index)
    local rec = record_for(key);
    if (rec == nil) then return false; end
    local extra = config.extraPh[key];
    if (extra ~= nil) then
        for i, p in ipairs(extra) do
            if (p[1] == index) then
                table.remove(extra, i);
                if (#extra == 0) then config.extraPh[key] = nil; end
                timers.Remove(state.timers, mobs.PlaceholderKey(rec, index));
                rebuild_watch();
                persist_timers();
                return true;
            end
        end
    end
    for _, p in ipairs(rec.ph or {}) do
        if (p[1] == index) then
            local edits = config.phEdits[key] or T{};
            edits[tostring(index)] = false;
            config.phEdits[key] = edits;
            timers.Remove(state.timers, mobs.PlaceholderKey(rec, index));
            rebuild_watch();
            persist_timers();
            return true;
        end
    end
    return false;
end

function actions.SetPops(key, pops)
    local rec = record_for(key);
    if (rec == nil) then return false; end
    pops = track.IsNumber(pops) and math.floor(pops) or 0;
    if (pops < 0) then pops = 0; end
    local o = override_for(key);
    if (pops == (rec.pops or 0)) and (o.counts == nil) then
        o.pops = nil;
    else
        o.pops = pops;
        own_counts(o, rec);
    end
    tidy_override(key);
    if (pops == 0) then clear_tally(key); end
    rebuild_watch();
    queue_save();
    return true;
end

function actions.AddCounted(key, index)
    local rec = record_for(key);
    if (rec == nil) then return false, 'no such camp'; end
    if (not track.ValidIndex(index)) then return false, 'type an ID or target a mob'; end
    if (not here(rec.zone)) then return false, 'that camp is in another zone'; end
    local o = override_for(key);
    local counts = own_counts(o, rec);
    for _, i in ipairs(counts) do
        if (i == index) then return false, 'already counted'; end
    end
    counts[#counts + 1] = index;
    if (o.pops == nil) then o.pops = rec.pops or #counts; end
    rebuild_watch();
    queue_save();
    return true;
end

function actions.DropCounted(key, index)
    local rec = record_for(key);
    if (rec == nil) then return false; end
    local o = override_for(key);
    local counts = own_counts(o, rec);
    for i, v in ipairs(counts) do
        if (v == index) then
            table.remove(counts, i);
            if (o.pops == nil) then o.pops = rec.pops or 0; end
            rebuild_watch();
            queue_save();
            return true;
        end
    end
    tidy_override(key);
    return false;
end

function actions.ResetCamp(key)
    local rec = record_for(key);
    config.overrides[key] = nil;
    config.phEdits[key] = nil;
    config.extraPh[key] = nil;
    local running = timers.Find(state.timers, key);
    if (running ~= nil) and (rec ~= nil) then
        local min, max = window_for(rec);
        if (min ~= nil) then running.min, running.max = min, max; end
    end
    rebuild_watch();
    persist_timers();
end

function actions.NameAt(index)
    if (not here(state.zone)) then return nil; end
    return track.EntityName(entity_manager(), index);
end

function actions.ZoneList()
    if (state.zoneList ~= nil) then return state.zoneList; end
    local out = {};
    for id = 1, 299 do
        local name = zone_name(id);
        if (name ~= nil) and (name ~= '') then out[#out + 1] = { id = id, name = name }; end
    end
    table.sort(out, function (a, b) return a.name < b.name; end);
    state.zoneList = out;
    return out;
end

function actions.StartNow(key)
    local spec = state.armed[key];
    if (spec == nil) then return; end
    start_timer(spec, os.time());
end

function actions.ResetTally(key)
    clear_tally(key);
end

-- A row is a camp, so both buttons act on every timer under it.
function actions.Reset(key)
    local now = os.time();
    local touched = false;
    for _, rec in ipairs(state.timers) do
        if ((rec.parent or rec.key) == key) then
            timers.Reset(rec, now);
            rec.alerted = nil;
            touched = true;
        end
    end
    if (touched) then persist_timers(); end
end

function actions.Drop(key)
    for i = #state.timers, 1, -1 do
        if ((state.timers[i].parent or state.timers[i].key) == key) then
            table.remove(state.timers, i);
        end
    end
    clear_tries(key);
    persist_timers();
end

function actions.DropAll()
    state.timers = {};
    persist_timers();
end

function actions.SetEra(era)
    if (ERA_LIMIT[era] == nil) then return false; end
    config.era = era;
    state.mobList = nil;
    rebuild_watch();
    queue_save();
    return true;
end

-- Both buttons act on whatever the list is showing, filter and search included.
-- Untracking used to wipe every camp in the game from a button under one zone's list.
function actions.SetTrackedMany(keys, on)
    local touched = 0;
    for _, key in ipairs(keys) do
        if ((config.tracked[key] == true) ~= on) then
            config.tracked[key] = on and true or nil;
            touched = touched + 1;
        end
        if (not on) then
            for i = #state.timers, 1, -1 do
                if ((state.timers[i].parent or state.timers[i].key) == key) then
                    table.remove(state.timers, i);
                end
            end
        end
    end
    if (touched > 0) then
        rebuild_watch();
        persist_timers();
    end
    return touched;
end

function actions.TargetName()
    local index = track.TargetIndex(AshitaCore:GetMemoryManager():GetTarget());
    if (index == nil) then return nil, nil; end
    local entity = AshitaCore:GetMemoryManager():GetEntity();
    if (not track.IsMob(entity, index)) then return nil, index; end
    return track.EntityName(entity, index), index;
end

-- Stored under a key of its own so a shipped record of the same name is never
-- overwritten. Pinned to a target, the next target of that name joins it.
function actions.AddCustom(name, min, max, useIndex, zone)
    if (type(name) ~= 'string') then return false, 'no name'; end
    name = name:gsub('^%s+', ''):gsub('%s+$', '');
    if (name == '') then return false, 'no name'; end
    if (#config.custom >= MAX_CUSTOM) then return false, 'the custom list is full'; end

    local slug = name:lower():gsub('[^%w]+', '-'):gsub('^%-+', ''):gsub('%-+$', '');
    local key = 'custom-' .. slug;
    local pinned = track.ValidIndex(useIndex);

    local existing = record_for(key);
    if (existing ~= nil) then
        if (existing.custom) and (pinned) and (existing.min == nil) then
            return actions.AddPlaceholder(key, useIndex, min);
        end
        return false, 'already on the list';
    end

    if (not track.IsNumber(zone)) then return false, 'pick a zone'; end
    if (pinned) and (not here(zone)) then return false, 'your target is not in that zone'; end

    local lo, hi = timers.ClampWindow(min, max);
    if (lo <= 0) then return false, 'give it a respawn time'; end

    local rec = { key = key, name = name, zone = zone, min = lo, max = hi, custom = true };
    if (pinned) then
        rec.ph = { { useIndex, lo } };
        rec.min, rec.max = nil, nil;
    end

    config.custom[#config.custom + 1] = rec;
    config.tracked[key] = true;
    rebuild_watch();
    queue_save();
    return true, key;
end

function actions.RemoveCustom(key)
    for i, rec in ipairs(config.custom) do
        if (rec.key == key) then
            table.remove(config.custom, i);
            config.tracked[key] = nil;
            timers.Remove(state.timers, key);
            for _, ph in ipairs(ph_for(rec)) do
                timers.Remove(state.timers, mobs.PlaceholderKey(rec, ph[1]));
            end
            config.overrides[key] = nil;
            config.extraPh[key] = nil;
            config.phEdits[key] = nil;
            config.tally[key] = nil;
            config.camp[key] = nil;
            rebuild_watch();
            persist_timers();
            return true;
        end
    end
    return false;
end

actions.ShortId = short_id;

-- Turns a typed id into a slot in this zone. When three digits fit two slots, the
-- one loaded nearby, or the one with the given name, settles it.
function actions.ResolveId(text, name)
    local found = track.ParseId(text, state.zone);
    if (#found == 0) then return nil, 'type a three digit ID or target a mob'; end
    if (#found == 1) then return found[1]; end

    local entity = entity_manager();
    local loaded, named = {}, {};
    for _, index in ipairs(found) do
        local seen = track.EntityName(entity, index);
        if (seen ~= nil) and track.IsMob(entity, index) then
            loaded[#loaded + 1] = index;
            if (farm.SameName(seen, name)) then named[#named + 1] = index; end
        end
    end
    if (#named == 1) then return named[1]; end
    if (#loaded == 1) then return loaded[1]; end
    return nil, 'two mobs here share that ID, so target the one you mean';
end

-- A slot is only meaningful in the zone it was read in, so adding always happens here.
function actions.FarmAdd(index, name, min, max, note)
    if (state.zone == nil) then return false, 'still zoning'; end
    if (not track.ValidIndex(index)) or (index == 0) then return false, 'type an ID or target a mob'; end
    local entity = entity_manager();
    local seen = track.EntityName(entity, index);
    if (seen ~= nil) and (not track.IsMob(entity, index)) then return false, 'that is not a mob'; end
    if (type(name) == 'string') then name = name:gsub('^%s+', ''):gsub('%s+$', ''); end
    name = seen or name;
    if (type(name) ~= 'string') or (name == '') then return false, 'it is not loaded nearby, so type its name'; end
    if (farm.Find(config.farm, state.zone, index) ~= nil) then return false, 'already farming that one'; end
    if (#config.farm >= farm.MAX) then return false, 'the farming list is full'; end
    local lo, hi = timers.ClampWindow(min, max);
    if (lo <= 0) then return false, 'give it a respawn time'; end

    config.farm[#config.farm + 1] = { zone = state.zone, index = index, name = name, min = lo, max = hi,
                                      note = farm.CleanNote(note) };
    rebuild_farm();
    queue_save();
    return true, name;
end

function actions.FarmAddNamed(name, min, max)
    if (type(name) ~= 'string') or (name:gsub('%s', '') == '') then return 0, 'type a name or use your target'; end
    local found = farm.ScanNamed(entity_manager(), name);
    if (#found == 0) then return 0, 'none of those are loaded nearby'; end
    local added, why = 0, nil;
    for _, index in ipairs(found) do
        local done, reason = actions.FarmAdd(index, name, min, max);
        if (done) then added = added + 1; else why = reason; end
    end
    if (added == 0) then return 0, why; end
    return added, nil;
end

function actions.FarmSetNote(key, note)
    for _, e in ipairs(config.farm) do
        if (farm.Key(e.zone, e.index) == key) then
            e.note = farm.CleanNote(note);
            queue_save();
            return true;
        end
    end
    return false;
end

actions.FarmNoteMax = farm.NOTE_MAX;

function actions.FarmRemove(key)
    for i = #config.farm, 1, -1 do
        local e = config.farm[i];
        if (farm.Key(e.zone, e.index) == key) then table.remove(config.farm, i); end
    end
    timers.Remove(state.farmTimers, key);
    rebuild_farm();
    persist_farm();
end

function actions.FarmRemoveGroup(group)
    for i = #config.farm, 1, -1 do
        local e = config.farm[i];
        if (farm.GroupKey(e.zone, e.name) == group) then
            timers.Remove(state.farmTimers, farm.Key(e.zone, e.index));
            table.remove(config.farm, i);
        end
    end
    rebuild_farm();
    persist_farm();
end

-- For a kill the addon missed, out of range or before it was loaded.
function actions.FarmStart(key)
    for _, e in ipairs(config.farm) do
        if (farm.Key(e.zone, e.index) == key) and (not e.off) then start_farm_timer(e, os.time(), false); return; end
    end
end

function actions.FarmStop(key)
    if (timers.Remove(state.farmTimers, key)) then persist_farm(); end
end

function actions.FarmStopAll()
    state.farmTimers = {};
    persist_farm();
end

-- Switching a mob off also drops its running timer: the kill it counts from was
-- probably someone else's.
local function set_farm_on(e, on)
    e.off = (not on) or nil;
    if (not on) then timers.Remove(state.farmTimers, farm.Key(e.zone, e.index)); end
end

function actions.FarmSetOn(key, on)
    for _, e in ipairs(config.farm) do
        if (farm.Key(e.zone, e.index) == key) then set_farm_on(e, on); end
    end
    rebuild_farm();
    persist_farm();
end

function actions.FarmSetGroupOn(group, on)
    for _, e in ipairs(config.farm) do
        if (farm.GroupKey(e.zone, e.name) == group) then set_farm_on(e, on); end
    end
    rebuild_farm();
    persist_farm();
end

-- Mobs sharing a name share a respawn, so the time is set for the whole group.
function actions.FarmSetWindow(group, min, max)
    local lo, hi = timers.ClampWindow(min, max);
    if (lo <= 0) then return false, 'give it a respawn time'; end
    for _, e in ipairs(config.farm) do
        if (farm.GroupKey(e.zone, e.name) == group) then
            e.min, e.max = lo, hi;
            local rec = timers.Find(state.farmTimers, farm.Key(e.zone, e.index));
            if (rec ~= nil) then rec.min, rec.max = lo, hi; end
        end
    end
    rebuild_farm();
    persist_farm();
    return true;
end

-- Plates switched off or recolored are released, and repainted if still wanted, on
-- the next paint pass.
function actions.SetPlates(on)
    config.plates.visible = on and true or false;
    queue_save();
end

function actions.SetFarmPlates(on)
    config.plates.farm = on and true or false;
    queue_save();
end

function actions.SetPlateColor(key)
    config.plates.vivid = plates.ValidVivid(key, config.plates.vivid);
    queue_save();
end

function actions.SetFarmPlateColor(key)
    config.plates.farmVivid = plates.ValidVivid(key, config.plates.farmVivid);
    queue_save();
end

actions.PlateColors = plates.VIVID;
actions.PlateRGBA = plates.RGBA;

function actions.PreviewSound(file)
    state.lastSound = 0;
    play(file);
end

function actions.Save()
    queue_save();
end

actions.Sounds = SOUNDS;

-- Rebuilt only when something on it changes: it is the whole camp file long and is
-- read every frame the list is up.
local function mob_list()
    if (state.mobList ~= nil) then return state.mobList; end
    local list = {};
    for _, rec in ipairs(all_records()) do
        local min, max = window_for(rec);
        local pops, counts = pops_for(rec);
        local ph = ph_view(rec);
        list[#list + 1] = {
            key      = rec.key,
            name     = rec.name,
            zone     = rec.zone,
            zoneName = zone_name(rec.zone),
            tracked  = config.tracked[rec.key] == true,
            min      = min,
            max      = max,
            ph       = ph,
            phCount  = #ph,
            pops     = pops,
            counts   = counts or {},
            tally    = config.tally[rec.key] or 0,
            custom   = rec.custom == true,
            edited   = (config.overrides[rec.key] ~= nil) or (config.phEdits[rec.key] ~= nil) or (config.extraPh[rec.key] ~= nil),
        };
    end
    table.sort(list, function (a, b)
        if (a.zone ~= b.zone) then return (a.zone or 0) < (b.zone or 0); end
        return a.name < b.name;
    end);
    state.mobList = list;
    return list;
end

-- One row per camp, not one per mob: Despot alone filled seventeen. The monster's own
-- timer is the authority wherever it exists.
local function camp_name(key)
    local rec = record_for(key);
    if (rec ~= nil) then return rec.name; end
    local spec = state.armed[key];
    return (spec ~= nil) and spec.label or key;
end

local STATE_ORDER = { up = 0, open = 1, overdue = 2, waiting = 3 };

local function farm_row(rec, now)
    return {
        key       = rec.key,
        label     = rec.label,
        zone      = rec.zone,
        state     = timers.State(rec, now),
        remaining = timers.Remaining(rec, now),
        elapsed   = timers.Elapsed(rec, now),
        progress  = timers.Progress(rec, now),
        fixed     = timers.IsFixed(rec),
        kills     = rec.kills or 0,
        lottery   = false,
        held      = false,
    };
end

-- Soonest first, then a mob with no kill on it yet, then one switched off.
local function farm_rank(row)
    if (row.off) then return 11; end
    if (row.state == nil) then return 10; end
    return STATE_ORDER[row.state] or 9;
end

local function by_urgency(a, b)
    local sa, sb = farm_rank(a), farm_rank(b);
    if (sa ~= sb) then return sa < sb; end
    local ra, rb = a.remaining or 0, b.remaining or 0;
    if (ra ~= rb) then return ra < rb; end
    return tostring(a.label) < tostring(b.label);
end

-- One group per name in a zone, one row per slot under it.
local function farm_view(now)
    local running = {};
    for _, rec in ipairs(state.farmTimers) do running[rec.key] = rec; end

    local groups, order = {}, {};
    local hud = {};
    local hide = config.hud.onlyThisZone and (state.zone ~= nil);
    for _, e in ipairs(config.farm) do
        local gk = farm.GroupKey(e.zone, e.name);
        local g = groups[gk];
        if (g == nil) then
            g = { key = gk, name = e.name, zone = e.zone, zoneName = zone_name(e.zone),
                  min = e.min, max = e.max, mixed = false, mobs = {}, on = 0 };
            groups[gk] = g;
            order[#order + 1] = g;
        elseif (g.min ~= e.min) or (g.max ~= e.max) then
            g.mixed = true;
        end

        local key = farm.Key(e.zone, e.index);
        local rec = running[key];
        local row;
        if (rec ~= nil) then
            row = farm_row(rec, now);
            row.label = farm.Label(e);
            if ((not hide) or here(rec.zone)) then hud[#hud + 1] = row; end
        else
            row = { key = key, label = farm.Label(e), zone = e.zone, kills = 0 };
        end
        row.index = e.index;
        row.id = track.ShortId(e.zone, e.index);
        row.note = e.note;
        row.off = e.off == true;
        if (not row.off) then g.on = g.on + 1; end
        g.mobs[#g.mobs + 1] = row;
    end

    for _, g in ipairs(order) do table.sort(g.mobs, by_urgency); end
    table.sort(order, function (a, b)
        if (a.zone ~= b.zone) then return a.zone < b.zone; end
        return a.name < b.name;
    end);
    table.sort(hud, by_urgency);
    return order, hud, #state.farmTimers;
end

local function build_view()
    local now = os.time();
    local locked = locked_camps(now);
    local rows = {};
    local elsewhere = 0;
    local hide = config.hud.onlyThisZone and (state.zone ~= nil);

    local camps, order = {}, {};
    for _, rec in ipairs(state.timers) do
        local parent = rec.parent or rec.key;
        local g = camps[parent];
        if (g == nil) then
            g = { key = parent, zone = rec.zone, phs = {} };
            camps[parent] = g;
            order[#order + 1] = g;
        end
        if (rec.key == parent) then g.own = rec; else g.phs[#g.phs + 1] = rec; end
        if (g.zone == nil) then g.zone = rec.zone; end
    end

    for _, g in ipairs(order) do
        if (hide) and (not here(g.zone)) then
            elsewhere = elsewhere + 1;
        else
            local soon, left = nil, nil;
            for _, p in ipairs(g.phs) do
                local r = timers.Remaining(p, now);
                if (soon == nil) or (r < left) then soon, left = p, r; end
            end

            local driver = g.own or soon;
            local note = config.camp[g.key] or {};
            local tries = note.tries or 0;

            -- One clock outside the brackets, always the one the row is counting.
            -- On a lockout the placeholders are not the story, so theirs is left off.
            local onHold = (g.own ~= nil) and (locked[g.key] == true);
            local nextPh = (g.own ~= nil) and (not onHold) and (soon ~= nil) and left or nil;

            -- The spot the row's clock belongs to, or the last one killed.
            local phId = (soon ~= nil) and soon.index or note.phId;
            local bits = {};
            if (note.ph ~= nil) then
                local who = note.ph;
                if (phId ~= nil) then who = ('%s %s'):format(who, short_id(g.zone, phId)); end
                bits[#bits + 1] = (tries > 0) and ('%s x%d'):format(who, tries) or who;
            end
            if (nextPh ~= nil) then bits[#bits + 1] = 'next ' .. timers.FormatClock(nextPh); end
            local detail = (#bits > 0) and ('[%s]'):format(table.concat(bits, ', ')) or nil;

            rows[#rows + 1] = {
                key       = g.key,
                -- A lottery camp with no lockout is never armed, so the name comes
                -- off the record: state.armed left Leaping Lizzy as leaping-lizzy.
                label     = (g.own == nil) and (soon ~= nil) and (soon.shared ~= nil)
                    and join_names(soon.shared) or camp_name(g.key),
                detail    = detail,
                zone      = g.zone,
                state     = timers.State(driver, now),
                remaining = timers.Remaining(driver, now),
                elapsed   = timers.Elapsed(driver, now),
                progress  = timers.Progress(driver, now),
                fixed     = timers.IsFixed(driver),
                lottery   = (g.own ~= nil) and (g.own.lottery == true) or false,
                held      = onHold,
                tries     = tries,
                nextPh    = nextPh,
                phCount   = #g.phs,
                kills     = (g.own ~= nil) and (g.own.kills or 0) or 0,
                min       = driver.min,
                max       = driver.max,
            };
        end
    end

    table.sort(rows, function (a, b)
        local sa = STATE_ORDER[a.state] or 9;
        local sb = STATE_ORDER[b.state] or 9;
        if (sa ~= sb) then return sa < sb; end
        if (a.remaining ~= b.remaining) then return a.remaining < b.remaining; end
        return tostring(a.label) < tostring(b.label);
    end);

    local tallies = {};
    for key, n in pairs(config.tally) do
        local spec = state.armed[key];
        local pops = state.popsFor[key];
        if (spec ~= nil) and (pops ~= nil) and ((not hide) or here(spec.zone)) then
            tallies[#tallies + 1] = { key = key, label = spec.label, count = n, pops = pops };
        end
    end
    table.sort(tallies, function (a, b) return a.label < b.label; end);

    local list = mob_list();
    local farmGroups, farmRows, farmRunning = farm_view(now);

    local prompt = nil;
    if (state.prompt ~= nil) then
        local note = config.camp[state.prompt.key];
        prompt = {
            label   = ('%s %s'):format((note ~= nil) and note.ph or 'Placeholder', short_id(state.zone, state.prompt.index)),
            shipped = state.prompt.shipped,
            seen    = state.prompt.seen,
        };
    end

    return {
        now      = now,
        prompt   = prompt,
        zone     = state.zone,
        zoneName = state.zoneName,
        rows     = rows,
        tallies  = tallies,
        elsewhere = elsewhere,
        mobs     = list,
        farm     = farmGroups,
        farmRows = farmRows,
        farmRunning = farmRunning,
        cfg      = config,
        act      = actions,
        fmt      = timers.FormatClock,
        eras     = ERAS,
    };
end

-- A placeholder added by hand and later shipped was two copies of one spot, and an
-- edit landed on the hidden one. Any different time it carried becomes an edit.
local function fold_extra()
    local changed = false;
    for key, list in pairs(config.extraPh or {}) do
        local rec = mobs.Get(key);
        if (rec ~= nil) and (type(list) == 'table') then
            local shipped = {};
            for _, p in ipairs(rec.ph or {}) do shipped[p[1]] = p[2]; end
            for i = #list, 1, -1 do
                local p = list[i];
                if (shipped[p[1]] ~= nil) then
                    if (shipped[p[1]] ~= p[2]) then
                        local edits = config.phEdits[key] or T{};
                        if (edits[tostring(p[1])] == nil) then edits[tostring(p[1])] = p[2]; end
                        config.phEdits[key] = edits;
                    end
                    table.remove(list, i);
                    changed = true;
                end
            end
            if (#list == 0) then config.extraPh[key] = nil; end
        end
    end
    return changed;
end

local function update_settings(s)
    if (s ~= nil) then
        config = s;
    end
    fold_extra();
    config.farm = farm.Clean(config.farm);
    config.alerts.soundFarm    = valid_sound(config.alerts.soundFarm);
    config.alerts.soundOpen    = valid_sound(config.alerts.soundOpen);
    config.alerts.soundPop     = valid_sound(config.alerts.soundPop);
    config.alerts.soundSpotted = valid_sound(config.alerts.soundSpotted);
    config.alerts.soundCount   = valid_sound(config.alerts.soundCount);
    config.plates.vivid = plates.ValidVivid(config.plates.vivid, 'cyan');
    config.plates.farmVivid = plates.ValidVivid(config.plates.farmVivid, 'orange');
    config.hud.scale = hud.ClampScale(config.hud.scale);
    -- The library saves and re-reads around each zone line, so this is not only a
    -- character switch.
    state.charKey = nil;
    ensure_import();
    rebuild_watch();
    rebuild_farm();
    cfglib.save();
end

cfglib.register('settings', 'settings_update', update_settings);

-- Render flags catch cutscene and zoning: 0x200 visible, 0x4000 hidden.
-- Signature is atom0s's.
local pInterfaceHidden = ashita.memory.find('FFXiMain.dll', 0, '8B4424046A016A0050B9????????E8????????F6D81BC040C3', 0, 0);

local function interface_hidden()
    if (pInterfaceHidden ~= 0) then
        local ptr = ashita.memory.read_uint32(pInterfaceHidden + 10);
        if (ptr ~= 0) and (ashita.memory.read_uint8(ptr + 0xB4) == 1) then
            return true;
        end
    end

    local index = AshitaCore:GetMemoryManager():GetParty():GetMemberTargetIndex(0);
    if (index == 0) then return true; end

    local flags = AshitaCore:GetMemoryManager():GetEntity():GetRenderFlags0(index);
    return (bit.band(flags, 0x200) ~= 0x200) or (bit.band(flags, 0x4000) ~= 0);
end

ashita.events.register('load', 'load_cb', function ()
    -- theme.Push skips styling on a stale libs folder, so say why.
    if (compat.StaleLibs) then
        print(chat.header(addon.name)
            :append(chat.message('Your Ashita addons\\libs folder is out of date. Styling is off until you replace it.')));
    end
    if (fold_extra()) then queue_save(); end
    local cleaned, changed = farm.Clean(config.farm);
    config.farm = cleaned;
    if (changed) then queue_save(); end
    config.alerts.soundFarm = valid_sound(config.alerts.soundFarm);
    config.hud.scale = hud.ClampScale(config.hud.scale);
    rebuild_watch();
    rebuild_farm();
    state.loaded = true;
end);

ashita.events.register('unload', 'unload_cb', function ()
    plates.ReleaseAll(entity_manager());
    plates.RestoreAll();
    config.active = timers.Serialize(state.timers);
    config.farmActive = timers.Serialize(state.farmTimers);
    cfglib.save();
end);

ashita.events.register('packet_in', 'packet_in_cb', function (e)
    if (e.id == track.BATTLE_MESSAGE) then
        local index = track.ReadDeath(e, struct.unpack);
        if (index == nil) then return; end
        local entity = AshitaCore:GetMemoryManager():GetEntity();
        on_death(index, track.EntityName(entity, index));
    elseif (e.id == track.ZONE_IN) then
        local zone = track.ReadZone(e, struct.unpack);
        if (zone ~= nil) then on_zone_change(zone); end
    end
end);

ashita.events.register('command', 'command_cb', function (e)
    local args = e.command:args();
    if (#args == 0) then return; end
    local cmd = args[1]:lower();
    if (cmd ~= '/tod') then return; end

    e.blocked = true;
    if (#args > 1) then
        say('Everything lives in the window. Type /tod on its own to open it.');
        return;
    end
    ensure_import();
    ui.Toggle();
end);

ashita.events.register('d3d_present', 'present_cb', function ()
    if (not state.loaded) then return; end

    if (state.saveAt ~= nil) and (ashita.time.get_tick() >= state.saveAt) then
        state.saveAt = nil;
        cfglib.save();
    end

    ensure_import();

    local now = os.time();
    if (state.zone == nil) then
        local zone = current_zone();
        if (zone ~= nil) then on_zone_change(zone); end
    end

    if (state.pendingArrival) and ((ashita.time.get_tick() - state.arriveAt) >= ARRIVAL_SETTLE) then
        state.pendingArrival = nil;
        announce_zone(now);
    end

    scan_for_spawns(now);
    check_windows(now);
    paint_plates();

    if (AshitaCore:GetFontManager():GetVisible() == false)
        or (AshitaCore:GetGuiManager():GetVisible() == false)
        or (AshitaCore:GetPrimitiveManager():GetVisible() == false) then
        return;
    end
    if (interface_hidden()) then return; end

    local view = nil;
    if (config.hud.visible) then
        view = build_view();
        hud.Draw(view);
    end
    if (ui.IsOpen()) then
        view = view or build_view();
        ui.Draw(view);
    end
    -- The offer stands on its own, so it shows even with the list and window hidden.
    if (view == nil) and (state.prompt ~= nil) then view = build_view(); end
    if (view ~= nil) then hud.DrawPrompt(view); end
end);
