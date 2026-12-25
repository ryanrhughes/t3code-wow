-- A "T3 Code" section beside the objective tracker: what's running, what needs
-- you, and what just finished. Click a line to open that thread. Classic keeps
-- the tracker's own header. Modern is a card on the window's ground, in the
-- theme's colors: a blue bar while a thread works, orange when it needs you.

local _, ns = ...
local Theme = ns.Theme

local K = {}
ns.Tracker = K

local MAX_LINES = 6
local WIDTH = 260

-- The section stays a child of UIParent. Never add a module or padding provider
-- to Blizzard's tracker: its layout runs through secure quest-item buttons.
local function AttachState()
	local p = ns.db.settings.trackerPoint
	if p then return "custom" end
	local otf = ObjectiveTrackerFrame
	if not otf then return "screen" end
	if not otf:IsShown() then return "replace" end
	if otf.IsCollapsed and otf:IsCollapsed() and otf.Header then return "header" end
	if otf.NineSlice and otf.NineSlice:IsShown() then return "below" end
	return "replace"
end

-- Forever stacks Quests by its TOP anchor, then hangs the remaining sections
-- from the one above. Offset just that anchor, keeping its original relative
-- frame (All Objectives or a preceding section). No game frame depends on ours.
local gap

local function QuestSpace(q, otf, height)
	if not q or not otf or q:IsForbidden() or q:GetParent() ~= otf then return 0 end
	if q:IsAnchoringRestricted() or q:IsAnchoringSecret() then return 0 end
	local point, relative, edge, x, y = q:GetPointByName("TOP")
	-- Blizzard replaces these anchors on a quest update. Only undo a gap if
	-- the point is still the one we set, never subtract it from a new layout.
	if gap and (gap.quest ~= q or gap.relative ~= relative or gap.edge ~= edge or gap.x ~= x or gap.y ~= y) then
		gap = nil
	end
	if not point or not relative or relative:IsForbidden() then return 0 end
	if relative == otf then
		if edge ~= "TOP" then return 0 end
	elseif edge ~= "BOTTOM" or relative:GetParent() ~= otf then
		return 0
	end
	local previous = gap and gap.height or 0
	-- The background ends just below the last objective. Count space already
	-- reserved so a full column doesn't alternate between two placements.
	local bottom = height > 0 and not otf.NineSlice:IsAnchoringSecret() and otf.NineSlice:GetBottom()
	local full = bottom and bottom + previous < height
	if full then height = 0 end
	if height == previous or InCombatLockdown() then return previous, full end
	local base = gap and gap.base or y
	q:SetPoint("TOP", relative, edge, x, base - height)
	gap = nil
	if height > 0 then
		-- Read back the client's rounded offset so successive refreshes don't drift.
		local applied = select(5, q:GetPointByName("TOP"))
		if not applied or applied == base then return 0 end
		gap = { quest = q, relative = relative, edge = edge, x = x, base = base, y = applied, height = height }
	end
	return height, full
end

-- A change in the distance to Quests tells us the game has laid it out again.
-- Watch our own frame and wait for that layout to finish, without hooking the
-- tracker or running addon code in its update.
local watch
local function WatchQuests(q, otf)
	if watch then return end
	watch = CreateFrame("Frame", nil, UIParent)
	watch:SetWidth(1)
	watch:SetPoint("TOP", otf, "TOP")
	watch:SetPoint("BOTTOM", q, "TOP")
	local Check = ns.Safe(function()
		watch.pending = false
		K:Place()
	end)
	watch:SetScript("OnSizeChanged", function()
		if gap and not watch.pending then
			watch.pending = true
			C_Timer.After(0, Check)
		end
	end)
end

