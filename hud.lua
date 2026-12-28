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
local imgui = require('imgui');
local theme = require('theme');

local M = {};

local BASE_FLAGS = bit.bor(
    ImGuiWindowFlags_NoTitleBar,
    ImGuiWindowFlags_NoScrollbar,
    ImGuiWindowFlags_NoCollapse,
    ImGuiWindowFlags_NoFocusOnAppearing,
    ImGuiWindowFlags_NoNav,
    ImGuiWindowFlags_AlwaysAutoResize
);

M.SCALE_MIN = 0.5;
M.SCALE_MAX = 3.0;

function M.ClampScale(v)
    if (type(v) ~= 'number') or (v ~= v) then return 1.0; end
    return math.max(M.SCALE_MIN, math.min(M.SCALE_MAX, v));
end

local function font_base()
    local okStyle, base = pcall(function () return imgui.GetStyle().FontSizeBase; end);
    if (okStyle) and (type(base) == 'number') and (base > 0) then return base; end
    return nil;
end

-- ImGui 1.92 dropped SetWindowFontScale, and Ashita's binding with it, so text is
-- sized by pushing the current font at a new size. Older libs keep the window scale.
-- Returns true when a font was pushed and has to be popped before End.
local function push_scale(cfg)
    local scale = M.ClampScale(cfg.hud.scale);
    if (scale == 1.0) then return false; end
    local base = font_base();
    if (base ~= nil) and (imgui.PushFont ~= nil) then
        imgui.PushFont(imgui.GetFont(), base * scale);
        return true;
    end
    if (imgui.SetWindowFontScale ~= nil) then imgui.SetWindowFontScale(scale); end
    return false;
end

local function state_tag(row)
    if (row.held) and (row.state ~= 'waiting') then return 'HOLD'; end
    if (row.state == 'up') then return 'UP'; end
    if (row.state == 'overdue') then return 'LATE'; end
    if (row.state == 'open') then
        if (not row.fixed) then return 'OPEN'; end
        return row.lottery and 'LOTTO' or 'DUE';
    end
    return nil;
end

-- Two buttons, the time they saw or the time we had. Ignored, it goes away on its own.
function M.DrawPrompt(view)
    local p = view.prompt;
    if (p == nil) then return; end
    local gui = imgui.GetIO();
    if (gui.DisplaySize.x <= 0) or (gui.DisplaySize.y <= 0) then return; end

    -- Under the list, however tall it happens to be, rather than at a guessed
    -- offset. Always rather than FirstUseEver, so it stays there as rows come and go.
    local cfg = view.cfg;
    local x = math.max(0, math.min(cfg.hud.x, gui.DisplaySize.x - 40));
    local y = math.max(0, math.min(cfg.hud.y + 40, gui.DisplaySize.y - 40));
    if (M.below ~= nil) then
        x = math.max(0, math.min(M.below.x, gui.DisplaySize.x - 40));
        y = math.max(0, math.min(M.below.y, gui.DisplaySize.y - 40));
    end

    local pushed = theme.Push();
    imgui.SetNextWindowPos({ x, y }, ImGuiCond_Always);
    imgui.SetNextWindowBgAlpha(0.75);
    if (imgui.Begin('###todlearn', nil, BASE_FLAGS)) then
        local scaled = push_scale(cfg);
        imgui.Text(p.label);
        imgui.SameLine();
        imgui.TextDisabled(('came back at %s, we had %s'):format(view.fmt(p.seen), view.fmt(p.shipped)));
        if (imgui.SmallButton('Use ' .. view.fmt(p.seen))) then view.act.AcceptLearned(); end
        imgui.SameLine();
        if (imgui.SmallButton('Keep ' .. view.fmt(p.shipped))) then view.act.DismissLearned(); end
        if (scaled) then imgui.PopFont(); end
    end
    imgui.End();
    theme.Pop(pushed);
end

function M.Draw(view)
    local cfg = view.cfg;

    local rows = {};
    for _, row in ipairs(view.rows) do
        rows[#rows + 1] = row;
        if (#rows >= cfg.hud.rows) then break; end
    end
    local tallies = {};
    for _, t in ipairs(view.tallies) do
        if (#rows + #tallies >= cfg.hud.rows) then break; end
        tallies[#tallies + 1] = t;
    end
    -- Farming rows take whatever the camps leave, so a big pull never pushes a camp off.
    local farmed = {};
    if (cfg.hud.farm) then
        for _, row in ipairs(view.farmRows) do
            if (#rows + #tallies + #farmed >= cfg.hud.rows) then break; end
            farmed[#farmed + 1] = row;
        end
    end
    if (#rows == 0) and (#tallies == 0) and (#farmed == 0) then return; end

    -- DisplaySize reads zero while minimized, and clamping against it would pin the
    -- window to a corner it never comes back from.
    local gui = imgui.GetIO();
    if (gui.DisplaySize.x <= 0) or (gui.DisplaySize.y <= 0) then return; end

    local flags = BASE_FLAGS;
    if (cfg.hud.locked) then
        flags = bit.bor(flags, ImGuiWindowFlags_NoMove, ImGuiWindowFlags_NoInputs);
    end

    -- Only the first placement. Where it sits after that is imgui.ini's business.
    local x = math.max(0, math.min(cfg.hud.x, gui.DisplaySize.x - 40));
    local y = math.max(0, math.min(cfg.hud.y, gui.DisplaySize.y - 40));

    local pushed = theme.Push();
    imgui.SetNextWindowPos({ x, y }, ImGuiCond_FirstUseEver);
    imgui.SetNextWindowBgAlpha(0.55);

    -- nil rather than a table: there is no title bar, so there is no close control.
    if (imgui.Begin('###todhud', nil, flags)) then
        local scaled = push_scale(cfg);
        local wx, wy = imgui.GetWindowPos();
        local _, wh = imgui.GetWindowSize();
        if (type(wx) == 'number') and (type(wy) == 'number') and (type(wh) == 'number') then
            M.below = { x = wx, y = wy + wh + 4 };
        end
        if (cfg.hud.showZone) and (view.zoneName ~= '') then
            imgui.TextDisabled(view.zoneName);
        end

        local function draw_row(row)
            local color = theme.StateColor(row.held and row.state ~= 'waiting' and 'held' or row.state);
            local tag = state_tag(row);
            if (tag ~= nil) then
                imgui.TextColored(color, tag);
            else
                imgui.TextColored(color, view.fmt(row.remaining));
            end
            imgui.SameLine();
            imgui.Text(row.label);
            if (row.note ~= nil) then
                imgui.SameLine();
                theme.Note(row.note);
            elseif (row.detail ~= nil) then
                imgui.SameLine();
                imgui.TextDisabled(row.detail);
            end
        end

        for _, row in ipairs(rows) do
            imgui.PushID(row.key);
            draw_row(row);
            imgui.PopID();
        end
        for _, t in ipairs(tallies) do
            imgui.PushID('tally-' .. t.key);
            imgui.TextColored(theme.StateColor('tally'), ('%d/%d'):format(t.count, t.pops));
            imgui.SameLine();
            imgui.Text(t.label);
            imgui.PopID();
        end
        for _, row in ipairs(farmed) do
            imgui.PushID(row.key);
            draw_row(row);
            imgui.PopID();
        end
        if (scaled) then imgui.PopFont(); end
    end
    imgui.End();
    theme.Pop(pushed);
end

return M;
