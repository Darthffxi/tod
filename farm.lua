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
--]]

local timers = require('timers');
local track = require('track');

local M = {};

M.MAX = 300;
M.DEFAULT_RESPAWN = 300;

-- 0 to 1023 is the zone's own spawns, the only slots that always hold the same mob.
-- Pets and trusts cycle through the rest, so a bulk add never reaches past it.
M.STATIC_MAX = 1023;

-- A farmed mob is one entity slot in one zone. Ten Goblin Thugs are ten of these,
-- each on its own clock, so the key is the slot and never the name.
function M.Key(zone, index)
    return ('farm:%d#%03X'):format(zone, index);
end

function M.Label(e)
    return ('%s %s'):format(e.name, track.ShortId(e.zone, e.index));
end

M.NOTE_MAX = 48;

function M.CleanNote(note)
    if (type(note) ~= 'string') then return nil; end
    note = note:gsub('%c', ' '):gsub('^%s+', ''):gsub('%s+$', '');
    if (#note > M.NOTE_MAX) then note = note:sub(1, M.NOTE_MAX); end
    if (note == '') then return nil; end
    return note;
end

function M.GroupKey(zone, name)
    return ('%d:%s'):format(zone, name:upper());
end

function M.SameName(a, b)
    return (type(a) == 'string') and (type(b) == 'string') and (a:upper() == b:upper());
end

function M.Find(list, zone, index)
    for i, e in ipairs(list) do
        if (e.zone == zone) and (e.index == index) then return e, i; end
    end
    return nil, nil;
end

-- The settings file is rewritten from memory, so every field is checked on the way in.
function M.Clean(raw)
    local out, seen = {}, {};
    if (type(raw) ~= 'table') then return out, false; end
    local changed = false;
    for _, e in ipairs(raw) do
        local ok = (type(e) == 'table') and timers.IsNumber(e.zone) and track.ValidIndex(e.index)
            and (type(e.name) == 'string') and (e.name ~= '');
        if (ok) then
            local key = M.Key(math.floor(e.zone), e.index);
            if (seen[key] == nil) and (#out < M.MAX) then
                seen[key] = true;
                local min, max = timers.ClampWindow(e.min, e.max);
                if (min <= 0) then min, max = M.DEFAULT_RESPAWN, math.max(max, M.DEFAULT_RESPAWN); end
                out[#out + 1] = { zone = math.floor(e.zone), index = e.index, name = e.name, min = min, max = max,
                                  off = (e.off == true) or nil, note = M.CleanNote(e.note) };
            else
                changed = true;
            end
        else
            changed = true;
        end
    end
    return out, changed;
end

-- Every loaded mob slot carrying this name. A slot keeps its last name after the mob
-- dies, so the ones lying dead nearby are found too.
function M.ScanNamed(entity, name)
    local out = {};
    if (entity == nil) or (type(name) ~= 'string') or (name == '') then return out; end
    for index = 1, M.STATIC_MAX do
        local seen = track.EntityName(entity, index);
        if (seen ~= nil) and M.SameName(seen, name) and track.IsMob(entity, index) then
            out[#out + 1] = index;
        end
    end
    return out;
end

return M;