function K:Place(force)
	local frame = self.frame
	if not frame or self.dragging then return end
	local state = AttachState()
	local otf = ObjectiveTrackerFrame
	local q = QuestObjectiveTracker
	local above = state == "below" and ns.db.settings.trackerAbove and frame:IsShown()
		and q and not q:IsForbidden() and q:IsShown() and q:GetParent() == otf
	local space = 0
	if above or gap then
		local scale = above and q:GetEffectiveScale() / frame:GetEffectiveScale() or 1
		local height = above and math.ceil((frame:GetHeight() + 4) / scale) or 0
		local reserved, full = QuestSpace(q, otf, height)
		if full then
			state = "beside"
		elseif above and reserved >= height then
			WatchQuests(q, otf)
			state, space = "above", reserved * scale
		end
	end

	local width = WIDTH
	if otf and state ~= "custom" and state ~= "screen" then
		local w = otf:GetWidth()
		if w and w > 120 then width = w end
	end
	if not force and self.attached == state and self.space == space and math.abs(width - frame:GetWidth()) < 1 then return end
	self.attached, self.space = state, space
	frame:ClearAllPoints()
	if state == "custom" then
		local p = ns.db.settings.trackerPoint
		frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
	elseif state == "above" then
		frame:SetPoint("TOPLEFT", q, "TOPLEFT", 0, space)
	elseif state == "beside" then
		-- No room to shift the quests down without pushing one off the screen.
		local left = q:GetLeft()
		if left and left * q:GetEffectiveScale() < (width + 20) * frame:GetEffectiveScale() then
			frame:SetPoint("TOPLEFT", q, "TOPRIGHT", 20, 0)
		else
			frame:SetPoint("TOPRIGHT", q, "TOPLEFT", -20, 0)
		end
	elseif state == "below" then
		frame:SetPoint("TOP", otf.NineSlice, "BOTTOM", 0, -2)
		frame:SetPoint("LEFT", otf, "LEFT", 0, 0)
	elseif state == "header" then
		frame:SetPoint("TOP", otf.Header, "BOTTOM", 0, -6)
		frame:SetPoint("LEFT", otf, "LEFT", 0, 0)
	elseif state == "replace" then
		frame:SetPoint("TOPLEFT", otf, "TOPLEFT", 0, 0)
	else
		frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -320, -220)
	end
	frame:SetWidth(width)
end

function K:Dock(above)
	if above and not QuestObjectiveTracker then
		ns.Print("This version of WoW has no quest section to move above.")
		return
	end
	ns.db.settings.trackerPoint = nil
	ns.db.settings.trackerAbove = above
	self:Place(true)
	if above and self.attached == "beside" then
		ns.Print("The quest list is full. T3 Code will move above Quests when there's room.")
	elseif above and InCombatLockdown() and self.attached ~= "above" then
		ns.Print("T3 Code will move above Quests after combat.")
	end
	if ns.Main.page == "settings" then ns.Settings:Refresh() end
end

local function Font(name, fallback)
	return _G[name] and name or fallback
end

local function TitleFont() return Font("ObjectiveTrackerHeaderFont", "GameFontNormalMed2") end
local function LineFont() return Font("ObjectiveTrackerLineFont", "GameFontHighlightSmall") end

-- The modern card's second row: plain words, no objective-tracker dash or color codes.
local function Plain(t)
	if t.s == "working" then
		return string.format("%s · %s", t.l or "Working", ns.Duration(time() - (t.st or time()))), "working"
	elseif t.s == "waiting" then
		return string.format("%s · %s", t.l or "Waiting", ns.Duration(time() - (t.st or time()))), "waiting"
	elseif t.s == "input" or t.s == "plan" then
		return t.l or "Needs you", "needs"
	elseif t.s == "failed" then
		return "Failed", "failed"
	end
	return "Finished · " .. ns.Ago(t.u), "done"
end

-- The bar down a line's left edge, by kind, in the theme's colors: blue while it
-- works, orange when it needs you, red when it failed.
local MARK = { working = "blue", needs = "orange", failed = "red" }

-- The kit's flat font, colored from the theme.
local function Flat(fs, font)
	fs:SetFontObject(font)
	fs:SetShadowOffset(0, 0)
end

-- A line's second row, and the colour of its dot.
local function SubText(t)
	if t.s == "working" then
		return string.format("- %s (%s)", t.l or "Working", ns.Duration(time() - (t.st or time()))), 0.29, 0.62, 1
	elseif t.s == "waiting" then
		return string.format("- %s (%s)", ns.Color("grey", t.l or "Waiting"), ns.Duration(time() - (t.st or time()))), 0.55, 0.6, 0.7
	elseif t.s == "input" or t.s == "plan" then
		return "- " .. ns.Color("orange", t.l or "Needs you"), 1, 0.6, 0.2
	elseif t.s == "failed" then
		return "- " .. ns.Color("red", "Failed"), 1, 0.25, 0.25
	end
	return "- " .. ns.Color("green", "Finished") .. ns.Color("grey", " " .. ns.Ago(t.u)), 0.3, 0.9, 0.3
