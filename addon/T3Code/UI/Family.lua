-- The thread header has tabs for its conversations and, separately, links
-- to related work (subagents, forks and threads on other computers).

local _, ns = ...
local UI = ns.UI

local F = {}
ns.Family = F

local BAR_H = 24
local KIDS_MIN_W, KIDS_MAX_W = 110, 260

---------------------------------------------------------------------------
-- Wording

local UP_LEAD = { sub = "Started by:", fork = "Forked from:", side = "Side chat of:" }
local KIDS_NOUN = { sub = "Subagents", fork = "Forks", side = "Side chats", sent = "Sent to other computers" }

local function StatusWord(s)
	if not s then return "" end
	return ns.Color(ns.Store.StatusColor(s), ns.Store.StatusText(s))
end

-- How the open thread came from `up`: "Started by:", "Sent from laptop:", ...
function F.UpLead(up)
	if up.k == "sent" then
		if up.id and up.env then return "Sent from " .. up.env .. ":" end
		return "Sent from another computer:"
	end
	return UP_LEAD[up.k] or UP_LEAD.sub
end

-- "Subagents (31) · 2 working": what the children are, how many, and how many need the
-- player or are still busy.
function F.KidsLabel(kids)
	local kind = kids[1].k
	local need, busy = 0, 0
	for _, kid in ipairs(kids) do
		if kid.k ~= kind then kind = nil end
		if kid.s == "input" or kid.s == "plan" then
			need = need + 1
		elseif kid.s == "working" or kid.s == "waiting" then
			busy = busy + 1
		end
	end
	local text = string.format("%s (%d)", KIDS_NOUN[kind] or "Started here", #kids)
	if need > 0 then
		return text .. ns.Color(ns.Store.StatusColor("input"), string.format(" · %d %s", need, need == 1 and "needs you" or "need you"))
	elseif busy > 0 then
		return text .. ns.Color(ns.Store.StatusColor("working"), string.format(" · %d working", busy))
	end
	return text
end

-- The Kids list: a row per child in the order they started, the status first so a long
-- title can't push it out of sight.
function F.KidsOptions(kids)
	local options = {}
	for _, kid in ipairs(kids) do
		local label = StatusWord(kid.s) .. "  " .. kid.t
		if kid.env then label = label .. ns.Color("grey", "  · " .. kid.env) end
		table.insert(options, { value = kid.id, label = label })
	end
	return options
end

---------------------------------------------------------------------------
-- Keep the main conversation and its side chats together. The parent
-- snapshot lists all its chats, while a child only knows its own parent.
-- Retain these small labels during the round trip, never message bodies.

local function ChatTab(parent, width)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(width, 26)
	local theme = ns.Theme.Get()
	b.Text = UI.Text(b, "GameFontHighlightSmall", "CENTER")
	b.Text:SetPoint("LEFT", 5, 1)
	b.Text:SetPoint("RIGHT", -5, 1)
	b.Text:SetWordWrap(false)
	b.Fill = ns.Theme.Solid(b, theme and theme.selected or { 1, 0.82, 0, 0.09 })
	b.Fill:SetAllPoints()
	b.Line = ns.Theme.Solid(b, theme and theme.accent or { 1, 0.82, 0 })
	b.Line:SetPoint("BOTTOMLEFT")
	b.Line:SetPoint("BOTTOMRIGHT")
	b.Line:SetHeight(2)
	ns.Theme.Solid(b, theme and theme.hover or { 1, 1, 1, 0.12 }, "HIGHLIGHT"):SetAllPoints()
	b:SetScript("OnClick", function(self) F:OpenChat(self.target) end)
	UI.Tooltip(b, function(self) return self.title end, function(self) return self.tip end)
	return b
end

local function ChatStrip(right, header)
	local strip = CreateFrame("Frame", nil, right)
	strip:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -3)
	strip:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, -3)
	strip:SetHeight(26)
	strip:Hide()
	local theme = ns.Theme.Get()
	local rule = ns.Theme.Solid(strip, theme and theme.hairline or { 0.45, 0.36, 0.2, 0.6 })
	rule:SetPoint("BOTTOMLEFT")
	rule:SetPoint("BOTTOMRIGHT")
	rule:SetHeight(1)
	strip.Main = ChatTab(strip, 94)
	strip.Main:SetPoint("LEFT")
	strip.First = ChatTab(strip, 102)
	strip.First:SetPoint("LEFT", strip.Main, "RIGHT", 2, 0)
	strip.Second = ChatTab(strip, 102)
	strip.Second:SetPoint("LEFT", strip.First, "RIGHT", 2, 0)
	local more = ns.Actions.Link(strip, "More…", 64, function(self) UI.OpenList(self) end)
	more:SetPoint("LEFT", strip.Second, "RIGHT", 2, 0)
	more.options, more.listWidth, more.listAlignRight = {}, 340, true
	more.Update = function(self) self.value = nil end
	more.onChange = function(id) F:OpenChat(id) end
	UI.Tooltip(more, "All side chats")
	strip.More = more
	strip.buttons = { strip.Main, strip.First, strip.Second, more }
	return strip
