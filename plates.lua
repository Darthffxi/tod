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
local track = require('track');

local M = {};

--[[
* Every entity in a zone carries 23, players and monsters alike. Anything else in
* the field was put there by the client for a reason of its own.
--]]
M.DEFAULT = 23;

M.MIN_COLOR = 0;
M.MAX_COLOR = 22;

local painted = {};

--[[
* A name color is an index into the client's table of 23 colors, not a color, and
* every stock entry is muted. So each kind of plate borrows one table slot and the
* chosen color is written into it, the way atom0s's namecolors addon edits the
* table. The originals go back on unload.
*
* 14 and 15 repeat 13's dark red, special name colors ordinary play never shows.
* stock is the nearest untouched slot, used when the table cannot be found.
--]]
M.VIVID = {
    { key = 'red',     name = 'Red',     rgb = 0xFF2020, stock = 6 },
    { key = 'orange',  name = 'Orange',  rgb = 0xFF8C00, stock = 8 },
    { key = 'yellow',  name = 'Yellow',  rgb = 0xFFFF00, stock = 5 },
    { key = 'lime',    name = 'Lime',    rgb = 0x40FF40, stock = 4 },
    { key = 'cyan',    name = 'Cyan',    rgb = 0x00FFFF, stock = 1 },
    { key = 'blue',    name = 'Blue',    rgb = 0x3080FF, stock = 19 },
    { key = 'magenta', name = 'Magenta', rgb = 0xFF30FF, stock = 7 },
    { key = 'white',   name = 'White',   rgb = 0xFFFFFF, stock = 0 },
};

M.SLOTS = { placeholder = 14, farm = 15 };

local byKey = {};
for _, v in ipairs(M.VIVID) do byKey[v.key] = v; end

function M.ValidVivid(key, fallback)
    if (byKey[key] ~= nil) then return key; end
    return fallback;
end

function M.RGBA(rgb)
    return { bit.band(bit.rshift(rgb, 16), 0xFF) / 255, bit.band(bit.rshift(rgb, 8), 0xFF) / 255,
             bit.band(rgb, 0xFF) / 255, 1.0 };
end

-- The client counts 0x80 as full brightness, so each channel is halved on the way in.
-- The alpha byte matches the stock entries.
function M.ToTable(rgb)
    local function half(shift)
        return math.floor((bit.band(bit.rshift(rgb, shift), 0xFF) * 128 / 255) + 0.5);
    end
    return 0xC0000000 + (half(16) * 0x10000) + (half(8) * 0x100) + half(0);
end

-- The signature is the one atom0s's namecolors addon uses for the same table.
local tablePtr = nil;

local function table_addr()
    if (tablePtr == nil) then
        local okFind, ptr = pcall(ashita.memory.find, 0, 0, 'B917000000B880808080BF', 0x0B, 0);
        tablePtr = (okFind) and (type(ptr) == 'number') and ptr or 0;
    end
    if (tablePtr == 0) then return 0; end
    local okRead, addr = pcall(ashita.memory.read_uint32, tablePtr);
    if (not okRead) or (type(addr) ~= 'number') then return 0; end
    return addr;
end

local original = {};

-- The slot index to paint with for this kind of plate, after making sure the slot
-- holds the chosen color. Without the table, the nearest stock slot stands in.
function M.SlotFor(kind, key)
    local v = byKey[key] or M.VIVID[1];
    local slot = M.SLOTS[kind];
    local addr = table_addr();
    if (slot == nil) or (addr == 0) then return v.stock; end

    local at = addr + (slot * 4);
    local okRead, have = pcall(ashita.memory.read_uint32, at);
    if (not okRead) or (type(have) ~= 'number') then return v.stock; end
    if (original[slot] == nil) then original[slot] = have; end
    local want = M.ToTable(v.rgb);
    if (have ~= want) then pcall(ashita.memory.write_uint32, at, want); end
    return slot;
end

function M.RestoreSlot(kind)
    local slot = M.SLOTS[kind];
    if (slot == nil) or (original[slot] == nil) then return; end
    local addr = table_addr();
    if (addr ~= 0) then pcall(ashita.memory.write_uint32, addr + (slot * 4), original[slot]); end
    original[slot] = nil;
end

function M.RestoreAll()
    for kind in pairs(M.SLOTS) do M.RestoreSlot(kind); end
end

function M.Clamp(color)
    if (type(color) ~= 'number') or (color ~= color) then return M.DEFAULT; end
    color = math.floor(color);
    if (color < M.MIN_COLOR) then return M.MIN_COLOR; end
    if (color > M.MAX_COLOR) then return M.MAX_COLOR; end
    return color;
end

local function read(entity, index)
    local okRead, value = pcall(entity.GetNameColor, entity, index);
    if (not okRead) or (type(value) ~= 'number') then return nil; end
    return value;
end

-- Status 0 is standing there; anything else is fighting, dead or in an event. The low
-- word of the claim field is the server id of whoever holds it, so nonzero is taken.
function M.Eligible(entity, index)
    if (entity == nil) or (not track.ValidIndex(index)) then return false; end
    if (track.EntityName(entity, index) == nil) then return false; end
    if (not track.IsMob(entity, index)) then return false; end
    if (not track.IsAlive(entity, index)) then return false; end

    local okStatus, status = pcall(entity.GetStatus, entity, index);
    if (not okStatus) or (status ~= 0) then return false; end

    local okClaim, claim = pcall(entity.GetClaimStatus, entity, index);
    if (not okClaim) or (type(claim) ~= 'number') or (claim ~= 0) then return false; end

    return true;
end

-- Only when the field still holds what we wrote: the client takes it over the moment
-- a monster is claimed.
function M.Release(entity, index)
    local was = painted[index];
    painted[index] = nil;
    if (was == nil) or (entity == nil) then return false; end
    if (read(entity, index) ~= was) then return false; end
    pcall(entity.SetNameColor, entity, index, M.DEFAULT);
    return true;
end

function M.ReleaseAll(entity)
    for index in pairs(painted) do M.Release(entity, index); end
    painted = {};
end

-- Zoning hands the same indices to different monsters, so writing here would recolor
-- whatever moved into the slot.
function M.Forget()
    painted = {};
end

function M.Painted()
    local n = 0;
    for _ in pairs(painted) do n = n + 1; end
    return n;
end

function M.IsPainted(index)
    return painted[index] ~= nil;
end

-- wanted maps an entity index to the color it should wear, already only this zone's.
-- A monster whose color is not the untouched default is left as the client has it.
function M.Apply(entity, wanted)
    if (entity == nil) then return 0; end

    for index in pairs(painted) do
        if (wanted == nil) or (wanted[index] == nil) or (painted[index] ~= M.Clamp(wanted[index])) then
            M.Release(entity, index);
        end
    end
    if (wanted == nil) then return M.Painted(); end

    for index, want in pairs(wanted) do
        local color = M.Clamp(want);
        if (painted[index] == nil) and M.Eligible(entity, index) then
            if (read(entity, index) == M.DEFAULT) then
                pcall(entity.SetNameColor, entity, index, color);
                painted[index] = color;
            end
        elseif (painted[index] ~= nil) and (not M.Eligible(entity, index)) then
            M.Release(entity, index);
        end
    end

    return M.Painted();
end

return M;
