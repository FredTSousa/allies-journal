local addon = AlliesJournal
local ReviewPrompt = addon:NewModule("ReviewPrompt", "AceEvent-3.0")
local AceGUI = LibStub("AceGUI-3.0")

-- Makes a stock Button read as the main action by size alone: taller, with a
-- larger label. Same colour as every other button on purpose. Buttons are
-- pooled and shared, so the original size and font are put back when it is
-- released.
local function StyleAsPrimary(button)
    local text = button.text
    local path, size, flags
    if text and text.GetFont then path, size, flags = text:GetFont() end
    if path and size then text:SetFont(path, size + 3, flags) end
    button:SetHeight(34)
    button:SetCallback("OnRelease", function()
        if path and size then text:SetFont(path, size, flags) end
        button:SetHeight(24)
    end)
end

-- Optional shortcuts (the quick-note chips) shouldn't weigh as much as the
-- real buttons: a little shorter, with a slightly smaller label. Restored on
-- release since buttons are pooled.
local function StyleAsSmall(button)
    local text = button.text
    local path, size, flags
    if text and text.GetFont then path, size, flags = text:GetFont() end
    if path and size then text:SetFont(path, size - 1, flags) end
    button:SetHeight(18)
    button:SetCallback("OnRelease", function()
        if path and size then text:SetFont(path, size, flags) end
        button:SetHeight(24)
    end)
end

local RATING_ORDER = { "good", "average", "bad" }
local ROLE_ORDER = { "tank", "healer", "dps" }
local ROLE_LABELS = { tank = "Tank", healer = "Healer", dps = "DPS" }

-- Every note window, for one person or a whole group, is the same group
-- window (self.group, see "Writing a group's notes" below): Later and the X
-- put the notes off, they survive a /reload (SavePending), and Skip drops
-- one. "One window for the whole group" in /aj options only decides whether
-- a group shows a tab per person or one person after another. Editing a
-- saved note (EditReview) is separate: it borrows the window, and any notes
-- waiting come back when it closes (EndEdit).

-- data: { nameRealm, encounter, role, guid, fights }, plus sessionIds and
-- runDate when the note is about a saved run (see QueueRunMemberForReview)
-- asked: the person chose to write this note (right-click menu, /aj), as
-- opposed to the end-of-run prompt, so it is shown right away.
function ReviewPrompt:QueueBatch(list, asked)
    if not list or #list == 0 then return end
    -- Someone is already writing (or has put off) notes: add these people to
    -- the same window instead of opening a second one.
    if self.group then
        self:AddToGroup(list, asked)
    else
        self:StartGroup(list)
    end
end

-- Hides the window without it counting as the player closing it: the
-- window's OnClose fires on every hide, and closing it by hand puts the
-- notes off (or cancels an edit).
function ReviewPrompt:HideWindow()
    if not self.frame then return end
    self.hidingWindow = true
    self.frame:Hide()
    self.hidingWindow = false
end

-- In front of the addon's other windows (the Runs window or journal that was
-- just clicked). For notes you asked for; a rebuild of a window that is
-- already open leaves it where it is.
function ReviewPrompt:BringForward()
    if self.frame then self.frame.frame:Raise() end
end

-- Closes the edit of a saved note (saved or cancelled). Notes that were
-- waiting, or arrived during the edit, come back on screen unless they were
-- put off with Later.
function ReviewPrompt:EndEdit()
    self.editingReviewID = nil
    local index = self.group and not self.groupHidden and self:NextPending(self.groupIndex)
    if index then
        self:ShowMember(index)
    else
        self:HideWindow()
    end
    self:UpdateReminders()
end

function ReviewPrompt:Skip()
    if self.editingReviewID then
        self:EndEdit()  -- Cancel: the note stays as it was
    elseif self.group then
        self:GroupAdvance("skipped")
    end
end

function ReviewPrompt:Save()
    local form = self.form

    if form.mode == "simple" then
        if form.social ~= "average" and strtrim(form.socialNote or "") == "" then
            self:ShowValidationError("A note is required unless it was Fine.")
            return
        end
        -- Stored like a detailed note (everything reads both fields), with
        -- the one answer in both.
        form.performance = form.social
        form.performanceNote = ""
    else
        if form.social ~= "average" and strtrim(form.socialNote or "") == "" then
            self:ShowValidationError("A note is required when Social isn't Fine.")
            return
        end
        if form.performance ~= "average" and strtrim(form.performanceNote or "") == "" then
            self:ShowValidationError("A note is required when Performance isn't Solid.")
            return
        end
    end

    local data = self.current

    if self.editingReviewID then
        -- Mutates the existing review in place (same ID) instead of
        -- minting a new one - see EditReview below.
        addon:UpdateReview(self.editingReviewID, {
            role = form.role,
            social = form.social,
            socialNote = form.socialNote or "",
            performance = form.performance,
            performanceNote = form.performanceNote or "",
            mode = form.mode,
        })
        self:EndEdit()
        addon:GetModule("Tooltip"):RefreshFramesSoon()
        addon:GetModule("Browser"):RefreshIfShown()
        pcall(function() addon:GetModule("LFGAnnotate"):ScanBrowseResults() end)
        return
    end

    -- Aggregates only the fights still checked in the selection UI (all
    -- of them, by default) into the review's own compact dps/hps/
    -- numbers - see AddRatingSection's sibling,
    -- AddFightSelectionSection, for the checklist itself.
    local selectedIndices = {}
    for i in ipairs(data.fights or {}) do
        if form.selectedFights[i] then table.insert(selectedIndices, i) end
    end
    local aggregate = addon:GetModule("ReviewCapture"):AggregateFights(data.fights, selectedIndices)

    addon:AddReview(data.nameRealm, {
        encounter = data.encounter,
        role = form.role,
        social = form.social,
        socialNote = form.socialNote or "",
        performance = form.performance,
        performanceNote = form.performanceNote or "",
        mode = form.mode,
        dps = aggregate.dps,
        hps = aggregate.hps,
        groupMaxDps = aggregate.groupMaxDps,
        groupMaxHps = aggregate.groupMaxHps,
        groupTotalDps = aggregate.groupTotalDps,
        groupTotalHps = aggregate.groupTotalHps,
        fightsIncluded = #selectedIndices,
        -- Chat only ever persists long-term via a review, never a plain
        -- session - read right before Clear() below wipes the live
        -- buffer, so this is everything captured up to this exact save.
        -- Nothing is saved with "Keep chat with my notes" off.
        chat = addon:TracksChat() and addon:GetModule("ChatLog"):GetMessages(data.guid) or {},
        -- A note written from a saved run (Runs window) links that run's
        -- sessions only. Otherwise every session recorded for this player
        -- since their last review (or ever, if this is their first) gets
        -- linked onto this one.
        sessionIds = data.sessionIds or addon:GetUnlinkedSessionsForPlayer(data.nameRealm),
        forRun = data.runDate and true or nil,
        -- Whatever C_RecentAllies logged for this guid during the actual
        -- grouped window (data.since -> now) - nil-safe, since data.since
        -- is only set when this came through RosterTracker (not /pr
        -- test/testgroup or an edit).
        interactions = data.since and addon:GetRecentAllyInteractionsInWindow(data.guid, data.since) or {},
        -- zone moves the player's "last seen" to now; a note about an
        -- older run must not claim you just saw them there.
        zone = not data.runDate and data.encounter or nil,
    })

    -- Falls back to a name-based GUID lookup when there's no live unit
    -- (e.g. /pr queuename, or "Review Player" on a chat name you're not
    -- currently grouped with) - otherwise a review saved that way could
    -- never sync to C_RecentAllies at all, confirmed in-game as the
    -- actual cause of two real reviews showing up unpinned.
    addon:SyncRecentAlly(data.guid or addon:FindRecentAllyGUID(data.nameRealm), form, data.nameRealm)

    addon:GetModule("ChatLog"):Clear(data.guid)
    addon:GetModule("Tooltip"):RefreshFramesSoon()
    addon:GetModule("Browser"):RefreshIfShown()
    addon:GetModule("Diary"):RefreshRunsIfShown()
    -- Otherwise the new badge/tooltip only appears after LFGAnnotate's own
    -- 1s ticker happens to fire next, or a full /reload - force an
    -- immediate rescan the same way the other two modules refresh here.
    pcall(function() addon:GetModule("LFGAnnotate"):ScanBrowseResults() end)
    self:GroupAdvance("saved")
end

-- Separate entry point from QueueBatch above - editing an existing review
-- isn't one of the notes waiting to be written, it's a one-off triggered
-- from Browser's Edit button (or the Runs window). Whoever was on screen
-- keeps their form in the group and comes back when the edit closes.
function ReviewPrompt:EditReview(nameRealm, reviewId)
    local review = addon:GetReview(reviewId)
    if not review then return end

    self.editingReviewID = reviewId
    self.current = {
        nameRealm = nameRealm,
        encounter = review.encounter,
        -- No live unit/guid to read a fresh meter snapshot or chat log
        -- from when editing an old review - BuildFrame's meter/chat
        -- sections already no-op cleanly without one.
        guid = nil,
    }
    self.form = {
        social = review.social,
        performance = review.performance,
        socialNote = review.socialNote or "",
        performanceNote = review.performanceNote or "",
        role = review.role,
        -- An edit stays in the mode the note was written in, whatever the
        -- option is now (notes from before simple mode have no mode).
        mode = review.mode or "detailed",
    }
    self:BuildFrame()
    self:BringForward()

    pcall(function()
        self.frame.frame:SetAlpha(0)
        UIFrameFadeIn(self.frame.frame, 0.25, 0, 1)
    end)
