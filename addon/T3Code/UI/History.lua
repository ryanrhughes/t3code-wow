-- Search and paging share the transcript. The bridge freezes the page until
-- Latest, so an incoming reply doesn't move a result out from under the player.
local _, ns = ...
local UI = ns.UI
local H = {}
ns.History = H

function H:Create(right)
	local inset = ns.Transcript.inset
	local bar = CreateFrame("Frame", nil, inset)
	bar:SetPoint("TOPLEFT", 8, -4)
	bar:SetPoint("TOPRIGHT", -6, -4)
	bar:SetHeight(28)
	bar:Hide()
	self.bar = bar
	bar.Latest = UI.Button(bar, "Latest", 68, function() H:Latest() end)
	bar.Latest:SetPoint("RIGHT")
	bar.Next = UI.Button(bar, "Next", 52, function() H:Find("next") end)
	bar.Next:SetPoint("RIGHT", bar.Latest, "LEFT", -4, 0)
	bar.Prev = UI.Button(bar, "Prev", 52, function() H:Find("prev") end)
	bar.Prev:SetPoint("RIGHT", bar.Next, "LEFT", -4, 0)
	UI.Tooltip(bar.Latest, "Return to the latest messages", "Close search and follow new replies.")
	UI.Tooltip(bar.Prev, "Find an older match")
	UI.Tooltip(bar.Next, "Find a newer match")
	local box = CreateFrame("EditBox", nil, bar, "SearchBoxTemplate")
	bar.Search = box
	box:SetPoint("LEFT", 4, 0)
	box:SetPoint("RIGHT", bar.Prev, "LEFT", -8, 0)
	box:SetHeight(20)
	box:SetAutoFocus(false)
	box:SetMaxLetters(160)
	local theme = ns.Theme.Get()
	if theme then
		ns.Theme.Solid(box, theme.panel, "ARTWORK"):SetAllPoints()
		ns.Theme.Edges(box, theme.controlBorder)
		UI.UseLineSearch(box)
	end
	box:SetScript("OnEnterPressed", function() H:Find(IsShiftKeyDown() and "next" or "prev") end)
	box:SetScript("OnEscapePressed", function() H:Latest() end)
	box:HookScript("OnTextChanged", function() H:UpdateButtons() end)
	local toggle = ns.Actions.Link(right.ComposerInset, "Find", 38, function() H:Toggle() end)
	toggle:SetPoint("BOTTOMLEFT", 5, 2)
	UI.Tooltip(toggle, "Find in conversation", "Search older messages too. Press Ctrl+F while typing a message.")
	self.toggle = toggle
	right.Hint:ClearAllPoints()
	right.Hint:SetPoint("BOTTOMLEFT", toggle, "BOTTOMRIGHT", 6, 3)
	right.Hint:SetPoint("BOTTOMRIGHT", right.Counter, "BOTTOMLEFT", -6, 0)
	right.Hint:SetWordWrap(false)
	self:UpdateButtons()
end

function H:Show(show)
	local bar = self.bar
	if not bar or show == bar:IsShown() then return end
	bar:SetShown(show)
	if not show then
		bar.Search:ClearFocus()
		bar.Search:SetText("")
	end
	ns.Transcript.scrollBox:SetPoint("TOPLEFT", ns.Transcript.inset, "TOPLEFT", 4, show and -34 or -4)
end

function H:Toggle()
	ns.Draft:Close()
	if self.bar:IsShown() then return self:Latest() end
	self:Show(true)
	self.bar.Search:SetFocus()
	self.bar.Search:HighlightText()
end

function H:UpdateButtons()
	if not self.bar then return end
	local text = strtrim(self.bar.Search:GetText() or "")
	local matched = self.query == text
	self.bar.Prev:SetText(self.pending and "…" or (matched and "Prev" or "Find"))
	self.bar.Prev:SetEnabled(not self.pending and text ~= "")
	self.bar.Next:SetEnabled(not self.pending and matched)
end

function H:Request(action, value, ...)
	if self.pending and action ~= "latest" then return end
	local id = ns.Transport:Send("history", ns.viewId, action, value, ...)
	if not id then return end
	self.pending = { id = id, action = action, value = value }
	self:UpdateButtons()
end

function H:Find(direction)
	local query = strtrim(self.bar.Search:GetText() or "")
	if query == "" then return end
	self:Request(self.query == query and direction or "find", query)
end