end

local function ShowTab(tab, target, label, title, status)
	if not target then tab:Hide() tab.target = nil return end
	local active = target == ns.viewId
	tab.target, tab.title, tab.tip = target, title or label, StatusWord(status)
	if tab.label ~= label or tab.active ~= active then
		tab.label, tab.active = label, active
		tab.Text:SetText(label)
		tab.Fill:SetShown(active)
		tab.Line:SetShown(active)
		local theme = ns.Theme.Get()
		if theme then ns.Theme.SetText(tab.Text, active and theme.accent or theme.text)
		elseif active then tab.Text:SetTextColor(1, 0.82, 0)
		else tab.Text:SetTextColor(0.85, 0.85, 0.85) end
	end
	tab:Show()
end

local function FindChat(group, id)
	if not group then return end
	for i, chat in ipairs(group.sides) do if chat.id == id then return i end end
end

function F:RememberSide(parent, child)
	self.chatLayout = nil
	local group = self.group
	if not group or group.main ~= parent then
		local t = ns.Store:Thread(parent)
		group = { main = parent, title = t and t.title, sides = {} }
		self.group = group
	end
	local i = FindChat(group, child) or #group.sides + 1
	local t = ns.Store:Thread(child)
	if t or not group.sides[i] then group.sides[i] = { id = child, t = t and t.title or "Side chat", s = t and t.s } end
	group.last = child
end

function F:ChatParent()
	if ns.Main.mode ~= "thread" then return end
	local fam = ns.Store:Family()
	if fam and fam.up and fam.up.k == "side" then return fam.up.id end
	if FindChat(self.group, ns.viewId) then return self.group.main end
end

function F:OpenChat(id)
	if not id or id == ns.viewId then return end
	ns.Main:SelectThread(id)
	if ns.Gamepad.capturing then
		for _, tab in ipairs(self.tabs.buttons) do
			if tab.target == id and tab:IsVisible() then ns.Gamepad:Highlight(tab) return end
		end
	end
end