end

function ReviewPrompt:ShowValidationError(msg)
    if self.frame then
        self.frame:SetStatusText(msg)
    end
end

local RATING_COLORS = { good = "|cff40ff40", average = "|cffffd100", bad = "|cffff4040" }

-- One-click tags under each note: clicking one appends it to the note, so
-- a required note (Good/Bad) can be satisfied without typing, and an
-- optional Average note takes one click too.
local TAGS = {
    -- Simple notes: one merged set for the single question.
    simple = {
        good = { "Friendly", "Great communicator", "Helpful", "Good at their role", "Fun to play with" },
        average = { "Quiet", "Polite", "Did their job", "Nothing notable" },
        bad = { "Rude", "Toxic chat", "Left early", "Ignored the group", "Died a lot" },
    },
    social = {
        good = { "Friendly", "Great communicator", "Patient", "Helpful" },
        average = { "Quiet", "Polite", "Didn't say much", "Nothing notable" },
        bad = { "Rude", "Toxic chat", "Left early", "Ignored the group" },
    },
    performance = {
        good = { "Strong output", "Knew the mechanics", "Great utility", "Carried" },
        average = { "Did their job", "Decent output", "No issues", "Learning the fights" },
        bad = { "Low output", "Died a lot", "Didn't know the fights", "Pulled too much", "AFK / distracted" },
    },
}

-- The Recent Allies note mirrors the review in 127 characters, and its
-- fixed "[AJ] <social>, <perf> - " prefix uses up to ~36 of those, so
-- roughly this much of a note survives there.
local NOTE_SOFT_LIMIT = 90

-- Resizes an already-open review window to the current /pr options size
-- without rebuilding it (so nothing typed or scrolled is lost). BuildFrame
-- applies the same numbers on every build, which covers the next review.
function ReviewPrompt:ApplyWindowSize()
    local outer = self.frame
    if not outer or not outer.frame:IsShown() then return end
    local windowSettings = addon.db.global.settings.reviewWindow
    outer:SetWidth(windowSettings.width)
    outer:SetHeight(windowSettings.height)
    if self.formScroll then
        self.formScroll:SetHeight(windowSettings.height - 110 - addon.windowExtra)
    end
    outer:DoLayout()
    if self.formScroll then self.formScroll:DoLayout() end
    self:FitWindowHeight()
end

-- The height from /aj options is the most the window takes. When the form
-- is shorter than that (no fight details or chat to show, a note started by
-- name), the window shrinks to fit it instead of leaving an empty area
-- above the buttons; when the form grows again (more quick tags, the fight
-- list opened) it grows back, up to that height. The top edge stays where
-- it is, so the tabs and the form don't move under the mouse.
local MIN_WINDOW_HEIGHT = 260
local FORM_BOTTOM_PADDING = 8

function ReviewPrompt:FitWindowHeight()
    local outer, scroll = self.frame, self.formScroll
    if not outer or not scroll or not outer.frame:IsShown() then return end

    local visible = scroll.frame:GetHeight()
    local needed = scroll.content:GetHeight()
    local current = outer.frame:GetHeight()
    if not visible or not needed or not current or visible <= 0 or needed <= 0 then return end

    local maxHeight = addon.db.global.settings.reviewWindow.height
    local target = current - (visible - (needed + FORM_BOTTOM_PADDING))
    target = math.floor(math.min(maxHeight, math.max(MIN_WINDOW_HEIGHT, target)) + 0.5)
    local delta = target - current
    if math.abs(delta) < 1 then return end

    local top, left = outer.frame:GetTop(), outer.frame:GetLeft()
    outer:SetHeight(target)
    -- In a group window the form fills the tab group, which has the fixed
    -- height; otherwise the form itself has it.
    local sized = self.formTabs or scroll
    sized:SetHeight(sized.frame:GetHeight() + delta)
    if top and left then
        outer.frame:ClearAllPoints()
        outer.frame:SetPoint("TOP", UIParent, "BOTTOM", 0, top)
        outer.frame:SetPoint("LEFT", UIParent, "LEFT", left, 0)
    end
    outer:DoLayout()
    -- The tab group hands its new height on to the form right away, so a
    -- second call measures the form at its real size.
    if self.formTabs then self.formTabs:DoLayout() end
    scroll:DoLayout()
end

-- Green text for the Save button so it reads as the main action.
local function SaveLabel(text)
    return text
end

-- The chart's bars are raw frames parented to a chart container that AceGUI
-- pools. When the next form has no chart (a person with no fights), nothing
-- hides them, and the pooled container gets reused somewhere else - the old
-- bars then draw over it (behind the Save row, for one). Hidden before every
-- rebuild; the chart shows what it needs again when it is built.
function ReviewPrompt:HideChartRows()
    for _, row in ipairs(self.chartBarRows or {}) do
        row.roleIcon:Hide()
        row.nameText:Hide()
        row.bg:Hide()
        row.bar:Hide()
        row.dpsText:Hide()
        row.outline:Hide()
    end
end

