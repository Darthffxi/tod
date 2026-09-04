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

local M = {};

M.WAITING = 'waiting';
M.OPEN    = 'open';
M.OVERDUE = 'overdue';
M.UP      = 'up';

M.PLACEHOLDER = 'ph';
M.NOTORIOUS   = 'nm';

-- An entity seen this recently still counts as up. One zone tick is well inside it.
M.SEEN_GRACE = 6;

-- A window this far past its close is nobody's camp any more and is dropped on restore.
M.STALE_AFTER = 86400;

-- Nothing is dropped early: the player drops a row, and the addon only lets go a day
-- past due.
M.MAX_WINDOW = 604800;

local function isNumber(v)
    -- nan fails every comparison, so it has to be tested against itself.
    return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge;
end

M.IsNumber = isNumber;

local function clampWindow(min, max)
    if (not isNumber(min)) or (min < 0) then min = 0; end
    if (not isNumber(max)) or (max < min) then max = min; end
    if (min > M.MAX_WINDOW) then min = M.MAX_WINDOW; end
    if (max > M.MAX_WINDOW) then max = M.MAX_WINDOW; end
    return math.floor(min), math.floor(max);
end

M.ClampWindow = clampWindow;

-- A timer record: killedAt is epoch seconds of the kill it counts from, min and max
-- are seconds from there to the earliest and latest respawn, and seenAt is when the
-- mob was last on the entity table.
function M.KindOf(rec)
    if (rec.kind == M.PLACEHOLDER) or (rec.kind == M.NOTORIOUS) then return rec.kind; end
    if (type(rec.key) == 'string') and (rec.key:find('#', 1, true)) then return M.PLACEHOLDER; end
    return M.NOTORIOUS;
end

function M.New(spec, now)
    local min, max = clampWindow(spec.min, spec.max);
    return {
        key      = spec.key,
        label    = spec.label or spec.key,
        zone     = spec.zone,
        kind     = (spec.kind == M.PLACEHOLDER) and M.PLACEHOLDER or M.NOTORIOUS,
        killedAt = now,
        min      = min,
        max      = max,
        kills    = spec.kills or 0,
        lottery  = spec.lottery == true,
        seenAt   = nil,
    };
end

-- How long a timer stays on screen once there is nothing left to count.
function M.Expired(rec, now)
    if (rec.seenAt ~= nil) and ((now - rec.seenAt) <= M.SEEN_GRACE) then
        return false;
    end
    return M.Elapsed(rec, now) > (rec.max + M.STALE_AFTER);
end

function M.IsFixed(rec)
    return rec.max <= rec.min;
end

function M.Elapsed(rec, now)
    -- A clock moved backwards would otherwise read as a window that opened long ago.
    local elapsed = now - rec.killedAt;
    if (elapsed < 0) then return 0; end
    return elapsed;
end

function M.State(rec, now)
    if (rec.seenAt ~= nil) and ((now - rec.seenAt) <= M.SEEN_GRACE) then
        return M.UP;
    end

    local elapsed = M.Elapsed(rec, now);
    if (elapsed < rec.min) then
        return M.WAITING;
    end

    -- A fixed respawn has no window to be late for. It is simply out.
    if (M.IsFixed(rec)) then
        return M.OPEN;
    end

    if (elapsed <= rec.max) then
        return M.OPEN;
    end
    return M.OVERDUE;
end

-- Seconds until the window opens. Zero once it has.
function M.Remaining(rec, now)
    local left = rec.min - M.Elapsed(rec, now);
    if (left < 0) then return 0; end
    return left;
end

-- How far through min to max, 0 to 1. nil for a fixed respawn, which has no span.
function M.Progress(rec, now)
    if (M.IsFixed(rec)) then return nil; end
    local elapsed = M.Elapsed(rec, now);
    if (elapsed <= rec.min) then return 0; end
    if (elapsed >= rec.max) then return 1; end
    return (elapsed - rec.min) / (rec.max - rec.min);
end