-- Opening a chat must leave its way back in place while its view loads.
function F:RefreshChats(fam)
	local id = ns.Main.mode == "thread" and ns.viewId
	local view = ns.Store:View()
	local loaded = view and not view.loading
	-- The family is its own snapshot part. Streaming and status ticks can
	-- reuse the tabs, the filtered child list and any open dropdown.
	local cached = self.chatLayout
	if cached and cached.fam == fam and cached.id == id and cached.loaded == loaded then
		return cached.up, cached.kids
	end
	local up = fam and fam.up
	local others, sides = {}, {}
	for _, kid in ipairs(fam and fam.kids or {}) do
		local list = kid.k == "side" and sides or others
		list[#list + 1] = kid
	end
	local group = self.group
	if not id then
		group = nil
	elseif up and up.k == "side" and up.id then
		self:RememberSide(up.id, id)
		group = self.group
		group.title, group.status = up.t, up.s
		up = nil
		-- A side chat can itself start a side chat.
		for _, kid in ipairs(sides) do
			if not FindChat(group, kid.id) then table.insert(group.sides, kid) end
		end
	elseif #sides > 0 then
		local t = ns.Store:Thread(id)
		group = { main = id, title = t and t.title, status = t and t.s, sides = sides,
			last = group and group.main == id and group.last }
	elseif fam or loaded or not (group and (group.main == id or FindChat(group, id))) then
		group = nil
	end
	self.group = group
	local tabs = self.tabs
	tabs:SetShown(group ~= nil)
	if group then
		ShowTab(tabs.Main, group.main, "Main chat", group.title, group.status)
		local count = #group.sides
		local second = math.max(2, FindChat(group, group.last) or 2)
		local function Side(tab, i)
			local chat = group.sides[i]
			ShowTab(tab, chat and chat.id, count == 1 and "Side chat" or ("Side chat " .. i), chat and chat.t, chat and chat.s)
		end
		Side(tabs.First, 1)
		Side(tabs.Second, second)
		local more = tabs.More
		more:SetShown(count > 2)
		if count > 2 then
			more.options = {}
			for i, chat in ipairs(group.sides) do
				table.insert(more.options, { value = chat.id, label = "Side chat " .. i .. "  ·  " .. chat.t })
			end
			local open = UI.ListOpen()
			if open and open.owner == more then UI.RefreshList() end
		end
	end
	local kids = #others > 0 and others or nil
	self.chatLayout = { id = id, fam = fam, loaded = loaded, up = up, kids = kids }
	return up, kids
end

---------------------------------------------------------------------------
-- The bar

function F:Create(right, header)
	self.tabs = ChatStrip(right, header)
	local bar = CreateFrame("Frame", nil, right)
	bar:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -3)
	bar:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, -3)
	bar:SetHeight(BAR_H)
	bar:Hide()
	local theme = ns.Theme.Get()
	local line = bar:CreateTexture(nil, "ARTWORK")
	if theme then
		ns.Theme.Paint(line, theme.hairline)
	else
		line:SetColorTexture(0.45, 0.36, 0.2, 0.6)
	end
	line:SetHeight(1)
	line:SetPoint("BOTTOMLEFT")
	line:SetPoint("BOTTOMRIGHT")

	local up = CreateFrame("Button", nil, bar)
	up:SetHeight(BAR_H - 2)
	-- A sender on a computer the bridge doesn't know can't be opened, but its tooltip
	-- still says why.
	up:SetMotionScriptsWhileDisabled(true)
	local hl = up:CreateTexture(nil, "HIGHLIGHT")
	if theme then
		ns.Theme.Paint(hl, theme.hover)
	else
		hl:SetAtlas("Options_List_Hover")
		hl:SetAlpha(0.5)
	end
	hl:SetAllPoints()
	up.Icon = up:CreateTexture(nil, "ARTWORK")
	up.Icon:SetSize(14, 14)
	up.Icon:SetPoint("LEFT", 4, 0)
	if not UI.SetIcon(up.Icon, "common-icon-backarrow", 14) then
		up.Icon:SetAtlas("common-icon-backarrow")
		if not up.Icon:GetAtlas() then up.Icon:SetAtlas("common-dropdown-icon-back") end
	end
	up.Icon:SetRotation(-math.pi / 2)
	up.Text = up:CreateFontString(nil, "ARTWORK", UI.Font("GameFontHighlightSmall"))
	up.Text:SetPoint("LEFT", up.Icon, "RIGHT", 6, 0)
	up.Text:SetJustifyH("LEFT")
	up.Text:SetWordWrap(false)
	up.Status = up:CreateFontString(nil, "ARTWORK", UI.Font("GameFontHighlightSmall"))
	up.Status:SetPoint("LEFT", up.Text, "RIGHT", 8, 0)
	up:SetScript("OnClick", function(self)
		if not self.target then return end
		PlaySound(SOUNDKIT.IG_QUEST_LOG_OPEN or SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
		F:Open(self.target, "kids")
	end)
	UI.Tooltip(up, function(self) return self.title end, function(self) return self.tip end)
	up:SetScript("OnSizeChanged", function() F:Fit() end)
	bar.Up = up

	-- Like Snooze: a button that opens the shared list, so it carries what the list
	-- reads from its owner.
	local kids = UI.Button(bar, "", KIDS_MIN_W, function(self) UI.OpenList(self) end)
	kids:SetPoint("RIGHT", -2, 0)
	kids.options = {}
	kids.listWidth = 380
	kids.listAlignRight = true
	kids.Update = function(self) self.value = nil end
	kids.onChange = function(id) F:Open(id, "up") end
	UI.Tooltip(kids, function(self) return self:GetText() end, "Threads this one started. Pick one to open it.")
	bar.Kids = kids

	self.bar = bar
end

-- The bar hangs off the window; a rebuilt window needs a new one.
function F:Teardown()
	self.bar, self.tabs, self.chatLayout = nil, nil, nil
end

-- The status sits right after the title, so cut the title short enough to leave it room.
function F:Fit()
	local up = self.bar.Up
	local width = up:GetWidth() or 0
	if width < 100 then return end -- not laid out yet; OnSizeChanged comes back
	local status = up.Status:GetUnboundedStringWidth() or 0
	local room = width - 24 - (status > 0 and status + 8 or 0) - 6
	up.Text:SetWidth(math.max(40, math.min(up.Text:GetUnboundedStringWidth() or room, room)))
end

-- Show the open thread's relatives, or hide the bar. The conversation hangs under
-- whichever of the bar and the header is lowest.
function F:Refresh()
	local bar = self.bar
	if not bar then return end
	local fam = ns.Main.mode == "thread" and ns.Store:Family() or nil
	local up, kids = self:RefreshChats(fam)
	local above = self.tabs:IsShown() and self.tabs or ns.Transcript.header
	if bar.above ~= above then
		bar.above = above
		bar:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, -3)
		bar:SetPoint("TOPRIGHT", above, "BOTTOMRIGHT", 0, -3)
	end
	local shown = (up or kids) and true or false
	bar:SetShown(shown)
	ns.Transcript:SetTop(shown and bar or above)
	if not shown then
		self:LandBack(false)
		return
	end

	local k = bar.Kids
	k:SetShown(kids ~= nil)
	if kids then
		k:SetText(F.KidsLabel(kids))
		k:SetWidth(math.min(KIDS_MAX_W, math.max(KIDS_MIN_W, math.ceil(k:GetTextWidth() or 0) + 28)))
		if k.fam ~= fam then
			k.fam = fam
			k.options = F.KidsOptions(kids)
			local open = UI.ListOpen()
			if open and open.owner == k then UI.RefreshList() end
		end
	end

	local b = bar.Up
	b:SetShown(up ~= nil)
	if up then
		local lead = F.UpLead(up)
		b.target = up.id
		b:SetEnabled(up.id ~= nil)
		b.Icon:SetDesaturated(up.id == nil)
		if up.id then
			b.Text:SetText(ns.Color("gold", lead) .. " " .. up.t)
			b.Status:SetText(StatusWord(up.s))
			b.tip = "Open the thread this one came from."
		else
			b.Text:SetText(ns.Color("grey", lead .. " " .. up.t))
			b.Status:SetText("")
			b.tip = "It came from a computer the bridge doesn't know. Add that computer with t3code-wow env add on your desktop to open it here."
		end
		b.title = up.t
		b:ClearAllPoints()
		b:SetPoint("LEFT", 2, 0)
		if kids then b:SetPoint("RIGHT", k, "LEFT", -8, 0) else b:SetPoint("RIGHT", -2, 0) end
		self:Fit()
	end
	self:LandBack(shown)
end

-- Open relative `id`. `back` names the control that leads back where the player came
-- from: "up" after going down to a child, "kids" after going up to a parent. The
-- controller cursor waits on the message box until the new thread's bar shows it.
function F:Open(id, back)
	self.back = { id = id, to = back }
	ns.Gamepad:Park(ns.Main.composer)
	ns.Main:SelectThread(id)
end

function F:LandBack(shown)
	local back = self.back
	if not back then return end
	if back.id ~= ns.viewId then
		self.back = nil
	elseif shown then
		self.back = nil
		ns.Gamepad:Land(back.to == "up" and self.bar.Up or self.bar.Kids)
	elseif ns.Store:View() then
		-- Its snapshot came with no family to show, so nothing leads back.
		self.back = nil
		ns.Gamepad:Land(nil)
	end
end