function H:Latest()
	local v = ns.Store:View()
	if self.pending or (v and v.history) then self:Request("latest") end
	self.query = nil
	self:Show(false)
end

function H:Jump(q)
	ns.Draft:Close()
	if not q.key then return end
	if q.thread and q.thread ~= ns.viewId then
		ns.Main:SelectThread(q.thread)
		self.jump = q
	else
		self:Request("jump", q.key, q.token or q.jump or "", q.from or "", q.to or "")
	end
end

function H:Refresh()
	if ns.Draft.active then return end
	local v = ns.Main.mode == "thread" and ns.Store:View()
	local enabled = not not (v and v.browse)
	if self.toggle:IsShown() ~= enabled then self.toggle:SetShown(enabled) end
	if not v or not v.browse then self:Show(false) return end
	if self.browsing and not v.history then
		self.query = nil
		self:Show(false)
		ns.Transcript.followBottom = true
	end
	self.browsing = v.history ~= nil
	if self.jump and self.jump.thread == ns.viewId then
		local quote = self.jump
		self.jump = nil
		self:Jump(quote)
	end
	if v.history and not (self.pending and self.pending.action == "latest") then self:Show(true) end
end

-- Scroll once, after the data provider has been replaced. A style change or
-- an image arriving on the same page must not move the reader a second time.
function H:Position(v, items, box)
	local h = ns.Main.mode == "thread" and v and v.history
	if not h then self.positioned = nil return end
	if self.positioned == h.cmd then return end
	self.positioned = h.cmd
	if h.focus then
		for i, ed in ipairs(items) do
			if ed.kind == "msg" and ed.msg.k == h.focus then
				box:ScrollToElementDataIndex(i, ScrollBoxConstants.AlignCenter, nil, true)
				return
			end
		end
	end
	if h.forward then
		box:ScrollToElementDataIndex(1, ScrollBoxConstants.AlignCenter, nil, true)
	else
		box:ScrollToEnd(ScrollBoxConstants.NoScrollInterpolation)
	end
end

-- Only an empty composer or an unchanged recall participates. Typing
-- anything, including while the response is in flight, wins over history.
function H:Recall(key)
	local v = ns.Store:View()
	if ns.Main.mode ~= "thread" or not v or not v.browse or self.recalling then return end
	local text = ns.Main.composer:GetInputText() or ""
	if text == "" then self.prompt = nil end
	if self.prompt and self.prompt.text ~= text then self.prompt = nil end
	if not self.prompt and (text ~= "" or key == "DOWN") then return end
	local id = ns.Transport:Send("recall", ns.viewId, key == "UP" and "older" or "newer", self.prompt and self.prompt.key or "")
	if id then self.recalling = { id = id, text = text } end
end

function H:ForgetPrompt()
	self.prompt, self.recalling = nil, nil
end

function H:Reset()
	self.pending, self.query, self.positioned, self.jump, self.browsing = nil, nil, nil, nil, nil
	self:ForgetPrompt()
	self:Show(false)
end

ns:On("ViewSelected", function() H:Reset() end)
ns:On("WindowHidden", function() H:ForgetPrompt() end)
ns:On("PageChanged", function() H:ForgetPrompt() end)
ns:On("CommandResult", function(r)
	local p = H.pending
	if p and p.id == r.id then
		H.pending = nil
		if r.ok then
			if p.action == "find" then H.query = p.value
			elseif p.action ~= "prev" and p.action ~= "next" then H.query = nil end
			if p.action == "latest" then ns.Transcript.followBottom = true end
		end
		H:UpdateButtons()
	end
	if H.recalling and H.recalling.id == r.id and r.ok == false then H.recalling = nil end
end)
ns:On("DataChanged", function()
	local read, pending = ns.Store.data.reader, H.recalling
	if not pending or not read or read.cmd ~= pending.id or read.thread ~= ns.viewId then return end
	H.recalling = nil
	local box = ns.Main.composer
	if ns.Main.mode ~= "thread" or (box:GetInputText() or "") ~= pending.text then return end
	local text = read.text or ""
	if read.cut or strlenutf8(text) > 2000 then
		ns.Print("That prompt is too long for the message box. Select a passage from it in the conversation.")
		H:Jump(read)
		return
	end
	H.prompt = read.key and { key = read.key, text = text } or nil
	box:SetText(text)
	box:GetEditBox():SetCursorPosition(#text)
	ns.Main:UpdateCounter()
end)