function M.Kill(rec, now)
    rec.killedAt = now;
    rec.kills = (rec.kills or 0) + 1;
    rec.seenAt = nil;
end

function M.Reset(rec, now)
    rec.killedAt = now;
    rec.seenAt = nil;
end

function M.MarkSeen(rec, now)
    rec.seenAt = now;
end

local ORDER = { up = 0, open = 1, overdue = 2, waiting = 3 };

-- Whatever needs attention first: on screen now, then in window, then late, then counting.
function M.Sort(list, now)
    local out = {};
    for i = 1, #list do out[i] = list[i]; end
    table.sort(out, function (a, b)
        local sa, sb = M.State(a, now), M.State(b, now);
        if (sa ~= sb) then
            return (ORDER[sa] or 9) < (ORDER[sb] or 9);
        end
        local ra, rb = M.Remaining(a, now), M.Remaining(b, now);
        if (ra ~= rb) then return ra < rb; end
        return tostring(a.label) < tostring(b.label);
    end);
    return out;
end

function M.FormatClock(seconds)
    if (not isNumber(seconds)) then return '--:--:--'; end
    local s = math.floor(seconds);
    if (s < 0) then s = 0; end
    local h = math.floor(s / 3600);
    local m = math.floor((s % 3600) / 60);
    return string.format('%02d:%02d:%02d', h, m, s % 60);
end

-- The camps a placeholder is shared between, as a list of their keys, or nothing.
function M.CleanShared(raw)
    if (type(raw) ~= 'table') then return nil; end
    local out = {};
    for _, k in ipairs(raw) do
        if (type(k) == 'string') and (k ~= '') then out[#out + 1] = k; end
    end
    if (#out < 2) then return nil; end
    return out;
end

function M.Serialize(list)
    local out = {};
    for i = 1, #list do
        local rec = list[i];
        out[i] = {
            key      = rec.key,
            label    = rec.label,
            zone     = rec.zone,
            kind     = rec.kind,
            killedAt = rec.killedAt,
            min      = rec.min,
            max      = rec.max,
            kills    = rec.kills or 0,
            shared   = rec.shared,
        };
    end
    return out;
end

-- Every field is re-checked rather than trusted: the settings library writes whatever
-- was in memory, a nan included, which fails both halves of a range test.
function M.Restore(raw, now)
    local out = {};
    local dropped = 0;
    if (type(raw) ~= 'table') then return out, 0; end

    local seen = {};
    for _, rec in pairs(raw) do
        local ok = type(rec) == 'table'
            and type(rec.key) == 'string' and rec.key ~= ''
            and isNumber(rec.killedAt)
            and seen[rec.key] == nil;

        if (ok) then
            local min, max = clampWindow(rec.min, rec.max);
            local candidate = {
                key      = rec.key,
                label    = type(rec.label) == 'string' and rec.label or rec.key,
                zone     = isNumber(rec.zone) and math.floor(rec.zone) or nil,
                -- A file written before kind existed still says which it is: a
                -- placeholder key carries the entity index after a hash.
                kind     = M.KindOf(rec),
                killedAt = isNumber(rec.killedAt) and math.floor(rec.killedAt) or 0,
                min      = min,
                max      = max,
                kills    = isNumber(rec.kills) and math.floor(rec.kills) or 0,
                seenAt   = nil,
                shared   = M.CleanShared(rec.shared),
            };
            -- A kill in the future means the clock moved, not that the mob is early.
            if ((now - candidate.killedAt) < 0) or M.Expired(candidate, now) then
                ok = false;
            else
                seen[rec.key] = true;
                out[#out + 1] = candidate;
            end
        end

        if (not ok) then dropped = dropped + 1; end
    end

    return out, dropped;
end

function M.Find(list, key)
    for i = 1, #list do
        if (list[i].key == key) then return list[i], i; end
    end
    return nil, nil;
end

function M.Remove(list, key)
    local _, index = M.Find(list, key);
    if (index == nil) then return false; end
    table.remove(list, index);
    return true;
end

return M;