end

local function CreateLine(parent)
	local b = CreateFrame("Button", nil, parent)
	b:RegisterForClicks("LeftButtonUp")
	b.Dot = b:CreateTexture(nil, "ARTWORK")
	b.Dot:SetTexture("Interface\\Buttons\\WHITE8X8")
	b.Dot:SetMask("Interface\\CharacterFrame\\TempPortraitAlphaMask")
	b.Dot:SetSize(8, 8)
	b.Dot:SetPoint("TOPLEFT", 4, -5)
	b.Title = b:CreateFontString(nil, "ARTWORK", TitleFont())
	b.Title:SetPoint("TOPLEFT", 18, 0)
	b.Title:SetPoint("RIGHT", -4, 0)
	b.Title:SetJustifyH("LEFT")
	b.Title:SetWordWrap(false)
	b.Sub = b:CreateFontString(nil, "ARTWORK", LineFont())
	b.Sub:SetPoint("TOPLEFT", b.Title, "BOTTOMLEFT", 0, -2)
	b.Sub:SetPoint("RIGHT", -4, 0)
	b.Sub:SetJustifyH("LEFT")
	b.Sub:SetWordWrap(false)
	b.Bar = b:CreateTexture(nil, "ARTWORK")
	b.Bar:Hide()
	b.Hover = b:CreateTexture(nil, "BACKGROUND")
	b.Hover:SetAllPoints()
	b.Hover:Hide()
	b:SetHeight(36)
	b:SetScript("OnEnter", function(self)
		local theme = Theme.Get()
		if theme then
			Theme.Paint(self.Hover, theme.hover)
			self.Hover:Show()
		else
			self.Title:SetTextColor(1, 1, 1)
		end
		local t = self.thread
		if not t then return end
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		local tr, tg, tb = 1, 0.82, 0
		if theme then tr, tg, tb = theme.text[1], theme.text[2], theme.text[3] end
		GameTooltip:SetText(t.title, tr, tg, tb, 1, true)
		GameTooltip:AddLine(ns.Store:ProjectName(t.p), 0.7, 0.7, 0.7)
		if t.last then GameTooltip:AddLine(t.last, 1, 1, 1, true) end
		GameTooltip:AddLine("Click to open", 0.5, 0.5, 0.5)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function(self)
		if Theme.Get() then
			self.Hover:Hide()
		else
			self.Title:SetTextColor(OBJECTIVE_TRACKER_COLOR and OBJECTIVE_TRACKER_COLOR.Header.r or 1, OBJECTIVE_TRACKER_COLOR and OBJECTIVE_TRACKER_COLOR.Header.g or 0.82, OBJECTIVE_TRACKER_COLOR and OBJECTIVE_TRACKER_COLOR.Header.b or 0)
		end
		GameTooltip:Hide()
	end)
	b:SetScript("OnClick", function(self, mouse)
		local t = self.thread
		if not t then
			if self.action then self.action() end
			return
		end
		ns.Main:SelectThread(t.id, { show = true })
	end)
	return b
end

-- Shift lets the player move the section once without changing the lock.
-- A drag also gets a mouse-up, which shouldn't open or close the window.
local function SetupHeader(header, f)
	local clicked
	header:EnableMouse(true)
	header:RegisterForDrag("LeftButton")
	header:HookScript("OnMouseDown", function(_, button)
		if button == "LeftButton" then clicked = ns.db.settings.trackerLocked end
	end)
	header:SetScript("OnDragStart", function()
		clicked = false
		if ns.db.settings.trackerLocked and not IsShiftKeyDown() then return end
		f:StartMoving()
		K.dragging = header
	end)
	local function StopDrag()
		if K.dragging ~= header then return end
		K.dragging = nil
		f:StopMovingOrSizing()
		f:SetUserPlaced(false)
		local point, _, rel, x, y = f:GetPoint()
		ns.db.settings.trackerPoint = { point, rel, x, y }
		ns.db.settings.trackerAbove = false
		K:Place(true)
		if ns.Main.page == "settings" then ns.Settings:Refresh() end
	end
	header:SetScript("OnDragStop", StopDrag)
	header:HookScript("OnHide", StopDrag)
	header:SetScript("OnMouseUp", function(_, button)
		if button == "LeftButton" and clicked then
			clicked = false
			ns.Main:Toggle()
		end
	end)
	ns.UI.Tooltip(header, "T3 Code", function()
		if ns.db.settings.trackerLocked then return "Click to open or close. Hold Shift and drag to move the tracker." end
		return "Drag to move the tracker. Type /t3 lock to lock it in place."
	end)
