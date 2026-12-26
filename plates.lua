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
* A name color is an index into the client's table of 23 colors, not a color.
* These are the table's stock values, used when it cannot be found in memory. An
* addon such as namecolors can rewrite the table, so the live one is read when it can be.
--]]
M.PALETTE_SIZE = 23;

local STOCK = {
    0xC0808080, 0xC0618080, 0xC0616180, 0xC0416180, 0xC0618061, 0xC0808061,
    0xC0804141, 0xC0804180, 0xC0806141, 0xC0414141, 0xC0808080, 0xC0808080,
    0xC0617180, 0xC0592121, 0xC0592121, 0xC0592121, 0xC0806169, 0xC0494980,
    0xC0802141, 0xC0214180, 0xC0616121, 0xC0013D5A, 0xC02E4D20,
};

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

-- The client counts 0x80 as full brightness, so each channel is doubled for display.
function M.ToRGBA(argb)
    local function channel(shift)
        return math.min(1.0, (bit.band(bit.rshift(argb, shift), 0xFF) * 2) / 255);
    end
    return { channel(16), channel(8), channel(0), 1.0 };
end

-- Every slot as { index, argb }, skipping a slot that repeats an earlier color unless
-- it is the one in use, so the picker never offers the same swatch twice.
function M.Palette(current)
    local addr = table_addr();
    local out, seen = {}, {};
    for i = 0, M.PALETTE_SIZE - 1 do
        local argb = STOCK[i + 1];
        if (addr ~= 0) then
            local okRead, live = pcall(ashita.memory.read_uint32, addr + (i * 4));
            if (okRead) and (type(live) == 'number') then argb = live; end
        end
        local rgb = bit.band(argb, 0xFFFFFF);
        if (seen[rgb] == nil) or (i == current) then
            seen[rgb] = true;
            out[#out + 1] = { index = i, argb = argb };
        end
    end
    return out;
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
