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

local track = require('track');

local M = {};

--[[
* Every entity in a zone carries 23, players and monsters alike. Anything else in
* the field was put there by the client for a reason of its own.
--]]
M.DEFAULT = 23;

M.MIN_COLOR = 0;
M.MAX_COLOR = 31;

local painted = {};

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

-- wanted is the placeholder watch list, already only this zone's. A monster whose
-- color is not the untouched default is left as the client has it.
function M.Apply(entity, wanted, color)
    if (entity == nil) then return 0; end
    color = M.Clamp(color);

    for index in pairs(painted) do
        if (wanted == nil) or (wanted[index] == nil) or (painted[index] ~= color) then
            M.Release(entity, index);
        end
    end
    if (wanted == nil) or (color == M.DEFAULT) then return M.Painted(); end

    for index in pairs(wanted) do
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
