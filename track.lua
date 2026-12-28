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

local bit = require('bit');

local M = {};

M.BATTLE_MESSAGE = 0x0029;
M.ZONE_IN        = 0x000A;
M.ZONE_OUT       = 0x000B;

-- Every message id the client uses for "it fell to the ground".
local DEATH_MESSAGES = { [6] = true, [20] = true, [97] = true, [113] = true,
                         [406] = true, [605] = true, [646] = true };

M.MAX_INDEX = 2303;

-- 0x14 actor index, 0x16 target index, 0x18 message id.
local BATTLE_MIN_SIZE = 0x1A;
local ZONE_ID_OFFSET = 0x30;
local ZONE_MIN_SIZE = ZONE_ID_OFFSET + 2;

-- Spawn flag bits for the two kinds that are never a camp target.
local SPAWN_PLAYER = 0x0001;
local SPAWN_NPC    = 0x0002;

M.SCAN_INTERVAL = 1000;

function M.IsNumber(v)
    return type(v) == 'number' and v == v;
end

local function u16(unpack, data, offset)
    local okRead, value = pcall(unpack, 'I2', data, offset + 1);
    if (not okRead) or (type(value) ~= 'number') then return nil; end
    return value;
end

function M.ValidIndex(index)
    return type(index) == 'number' and index == index
        and index >= 0 and index <= M.MAX_INDEX and index % 1 == 0;
end

-- The server's id for a zone entity is the zone above the slot. Slots from 0x700 up
-- are spawned on demand and sit 0x100 higher in that id.
local SERVER_ID_BASE = 0x1000000;
local DYNAMIC_START = 0x700;

function M.ServerId(zone, index)
    local slot = (index >= DYNAMIC_START) and (index + 0x100) or index;
    return SERVER_ID_BASE + ((zone or 0) * 0x1000) + slot;
end

-- The last three digits of the server id, the way other addons show a mob's id.
function M.ShortId(zone, index)
    return ('%03d'):format(M.ServerId(zone, index) % 1000);
end

-- Reads a typed id back into slots of this zone. Three digits can name two slots,
-- since a zone holds more than a thousand, so every match comes back.
function M.ParseId(text, zone)
    if (type(text) ~= 'string') or (not M.IsNumber(zone)) then return {}; end
    local typed = text:gsub('%s', '');
    if (typed == '') or (typed:find('%D') ~= nil) then return {}; end
    local n = tonumber(typed);

    if (n >= SERVER_ID_BASE) then
        if (math.floor((n - SERVER_ID_BASE) / 0x1000) ~= zone) then return {}; end
        local slot = n % 0x1000;
        local index = (slot >= 0x800) and (slot - 0x100) or slot;
        if (slot >= DYNAMIC_START) and (slot < 0x800) then return {}; end
        if (index > 0) and M.ValidIndex(index) then return { index }; end
        return {};
    end

    if (#typed > 3) then return {}; end
    local out = {};
    local first = (n - (M.ServerId(zone, 0) % 1000)) % 1000;
    for index = first, 1023, 1000 do
        if (index > 0) then out[#out + 1] = index; end
    end
    return out;
end

-- e.data is a fixed 512 byte buffer and e.size is how much of it this packet used, so
-- a short packet would read against the previous packet's leftovers.
function M.ReadDeath(e, unpack)
    if (e == nil) or (e.data == nil) then return nil; end
    if (type(e.size) ~= 'number') or (e.size < BATTLE_MIN_SIZE) then return nil; end

    local message = u16(unpack, e.data, 0x18);
    if (message == nil) or (not DEATH_MESSAGES[message]) then return nil; end

    local index = u16(unpack, e.data, 0x16);
    if (not M.ValidIndex(index)) then return nil; end

    return index, message;
end

function M.ReadZone(e, unpack)
    if (e == nil) or (e.data == nil) then return nil; end
    if (type(e.size) ~= 'number') or (e.size < ZONE_MIN_SIZE) then return nil; end

    local zone = u16(unpack, e.data, ZONE_ID_OFFSET);
    if (type(zone) ~= 'number') or (zone < 0) or (zone > 65535) then return nil; end
    return zone;
end

-- A Mog House reports its city's zone id, so anything stored per zone has to separate
-- the two or a camp list follows the player indoors.
function M.ZoneKey(zone, inMogHouse)
    if (not M.IsNumber(zone)) then return nil; end
    if (inMogHouse) then return zone + 10000; end
    return zone;
end

-- The entity array is a raw array with null pointers in the middle, so a name that
-- comes back nil or empty is an unloaded slot rather than the end of the list.
function M.EntityName(entity, index)
    if (entity == nil) or (not M.ValidIndex(index)) then return nil; end
    local okRead, name = pcall(entity.GetName, entity, index);
    if (not okRead) or (type(name) ~= 'string') or (name == '') then return nil; end
    return name;
end

function M.IsMob(entity, index)
    if (entity == nil) or (not M.ValidIndex(index)) then return false; end
    local okRead, flags = pcall(entity.GetSpawnFlags, entity, index);
    if (not okRead) or (type(flags) ~= 'number') then return false; end
    if (bit.band(flags, SPAWN_PLAYER) ~= 0) then return false; end
    if (bit.band(flags, SPAWN_NPC) ~= 0) then return false; end
    return flags ~= 0;
end

function M.IsAlive(entity, index)
    if (entity == nil) or (not M.ValidIndex(index)) then return false; end
    local okRead, hp = pcall(entity.GetHPPercent, entity, index);
    if (not okRead) or (type(hp) ~= 'number') then return false; end
    return hp > 0;
end

-- 0 to 1023 is static zone entities and 1792 to 2303 is everything that spawns.
-- Nothing between them is ever a mob.
function M.ScanNames(entity, wanted, onFound)
    if (entity == nil) or (wanted == nil) then return 0; end

    local found = 0;
    local ranges = { { 0, 1023 }, { 1792, M.MAX_INDEX } };
    for _, range in ipairs(ranges) do
        for index = range[1], range[2] do
            local name = M.EntityName(entity, index);
            if (name ~= nil) then
                local key = wanted[name:upper()];
                if (key ~= nil) and M.IsAlive(entity, index) then
                    found = found + 1;
                    onFound(key, index, name);
                end
            end
        end
    end
    return found;
end

-- Slot 0 is the main target and slot 1 is the subtarget the game is currently asking about.
function M.TargetIndex(target)
    if (target == nil) then return nil; end

    local slot = 0;
    local okSub, sub = pcall(target.GetIsSubTargetActive, target);
    if (okSub) and (sub ~= nil) and (sub ~= false) and (sub ~= 0) then slot = 1; end

    local okRead, index = pcall(target.GetTargetIndex, target, slot);
    if (okRead) and M.ValidIndex(index) and (index > 0) then return index; end
    return nil;
end

return M;
