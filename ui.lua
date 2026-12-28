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
local hud = require('hud');
local imgui = require('imgui');
local theme = require('theme');

local M = {};

local function hms()
    return { h = { 0 }, m = { 0 }, s = { 0 } };
end

M.S = {
    open      = { false },
    search    = { '' },
    thisZone  = { true },
    newName   = { '' },
    newZone   = nil,
    newFrom   = hms(),
    newTo     = hms(),
    phCamp    = nil,
    newTarget = nil,
    addNote   = nil,
    editKey   = nil,
    editLoaded = nil,
    editFrom  = hms(),
    editTo    = hms(),
    editPhNew = hms(),
    editPhId  = { '' },
    editH     = 0,
    editCntId = { '' },
    newPhId   = { '' },
    editPops  = { 0 },
    editNote  = nil,
    phBuf     = {},
    rows      = { 8 },
    scale     = { 1.0 },
    farmZone  = { true },
    farmName  = { '' },
    farmId    = { '' },
    farmFrom  = { h = { 0 }, m = { 5 }, s = { 0 } },
    farmTo    = { h = { 0 }, m = { 5 }, s = { 0 } },
    farmEdit  = nil,
    farmEditLoaded = nil,
    farmEditFrom = hms(),
    farmEditTo = hms(),
    farmEditH = 0,
    farmFootH = 200,
    farmNote  = nil,
    farmTag   = { '' },
    tagKey    = nil,
    tagText   = { '' },
};

local NAME_MAX = 64;
local ID_MAX = 12;
local SEARCH_MAX = 48;
local NUM_WIDTH = 46;
local MAX_HOURS = 168;

-- Height of everything under the mob list, so the list takes what is left and the
-- controls stay on screen at any window height.
local MOBS_FOOTER = 276;

-- The list never shrinks past this, however tall the open editor is.
local MOBS_MIN = 90;

local STATE_HELP = table.concat({
    'WAIT    counting down',
    'OPEN    inside its window',
    'DUE     out now',
    'LOTTO   kill placeholders to pop it',
    'HOLD    on its lockout, placeholders do nothing',
    'LATE    past its window',
    'UP      on screen',
    'COUNT   kills toward a pop',
}, '\n');

local FARM_HELP = table.concat({
    'One row per mob ID, so mobs sharing a name each keep their own clock.',
    'A kill starts it. Start is for a kill you missed.',
    'Untick a mob while someone else is killing it, so its kills start nothing.',
    '',
    'WAIT    counting down',
    'OPEN    inside its window',
    'DUE     respawned',
    'LATE    past its window',
    'UP      on screen',
    'IDLE    no kill yet',
    'OFF     switched off, kills ignored',
}, '\n');

function M.Toggle()
    M.S.open[1] = not M.S.open[1];
end

function M.IsOpen()
    return M.S.open[1];
end

local function load_hms(t, seconds)
    seconds = math.max(0, math.floor(seconds or 0));
    t.h[1] = math.floor(seconds / 3600);
    t.m[1] = math.floor((seconds % 3600) / 60);
    t.s[1] = seconds % 60;
end

local function read_hms(t)
    return (t.h[1] * 3600) + (t.m[1] * 60) + t.s[1];
end

local function hms_input(id, label, t)
    local touched = false;

    local function box(unit, buf, cap)
        imgui.PushItemWidth(NUM_WIDTH);
        if (imgui.InputInt(unit .. '##' .. unit .. id, buf, 0, 0)) then
            if (buf[1] < 0) then buf[1] = 0; end
            if (buf[1] > cap) then buf[1] = cap; end
            touched = true;
        end
        imgui.PopItemWidth();
        imgui.SameLine();
    end

    box('h', t.h, MAX_HOURS);
    box('m', t.m, 59);
    box('s', t.s, 59);
    imgui.TextDisabled(label);
    return touched;
end

-- A button row sitting straight under a list or an input field reads as part of it.
local function button_gap()
    imgui.Dummy({ 0, 5 });
end

-- BeginCombo and Selectable, never the array taking Combo overload: through Ashita's
-- binding that one renders empty rows and flickering memory.
local function zone_picker(view)
    local list = view.act.ZoneList();
    local shown = 'Pick a zone';
    for _, z in ipairs(list) do
        if (z.id == M.S.newZone) then shown = z.name; end
    end

    imgui.PushItemWidth(200);
    if (imgui.BeginCombo('##cbzone', shown)) then
        for _, z in ipairs(list) do
            imgui.PushID(z.id);
            if (imgui.Selectable(z.name, z.id == M.S.newZone)) then
                M.S.newZone = z.id;
                M.S.phCamp = nil;
            end
            imgui.PopID();
        end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
    imgui.SameLine();
    if (imgui.SmallButton('Here')) then M.S.newZone = view.zone; M.S.phCamp = nil; end
end

local function camp_picker(view)
    local shown = 'pick a camp';
    for _, mob in ipairs(view.mobs) do
        if (mob.key == M.S.phCamp) then shown = mob.name; end
    end

    imgui.PushItemWidth(140);
    if (imgui.BeginCombo('##cbphcamp', shown)) then
        for _, mob in ipairs(view.mobs) do
            if (mob.zone == M.S.newZone) then
                imgui.PushID(mob.key);
                if (imgui.Selectable(mob.name, mob.key == M.S.phCamp)) then M.S.phCamp = mob.key; end
                imgui.PopID();
            end
        end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