end

function K:Create()
	if self.frame then return end
	local f = CreateFrame("Frame", "T3CodeTracker", UIParent)
	f:SetSize(WIDTH, 40)
	f:SetFrameStrata("LOW")
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	self.frame = f

	local header
	if C_AddOns.IsAddOnLoaded("Blizzard_ObjectiveTracker") and ObjectiveTrackerModuleHeaderMixin then
		header = CreateFrame("Frame", nil, f, "ObjectiveTrackerModuleHeaderTemplate")
		header:SetPoint("TOPLEFT", 0, 0)
	else
		header = CreateFrame("Frame", nil, f)
		header:SetSize(WIDTH, 26)
		header:SetPoint("TOPLEFT")
		header.Text = header:CreateFontString(nil, "ARTWORK", "GameFontNormalMed2")
		header.Text:SetPoint("LEFT", 7, 0)
		local line = header:CreateTexture(nil, "ARTWORK")
		line:SetColorTexture(0.8, 0.6, 0.1, 0.8)
		line:SetHeight(1)
		line:SetPoint("BOTTOMLEFT")
		line:SetPoint("BOTTOMRIGHT")
		header.MinimizeButton = CreateFrame("Button", nil, header)
		header.MinimizeButton:SetSize(16, 16)
		header.MinimizeButton:SetPoint("RIGHT", -2, 0)
		header.MinimizeButton:SetNormalAtlas("common-button-list-minus")
		header.MinimizeButton:SetScript("OnClick", function() f:ToggleCollapsed() end)
		function header:SetCollapsed(c)
			self.MinimizeButton:SetNormalAtlas(c and "common-button-list-plus" or "common-button-list-minus")
		end
	end
	header.Text:SetText("T3 Code")
	SetupHeader(header, f)
	f.Header = header

	-- The module header template calls GetParent():ToggleCollapsed().
	function f:ToggleCollapsed()
		ns.db.settings.trackerCollapsed = not ns.db.settings.trackerCollapsed
		K:Refresh()
	end

	f.Lines = {}
end

local BAND = 22

-- The modern card, on the window's ground. Built the first time the modern design is on, then shown or
-- hidden with the design so the classic header stays the one the tracker knows.
function K:EnsureModern()
	local f = self.frame
	if f.Modern then return end
	local theme = Theme.MODERN
	local bg = Theme.Solid(f, theme.windowBg)
	bg:SetAllPoints()
	local top, bottom, left, right = Theme.Edges(f, theme.hairline)
	local band = CreateFrame("Frame", nil, f)
	band:SetPoint("TOPLEFT")
	band:SetPoint("TOPRIGHT")
	band:SetHeight(BAND)
	band:SetFrameLevel((f:GetFrameLevel() or 1) + 5)
	SetupHeader(band, f)
	local label = band:CreateFontString(nil, "ARTWORK", "T3ModernBodyBold")
	label:SetPoint("LEFT", 10, 0)
	label:SetText("T3 Code")
	local chevron = CreateFrame("Button", nil, band)
	chevron:SetSize(16, 16)
	chevron:SetPoint("RIGHT", -4, 0)
	local icon = chevron:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints()
	icon:SetTexture(ns.UI.LineIcon("chevron-down"))
	chevron:SetScript("OnClick", function() f:ToggleCollapsed() end)
	label:SetPoint("RIGHT", chevron, "LEFT", -4, 0)
	label:SetJustifyH("LEFT")
	local rule = Theme.Solid(band, theme.hairline, "ARTWORK")
	rule:SetHeight(1)
	rule:SetPoint("BOTTOMLEFT", 1, 0)
	rule:SetPoint("BOTTOMRIGHT", -1, 0)
	f.Modern = { Bg = bg, Edges = { top, bottom, left, right }, Band = band, Chevron = icon, Rule = rule, Label = label }