function ReviewPrompt:SayThanks()
    local data = self.current
    if not data then return end
    local short = addon:GetShortName(data.nameRealm)
    local template = addon.db.global.settings.thanksMessage or "Thanks for the run, {name}!"
    local msg = template:gsub("{name}", function() return short end):gsub("{place}", function() return data.encounter or "" end)
    local ok, err = pcall(function()
        ChatFrame_SendTell(short)
        local box = ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow()
        if box then
            box:SetText(msg)
            box:SetCursorPosition(#msg)
        end
    end)
    if not ok then addon:Print("Couldn't open a whisper: " .. tostring(err)) end
end

function ReviewPrompt:BuildFrame()
    local started = debugprofilestop()
    self:BuildFrameInner()
    if addon.db.global.settings.developerTools then
        addon:Print(string.format("[note window] built in %.0f ms", debugprofilestop() - started))
    end
end

function ReviewPrompt:BuildFrameInner()
    local data = self.current
    local inGroup = self.group and not self.editingReviewID
    -- A tab per person when there's more than one and the option is on;
    -- otherwise one person after another.
    local showTabs = inGroup and #self.group > 1 and addon.db.global.settings.playerStrip

    if not self.frame then
        local frame = addon:CreateWindow()
        frame.frame:SetFrameStrata("DIALOG") -- AceGUI defaults to FULLSCREEN_DIALOG, which sits above the game's confirmation popups
        -- List (not Fill): the form scrolls in the top part and a fixed
        -- footer (status line + Skip/Save) sits underneath it, so Save is
        -- always visible instead of at the bottom of the scroll content.
        frame:SetLayout("List")
        frame:EnableResize(false)
        frame:SetCallback("OnClose", function()
            -- The addon hiding its own window (see HideWindow) isn't the
            -- player closing it, and neither is the whole interface being
            -- hidden (Alt+Z, a cutscene): the window itself is still shown
            -- then, and comes back with the interface.
            if self.hidingWindow or self.frame.frame:IsShown() then return end
            if self.editingReviewID then
                self:Skip()  -- cancels the edit
            elseif self.group then
                -- closing puts the notes off, it doesn't throw anything away
                self:GroupLater()
            end
        end)
        self.frame = frame
    end

    local outer = self.frame
    -- Applied on every build (not just first creation) so a size change
    -- made in /pr options takes effect on the very next review prompt,
    -- without needing a /reload - the frame widget itself is created once
    -- and reused for every subsequent review.
    local windowSettings = addon.db.global.settings.reviewWindow
    outer:SetWidth(windowSettings.width)
    outer:SetHeight(windowSettings.height)
    self:HideChartRows()
    outer:ReleaseChildren()
    outer:SetTitle(self.editingReviewID
        and ("Edit Note: " .. addon:DisplayName(data.nameRealm))
        or inGroup and #self.group > 1 and string.format("Journal: %s   %d of %d", addon:DisplayName(data.nameRealm), self.groupIndex, #self.group)
        or ("Journal: " .. addon:DisplayName(data.nameRealm)))
    outer:Show()

    -- Scrollable so a long form doesn't overflow the fixed-height window.
    -- Its height leaves room under it for the fixed footer (status line +
    -- buttons) added to `outer` at the end of this function.
    local frame = AceGUI:Create("ScrollFrame")
    frame:SetLayout("List")
    frame:SetFullWidth(true)
    frame:SetHeight(windowSettings.height - 110 - addon.windowExtra)
    if showTabs then
        -- The tab row and border take about 40 pixels more than the plain form,
        -- so leave that out or the Skip / Save footer is pushed off the window.
        local tabs = self:CreateGroupTabs(windowSettings.height - 114 - addon.windowExtra)
        tabs:AddChild(frame)
        outer:AddChild(tabs)
        self.formTabs = tabs
    else
        outer:AddChild(frame)
        self.formTabs = nil
    end

    -- Everything below belongs to this build only - rating clicks update
    -- these widgets in place rather than rebuilding the whole window.
    self.formScroll = frame
    self.noteBoxes = {}
    self.ratingBoxes = {}
    self.chipRows = {}
    self.noteHint = nil
    self.saveBtn = nil

    local header = AceGUI:Create("Label")
    header:SetFullWidth(true)
    local headerText = data.encounter or "Unknown"
    if data.runDate then
        headerText = headerText .. "   |cff999999run of " .. date("%Y-%m-%d %H:%M", data.runDate) .. "|r"
    end
    -- Without tabs, nothing else shows that more people are waiting.
    if inGroup and not showTabs then
        local shown = self.group[self.groupIndex]
        local remaining = self:PendingCount() - ((shown and shown.status == "pending") and 1 or 0)
        if remaining > 0 then
            headerText = headerText .. "   |cff999999- " .. remaining .. " more after this one|r"
        end
    end
    header:SetText(headerText)
    frame:AddChild(header)

    -- Visible before writing/editing a review so a repeat encounter with
    -- the same "random" isn't invisible - doesn't list them inline here,
    -- just the count; full history with chat/meter per session lives in
    -- Browser's Sessions section.
    local sessionCount = #addon:GetSessionsForPlayer(data.nameRealm)
    if sessionCount > 0 then
        local sessionNote = AceGUI:Create("Label")
        sessionNote:SetFullWidth(true)
        sessionNote:SetText(string.format("|cffffd100%d previous session(s)|r with this player - see Browser for full history.", sessionCount))
        frame:AddChild(sessionNote)
    end

    local roleDropdown = AceGUI:Create("Dropdown")
    roleDropdown:SetLabel(data.role and "Role (auto-filled, editable)" or "Role (not detected - pick one)")
    roleDropdown:SetList(ROLE_LABELS, ROLE_ORDER)
    roleDropdown:SetValue(self.form.role)
    roleDropdown:SetWidth(200)
    roleDropdown:SetCallback("OnValueChanged", function(widget, event, value)
        self.form.role = value
    end)
    frame:AddChild(roleDropdown)

    if self.form.mode == "simple" then
        self:AddRatingSection(frame, "social", "How was it?")
    else
        self:AddRatingSection(frame, "social", "Social")
        self:AddRatingSection(frame, "performance", "Performance")
    end

    -- The fight data/chat below the rating form, under its own divider
    -- line (AddDetails draws both, or nothing at all when neither kind of
    -- data is being recorded).
    self:AddDetails(frame, data)

    -- Fixed footer, outside the scrolling form: a one-line status that
    -- always says whether the review can be saved (and what's missing),
    -- then Skip/Save. The status is one line in both states, so its
    -- height never changes when its text does (no relayout needed).
    local hint = AceGUI:Create("Label")
    hint:SetFullWidth(true)
    hint:SetText(" ")
    outer:AddChild(hint)
    self.noteHint = hint

    local buttonRow = AceGUI:Create("SimpleGroup")
    buttonRow:SetFullWidth(true)
    buttonRow:SetLayout("Flow")

    if inGroup then
        local laterBtn = AceGUI:Create("Button")
        laterBtn:SetText("Later")
        laterBtn:SetWidth(70)
        laterBtn:SetCallback("OnClick", function() self:GroupLater() end)
        buttonRow:AddChild(laterBtn)
    end

    local skipBtn = AceGUI:Create("Button")
    skipBtn:SetText(self.editingReviewID and "Cancel" or "Skip")
    skipBtn:SetWidth(70)
    skipBtn:SetCallback("OnClick", function() self:Skip() end)
    buttonRow:AddChild(skipBtn)

    -- Opens a whisper with a thank-you ready; nothing is sent until you press Enter.
    if not self.editingReviewID then
        local thanksBtn = AceGUI:Create("Button")
        thanksBtn:SetText("Thanks")
        thanksBtn:SetWidth(80)
        thanksBtn:SetCallback("OnClick", function() self:SayThanks() end)
        thanksBtn:SetCallback("OnEnter", function(widget)
            GameTooltip:SetOwner(widget.frame, "ANCHOR_TOP")
            GameTooltip:SetText("Say thanks", 1, 1, 1)
            GameTooltip:AddLine("Opens a whisper to them with your thank-you message ready. Nothing is sent until you press Enter. You can change the message in /aj options.", nil, nil, nil, true)
            GameTooltip:Show()
        end)
        thanksBtn:SetCallback("OnLeave", function() GameTooltip:Hide() end)
        buttonRow:AddChild(thanksBtn)
    end

    -- Save takes all the room left in the row after the buttons on its left.
    local leftWidth = (inGroup and 70 or 0) + 70 + (not self.editingReviewID and 80 or 0)
    local saveWidth = math.max(150, windowSettings.width - 32 - leftWidth - 12)

    -- Reads "Save as Fine/Solid" while nothing has been touched (see
    -- RefreshRequirements) - the one-click path for an unremarkable run.
    local saveBtn = AceGUI:Create("Button")
    saveBtn:SetText(SaveLabel("Save"))
    saveBtn:SetWidth(saveWidth)
    StyleAsPrimary(saveBtn)  -- the main action; Later and Skip are smaller
    saveBtn:SetCallback("OnClick", function() self:Save() end)
    buttonRow:AddChild(saveBtn)
    self.saveBtn = saveBtn

    outer:AddChild(buttonRow)

    self:RefreshRequirements()

    -- Now, and once more after this frame's layout has settled (some
    -- heights are only final once widths have been applied).
    self:FitWindowHeight()
    C_Timer.After(0, function()
        if self.formScroll == frame then self:FitWindowHeight() end
    end)
end

-- Tints the EditBox's own border art (the Left/Middle/Right textures of
-- Blizzard's InputBoxTemplate) rather than drawing anything extra around
-- it. White (1,1,1) is "no tint". EditBox widgets are pooled and shared
-- with other parts of the addon (Browser's search box), so the tint is
-- also cleared whenever the widget is released - otherwise a recycled box
-- could keep a stale red border somewhere it doesn't belong.
local function TintInputBorder(note, r, g, b)
    if not note.ajTintHooked then
        note.ajTintHooked = true
        local originalOnRelease = note.OnRelease
        note.OnRelease = function(self, ...)
            for _, region in ipairs({ self.editbox:GetRegions() }) do
                if region.IsObjectType and region:IsObjectType("Texture") then
                    region:SetVertexColor(1, 1, 1)
                end
            end
            if originalOnRelease then return originalOnRelease(self, ...) end
        end
    end
    for _, region in ipairs({ note.editbox:GetRegions() }) do
        if region.IsObjectType and region:IsObjectType("Texture") then
            region:SetVertexColor(r, g, b)
        end
    end
end

local function CounterText(text)
    local n = #strtrim(text or "")
    if n == 0 then return "" end
    if n > NOTE_SOFT_LIMIT then
        return "  |cffff9933" .. n .. "/" .. NOTE_SOFT_LIMIT .. " - cut short in Recent Allies|r"
    end
    return "  |cff777777" .. n .. "/" .. NOTE_SOFT_LIMIT .. "|r"
end

-- Recomputes everything that depends on which notes are required and
-- filled in: each note's label, character counter and red border, the
-- footer status line, and Save's enabled state and caption. Called after
-- every build and on every keystroke in a note box.
function ReviewPrompt:RefreshRequirements()
    local form = self.form
    local missing = {}

    local simple = form.mode == "simple"
    local axes = simple and { { "social", "Your" } } or { { "social", "Social" }, { "performance", "Performance" } }
    for _, entry in ipairs(axes) do
        local key, name = entry[1], entry[2]
        local required = form[key] ~= "average"
        local noteText = form[key .. "Note"] or ""
        local empty = strtrim(noteText) == ""
        local note = self.noteBoxes and self.noteBoxes[key]

        if note then
            if required and empty then
                note:SetLabel("|cffff4040" .. name .. " note - required for " .. addon:RatingWord(simple and "simple" or key, form[key]) .. "|r")
            elseif required then
                note:SetLabel(name .. " note (required for " .. addon:RatingWord(simple and "simple" or key, form[key]) .. ")" .. CounterText(noteText))
            else
                note:SetLabel("|cff999999" .. name .. " note (optional)|r" .. CounterText(noteText))
            end
            if required and empty then
                TintInputBorder(note, 1, 0.25, 0.25)
            else
                TintInputBorder(note, 1, 1, 1)
            end
        end

        if required and empty then table.insert(missing, name) end
    end

    if self.noteHint then
        if #missing > 0 then
            self.noteHint:SetText(simple and "|cffff4040Add a note to save.|r"
                or ("|cffff4040Add a note for " .. table.concat(missing, " and ") .. " to save.|r"))
        else
            self.noteHint:SetText("|cff40ff40Ready to save.|r")
        end
    end
    if self.saveBtn then
        self.saveBtn:SetDisabled(#missing > 0)
        local untouched
        if simple then
            untouched = form.social == "average" and strtrim(form.socialNote or "") == ""
        else
            untouched = form.social == "average" and form.performance == "average"
                and strtrim(form.socialNote or "") == "" and strtrim(form.performanceNote or "") == ""
        end
        self.saveBtn:SetText(SaveLabel(untouched and (simple and "Save as Fine" or "Save as Fine/Solid") or "Save"))
    end
end

-- Switches a rating in place (no window rebuild, so scroll position and
-- anything typed stay put): updates the radios, swaps the quick tags, and
-- jumps into the note when it just became required.
function ReviewPrompt:SelectRating(key, value)
    self.form[key] = value
    for v, cb in pairs(self.ratingBoxes[key]) do
        cb:SetValue(v == value)
    end
    self:FillChips(key)
    self:RefreshRequirements()
    -- The chip row's height changed after the form was laid out.
    if self.formScroll then self.formScroll:DoLayout() end
    self:FitWindowHeight()
    if value ~= "average" and self.noteBoxes[key] then
        self.noteBoxes[key]:SetFocus()
    end
end

-- Rebuilds one section's quick-tag buttons for its current rating.
function ReviewPrompt:FillChips(key)
    local row = self.chipRows[key]
    row:ReleaseChildren()

    local tags = TAGS[self.form.mode == "simple" and "simple" or key][self.form[key]]
    if tags then
        for _, tag in ipairs(tags) do
            local btn = AceGUI:Create("Button")
            btn:SetText(tag)
            btn:SetAutoWidth(true)
            StyleAsSmall(btn)
            btn:SetCallback("OnClick", function() self:AddTag(key, tag) end)
            row:AddChild(btn)
        end
    else
        row:DoLayout()
    end
end

function ReviewPrompt:AddTag(key, tag)
    local noteKey = key .. "Note"
    local current = strtrim(self.form[noteKey] or "")
    -- Already there (clicked twice, or typed by hand) - nothing to add.
    if current:lower():find(tag:lower(), 1, true) then return end

    local updated = current == "" and tag or (current .. ", " .. tag)
    self.form[noteKey] = updated
    -- SetText doesn't fire OnTextChanged (the widget treats it as its own
    -- change), so the form and requirements are updated here directly.
    self.noteBoxes[key]:SetText(updated)
    self:RefreshRequirements()
end

-- Three CheckBox widgets styled as radios (AceGUI has no native radio-group
-- widget), updated in place by SelectRating. The note field is always shown
-- (optional for Average, required otherwise - see RefreshRequirements) so an
-- Average rating can still carry context.
function ReviewPrompt:AddRatingSection(frame, key, label)
    local heading = AceGUI:Create("Heading")
    heading:SetFullWidth(true)
    heading:SetText(label)
    frame:AddChild(heading)

    local row = AceGUI:Create("SimpleGroup")
    row:SetFullWidth(true)
    row:SetLayout("Flow")

    self.ratingBoxes[key] = {}
    for _, value in ipairs(RATING_ORDER) do
        local cb = AceGUI:Create("CheckBox")
        cb:SetLabel(RATING_COLORS[value] .. addon:RatingWord(self.form.mode == "simple" and "simple" or key, value) .. "|r")
        cb:SetType("radio")
        cb:SetWidth(150)
        cb:SetValue(self.form[key] == value)
        cb:SetCallback("OnValueChanged", function(widget, event, checked)
            if not checked then
                -- A radio can't be un-chosen - put the check back.
                widget:SetValue(self.form[key] == value)
                return
            end
            self:SelectRating(key, value)
        end)
        row:AddChild(cb)
        self.ratingBoxes[key][value] = cb
    end
    frame:AddChild(row)

    local noteKey = key .. "Note"
    local note = AceGUI:Create("EditBox")
    note:SetFullWidth(true)
    -- Real label text, border tint and Save state are all applied by
    -- RefreshRequirements (once every widget exists, and again on every
    -- keystroke) - this is just a placeholder until then.
    note:SetLabel(" ")
    note:SetText(self.form[noteKey] or "")
    note:SetCallback("OnTextChanged", function(widget, event, text)
        self.form[noteKey] = text
        self:RefreshRequirements()
    end)
    -- Enter walks the form: Social -> Performance -> save (when valid),
    -- which makes a run of queued reviews doable from the keyboard.
    note:SetCallback("OnEnterPressed", function(widget, event, text)
        self.form[noteKey] = text
        self:RefreshRequirements()
        if key == "social" and self.form.mode ~= "simple" then
            if self.noteBoxes.performance then self.noteBoxes.performance:SetFocus() end
        elseif self.saveBtn and not self.saveBtn.disabled then
            self:Save()
        end
    end)
    frame:AddChild(note)
    self.noteBoxes[key] = note

    -- Quick tags are filled before the row is added, so it has its final
    -- height by the time anything is laid out under it.
    local chips = AceGUI:Create("SimpleGroup")
    chips:SetFullWidth(true)
    chips:SetLayout("Flow")
    self.chipRows[key] = chips
    self:FillChips(key)
    frame:AddChild(chips)
end

-- Fight stats, the DPS chart and the chat log, shown inline under the
-- "Fight details" heading. When there's nothing to show, an empty state
-- says why (instead of the section just silently being absent).
--
-- Follows the two recording switches (addon:TracksDamage / TracksChat):
-- with one off its part is left out and the wording only names the other,
-- and with both off there is no section at all - no heading, no "nothing
-- recorded" line - so the window simply ends at the ratings.
function ReviewPrompt:AddDetails(frame, data)
    local showDamage, showChat = addon:TracksDamage(), addon:TracksChat()
    if not showDamage and not showChat then return end

    -- AceGUI's "Heading" widget draws a full-width horizontal line with
    -- the text in the middle.
    local divider = AceGUI:Create("Heading")
    divider:SetText(showDamage and "Fight details" or "Chat while grouped")
    divider:SetFullWidth(true)
    frame:AddChild(divider)

    local hasFights = showDamage and data.fights and #data.fights > 0
    local hasChat = showChat and data.guid and #addon:GetModule("ChatLog"):GetMessages(data.guid) > 0

    if hasFights or hasChat then
        if showDamage then self:AddFightSelectionSection(frame, data) end
        -- The divider already says "Chat while grouped" when chat is the
        -- only thing here, so the chat box gets a shorter label.
        if showChat then self:AddChatLogSection(frame, data, not showDamage) end
        return
    end

    local reason
    if self.editingReviewID then
        reason = (showDamage and showChat and "Fight stats and chat aren't")
            or (showDamage and "Fight stats aren't") or "Chat isn't"
        reason = reason .. " available when editing a saved note."
    elseif not data.guid then
        local what = (showDamage and showChat and "no fight stats or chat were")
            or (showDamage and "no fight stats were") or "no chat was"
        reason = "This note was started by name, so " .. what .. " captured. That only happens while you're grouped with someone."
    else
        local what = (showDamage and showChat and "No fights or chat were")
            or (showDamage and "No fights were") or "No chat was"
        reason = what .. " recorded while you were grouped with this player."
    end

    local empty = AceGUI:Create("Label")
    empty:SetFullWidth(true)
    empty:SetText("|cff888888" .. reason .. "|r")
    frame:AddChild(empty)
end

-- One checkbox per fight recorded while grouped with this player (all
-- checked by default), plus a live preview of what the resulting
-- aggregate DPS/HPS would be from whatever's currently checked - lets a
-- fight that isn't representative (a wipe, AFK time counted as combat,
-- whatever) get excluded before it skews the review's own numbers.
-- Nothing shown when there's nothing to pick from (editing an old review,
-- or the synthetic /pr test prompt, both of which have no live fight data).
function ReviewPrompt:AddFightSelectionSection(frame, data)
    local fights = data.fights
    if not fights or #fights == 0 then return end

    local preview = AceGUI:Create("Label")
    preview:SetFullWidth(true)
    frame:AddChild(preview)

    -- Two earlier attempts at a real graphical StatusBar (raw CreateFrame,
    -- either positioned by hand against a shared container, or wrapped in
    -- its own AceGUI row) both broke the layout of everything below the
    -- chart. The actual root cause wasn't that raw frames don't work in
    -- AceGUI - it was that chartContainer grew AFTER the widgets below it
    -- (fight checkboxes, chat, Skip/Save) were already positioned by
    -- frame's own List layout, and nothing told frame to recompute. This
    -- version fixes that directly: chartContainer gets an explicit
    -- SetHeight() driven by our own pixel math (it holds no AceGUI
    -- children for the layout engine to measure on its own), and every
    -- refresh forces frame:DoLayout() afterward so everything below
    -- re-flows to match.
    local chartHeading = AceGUI:Create("Label")
    chartHeading:SetFullWidth(true)
    chartHeading:SetText("Group DPS (your bar is highlighted):")
    frame:AddChild(chartHeading)

    local chartContainer = AceGUI:Create("SimpleGroup")
    chartContainer:SetFullWidth(true)
    chartContainer:SetLayout(nil)
    frame:AddChild(chartContainer)

    local BAR_ROW_HEIGHT = 20
    local BAR_HEIGHT = 14
    local ROLE_ICON_SIZE = 14
    local NAME_WIDTH = 112
    local BAR_WIDTH = 160
    -- Breathing room between chartHeading's text and the first bar row -
    -- included in chartContainer's own SetHeight below so the fight
    -- checkboxes underneath still get pushed down to account for it.
    local CHART_TOP_PADDING = 6

    -- Role icons use Blizzard's long-standing LFG role atlas rather than
    -- a modern Atlas name, since it's confirmed present across every
    -- client flavor including Classic-style ones - safer bet for Forever.
    local ROLE_ICON_TEXTURE = "Interface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES"
    local ROLE_TCOORDS = {
        tank = { 0, 19 / 64, 22 / 64, 41 / 64 },
        healer = { 20 / 64, 39 / 64, 1 / 64, 20 / 64 },
        dps = { 20 / 64, 39 / 64, 22 / 64, 41 / 64 },
    }

    -- Kept on the MODULE (self.chartBarRows), not a local here - this
    -- whole function re-runs from scratch every BuildFrame (every new
    -- review shown, every in-place rebuild), which creates a brand new
    -- chartContainer widget each time. AceGUI's own ReleaseChildren only
    -- knows how to release AceGUI-tracked widgets - the raw FontStrings/
    -- Textures/StatusBar we create directly on chartContainer.frame are
    -- invisible to it, so a local `barRows = {}` here would just leave
    -- the previous review's bars behind, un-hidden, every single time
    -- (confirmed in-game: repeated /pr testgroup runs pile up bars on
    -- top of each other). Reusing the same small set of raw frames for
    -- the module's whole lifetime, and re-parenting/repositioning them
    -- onto whatever the CURRENT chartContainer is, means there's only
    -- ever one live copy of each row - nothing is ever left orphaned on
    -- a frame nothing points to anymore.
    self.chartBarRows = self.chartBarRows or {}

    local function GetBarRow(index)
        local row = self.chartBarRows[index]
        local yOffset = -CHART_TOP_PADDING - (index - 1) * BAR_ROW_HEIGHT

        if row then
            row.roleIcon:SetParent(chartContainer.frame)
            row.roleIcon:ClearAllPoints()
            row.roleIcon:SetPoint("TOPLEFT", chartContainer.frame, "TOPLEFT", 0, yOffset - 1)

            row.nameText:SetParent(chartContainer.frame)
            row.nameText:ClearAllPoints()
            row.nameText:SetPoint("TOPLEFT", row.roleIcon, "TOPRIGHT", 4, 1)

            row.bg:SetParent(chartContainer.frame)
            row.bg:ClearAllPoints()
            row.bg:SetPoint("LEFT", row.nameText, "RIGHT", 6, 0)

            row.bar:SetParent(chartContainer.frame)
            row.bar:ClearAllPoints()
            row.bar:SetPoint("TOPLEFT", row.bg, "TOPLEFT", 0, 0)

            row.dpsText:SetParent(chartContainer.frame)
            row.dpsText:ClearAllPoints()
            row.dpsText:SetPoint("LEFT", row.bar, "RIGHT", 6, 0)

            row.outline:SetParent(chartContainer.frame)
            row.outline:ClearAllPoints()
            row.outline:SetPoint("TOPLEFT", row.bar, "TOPLEFT", 0, 0)

            return row
        end

        local roleIcon = chartContainer.frame:CreateTexture(nil, "OVERLAY")
        roleIcon:SetSize(ROLE_ICON_SIZE, ROLE_ICON_SIZE)
        roleIcon:SetPoint("TOPLEFT", chartContainer.frame, "TOPLEFT", 0, yOffset - 1)

        local nameText = chartContainer.frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        nameText:SetJustifyH("LEFT")
        nameText:SetWidth(NAME_WIDTH)
        nameText:SetPoint("TOPLEFT", roleIcon, "TOPRIGHT", 4, 1)

        local bg = chartContainer.frame:CreateTexture(nil, "BACKGROUND")
        bg:SetColorTexture(0.15, 0.15, 0.15, 0.8)
        bg:SetPoint("LEFT", nameText, "RIGHT", 6, 0)
        bg:SetSize(BAR_WIDTH, BAR_HEIGHT)

        local bar = CreateFrame("StatusBar", nil, chartContainer.frame)
        bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
        bar:SetPoint("TOPLEFT", bg, "TOPLEFT", 0, 0)
        bar:SetSize(BAR_WIDTH, BAR_HEIGHT)
        bar:SetMinMaxValues(0, 1)

        local dpsText = chartContainer.frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        dpsText:SetJustifyH("LEFT")
        dpsText:SetPoint("LEFT", bar, "RIGHT", 6, 0)

        -- Marks "who you're reviewing" as a white outline traced around
        -- just the FILLED portion of their bar (width set per-refresh to
        -- match their actual dps fraction, not the whole track) - a solid
        -- background tint was tried first but a warm amber color reads as
        -- easily confusable with Rogue's class color on that member's bar,
        -- and filling the whole row regardless of their actual value was
        -- also more visual weight than wanted.
        --
        -- Built from four plain color textures rather than SetBackdrop -
        -- confirmed in-game that a flat SetBackdrop edgeFile (WHITE8X8)
        -- doesn't render a visible border at this size: the backdrop
        -- system expects an edge texture laid out as a proper multi-
        -- segment border sprite (like the default tooltip border), not a
        -- flat solid-color square, so it likely collapsed to nothing at
        -- edgeSize 1. Four independently-anchored strips sidestep that
        -- entirely and are guaranteed visible regardless of size.
        local OUTLINE_THICKNESS = 2
        local outline = CreateFrame("Frame", nil, chartContainer.frame)
        outline:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, 0)
        outline:SetHeight(BAR_HEIGHT)

        -- Gold (1, 0.82, 0) - the same accent color used everywhere else
        -- in this form (the reviewed player's dps text, |cffffd100 etc.).
        local outlineTop = outline:CreateTexture(nil, "OVERLAY")
        outlineTop:SetColorTexture(1, 0.82, 0, 1)
        outlineTop:SetPoint("TOPLEFT", outline, "TOPLEFT", 0, 0)
        outlineTop:SetPoint("TOPRIGHT", outline, "TOPRIGHT", 0, 0)
        outlineTop:SetHeight(OUTLINE_THICKNESS)

        local outlineBottom = outline:CreateTexture(nil, "OVERLAY")
        outlineBottom:SetColorTexture(1, 0.82, 0, 1)
        outlineBottom:SetPoint("BOTTOMLEFT", outline, "BOTTOMLEFT", 0, 0)
        outlineBottom:SetPoint("BOTTOMRIGHT", outline, "BOTTOMRIGHT", 0, 0)
        outlineBottom:SetHeight(OUTLINE_THICKNESS)

        local outlineLeft = outline:CreateTexture(nil, "OVERLAY")
        outlineLeft:SetColorTexture(1, 0.82, 0, 1)
        outlineLeft:SetPoint("TOPLEFT", outline, "TOPLEFT", 0, 0)
        outlineLeft:SetPoint("BOTTOMLEFT", outline, "BOTTOMLEFT", 0, 0)
        outlineLeft:SetWidth(OUTLINE_THICKNESS)

        local outlineRight = outline:CreateTexture(nil, "OVERLAY")
        outlineRight:SetColorTexture(1, 0.82, 0, 1)
        outlineRight:SetPoint("TOPRIGHT", outline, "TOPRIGHT", 0, 0)
        outlineRight:SetPoint("BOTTOMRIGHT", outline, "BOTTOMRIGHT", 0, 0)
        outlineRight:SetWidth(OUTLINE_THICKNESS)

        outline:Hide()

        row = { roleIcon = roleIcon, nameText = nameText, bg = bg, bar = bar, dpsText = dpsText, outline = outline }
        self.chartBarRows[index] = row
        return row
    end

    -- "X% of top, Y% of total" - how the aggregate dps compares to both
    -- the group's best performer and the group's combined output,
    -- duration-weighted the same way dps itself is, so it stays
    -- meaningful even across fights with different top performers.
    -- Doesn't try to average RANK across fights (1st in one, 3rd in
    -- another doesn't collapse into one honest number) - rank is only
    -- ever shown per-fight, below.
    local function RelativeSuffix(value, groupMax, groupTotal)
        if not value then return "" end
        local parts = {}
        if groupMax and groupMax > 0 then
            table.insert(parts, string.format("%d%% of group's best", math.floor(value / groupMax * 100)))
        end
        if groupTotal and groupTotal > 0 then
            table.insert(parts, string.format("%d%% of group total", math.floor(value / groupTotal * 100)))
        end
        if #parts == 0 then return "" end
        return " (" .. table.concat(parts, ", ") .. ")"
    end

    local function RefreshChart(breakdown)
        local maxDps, totalDps = 0, 0
        for _, m in ipairs(breakdown) do
            if m.dps and m.dps > maxDps then maxDps = m.dps end
            totalDps = totalDps + (m.dps or 0)
        end

        for i, m in ipairs(breakdown) do
            local row = GetBarRow(i)
            local isReviewed = (m.guid == data.guid)

            local coords = m.role and ROLE_TCOORDS[m.role]
            if coords then
                row.roleIcon:SetTexture(ROLE_ICON_TEXTURE)
                row.roleIcon:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
                row.roleIcon:Show()
            else
                row.roleIcon:Hide()
            end

            -- Class color (same RAID_CLASS_COLORS every unit frame/chat
            -- line uses) identifies WHO each bar is; a white outline
            -- traced around just the filled portion (below) marks WHICH
            -- one is being reviewed, so both pieces of information stay
            -- visible at once instead of one overriding the other.
            local classColor = m.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[m.class]
            local r, g, b = 0.9, 0.9, 0.9
            if classColor then
                r, g, b = classColor.r, classColor.g, classColor.b
            end

            row.nameText:SetText(addon:DisplayName(m.nameRealm))
            row.nameText:SetTextColor(r, g, b)
            row.bar:SetStatusBarColor(r, g, b)
            row.bg:SetColorTexture(0.15, 0.15, 0.15, 0.8)

            row.bar:SetMinMaxValues(0, maxDps > 0 and maxDps or 1)
            row.bar:SetValue(m.dps or 0)

            if isReviewed then
                -- Same fraction the StatusBar itself uses internally to
                -- size its fill texture, so the outline traces exactly
                -- the filled portion rather than the bar's whole track.
                local filledWidth = maxDps > 0 and math.max(2, (m.dps or 0) / maxDps * BAR_WIDTH) or 2
                row.outline:SetWidth(filledWidth)
                row.outline:Show()
            else
                row.outline:Hide()
            end

            -- Percentage of GROUP TOTAL for this exact set of bars - uses
            -- totalDps summed from this same breakdown rather than the
            -- separately-computed aggregate.groupTotalDps, so the
            -- percentage shown always matches what's actually drawn here
            -- (same reasoning as the groupMaxDps fix above).
            local pct = totalDps > 0 and math.floor((m.dps or 0) / totalDps * 100 + 0.5) or 0
            row.dpsText:SetText(string.format("(%d%%) %d DPS", pct, math.floor(m.dps or 0)))
            if isReviewed then
                row.dpsText:SetTextColor(1, 0.82, 0)
            else
                row.dpsText:SetTextColor(1, 1, 1)
            end

            row.nameText:Show()
            row.bg:Show()
            row.bar:Show()
            row.dpsText:Show()
        end

        -- Anything left over from a previous, larger breakdown (fewer
        -- fights selected can mean fewer distinct group members) is
        -- hidden rather than destroyed, ready to be reused if the count
        -- grows again on a later checkbox toggle.
        for i = #breakdown + 1, #self.chartBarRows do
            local row = self.chartBarRows[i]
            row.roleIcon:Hide()
            row.nameText:Hide()
            row.bg:Hide()
            row.bar:Hide()
            row.dpsText:Hide()
            row.outline:Hide()
        end

        -- chartContainer holds no AceGUI children (every bar above is a
        -- raw frame positioned by hand), so AceGUI has no way to know how
        -- tall it needs to be - tell it explicitly, then force frame's
        -- own List layout to recompute so everything below (fight
        -- checkboxes, chat, Skip/Save) re-flows to the chart's real
        -- height instead of staying stuck at its old (empty) offset.
        chartContainer:SetHeight(CHART_TOP_PADDING + math.max(#breakdown, 1) * BAR_ROW_HEIGHT)
        frame:DoLayout()
    end

    local UpdateAllRow

    local function RefreshPreview()
        local selectedIndices = {}
        for i in ipairs(fights) do
            if self.form.selectedFights[i] then table.insert(selectedIndices, i) end
        end
        local aggregate = addon:GetModule("ReviewCapture"):AggregateFights(fights, selectedIndices)
        preview:SetText(string.format("|cffffd100%d fight(s) selected|r - %s DPS%s / %s HPS%s",
            #selectedIndices,
            aggregate.dps and math.floor(aggregate.dps) or "-", RelativeSuffix(aggregate.dps, aggregate.groupMaxDps, aggregate.groupTotalDps),
            aggregate.hps and math.floor(aggregate.hps) or "-", RelativeSuffix(aggregate.hps, aggregate.groupMaxHps, aggregate.groupTotalHps)))
        RefreshChart(aggregate.groupBreakdown or {})
        if UpdateAllRow then UpdateAllRow() end
    end

    -- By default just "All fights (N)" - the per-fight list is what ate
    -- the vertical space, and most reviews keep every fight. "Choose
    -- fights..." expands it for picking individual ones.
    self.fightListExpanded = false
    local fightCount = #fights
    local fightBoxes = {}

    local selectRow = AceGUI:Create("SimpleGroup")
    selectRow:SetFullWidth(true)
    selectRow:SetLayout("Flow")

    local allCb = AceGUI:Create("CheckBox")
    allCb:SetWidth(230)
    selectRow:AddChild(allCb)

    local toggleBtn = AceGUI:Create("Button")
    toggleBtn:SetText("Choose fights...")
    toggleBtn:SetWidth(150)
    selectRow:AddChild(toggleBtn)
    frame:AddChild(selectRow)

    local listGroup = AceGUI:Create("SimpleGroup")
    listGroup:SetFullWidth(true)
    listGroup:SetLayout("List")
    frame:AddChild(listGroup)

    UpdateAllRow = function()
        local n = 0
        for i in ipairs(fights) do
            if self.form.selectedFights[i] then n = n + 1 end
        end
        allCb:SetValue(n == fightCount)
        allCb:SetLabel(n == fightCount and string.format("All fights (%d)", fightCount)
            or string.format("%d of %d fights selected", n, fightCount))
    end

    allCb:SetCallback("OnValueChanged", function(widget, event, checked)
        for i in ipairs(fights) do
            self.form.selectedFights[i] = checked or nil
        end
        for _, cb in pairs(fightBoxes) do
            cb:SetValue(checked and true or false)
        end
        RefreshPreview()
    end)

    -- Rebuilt on every expand/collapse; the list changes height after the
    -- form was laid out, so both containers re-flow.
    local function FillFightList()
        listGroup:ReleaseChildren()
        fightBoxes = {}
        -- Never leave the group empty: a List container with no children
        -- is sized to exactly 0, and a zero-height frame has no usable
        -- rectangle, so whatever is anchored below it (the chat box) was
        -- landing on top of the form. A blank Label is always at least 1px.
        local keepAlive = AceGUI:Create("Label")
        keepAlive:SetFullWidth(true)
        keepAlive:SetText("")
        listGroup:AddChild(keepAlive)
        if self.fightListExpanded then
            for i, fight in ipairs(fights) do
                local rankText = ""
                if fight.dpsRank and fight.groupDpsCount then
                    rankText = string.format(" - #%d of %d", fight.dpsRank, fight.groupDpsCount)
                end
                local fightLabel = fight.name and (fight.name .. " (Fight " .. i .. ")") or ("Fight " .. i)
                local cb = AceGUI:Create("CheckBox")
                cb:SetLabel(string.format("%s: %ds - %s DPS%s / %s HPS", fightLabel, fight.duration or 0,
                    fight.dps and math.floor(fight.dps) or "-", rankText, fight.hps and math.floor(fight.hps) or "-"))
                cb:SetFullWidth(true)
                cb:SetValue(self.form.selectedFights[i] or false)
                cb:SetCallback("OnValueChanged", function(widget, event, checked)
                    self.form.selectedFights[i] = checked or nil
                    RefreshPreview()
                end)
                listGroup:AddChild(cb)
                fightBoxes[i] = cb
            end
        end
        listGroup:DoLayout()
        frame:DoLayout()
    end

    toggleBtn:SetCallback("OnClick", function()
        self.fightListExpanded = not self.fightListExpanded
        toggleBtn:SetText(self.fightListExpanded and "Hide fight list" or "Choose fights...")
        FillFightList()
        self:FitWindowHeight()
    end)

    FillFightList()

    RefreshPreview()
end

-- Read-only recap of party/say/whisper chat captured while grouped with
-- this player (yours and theirs - not other party members' chatter), so
-- there's something to go on besides raw stats when writing the note.
-- Saving this review is what actually persists this chat long-term - see
-- Save(). Nothing shown for the synthetic /pr test prompt (no guid), when
-- editing an old review (also no guid), or once nobody said anything.
-- shortLabel: the section's divider already reads "Chat while grouped".
function ReviewPrompt:AddChatLogSection(frame, data, shortLabel)
    if not data.guid then return end

    local messages = addon:GetModule("ChatLog"):GetMessages(data.guid)
    if #messages == 0 then return end

    local heading = AceGUI:Create("Label")
    heading:SetFullWidth(true)
    heading:SetText(shortLabel and "Saved with this note:" or "Chat while grouped (saved with this note):")
    frame:AddChild(heading)

    local lines = {}
    for _, msg in ipairs(messages) do
        table.insert(lines, string.format("[%s] %s: %s", date("%H:%M", msg.time), msg.channel, msg.text))
    end

    local box = AceGUI:Create("MultiLineEditBox")
    box:SetLabel("")
    box:SetFullWidth(true)
    box:SetNumLines(4)
    box:SetText(table.concat(lines, "\n"))
    box:SetDisabled(true)
    frame:AddChild(box)
end

----------------------------------------------------------------------
-- Writing a group's notes
----------------------------------------------------------------------
-- Everyone waiting for a note (one person or a whole group) is a member of
-- self.group, each with their own form until saved or skipped. With more
-- than one, a strip of names across the top moves between people ("One
-- window for the whole group" in /aj options), or with that off they come
-- one after another.

local function ClassColoredName(data)
    local shortName = addon:DisplayName(data.nameRealm)
    local ok, _, classFile = pcall(GetPlayerInfoByGUID, data.guid)
    local color = ok and classFile and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile]
    if color and color.colorStr then return "|c" .. color.colorStr .. shortName .. "|r" end
    return shortName
end

local function NewMember(data)
    local form = {
        social = "average", performance = "average", socialNote = "", performanceNote = "",
        role = data.role, mode = addon.db.global.settings.simpleNotes and "simple" or "detailed", selectedFights = {},
    }
    for j in ipairs(data.fights or {}) do form.selectedFights[j] = true end
    return { data = data, form = form, status = "pending" }
end

-- The first person still waiting, from `start` on (wrapping round), or nil.
function ReviewPrompt:NextPending(start)
    local group = self.group
    if not group or #group == 0 then return nil end
    start = start or 1
    for step = 0, #group - 1 do
        local index = (start - 1 + step) % #group + 1
        if group[index].status == "pending" then return index end
    end
    return nil
end

function ReviewPrompt:StartGroup(list)
    self.group = {}
    self.groupIndex = 1
    self.groupHidden = false
    for i, data in ipairs(list) do self.group[i] = NewMember(data) end
    -- A saved note being edited keeps the window; these show once it closes
    -- (EndEdit).
    if self.editingReviewID then return end
    self:ShowMember(1)
    self:BringForward()
    pcall(function()
        self.frame.frame:SetAlpha(0)
        UIFrameFadeIn(self.frame.frame, 0.25, 0, 1)
    end)
end

function ReviewPrompt:ShowMember(index)
    local member = self.group and self.group[index]
    if not member then return end
    self.groupIndex = index
    self.current = member.data
    self.form = member.form
    self:BuildFrame()
end

-- A tab per person around the form: the one being shown is the selected tab,
-- saved people get a check (and can't be opened again, which would file the
-- note twice), skipped ones are greyed.
function ReviewPrompt:CreateGroupTabs(height)
    local entries = {}
    for index, member in ipairs(self.group) do
        local short = addon:DisplayName(member.data.nameRealm)
        local text
        if member.status == "saved" then
            text = "|TInterface\\Buttons\\UI-CheckBox-Check:14|t |cff40ff40" .. short .. "|r"
        elseif member.status == "skipped" then
            text = "|cff808080" .. short .. "|r"
        else
            text = ClassColoredName(member.data)
        end
        entries[index] = { value = index, text = text, disabled = member.status == "saved" }
    end

    local tabs = AceGUI:Create("TabGroup")
    -- A tab group normally resizes itself to fit its content; here the content
    -- is stretched to fit the tab group, so the two keep re-sizing each other
    -- and the layout never settles (the game stalls). A fixed height ends that.
    -- (Widgets are pooled, so it is cleared again on release.)
    tabs.noAutoHeight = true
    tabs:SetCallback("OnRelease", function() tabs.noAutoHeight = nil end)
    tabs:SetLayout("Fill")
    tabs:SetFullWidth(true)
    tabs:SetHeight(height)
    tabs:SetTabs(entries)
    tabs:SelectTab(self.groupIndex)
    tabs:SetCallback("OnGroupSelected", function(_, _, value)
        local index = tonumber(value)
        if not index or index == self.groupIndex then return end
        -- Rebuilt a moment later: this tab is released by the rebuild.
        C_Timer.After(0, function()
            local target = self.group and self.group[index]
            if not target then return end
            if target.status == "skipped" then target.status = "pending" end
            self:ShowMember(index)
        end)
    end)
    return tabs
end

-- Marks the person being shown as saved or skipped and moves to the next
-- one still waiting (wrapping around), or closes when nobody is left.
function ReviewPrompt:GroupAdvance(status)
    local member = self.group and self.group[self.groupIndex]
    if not member then return end
    member.status = status

    local index = self:NextPending(self.groupIndex % #self.group + 1)
    if index then
        C_Timer.After(0, function()
            if self.group and not self.editingReviewID then self:ShowMember(index) end
        end)
        return
    end
    self:GroupFinish()
end

-- Closes the group window; anyone not saved is dropped, with their chat.
function ReviewPrompt:GroupFinish()
    for _, member in ipairs(self.group or {}) do
        if member.status ~= "saved" then
            addon:GetModule("ChatLog"):Clear(member.data.guid)
        end
    end
    self.group, self.groupIndex, self.groupHidden = nil, nil, false
    -- An edit on screen stays open ("/aj notes skip" while editing).
    if not self.editingReviewID then self:HideWindow() end
    self:UpdateReminders()
end

----------------------------------------------------------------------
-- Putting a group off until later
----------------------------------------------------------------------
-- "Later" (or the window's X) closes the window but keeps everyone's form,
-- fights and chat. A chat line every 10 minutes, and a tinted minimap button,
-- remind you until they are all saved or skipped. They also survive a
-- /reload or relog for a while (see SavePending below).

local REMINDER_SECONDS = 600

-- A clickable "[Write them]" for chat lines. Clicking it comes back through
-- SetItemRef (the game's handler for every chat link) as "addon:AlliesJournal:notes".
local NOTES_LINK = "|cff40ff40|Haddon:AlliesJournal:notes|h[Write them now]|h|r"

hooksecurefunc("SetItemRef", function(link)
    if type(link) ~= "string" then return end
    local kind, name, action = strsplit(":", link)
    if kind == "addon" and name == "AlliesJournal" then
        if action == "notes" then
            addon:GetModule("ReviewPrompt"):GroupReopen()
        elseif action == "offer" then
            addon:GetModule("ReviewPrompt"):TakeOffer(tonumber((select(4, strsplit(":", link)))))
        elseif action == "runs" then
            addon:GetModule("Diary"):ShowRuns()
        elseif action == "endrun" then
            addon:GetModule("RosterTracker"):EndHeldRunNow()
        elseif action == "raid" then
            addon:GetModule("ReviewPrompt"):ShowRaidPicker(tonumber((select(4, strsplit(":", link)))))
        elseif action == "player" then
            local nameRealm = select(4, strsplit(":", link))
            if nameRealm then addon:GetModule("Browser"):ShowPlayer(nameRealm) end
        end
    end
end)

function ReviewPrompt:PendingCount()
    local count = 0
    for _, member in ipairs(self.group or {}) do
        if member.status == "pending" then count = count + 1 end
    end
    return count
end

-- True when there are notes put off and waiting.
function ReviewPrompt:HasWaiting()
    return self.group ~= nil and self.groupHidden == true and self:PendingCount() > 0
end

function ReviewPrompt:GroupLater()
    if not self.group then return end
    self:HideWindow()
    self.groupHidden = true
    local waiting = self:PendingCount()
    addon:Print(string.format("Saved for later: %d note%s to write. %s (or left-click the minimap button, or type /aj notes).",
        waiting, waiting == 1 and "" or "s", NOTES_LINK))
    self:UpdateReminders()
end

-- Brings the waiting window back.
function ReviewPrompt:GroupReopen()
    if not self.group then
        addon:Print("You have no notes waiting.")
        return
    end
    self.groupHidden = false
    if self.editingReviewID then
        -- Not over the note being edited: they open when it closes (EndEdit).
        addon:Print("Your notes waiting open when you close the note you're editing.")
        self:UpdateReminders()
        return
    end
    self:ShowMember(self:NextPending(1) or 1)
    self:BringForward()
    pcall(function()
        self.frame.frame:SetAlpha(0)
        UIFrameFadeIn(self.frame.frame, 0.25, 0, 1)
    end)
    self:UpdateReminders()
end

-- Throws away everything still waiting ("/aj notes skip").
function ReviewPrompt:GroupDrop()
    if not self.group then
        addon:Print("You have no notes waiting.")
        return
    end
    self:GroupFinish()
    addon:Print("Skipped the notes that were waiting.")
end

-- New people arriving while a group is open or put off join it.
function ReviewPrompt:AddToGroup(list, asked)
    local first = #self.group + 1
    for _, data in ipairs(list) do
        table.insert(self.group, NewMember(data))
    end
    if self.editingReviewID then
        -- A saved note being edited keeps the window; they show once it
        -- closes (EndEdit), starting with whoever was asked for.
        if asked then
            self.groupHidden = false
            self.groupIndex = first
            self:BringForward()  -- the edit that has to be closed first
            addon:Print(string.format("Your note on %s opens when you close the note you're editing.",
                addon:DisplayName(list[1].nameRealm)))
        elseif self.groupHidden then
            addon:Print(string.format("%d more note%s added to the ones waiting (%d in all). %s",
                #list, #list == 1 and "" or "s", self:PendingCount(), NOTES_LINK))
        end
        self:UpdateReminders()
        return
    end
    if asked then
        local wasHidden = self.groupHidden
        self.groupHidden = false
        self:ShowMember(first)
        self:BringForward()
        if wasHidden then
            pcall(function()
                self.frame.frame:SetAlpha(0)
                UIFrameFadeIn(self.frame.frame, 0.25, 0, 1)
            end)
        end
        self:UpdateReminders()
        return
    end
    if self.groupHidden then
        local waiting = self:PendingCount()
        addon:Print(string.format("%d more note%s added to the ones waiting (%d in all). %s",
            #list, #list == 1 and "" or "s", waiting, NOTES_LINK))
        self:UpdateReminders()
    elseif self.frame and self.frame:IsShown() then
        -- Rebuilt a moment later so the new tabs appear.
        C_Timer.After(0, function()
            if self.group and not self.groupHidden and not self.editingReviewID then
                self:ShowMember(self.groupIndex or 1)
            end
        end)
    end
end

-- "Anna, Bob, Cid, Dee and 2 more"
local function NameList(names)
    local shown = {}
    for i = 1, math.min(#names, 4) do shown[i] = names[i] end
    local text = table.concat(shown, ", ")
    if #names > 4 then text = text .. string.format(" and %d more", #names - 4) end
    return text
end

function ReviewPrompt:Remind()
    if not self:HasWaiting() then return end
    local names = {}
    for _, member in ipairs(self.group) do
        if member.status == "pending" then table.insert(names, addon:DisplayName(member.data.nameRealm)) end
    end
    addon:Print(string.format("You still have %d note%s to write: %s. %s",
        #names, #names == 1 and "" or "s", NameList(names), NOTES_LINK))
end

-- People you already have plenty of notes on (RosterTracker:KnownWell) get one
-- chat line instead of a window. Their fights are kept here, in memory only,
-- so the line's link opens the same note a window would have. Only the last
-- few lines stay clickable: each one holds a copy of that run's fights.
local OFFERS_KEPT = 10

ReviewPrompt.offers = {}      -- id -> list of QueueBatch entries
ReviewPrompt.offerCounter = 0

function ReviewPrompt:OfferInChat(list)
    self.offerCounter = self.offerCounter + 1
    local id = self.offerCounter
    self.offers[id] = list
    self.offers[id - OFFERS_KEPT] = nil

    local names = {}
    for i, data in ipairs(list) do names[i] = ClassColoredName(data) end
    addon:Print(string.format("Played with %s again. |cff40ff40|Haddon:AlliesJournal:offer:%d|h[Add a note]|h|r",
        NameList(names), id))
end

function ReviewPrompt:TakeOffer(id)
    local list = id and self.offers[id]
    if not list then
        addon:Print("That link has expired. You can still right-click their name to add a note.")
        return
    end
    self.offers[id] = nil
    self:QueueBatch(list, true)
end

----------------------------------------------------------------------
-- After a raid: asked first, then you pick who
----------------------------------------------------------------------
-- A raid is too many people to open the note window on each of them, so
-- when one is over (RosterTracker:AskAboutRaid) a popup and a chat line ask
-- whether you want to write notes. Yes opens a list of the people you were
-- with long enough; tick the ones you want and only they go to the note
-- window. The chat line's link opens the list again later, for the last
-- few raids (in memory only).

local RAID_OFFERS_KEPT = 3

ReviewPrompt.raidOffers = {}  -- id -> { place, people = list of QueueBatch entries }
ReviewPrompt.raidCounter = 0

local function RaidLink(id)
    return string.format("|cff40ff40|Haddon:AlliesJournal:raid:%d|h[Choose who]|h|r", id)
end

local function PeopleCount(n)
    return n == 1 and "the 1 person" or string.format("the %d people", n)
end

StaticPopupDialogs["ALLIESJOURNAL_RAID_NOTES"] = {
    text = "Your raid in %s is over.\n\nDo you want to write notes on any of %s you played with?",
    button1 = "Choose who",
    button2 = "Not now",
    OnAccept = function(_, data)
        addon:GetModule("ReviewPrompt"):ShowRaidPicker(data and data.id)
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- list: QueueBatch entries, each with `together` (seconds in the raid).
function ReviewPrompt:AskAboutRaid(list, place)
    if not list or #list == 0 then return end
    place = place or "Unknown"
    self.raidCounter = self.raidCounter + 1
    local id = self.raidCounter
    self.raidOffers[id] = { place = place, people = list }
    self.raidOffers[id - RAID_OFFERS_KEPT] = nil

    addon:Print(string.format("Your raid in %s is over. Want to write notes on any of %s you played with? %s",
        place, PeopleCount(#list), RaidLink(id)))
    StaticPopup_Show("ALLIESJOURNAL_RAID_NOTES", place, PeopleCount(#list), { id = id })
end

local function RaidDuration(seconds)
    seconds = math.floor(seconds or 0)
    local h, m = math.floor(seconds / 3600), math.floor(seconds % 3600 / 60)
    if h > 0 then return string.format("%dh %02dm", h, m) end
    return string.format("%dm", m)
end

-- The list of who was in the raid, to tick the ones you want notes on.
function ReviewPrompt:ShowRaidPicker(id)
    local offer = id and self.raidOffers[id]
    if not offer or #offer.people == 0 then
        addon:Print("That list has expired. You can still right-click someone's name to write a note.")
        return
    end
    -- Opened from the chat link while the popup is still up.
    pcall(StaticPopup_Hide, "ALLIESJOURNAL_RAID_NOTES")

    local height = 480
    local frame = self.raidFrame
    if not frame then
        frame = addon:CreateWindow()
        frame.frame:SetFrameStrata("DIALOG")
        -- List, like the note window: the names scroll, the buttons stay put.
        frame:SetLayout("List")
        frame:EnableResize(false)
        frame:SetWidth(380)
        frame:SetHeight(height)
        frame:SetCallback("OnClose", function(widget) widget:Hide() end)
        self.raidFrame = frame
    end
    frame:ReleaseChildren()
    frame:SetTitle("Allies Journal - Raid notes")
    frame:Show()
    frame.frame:Raise()

    local intro = AceGUI:Create("Label")
    intro:SetFullWidth(true)
    intro:SetText(string.format("|cffffd100%s|r\nTick the people you want to write notes on.", offer.place))
    frame:AddChild(intro)

    local picked, count = {}, 0
    local write

    local scroll = AceGUI:Create("ScrollFrame")
    scroll:SetLayout("List")
    scroll:SetFullWidth(true)
    scroll:SetHeight(height - 150 - addon.windowExtra)
    frame:AddChild(scroll)

    local boxes = {}
    for i, data in ipairs(offer.people) do
        local details = {}
        if data.role and ROLE_LABELS[data.role] then table.insert(details, ROLE_LABELS[data.role]) end
        if data.together and data.together > 0 then table.insert(details, RaidDuration(data.together) .. " together") end
        local notes = #addon:GetReviewsForPlayer(data.nameRealm)
        if notes > 0 then table.insert(details, notes == 1 and "1 note already" or (notes .. " notes already")) end

        local box = AceGUI:Create("CheckBox")
        box:SetFullWidth(true)
        box:SetLabel(ClassColoredName(data))
        if #details > 0 then box:SetDescription(table.concat(details, "  -  ")) end
        box:SetValue(false)
        box:SetCallback("OnValueChanged", function(_, _, value)
            if value and not picked[i] then count = count + 1 elseif not value and picked[i] then count = count - 1 end
            picked[i] = value and true or nil
            write:SetText(count > 0 and string.format("Write notes (%d)", count) or "Write notes")
            write:SetDisabled(count == 0)
        end)
        scroll:AddChild(box)
        boxes[i] = box
    end

    local function TickAll(value)
        for i, box in ipairs(boxes) do
            box:SetValue(value)
            picked[i] = value or nil
        end
        count = value and #boxes or 0
        write:SetText(count > 0 and string.format("Write notes (%d)", count) or "Write notes")
        write:SetDisabled(count == 0)
    end

    local row = AceGUI:Create("SimpleGroup")
    row:SetFullWidth(true)
    row:SetLayout("Flow")
    frame:AddChild(row)

    local all = AceGUI:Create("Button")
    all:SetText("All")
    all:SetRelativeWidth(0.24)
    all:SetCallback("OnClick", function() TickAll(true) end)
    row:AddChild(all)

    local none = AceGUI:Create("Button")
    none:SetText("None")
    none:SetRelativeWidth(0.24)
    none:SetCallback("OnClick", function() TickAll(false) end)
    row:AddChild(none)

    local later = AceGUI:Create("Button")
    later:SetText("Not now")
    later:SetRelativeWidth(0.48)
    later:SetCallback("OnClick", function() frame:Hide() end)
    row:AddChild(later)

    write = AceGUI:Create("Button")
    write:SetText("Write notes")
    write:SetFullWidth(true)
    write:SetDisabled(true)
    StyleAsPrimary(write)
    write:SetCallback("OnClick", function()
        -- The ones picked go to the note window; the rest stay on the list,
        -- so the chat link can still open it for them.
        local chosen, rest = {}, {}
        for i, data in ipairs(offer.people) do
            table.insert(picked[i] and chosen or rest, data)
        end
        if #chosen == 0 then return end
        offer.people = rest
        if #rest == 0 then self.raidOffers[id] = nil end
        frame:Hide()
        self:QueueBatch(chosen, true)
    end)
    frame:AddChild(write)
end

-- Starts or stops the repeating chat reminder and the minimap tint to match
-- whether anything is waiting.
function ReviewPrompt:UpdateReminders()
    local waiting = self:HasWaiting()
    if waiting and not self.reminderTicker then
        self.reminderTicker = C_Timer.NewTicker(REMINDER_SECONDS, function() self:Remind() end)
    elseif not waiting and self.reminderTicker then
        self.reminderTicker:Cancel()
        self.reminderTicker = nil
    end
    addon:GetModule("MinimapButton"):SetAttention(waiting)
end

----------------------------------------------------------------------
-- Surviving a /reload or relog
----------------------------------------------------------------------
-- Notes that are still waiting (open or put off with Later) are written to the
-- saved variables when the game logs out or reloads, and picked up again a few
-- seconds after the next login, so a /reload doesn't throw them away. Kept
-- outside `global` (in AlliesJournalDB.pendingNotes) so it never ends up in an
-- export, and only for a while: after 24 hours it is dropped.

local PENDING_MAX_AGE = 24 * 3600

function ReviewPrompt:OnEnable()
    self:RegisterEvent("PLAYER_LOGOUT", "SavePending")
    C_Timer.After(3, function() self:RestorePending() end)
end

function ReviewPrompt:SavePending()
    local db = AlliesJournalDB
    if not db then return end
    db.pendingNotes = nil
    -- Saved even while a saved note is being edited: they're still waiting.
    if not self.group or self:PendingCount() == 0 then return end

    local chatLog = addon:GetModule("ChatLog")
    local chat = {}
    for _, member in ipairs(self.group) do
        local guid = member.data and member.data.guid
        if member.status == "pending" and guid and chatLog.messages[guid] then
            chat[guid] = chatLog.messages[guid]
        end
    end
    db.pendingNotes = {
        savedAt = time(),
        index = self.groupIndex or 1,
        -- On screen (or behind a note being edited), not put off with Later.
        open = not self.groupHidden,
        members = self.group,
        chat = chat,
    }
end

function ReviewPrompt:RestorePending()
    local db = AlliesJournalDB
    local saved = db and db.pendingNotes
    if not saved then return end
    db.pendingNotes = nil  -- used up either way; saved again at the next logout

    if self.group then return end  -- something has already started
    if type(saved) ~= "table" or type(saved.members) ~= "table" or not saved.savedAt then return end
    if time() - saved.savedAt > PENDING_MAX_AGE then return end

    local members = {}
    for _, member in ipairs(saved.members) do
        if type(member) == "table" and type(member.data) == "table" and type(member.form) == "table"
            and member.data.nameRealm then
            table.insert(members, member)
        end
    end
    if #members == 0 then return end

    local chatLog = addon:GetModule("ChatLog")
    for guid, messages in pairs(saved.chat or {}) do
        if type(messages) == "table" then chatLog.messages[guid] = messages end
    end

    self.group = members
    self.groupIndex = math.min(saved.index or 1, #members)
    self.groupHidden = true
    if self:PendingCount() == 0 then
        self.group, self.groupIndex, self.groupHidden = nil, nil, false
        return
    end

    if saved.open then
        self:GroupReopen()
    else
        self:UpdateReminders()
    end
    local waiting = self:PendingCount()
    addon:Print(string.format("Your %d note%s still waiting were kept through the reload. %s",
        waiting, waiting == 1 and "" or "s", NOTES_LINK))
end