end

local function state_label(row)
    -- Its monster is on a lockout, so nothing it does matters until that runs out.
    if (row.held) and (row.state ~= 'waiting') then return 'HOLD'; end
    if (row.state == 'up') then return 'UP'; end
    if (row.state == 'overdue') then return 'LATE'; end
    if (row.state == 'open') then
        if (not row.fixed) then return 'OPEN'; end
        return row.lottery and 'LOTTO' or 'DUE';
    end
    return 'WAIT';
end

local function draw_camp(view)
    if (#view.rows == 0) and (#view.tallies == 0) then
        if (view.elsewhere > 0) then
            theme.Hint(('Nothing running here. %d in other zones, on the Settings tab.'):format(view.elsewhere));
        else
            theme.Hint('Nothing running. Track a camp on the Mobs tab, then kill something.');
        end
        return;
    end

    theme.Mark(STATE_HELP);
    imgui.SameLine();
    local count = ('%d running'):format(#view.rows);
    if (view.elsewhere > 0) then count = count .. (', %d elsewhere'):format(view.elsewhere); end
    imgui.TextDisabled(count);

    -- Reserved space at the bottom, so the buttons under this stay reachable however
    -- many timers are running.
    if (imgui.BeginChild('cbcamp', { 0, -40 }, ImGuiChildFlags_Borders)) then
        if (imgui.BeginTable('cbrows', 5, ImGuiTableFlags_SizingStretchProp)) then
            for _, row in ipairs(view.rows) do
                imgui.PushID(row.key);
                imgui.TableNextColumn();
                imgui.TextColored(theme.StateColor(row.held and row.state ~= 'waiting' and 'held' or row.state), state_label(row));

                imgui.TableNextColumn();
                imgui.Text(row.label);
                -- The count sits against the placeholder's name rather than the
                -- monster's, so it can never read as having killed the monster.
                if (row.detail ~= nil) then
                    imgui.SameLine();
                    imgui.TextDisabled(row.detail);
                end

                imgui.TableNextColumn();
                if (row.state == 'waiting') then
                    imgui.Text(view.fmt(row.remaining));
                else
                    imgui.Text(view.fmt(row.elapsed));
                end

                imgui.TableNextColumn();
                if (row.progress ~= nil) and (row.state ~= 'waiting') then
                    imgui.ProgressBar(row.progress, { -1, 12 }, '');
                elseif (row.kills > 0) then
                    imgui.TextDisabled(('x%d'):format(row.kills));
                else
                    imgui.TextDisabled('');
                end

                imgui.TableNextColumn();
                if (imgui.SmallButton('Reset')) then view.act.Reset(row.key); end
                imgui.SameLine();
                if (imgui.SmallButton('Drop')) then view.act.Drop(row.key); end
                imgui.PopID();
            end
            for _, t in ipairs(view.tallies) do
                imgui.PushID('tally-' .. t.key);
                imgui.TableNextColumn();
                imgui.TextColored(theme.StateColor('tally'), 'COUNT');
                imgui.TableNextColumn();
                imgui.Text(t.label);
                imgui.TableNextColumn();
                imgui.Text(('%d/%d'):format(t.count, t.pops));
                imgui.TableNextColumn();
                imgui.ProgressBar(t.count / t.pops, { -1, 12 }, '');
                imgui.TableNextColumn();
                if (imgui.SmallButton('Reset')) then view.act.ResetTally(t.key); end
                imgui.PopID();
            end
            imgui.EndTable();
        end
    end
    -- EndChild runs even when BeginChild returned false, or the stack unbalances.
    imgui.EndChild();

    button_gap();
    if (imgui.SmallButton('Clear all')) then view.act.DropAll(); end
end

-- Typing an ID is how a removed placeholder comes back, or one that is not in front
-- of you. Targeting is the shortcut, never the only route.
local function with_id(view, buf, add)
    local index, why = view.act.ResolveId(buf[1]);
    if (index == nil) then return false, why; end
    return add(index);
end

local function id_input(id, buf)
    imgui.PushID('id' .. id);
    imgui.PushItemWidth(NUM_WIDTH);
    imgui.InputTextWithHint('', 'ID', buf, ID_MAX);
    imgui.PopItemWidth();
    imgui.PopID();
end

local function index_label(view, mob, index)
    imgui.Text(view.act.ShortId(mob.zone, index));
    local name = (mob.zone == view.zone) and view.act.NameAt(index) or nil;
    if (name ~= nil) then
        imgui.SameLine();
        imgui.TextDisabled(name);
    end
end

-- The seconds box is fed from the view every frame and saved on every change, so
-- there is nothing to save or cancel; the row is always what the addon believes.
local function ph_row(view, mob, p)
    imgui.PushID(p.index);
    index_label(view, mob, p.index);
    imgui.SameLine();

    local t = M.S.phBuf[p.index];
    if (t == nil) then t = hms(); M.S.phBuf[p.index] = t; end
    load_hms(t, p.secs);

    if (hms_input('ph' .. p.index, '', t)) then
        view.act.SetPlaceholderRespawn(mob.key, p.index, read_hms(t));
    end
    imgui.SameLine();
    imgui.TextDisabled((p.changed and '*' or '') .. (p.added and ' added' or ''));
    imgui.SameLine();
    if (imgui.SmallButton('Remove')) then view.act.DropPlaceholder(mob.key, p.index); end
    imgui.PopID();
end

local function draw_editor(view, mob)
    if (M.S.editLoaded ~= mob.key) then
        M.S.editLoaded = mob.key;
        load_hms(M.S.editFrom, mob.min or 0);
        load_hms(M.S.editTo, mob.max or mob.min or 0);
        load_hms(M.S.editPhNew, 300);
        M.S.editNote = nil;
    end

    theme.Mark('Time from kill to respawn.\nSame in both means an exact respawn.');
    imgui.SameLine();
    imgui.TextDisabled('h m s');
    hms_input('emin', 'Earliest', M.S.editFrom);
    hms_input('emax', 'Latest', M.S.editTo);
    if (imgui.SmallButton('Save window')) then view.act.SetWindow(mob.key, read_hms(M.S.editFrom), read_hms(M.S.editTo)); end

    imgui.Spacing();
    imgui.Text('Placeholders');
    imgui.SameLine();
    theme.Mark('One spot in the zone, with its own respawn.');
    for _, p in ipairs(mob.ph) do ph_row(view, mob, p); end
    hms_input('newph', '', M.S.editPhNew);
    imgui.SameLine();
    id_input('newph', M.S.editPhId);
    imgui.SameLine();
    if (imgui.SmallButton('Add')) then
        local done, why = with_id(view, M.S.editPhId, function (i) return view.act.AddPlaceholder(mob.key, i, read_hms(M.S.editPhNew)); end);
        M.S.editNote = (not done) and why or nil;
        if (done) then M.S.editPhId[1] = ''; end
    end
    imgui.SameLine();
    if (imgui.SmallButton('Add my target')) then
        local _, index = view.act.TargetName();
        local done, why = view.act.AddPlaceholder(mob.key, index, read_hms(M.S.editPhNew));
        M.S.editNote = (not done) and why or nil;
    end

    imgui.Spacing();
    M.S.editPops[1] = mob.pops or 0;
    imgui.PushItemWidth(NUM_WIDTH);
    if (imgui.InputInt('##pops', M.S.editPops, 0, 0)) then view.act.SetPops(mob.key, M.S.editPops[1]); end
    imgui.PopItemWidth();
    imgui.SameLine();
    imgui.Text('Kills to pop');
    imgui.SameLine();
    theme.Mark('Some camps pop after a set number of kills.\nZero means this one does not.');
    if (mob.pops ~= nil) then
        for _, index in ipairs(mob.counts) do
            imgui.PushID('cnt' .. index);
            index_label(view, mob, index);
            imgui.SameLine();
            if (imgui.SmallButton('Remove')) then view.act.DropCounted(mob.key, index); end
            imgui.PopID();
        end
        id_input('cnt', M.S.editCntId);
        imgui.SameLine();
        if (imgui.SmallButton('Count')) then
            local done, why = with_id(view, M.S.editCntId, function (i) return view.act.AddCounted(mob.key, i); end);
            M.S.editNote = (not done) and why or nil;
            if (done) then M.S.editCntId[1] = ''; end
        end
        imgui.SameLine();
        if (imgui.SmallButton('Count my target')) then
            local _, index = view.act.TargetName();
            local done, why = view.act.AddCounted(mob.key, index);
            M.S.editNote = (not done) and why or nil;
        end
    end
    if (M.S.editNote ~= nil) then theme.Hint(M.S.editNote); end

    button_gap();
    if (imgui.SmallButton('Reset to shipped')) then
        view.act.ResetCamp(mob.key);
        M.S.editLoaded = nil;
    end
    imgui.SameLine();
    if (imgui.SmallButton('Close')) then M.S.editKey = nil; end
end

local function draw_mobs(view)
    imgui.Checkbox('This zone only', M.S.thisZone);
    imgui.SameLine();
    imgui.PushID('cbsearch');
    imgui.PushItemWidth(160);
    imgui.InputTextWithHint('', 'search by name', M.S.search, SEARCH_MAX);
    imgui.PopItemWidth();
    imgui.PopID();
    imgui.SameLine();
    theme.Mark('Arms the mob and its placeholders.\nA timer starts when one dies.');

    local needle = M.S.search[1]:lower();
    local shown = 0;
    -- What the two buttons below act on: exactly the rows in front of you.
    local listed = {};

    -- The editor draws under the list, not inline: inline pushed every mob below it
    -- down the scroll, moving the row being edited. Its height is whatever it measured
    -- last frame, which is how the list knows how much room to give up.
    local editing = nil;
    local _, roomY = imgui.GetContentRegionAvail();
    local listY = roomY - MOBS_FOOTER - M.S.editH;
    if (listY < MOBS_MIN) then listY = MOBS_MIN; end

    if (imgui.BeginChild('cbmoblist', { 0, listY }, ImGuiChildFlags_Borders)) then
        for _, mob in ipairs(view.mobs) do
            local inZone = (mob.zone == view.zone) or (mob.zone == 0);
            local hit = (needle == '') or (mob.name:lower():find(needle, 1, true) ~= nil);

            if (hit) and ((not M.S.thisZone[1]) or inZone) then
                shown = shown + 1;
                listed[#listed + 1] = mob.key;
                imgui.PushID(mob.key);

                local on = { mob.tracked };
                if (imgui.Checkbox('##track', on)) then
                    view.act.SetTracked(mob.key, on[1]);
                end
                imgui.SameLine();
                imgui.Text(mob.name);

                if (imgui.IsItemHovered()) then
                    local tip = ('%s\n%d placeholder%s')
                        :format(mob.zoneName, mob.phCount, mob.phCount == 1 and '' or 's');
                    imgui.SetTooltip(tip);
                end

                imgui.SameLine();
                local phs = (mob.phCount > 0) and ('%d ph'):format(mob.phCount) or nil;
                if (mob.pops ~= nil) then
                    phs = (phs and (phs .. ', ') or '') .. ('%d/%d kills'):format(mob.tally, mob.pops);
                end
                if (mob.min ~= nil) then
                    local text = view.fmt(mob.min) .. (mob.edited and ' *' or '') .. (phs ~= nil and (', ' .. phs) or '');
                    imgui.TextDisabled(text);
                elseif (phs ~= nil) then
                    imgui.TextDisabled(phs);
                else
                    imgui.TextDisabled('no timing');
                end

                imgui.SameLine();
                if (imgui.SmallButton('Edit')) then
                    if (M.S.editKey == mob.key) then
                        M.S.editKey = nil;
                    else
                        M.S.editKey = mob.key;
                        M.S.editLoaded = nil;
                    end
                end

                if (mob.tracked) and (mob.min ~= nil) then
                    imgui.SameLine();
                    if (imgui.SmallButton('Start')) then view.act.StartNow(mob.key); end
                end
                if (mob.custom) then
                    imgui.SameLine();
                    if (imgui.SmallButton('Remove')) then view.act.RemoveCustom(mob.key); end
                end

                if (M.S.editKey == mob.key) then editing = mob; end
                imgui.PopID();
            end
        end
        if (shown == 0) then
            theme.Hint('Nothing matches.');
        end
    end
    imgui.EndChild();

    if (editing ~= nil) then
        local top = imgui.GetCursorPosY();
        imgui.Separator();
        imgui.PushID(editing.key);
        imgui.Text(editing.name);
        draw_editor(view, editing);
        imgui.PopID();
        M.S.editH = imgui.GetCursorPosY() - top;
    else
        M.S.editH = 0;
        if (M.S.editKey ~= nil) then M.S.editKey = nil; end
    end

    button_gap();
    if (imgui.SmallButton('Track All')) then view.act.SetTrackedMany(listed, true); end
    imgui.SameLine();
    if (imgui.SmallButton('Untrack All')) then view.act.SetTrackedMany(listed, false); end
    imgui.SameLine();
    theme.Mark('Both act on the list above, filter and search included.');

    imgui.Separator();
    imgui.Text('Add a mob of your own');
    imgui.SameLine();
    theme.Mark('The zone is where it lives, not where you stand.');

    if (M.S.newZone == nil) then M.S.newZone = view.zone; end
    zone_picker(view);

    imgui.PushID('cbnew');
    imgui.PushItemWidth(200);
    if (imgui.InputTextWithHint('', 'name', M.S.newName, NAME_MAX)) then M.S.addNote = nil; end
    imgui.PopItemWidth();
    imgui.PopID();
    imgui.SameLine();
    if (imgui.SmallButton('Use my target')) then
        local name, index = view.act.TargetName();
        if (name ~= nil) then
            M.S.newName[1] = name;
            M.S.newTarget = { name = name, index = index };
            M.S.addNote = nil;
        end
    end

    hms_input('nmin', 'Earliest', M.S.newFrom);
    hms_input('nmax', 'Latest', M.S.newTo);

    button_gap();
    if (imgui.SmallButton('Add it')) then
        local pin = M.S.newTarget;
        local index = (pin ~= nil) and (pin.name == M.S.newName[1]) and pin.index or nil;
        local done, why = view.act.AddCustom(M.S.newName[1], read_hms(M.S.newFrom),
            read_hms(M.S.newTo), index, M.S.newZone);
        M.S.addNote = done and ((index ~= nil) and 'Added that one.' or 'Added.') or why;
        if (done) then M.S.newName[1] = ''; M.S.newTarget = nil; end
    end

    imgui.TextDisabled('or add a placeholder for');
    camp_picker(view);
    imgui.SameLine();
    id_input('newphc', M.S.newPhId);
    imgui.SameLine();
    if (imgui.SmallButton('Add')) then
        local done, why = with_id(view, M.S.newPhId, function (i) return view.act.AddPlaceholder(M.S.phCamp, i, read_hms(M.S.newFrom)); end);
        M.S.addNote = done and 'Placeholder added.' or why;
        if (done) then M.S.newPhId[1] = ''; end
    end
    imgui.SameLine();
    if (imgui.SmallButton('Add my target')) then
        local _, index = view.act.TargetName();
        local done, why = view.act.AddPlaceholder(M.S.phCamp, index, read_hms(M.S.newFrom));
        M.S.addNote = done and 'Placeholder added.' or why;
    end

    if (M.S.addNote ~= nil) then theme.Hint(M.S.addNote); end
end


local function farm_state(row)
    if (row.off) then return 'OFF', theme.col.textFaint; end
    if (row.state == nil) then return 'IDLE', theme.StateColor('held'); end
    return state_label(row), theme.StateColor(row.state);
end

local function farm_respawn(view, g)
    if (g.mixed) then return 'mixed'; end
    if (g.max > g.min) then return view.fmt(g.min) .. ' to ' .. view.fmt(g.max); end
    return view.fmt(g.min);
end

local function draw_farm_editor(view, g)
    if (M.S.farmEditLoaded ~= g.key) then
        M.S.farmEditLoaded = g.key;
        load_hms(M.S.farmEditFrom, g.min);
        load_hms(M.S.farmEditTo, g.max);
    end

    theme.Mark('Time from kill to respawn, for every one with this name.\nSame in both means an exact respawn.');
    imgui.SameLine();
    imgui.TextDisabled('h m s');
    hms_input('femin', 'Earliest', M.S.farmEditFrom);
    hms_input('femax', 'Latest', M.S.farmEditTo);

    button_gap();
    if (imgui.SmallButton(('Save for all %d'):format(#g.mobs))) then
        local done, why = view.act.FarmSetWindow(g.key, read_hms(M.S.farmEditFrom), read_hms(M.S.farmEditTo));
        M.S.farmNote = (not done) and why or nil;
    end
    imgui.SameLine();
    if (imgui.SmallButton('Remove all')) then
        view.act.FarmRemoveGroup(g.key);
        M.S.farmEdit = nil;
    end
    imgui.SameLine();
    if (imgui.SmallButton('Close')) then M.S.farmEdit = nil; end
end

local function draw_farm_tag(view, row)
    imgui.PushItemWidth(260);
    imgui.InputTextWithHint('', 'note', M.S.tagText, view.act.FarmNoteMax + 1);
    imgui.PopItemWidth();
    imgui.SameLine();
    theme.Mark('Shown beside this mob here and on its timer.\nLeave it empty to clear it.');

    button_gap();
    if (imgui.SmallButton('Save note')) then
        view.act.FarmSetNote(row.key, M.S.tagText[1]);
        M.S.tagKey = nil;
    end
    imgui.SameLine();
    if (imgui.SmallButton('Clear note')) then
        view.act.FarmSetNote(row.key, '');
        M.S.tagKey = nil;
    end
    imgui.SameLine();
    if (imgui.SmallButton('Close')) then M.S.tagKey = nil; end
end

local function draw_farm_row(view, row)
    imgui.PushID(row.key);
    imgui.TableNextColumn();
    local on = { not row.off };
    if (imgui.Checkbox('##on', on)) then view.act.FarmSetOn(row.key, on[1]); end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip(row.off and 'Off: kills are ignored. Tick to farm it again.'
            or 'Untick while someone else is killing it, so its kills start no timer.');
    end

    imgui.TableNextColumn();
    local label, color = farm_state(row);
    imgui.TextColored(color, label);

    imgui.TableNextColumn();
    imgui.Text(row.id);
    if (row.kills > 0) then
        imgui.SameLine();
        imgui.TextDisabled(('x%d'):format(row.kills));
    end
    if (row.note ~= nil) then
        imgui.SameLine();
        theme.Note(row.note);
        if (imgui.IsItemHovered()) and (imgui.BeginTooltip()) then
            imgui.TextUnformatted(row.note);
            imgui.EndTooltip();
        end
    end

    imgui.TableNextColumn();
    if (row.state == nil) then
        imgui.TextDisabled('--:--:--');
    elseif (row.state == 'waiting') then
        imgui.Text(view.fmt(row.remaining));
    else
        imgui.Text(view.fmt(row.elapsed));
    end

    imgui.TableNextColumn();
    if (not row.off) then
        if (imgui.SmallButton('Start')) then view.act.FarmStart(row.key); end
        imgui.SameLine();
    end
    if (row.state ~= nil) then
        if (imgui.SmallButton('Stop')) then view.act.FarmStop(row.key); end
        imgui.SameLine();
    end
    if (imgui.SmallButton('Note')) then
        if (M.S.tagKey == row.key) then
            M.S.tagKey = nil;
        else
            M.S.tagKey = row.key;
            M.S.tagText[1] = row.note or '';
            M.S.farmEdit = nil;
        end
    end
    imgui.SameLine();
    if (imgui.SmallButton('Remove')) then view.act.FarmRemove(row.key); end
    imgui.PopID();
end

local function draw_farm(view)
    imgui.Checkbox('This zone only##farmzone', M.S.farmZone);
    imgui.SameLine();
    theme.Mark(FARM_HELP);
    imgui.SameLine();
    imgui.TextDisabled(('%d running'):format(view.farmRunning));

    -- Same layout as the Mobs tab: the list takes what the editor and the add
    -- controls under it measured last frame.
    local editing, tagging = nil, nil;
    local _, roomY = imgui.GetContentRegionAvail();
    local listY = roomY - M.S.farmFootH - M.S.farmEditH;
    if (listY < MOBS_MIN) then listY = MOBS_MIN; end

    local shown = 0;
    if (imgui.BeginChild('cbfarmlist', { 0, listY }, ImGuiChildFlags_Borders)) then
        for _, g in ipairs(view.farm) do
            if (not M.S.farmZone[1]) or (g.zone == view.zone) then
                shown = shown + 1;
                imgui.PushID(g.key);
                local all = { g.on == #g.mobs };
                if (imgui.Checkbox('##groupon', all)) then view.act.FarmSetGroupOn(g.key, all[1]); end
                if (imgui.IsItemHovered()) then imgui.SetTooltip('Switch every one with this name on or off.'); end
                imgui.SameLine();
                imgui.Text(g.name);
                imgui.SameLine();
                local where = M.S.farmZone[1] and '' or (g.zoneName .. ', ');
                imgui.TextDisabled(('%s%d of %d on, respawn %s'):format(where, g.on, #g.mobs, farm_respawn(view, g)));
                imgui.SameLine();
                if (imgui.SmallButton('Edit')) then
                    if (M.S.farmEdit == g.key) then
                        M.S.farmEdit = nil;
                    else
                        M.S.farmEdit = g.key;
                        M.S.farmEditLoaded = nil;
                        M.S.tagKey = nil;
                    end
                end
                if (M.S.farmEdit == g.key) then editing = g; end

                if (imgui.BeginTable('cbfarmrows', 5, ImGuiTableFlags_SizingFixedFit or ImGuiTableFlags_SizingStretchProp)) then
                    imgui.TableSetupColumn('##on', ImGuiTableColumnFlags_WidthFixed or 0);
                    imgui.TableSetupColumn('##state', ImGuiTableColumnFlags_WidthFixed or 0);
                    imgui.TableSetupColumn('##id', ImGuiTableColumnFlags_WidthStretch or 0);
                    imgui.TableSetupColumn('##clock', ImGuiTableColumnFlags_WidthFixed or 0);
                    imgui.TableSetupColumn('##act', ImGuiTableColumnFlags_WidthFixed or 0);
                    for _, row in ipairs(g.mobs) do
                        draw_farm_row(view, row);
                        if (M.S.tagKey == row.key) then tagging = row; end
                    end
                    imgui.EndTable();
                end
                imgui.PopID();
                imgui.Spacing();
            end
        end
        if (shown == 0) then
            theme.Hint(#view.farm == 0 and 'Nothing to farm yet. Add mobs below, by target or by ID.'
                or 'Nothing farmed in this zone.');
        end
    end
    imgui.EndChild();

    if (editing ~= nil) and (M.S.farmEdit == editing.key) then
        local top = imgui.GetCursorPosY();
        imgui.Separator();
        imgui.PushID('fe' .. editing.key);
        imgui.Text(editing.name);
        draw_farm_editor(view, editing);
        imgui.PopID();
        M.S.farmEditH = imgui.GetCursorPosY() - top;
    elseif (tagging ~= nil) and (M.S.tagKey == tagging.key) then
        local top = imgui.GetCursorPosY();
        imgui.Separator();
        imgui.PushID('ft' .. tagging.key);
        imgui.Text(tagging.label);
        draw_farm_tag(view, tagging);
        imgui.PopID();
        M.S.farmEditH = imgui.GetCursorPosY() - top;
    else
        M.S.farmEditH = 0;
        M.S.farmEdit = nil;
        M.S.tagKey = nil;
    end

    local foot = imgui.GetCursorPosY();
    button_gap();
    if (imgui.SmallButton('Stop all')) then view.act.FarmStopAll(); end
    imgui.SameLine();
    theme.Mark('Stops every farming timer. The mobs stay on the list.');

    imgui.Separator();
    imgui.Text('Add mobs to farm');
    imgui.SameLine();
    theme.Mark('Each ID is one spawn with its own timer, and mobs with the same name share a group.\nThe ID is the three digit number shown on each row. A full mob ID works too.\nAdding works in the zone you are standing in.');

    hms_input('fmin', 'Earliest', M.S.farmFrom);
    hms_input('fmax', 'Latest', M.S.farmTo);

    imgui.PushID('cbfarmname');
    imgui.PushItemWidth(200);
    if (imgui.InputTextWithHint('', 'name', M.S.farmName, NAME_MAX)) then M.S.farmNote = nil; end
    imgui.PopItemWidth();
    imgui.PopID();
    imgui.SameLine();
    if (imgui.SmallButton('Use my target##farm')) then
        local name = view.act.TargetName();
        if (name ~= nil) then M.S.farmName[1] = name; M.S.farmNote = nil; end
    end

    imgui.PushID('cbfarmtag');
    imgui.PushItemWidth(200);
    imgui.InputTextWithHint('', 'note (optional)', M.S.farmTag, view.act.FarmNoteMax + 1);
    imgui.PopItemWidth();
    imgui.PopID();
    imgui.SameLine();
    theme.Mark('Goes on the one mob you add by ID or by target.');

    local from, to = read_hms(M.S.farmFrom), read_hms(M.S.farmTo);
    id_input('farm', M.S.farmId);
    imgui.SameLine();
    if (imgui.SmallButton('Add##farmid')) then
        local index, why = view.act.ResolveId(M.S.farmId[1], M.S.farmName[1]);
        local done = false;
        if (index ~= nil) then done, why = view.act.FarmAdd(index, M.S.farmName[1], from, to, M.S.farmTag[1]); end
        M.S.farmNote = done and ('Added %s.'):format(why) or why;
        if (done) then M.S.farmId[1] = ''; M.S.farmTag[1] = ''; end
    end
    imgui.SameLine();
    if (imgui.SmallButton('Add my target##farm')) then
        local name, index = view.act.TargetName();
        local done, why = view.act.FarmAdd(index, name, from, to, M.S.farmTag[1]);
        M.S.farmNote = done and ('Added %s %s.'):format(why, view.act.ShortId(view.zone, index)) or why;
        if (done) then M.S.farmName[1] = why; M.S.farmTag[1] = ''; end
    end
    imgui.SameLine();
    if (imgui.SmallButton('Add all with this name')) then
        local name = M.S.farmName[1];
        if (name:gsub('%s', '') == '') then name = view.act.TargetName() or ''; end
        local added, why = view.act.FarmAddNamed(name, from, to);
        M.S.farmNote = (added > 0) and ('Added %d.'):format(added) or why;
    end
    imgui.SameLine();
    theme.Mark('Every mob with the name in the box, or your target\'s name, each by its own ID.\nOnly finds the ones loaded around you, so walk the area and press it again for more.');

    if (M.S.farmNote ~= nil) then theme.Hint(M.S.farmNote); end
    M.S.farmFootH = imgui.GetCursorPosY() - foot;
end

local function sound_label(file)
    if (file == 'none') then return 'No sound'; end
    local stem = file:gsub('%.wav$', '');
    return stem:sub(1, 1):upper() .. stem:sub(2);
end

local function draw_alerts(view)
    local cfg = view.cfg;
    local list = view.act.Sounds;

    local function row(label, onKey, soundKey, mark)
        local on = { cfg.alerts[onKey] };
        if (imgui.Checkbox(label, on)) then
            cfg.alerts[onKey] = on[1];
            view.act.Save();
        end
        if (mark ~= nil) then
            imgui.SameLine();
            theme.Mark(mark);
        end

        imgui.PushID(soundKey);
        imgui.PushItemWidth(120);
        if (imgui.BeginCombo('##pick', sound_label(cfg.alerts[soundKey]))) then
            for i = 1, #list do
                local selected = (cfg.alerts[soundKey] == list[i]);
                if (imgui.Selectable(sound_label(list[i]), selected)) then
                    cfg.alerts[soundKey] = list[i];
                    view.act.PreviewSound(list[i]);
                    view.act.Save();
                end
                if (selected) then imgui.SetItemDefaultFocus(); end
            end
            imgui.EndCombo();
        end
        imgui.PopItemWidth();
        imgui.SameLine();
        if (imgui.SmallButton('Play')) then view.act.PreviewSound(cfg.alerts[soundKey]); end
        imgui.PopID();
        imgui.Spacing();
    end

    row('A window opens', 'onOpen', 'soundOpen',
        'The earliest it can be back.');
    row('Something tracked is killed', 'onPop', 'soundPop', nil);
    row('A tracked mob is spotted', 'onSpotted', 'soundSpotted',
        'Only reaches about 50 yalms.');

    row('A kill count fills', 'onCount', 'soundCount',
        'Some camps pop after a set number of kills.');

    row('A farming mob respawns', 'onFarm', 'soundFarm',
        'Mobs on the Farming Mobs tab.');

end

local function group(label)
    imgui.Spacing();
    imgui.TextDisabled(label);
    imgui.Separator();
end

local SWATCH_SIZE = 20;

local function plate_swatches(view, id, current, pick)
    local flags = bit.bor(ImGuiColorEditFlags_NoTooltip or 0, ImGuiColorEditFlags_NoAlpha or 0);
    for n, c in ipairs(view.act.PlateColors) do
        if (n > 1) then imgui.SameLine(); end
        local on = (c.key == current);
        local outlined = on and theme.PushOutline();
        if (imgui.ColorButton(('##%s%s'):format(id, c.key), view.act.PlateRGBA(c.rgb), flags,
            { SWATCH_SIZE, SWATCH_SIZE })) then
            pick(c.key);
        end
        if (outlined) then theme.PopOutline(); end
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip(on and (c.name .. ', in use') or c.name);
        end
    end
end

local function draw_display(view)
    local cfg = view.cfg;

    group('On screen');

    local vis = { cfg.hud.visible };
    if (imgui.Checkbox('Show the list on screen', vis)) then
        cfg.hud.visible = vis[1]; view.act.Save();
    end

    local lock = { cfg.hud.locked };
    if (imgui.Checkbox('Lock it in place', lock)) then
        cfg.hud.locked = lock[1]; view.act.Save();
    end
    imgui.SameLine();
    theme.Mark('Cannot be dragged, and clicks pass through it.');

    local zoneOnly = { cfg.hud.onlyThisZone };
    if (imgui.Checkbox('Only the zone I am in', zoneOnly)) then
        cfg.hud.onlyThisZone = zoneOnly[1]; view.act.Save();
    end
    imgui.SameLine();
    theme.Mark('Timers elsewhere keep running, and the Camp tab counts them.');

    local showFarm = { cfg.hud.farm };
    if (imgui.Checkbox('Include farming mobs', showFarm)) then
        cfg.hud.farm = showFarm[1]; view.act.Save();
    end
    imgui.SameLine();
    theme.Mark('Farming timers fill whatever rows the camps leave.');

    local showZone = { cfg.hud.showZone };
    if (imgui.Checkbox('Show the zone per row', showZone)) then
        cfg.hud.showZone = showZone[1]; view.act.Save();
    end

    M.S.rows[1] = cfg.hud.rows;
    imgui.PushItemWidth(NUM_WIDTH);
    if (imgui.InputInt('##cbrowcount', M.S.rows, 0, 0)) then
        if (M.S.rows[1] < 1) then M.S.rows[1] = 1; end
        if (M.S.rows[1] > 40) then M.S.rows[1] = 40; end
        cfg.hud.rows = M.S.rows[1];
        view.act.Save();
    end
    imgui.PopItemWidth();
    imgui.SameLine();
    imgui.Text('Rows');
    imgui.SameLine();
    theme.Mark('Rows on screen, most urgent first.');

    M.S.scale[1] = cfg.hud.scale or 1.0;
    imgui.PushItemWidth(160);
    if (imgui.SliderFloat('##cbscale', M.S.scale, hud.SCALE_MIN, hud.SCALE_MAX, '%.1fx')) then
        cfg.hud.scale = hud.ClampScale(M.S.scale[1]);
        view.act.Save();
    end
    imgui.PopItemWidth();
    imgui.SameLine();
    imgui.Text('Text size');
    imgui.SameLine();
    if (imgui.SmallButton('Reset##cbscale')) then
        cfg.hud.scale = 1.0;
        view.act.Save();
    end
    imgui.SameLine();
    theme.Mark('Size of the timers on screen. Ctrl+click the slider to type a value.');

    local plate = { cfg.plates.visible };
    if (imgui.Checkbox('Color placeholder nameplates', plate)) then view.act.SetPlates(plate[1]); end
    imgui.SameLine();
    theme.Mark('Placeholders take this color while nobody has claimed them.');
    if (cfg.plates.visible) then plate_swatches(view, 'plate', cfg.plates.vivid, view.act.SetPlateColor); end

    local farmPlate = { cfg.plates.farm };
    if (imgui.Checkbox('Color farming mob nameplates', farmPlate)) then view.act.SetFarmPlates(farmPlate[1]); end
    imgui.SameLine();
    theme.Mark('Mobs on the Farming Mobs tab take this color while nobody has claimed them.\nOnly the IDs you added, so same-named mobs you are not farming keep their normal color.\nA mob that is also a placeholder takes the placeholder color.');
    if (cfg.plates.farm) then plate_swatches(view, 'farmplate', cfg.plates.farmVivid, view.act.SetFarmPlateColor); end

    -- Later content does not exist on an era server, so it can be taken off the list.
    local names = { all = 'Everything', tvr = 'The Voracious Resurgence', rov = 'Rhapsodies of Vana\'diel',
                    abyssea = 'Abyssea', wotg = 'Wings of the Goddess', toau = 'Treasures of Aht Urhgan' };
    imgui.PushItemWidth(210);
    if (imgui.BeginCombo('##cbera', names[cfg.era] or 'Everything')) then
        for _, e in ipairs(view.eras) do
            if (imgui.Selectable(names[e], cfg.era == e)) then view.act.SetEra(e); end
        end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
    imgui.SameLine();
    imgui.Text('Content up to');
    imgui.SameLine();
    theme.Mark('Hides camps added after the expansion you pick.');

    local learn = { cfg.learn };
    if (imgui.Checkbox('Offer to correct a wrong timer', learn)) then
        cfg.learn = learn[1]; view.act.Save();
    end
    imgui.SameLine();
    theme.Mark('If a mob comes back late or early, offers to correct its timer.');

    group('In chat');

    local auto = { cfg.autoTrackZone };
    if (imgui.Checkbox('Track camps when I arrive', auto)) then
        cfg.autoTrackZone = auto[1]; view.act.Save();
    end
    imgui.SameLine();
    theme.Mark('Arms every camp in a zone when you arrive.');

    local tell = { cfg.announceZone };
    if (imgui.Checkbox('List the camps when I arrive', tell)) then
        cfg.announceZone = tell[1]; view.act.Save();
    end
    imgui.SameLine();
    theme.Mark('One line in chat when you land, soonest first.');

    local pop = { cfg.announceSpawn };
    if (imgui.Checkbox('Say when a timer runs out', pop)) then
        cfg.announceSpawn = pop[1]; view.act.Save();
    end
    imgui.SameLine();
    theme.Mark('Names the placeholder and the monster, since either can be there.');
end

function M.Draw(view)
    local pushed = theme.Push();
    imgui.SetNextWindowSize({ 480, 470 }, ImGuiCond_FirstUseEver);

    -- Three hashes: with two the version joins the id and a bump orphans the saved position.
    if (imgui.Begin(('tod v%s###todv1'):format(addon.version), M.S.open)) then
        if (view.zone ~= nil) then
            imgui.TextDisabled(view.zoneName);
        end

        if (imgui.BeginTabBar('cbtabs')) then
            if (imgui.BeginTabItem('Camp')) then draw_camp(view); imgui.EndTabItem(); end
            if (imgui.BeginTabItem('Mobs')) then draw_mobs(view); imgui.EndTabItem(); end
            if (imgui.BeginTabItem('Farming Mobs')) then draw_farm(view); imgui.EndTabItem(); end
            if (imgui.BeginTabItem('Sounds')) then draw_alerts(view); imgui.EndTabItem(); end
            if (imgui.BeginTabItem('Settings')) then draw_display(view); imgui.EndTabItem(); end
            imgui.EndTabBar();
        end
    end
    -- End is called even when Begin returns false, or the window stack unbalances.
    imgui.End();
    theme.Pop(pushed);
end

return M;