end

-- The card is built once; the theme can change after, so paint it on each refresh.
local function PaintModern(f, theme)
	local m = f.Modern
	Theme.Paint(m.Bg, theme.windowBg)
	for _, edge in ipairs(m.Edges) do Theme.Paint(edge, theme.hairline) end
	Theme.Paint(m.Rule, theme.hairline)
	Theme.SetText(m.Label, theme.text)
	m.Chevron:SetVertexColor(theme.muted[1], theme.muted[2], theme.muted[3], 1)
end

local function ShowModern(f, on)
	local m = f.Modern
	if not m then return end
	m.Bg:SetShown(on)
	for _, edge in ipairs(m.Edges) do edge:SetShown(on) end
	m.Band:SetShown(on)
end

-- Back to the tracker's own fonts: the modern card set its own size, no shadow,
-- and its own colors.
local function Unflat(fs, name)
	fs:SetFontObject(name)
	fs:SetShadowOffset(1, -1)
	local obj = _G[name]
	if obj and obj.GetTextColor then fs:SetTextColor(obj:GetTextColor()) end
end

local function StyleClassic(b)
	if b.flat then
		b.flat = nil
		Unflat(b.Title, TitleFont())
		Unflat(b.Sub, LineFont())
	end
	b.Bar:Hide()
	b.Hover:Hide()
	b.Dot:Show()
	b.Dot:ClearAllPoints()
	b.Dot:SetPoint("TOPLEFT", 4, -5)
	b.Title:ClearAllPoints()
	b.Title:SetPoint("TOPLEFT", 18, 0)
	b.Title:SetPoint("RIGHT", -4, 0)
	b.Sub:ClearAllPoints()
	b.Sub:SetPoint("TOPLEFT", b.Title, "BOTTOMLEFT", 0, -2)
	b.Sub:SetPoint("RIGHT", -4, 0)
end

local function StyleModern(b, theme)
	b.Dot:Hide()
	b.Hover:Hide()
	b.Title:ClearAllPoints()
	b.Title:SetPoint("TOPLEFT", 12, -3)
	b.Title:SetPoint("RIGHT", -10, 0)
	b.Sub:ClearAllPoints()
	b.Sub:SetPoint("TOPLEFT", b.Title, "BOTTOMLEFT", 0, -1)
	b.Sub:SetPoint("RIGHT", -10, 0)
	Flat(b.Title, "T3ModernBody")
	Flat(b.Sub, "T3ModernSmallDim")
	b.flat = true
	Theme.SetText(b.Title, theme.text)
	Theme.SetText(b.Sub, theme.muted)
end

local function Mark(b, token)
	if not token then
		b.Bar:Hide()
		return
	end
	b.Bar:Show()
	b.Bar:ClearAllPoints()
	b.Bar:SetWidth(2)
	b.Bar:SetPoint("TOPLEFT", 0, 0)
	b.Bar:SetPoint("BOTTOMLEFT", 0, 0)
	Theme.Paint(b.Bar, token)
end

function K:Refresh(resetPosition)
	if not self.frame then return end
	local f = self.frame
	local s = ns.db.settings
	if not s.tracker then
		f:Hide()
		self:Place(resetPosition)
		return
	end

	local entries = {}
	for _, t in ipairs(ns.Store:Active()) do table.insert(entries, t) end
	for _, t in ipairs(ns.Store.data.threads) do
		if #entries >= MAX_LINES then break end
		if (t.s == "open" or t.s == "failed") and t.un then table.insert(entries, t) end
	end
	local state = ns.Transport:BridgeState()
	self.bridgeState = state
	local notice
	if state == "exhausted" then
		notice = { text = "Live updates paused", sub = "Click to /reload", action = function() ReloadUI() end }
	elseif #entries > 0 and (state == "stale" or state == "t3offline") then
		notice = { text = "Connection lost", sub = state == "stale" and "Is t3code-wow running?" or "T3 Code is offline" }
	end

	if #entries == 0 and not notice and not s.trackerAlways then
		f:Hide()
		self:Place(resetPosition)
		return
	end
	f:Show()
	local theme = Theme.Get()
	if theme then
		self:EnsureModern()
		PaintModern(f, theme)
		f.Header:Hide()
		ShowModern(f, true)
		local collapsed = s.trackerCollapsed and true or false
		f.Modern.Chevron:SetTexture(ns.UI.LineIcon(collapsed and "chevron-right" or "chevron-down"))
		f.Modern.Chevron:SetVertexColor(theme.muted[1], theme.muted[2], theme.muted[3], 1)
		f.Modern.Rule:SetShown(not collapsed)
	else
		ShowModern(f, false)
		f.Header:Show()
	end
	f.Header:SetCollapsed(s.trackerCollapsed and true or false)
	local y = theme and -BAND or -30
	local step = theme and 34 or 38
	local shown = 0
	if not s.trackerCollapsed then
		local function Line(i)
			local b = f.Lines[i]
			if not b then
				b = CreateLine(f)
				f.Lines[i] = b
			end
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", theme and 1 or 0, y)
			b:SetPoint("RIGHT", f, "RIGHT", theme and -1 or 0, 0)
			b:SetHeight(theme and 34 or 36)
			b:Show()
			y = y - step
			return b
		end
		for i, t in ipairs(entries) do
			if i > MAX_LINES then break end
			shown = shown + 1
			local b = Line(shown)
			b.thread, b.action = t, nil
			b.Title:SetText(t.title)
			if theme then
				local plain, kind = Plain(t)
				b.Sub:SetText(plain)
				StyleModern(b, theme)
				if kind == "needs" then Theme.SetText(b.Title, theme.orange) end
				Mark(b, MARK[kind] and theme[MARK[kind]])
			else
				StyleClassic(b)
				local hc = OBJECTIVE_TRACKER_COLOR and OBJECTIVE_TRACKER_COLOR.Header
				if hc then b.Title:SetTextColor(hc.r, hc.g, hc.b) else b.Title:SetTextColor(1, 0.82, 0) end
				local sub, r, g, bl = SubText(t)
				b.Sub:SetText(sub)
				b.Dot:SetVertexColor(r, g, bl)
			end
		end
		if notice then
			shown = shown + 1
			local b = Line(shown)
			b.thread, b.action = nil, notice.action
			if theme then
				b.Title:SetText(notice.text)
				b.Sub:SetText(notice.sub)
				StyleModern(b, theme)
				Theme.SetText(b.Title, theme.orange)
				Mark(b, theme.orange)
			else
				StyleClassic(b)
				b.Title:SetText(ns.Color("orange", notice.text))
				b.Sub:SetText("- " .. notice.sub)
				b.Dot:SetVertexColor(1, 0.6, 0.2)
			end
		end
	end
	for i = shown + 1, #f.Lines do f.Lines[i]:Hide() end
	if shown == 0 then
		f:SetHeight(theme and BAND or 34)
	else
		f:SetHeight(-y + (theme and 8 or 4))
	end
	self:Place(resetPosition)
end

ns:On("Login", function()
	-- Earlier versions parked the section beside the tracker; start attached once.
	if not ns.db.trackerAttached then
		ns.db.trackerAttached = true
		ns.db.settings.trackerPoint = nil
	end
	K:Create()
	K:Refresh()
end)

-- Follow the tracker when it collapses, empties or comes back.
C_Timer.NewTicker(0.5, ns.Safe(function() K:Place() end))
ns:On("Combat", function(inCombat) if not inCombat then K:Place() end end)
ns:On("DataChanged", function() K:Refresh() end)
ns:On("LinkChanged", function() K:Refresh() end)

-- Once a second only the elapsed times change, and the link can go stale on its own
-- clock (no update for a while) with no data arriving to say so. Watch both: the text
-- is cheap, and a state change rebuilds the section so a notice can appear.
function K:RefreshTimers()
	local f = self.frame
	if not f or not f:IsShown() then return end
	local state = ns.Transport:BridgeState()
	if state ~= self.bridgeState then
		self.bridgeState = state
		K:Refresh()
		return
	end
	for _, b in ipairs(f.Lines) do
		if b:IsShown() and b.thread then
			local sub = Theme.Get() and Plain(b.thread) or SubText(b.thread)
			if sub ~= b.Sub:GetText() then b.Sub:SetText(sub) end
		end
	end
end

C_Timer.NewTicker(1, ns.Safe(function()
	if K.frame and K.frame:IsShown() then K:RefreshTimers() end
end))
