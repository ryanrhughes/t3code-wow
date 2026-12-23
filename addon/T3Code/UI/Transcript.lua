-- Right side of the window: the selected thread's conversation, what the agent is
-- doing right now, and anything it is waiting on you for.

local _, ns = ...
local UI = ns.UI

local T = {}
ns.Transcript = T

T.echo = {}      -- threadId -> { text, at, after } sent but not yet in a snapshot
T.answers = {}   -- requestId -> { [questionId] = { value = true, ... } }

local QUICK_REPLIES = {
	"Carry on.",
	"Looks good, thanks.",
	"Explain that more simply.",
	"Try a different approach.",
}

local BODY_FONT = "GameFontHighlight"
local PAD_X = 10

---------------------------------------------------------------------------
-- Measuring text so rows get the right height

local measurer, measurerFont, measurerSpacing, measurerWidth
local measureCur, measurePrev, measureCount = {}, {}, 0
local BODY_SPACING = 2

local function Measure(text, width, font, spacing)
	font = font or BODY_FONT
	spacing = spacing or 0
	local rw = math.floor(width)
	local key = font .. "\0" .. spacing .. "\0" .. rw .. "\0" .. text
	local hit = measureCur[key]
	if hit then return hit end
	hit = measurePrev[key]
	if hit then
		measureCur[key] = hit
		measureCount = measureCount + 1
		return hit
	end
	if not measurer then
		measurer = UIParent:CreateFontString(nil, "BACKGROUND", BODY_FONT)
		measurer:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -5000, 5000)
		measurer:SetJustifyH("LEFT")
		measurer:SetNonSpaceWrap(true)
		measurer:SetAlpha(0)
	end
	if measurerFont ~= font then
		measurer:SetFontObject(font)
		measurerFont = font
	end
	if measurerSpacing ~= spacing then
		measurer:SetSpacing(spacing)
		measurerSpacing = spacing
	end
	if measurerWidth ~= width then
		measurer:SetWidth(width)
		measurerWidth = width
	end
	measurer:SetText(text)
	local h = math.ceil(measurer:GetStringHeight())
	if measureCount >= 512 then
		measurePrev, measureCur, measureCount = measureCur, {}, 0
	end
	measureCur[key] = h
	measureCount = measureCount + 1
	return h
end

function T:BodyWidth()
	local w = self.scrollBox and self.scrollBox:GetWidth() or 560
	if w < 100 then w = 560 end
	return w - PAD_X * 2 - 26
end

---------------------------------------------------------------------------
-- Element initializers

-- A reply's speaker turns red while that reply is read aloud, and a click on it then
-- stops the reading.
local function SpeakId(m)
	return m.actions and ("msg:" .. m.k) or m.n
end

local function ShowSpeak(button, m)
	button.reading = ns.Reading(ns.ReadingKey(ns.viewId, SpeakId(m)))
	UI.TintActive(button.Icon, button.reading)
end

local function OnSpeakClick(self)
	local m = self._t3Msg
	if not m then return end
	if ns.Reading(ns.ReadingKey(ns.viewId, SpeakId(m))) then ns.Hush() else ns.Speak(m.t, ns.viewId, SpeakId(m)) end
end

local function InitMessage(frame, ed)
	ns.Selection.Bind(frame, ed)
	if not frame.Body then
		frame.Label = frame:CreateFontString(nil, "ARTWORK", UI.Font("GameFontNormalSmall"))
		frame.Label:SetPoint("TOPLEFT", PAD_X, -6)
		frame.Body = frame:CreateFontString(nil, "ARTWORK", UI.Font(BODY_FONT))
		frame.Body:SetPoint("TOPLEFT", frame.Label, "BOTTOMLEFT", 0, -4)
		frame.Body:SetJustifyH("LEFT")
		frame.Body:SetJustifyV("TOP")
		frame.Body:SetNonSpaceWrap(true)
		frame.Body:SetSpacing(BODY_SPACING)
		frame.Speak = UI.IconButton(frame, "voicechat-icon-speaker", 18, nil, nil)
		frame.Speak.Background:Hide()
		frame.Speak:SetPoint("TOPRIGHT", -6, -4)
		frame.Speak:SetAlpha(0.8)
		frame.Speak:SetScript("OnClick", OnSpeakClick)
		UI.Tooltip(frame.Speak, function(self) return self.reading and "Stop reading aloud" or "Read aloud" end)
		frame.Time = frame:CreateFontString(nil, "ARTWORK", UI.Font("GameFontDisableSmall"))
		frame.Time:SetPoint("RIGHT", frame.Speak, "LEFT", -6, 0)
		frame.Actions = ns.Actions.Link(frame, "…", 24, function(self) ns.Actions:Open(self.message, self) end)
		frame.Actions:SetPoint("RIGHT", frame.Time, "LEFT", -8, 0)
		UI.Tooltip(frame.Actions, "Select whole message", "Drag across text to select a passage, or use this button to select everything.")
	end
	local m = ed.msg
	local label
	if m.r == "u" then
		label = ns.Color("gold", ed.echo and "You  |cff9d9d9d(sending…)|r" or "You")
	elseif m.r == "h" then
		label = ns.Color("agent", "HTML")
	elseif m.r == "t" then
		label = ns.Color("grey", "Tool output")
	elseif m.r == "p" then
		label = ns.Color("gold", "Proposed plan")
	else
		label = ns.Color("agent", "Agent") .. (m.live and ns.Color("grey", "  writing…") or "")
	end
	if frame._t3Label ~= label then
		frame.Label:SetText(label)
		frame._t3Label = label
	end
	if m.b then
		if frame._t3BodyShown ~= false then
			frame.Body:Hide()
			frame.Body:SetText("")
			frame._t3BodyShown = false
			frame._t3BodyText = ""
		end
	else
		if frame._t3BodyShown ~= true then
			frame.Body:Show()
			frame._t3BodyShown = true
		end
		local w = T:BodyWidth()
		if frame._t3BodyW ~= w then
			frame.Body:SetWidth(w)
			frame._t3BodyW = w
		end
		local bodyText = ns.Theme.Markup(m.t)
		local textChanged = frame._t3BodyText ~= bodyText
		if textChanged then
			frame.Body:SetText(bodyText)
			frame._t3BodyText = bodyText
		end
		-- If the real text is taller than estimated (font or scale differences), grow the
		-- row and lay the list out again rather than letting the next row overlap it.
		local needed = 34 + math.ceil(frame.Body:GetStringHeight())
		if needed > (ed.height or 0) + 1 then
			ed.height = needed
			T.heightFix[ed.fixKey] = needed
			if not T.reflowQueued then
				T.reflowQueued = true
				C_Timer.After(0, function()
					T.reflowQueued = nil
					T:Reflow()
				end)
			end
		end
	end
	local timeText = m.at and date("%H:%M", m.at) or ""
	if frame._t3Time ~= timeText then
		frame.Time:SetText(timeText)
		frame._t3Time = timeText
	end
	local showSpeak = m.r == "a"
	if frame._t3SpeakShown ~= showSpeak then
		frame.Speak:SetShown(showSpeak)
		frame._t3SpeakShown = showSpeak
	end
	frame.Speak._t3Msg = m
	frame.Actions.message = m
	if frame.Actions.active ~= (not not m.actions) then
		frame.Actions.active = not not m.actions
		frame.Actions:SetShown(m.actions and true or false)
	end
	ShowSpeak(frame.Speak, m)
end

local function InitNote(frame, ed)
	if not frame.Text then
		frame.Icon = frame:CreateTexture(nil, "ARTWORK")
		frame.Icon:SetSize(16, 16)
		frame.Icon:SetPoint("TOPLEFT", PAD_X, -6)
		frame.Text = frame:CreateFontString(nil, "ARTWORK", UI.Font("GameFontNormal"))
		frame.Text:SetPoint("TOPLEFT", frame.Icon, "TOPRIGHT", 6, 0)
		frame.Text:SetJustifyH("LEFT")
		frame.Text:SetJustifyV("TOP")
		frame.Anim = frame.Icon:CreateAnimationGroup()
		local rot = frame.Anim:CreateAnimation("Rotation")
		rot:SetDegrees(-360)
		rot:SetDuration(1.4)
		frame.Anim:SetLooping("REPEAT")
	end
	local w = T:BodyWidth() - 22
	if frame._t3TextW ~= w then
		frame.Text:SetWidth(w)
		frame._t3TextW = w
	end
	local text = ed.text
	if ed.since then text = string.format("%s  |cff9d9d9d(%s)|r", text, ns.Duration(time() - ed.since)) end
	local rendered = ns.Theme.Markup(text)
	if frame._t3Text ~= rendered then
		frame.Text:SetText(rendered)
		frame._t3Text = rendered
	end
	local theme = ns.Theme.Get()
	local stamp = ns.Markdown.StyleStamp()
	if frame._t3Style ~= stamp then
		if theme then ns.Theme.SetText(frame.Text, theme.text) end
		frame._t3Style = stamp
		frame._t3Icon = nil
	end
	local mark = ed.icon or "common-icon-forwardarrow"
	if frame._t3Icon ~= mark then
		if not UI.SetIcon(frame.Icon, mark, 16) then frame.Icon:SetAtlas(mark) end
		frame._t3Icon = mark
	end
	local spin = not not ed.spin
	if frame._t3Spin ~= spin then
		if spin then frame.Anim:Play() else frame.Anim:Stop() end
		frame._t3Spin = spin
	end
end

local function OnOptionClick(self)
	PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
	if self._t3OnClick then self._t3OnClick() end
end

local function InitOption(button, ed)
	if not button.Label then
		button.Bullet = button:CreateTexture(nil, "ARTWORK")
		button.Bullet:SetSize(10, 10)
		button.Bullet:SetPoint("LEFT", PAD_X + 6, 0)
		button.Label = button:CreateFontString(nil, "ARTWORK", UI.Font("GameFontNormal"))
		button.Label:SetPoint("LEFT", button.Bullet, "RIGHT", 8, 0)
		button.Label:SetPoint("RIGHT", -8, 0)
		button.Label:SetJustifyH("LEFT")
		button.Label:SetWordWrap(false)
		local hl = button:CreateTexture(nil, "HIGHLIGHT")
		local theme = ns.Theme.Get()
		if theme then
			ns.Theme.Paint(hl, theme.hover)
		else
			hl:SetAtlas("Options_List_Hover")
			hl:SetAlpha(0.5)
		end
		hl:SetAllPoints()
		button:SetScript("OnEnter", function(self)
			if not self.desc or self.desc == "" then return end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(self.Label:GetText(), 1, 0.82, 0)
			GameTooltip:AddLine(self.desc, 1, 1, 1, true)
			GameTooltip:Show()
		end)
		button:SetScript("OnLeave", function() GameTooltip:Hide() end)
		button:SetScript("OnClick", OnOptionClick)
	end
	button.desc = ed.desc
	local theme = ns.Theme.Get()
	if ed.checked ~= nil then
		if theme then
			-- The kit's check box, square: the accent when checked, the control's
			-- border color when not.
			ns.Theme.Paint(button.Bullet, ed.checked and theme.accent or theme.controlBorder)
			button.Bullet:SetSize(10, 10)
		else
			button.Bullet:SetTexture(ed.checked and "Interface\\Buttons\\UI-CheckBox-Check" or "Interface\\Buttons\\UI-CheckBox-Up")
			button.Bullet:SetSize(16, 16)
		end
	else
		button.Bullet:SetTexture("Interface\\Buttons\\WHITE8X8")
		if theme then
			-- A short accent mark. A white square sat in the same colour as the words.
			ns.Theme.Paint(button.Bullet, theme.accent)
			button.Bullet:SetSize(3, 10)
		else
			button.Bullet:SetVertexColor(0.9, 0.9, 0.9)
			button.Bullet:SetSize(7, 7)
		end
	end
	button.Label:SetText(ed.label)
	if theme then
		button.Label:SetFontObject(ed.primary and "T3ModernBodyBold" or "T3ModernBody")
		ns.Theme.SetText(button.Label, ed.primary and theme.text or theme.muted)
	elseif ed.primary then
		button.Label:SetTextColor(1, 1, 1)
	else
		button.Label:SetTextColor(NORMAL_FONT_COLOR:GetRGB())
	end
	button._t3OnClick = ed.onClick
end

---------------------------------------------------------------------------

function T:Create(parent, header, composer)
	local inset
	if ns.Theme.Get() then
		-- The conversation sits on the window's own ground;
		-- the composer below is the panel.
		inset = CreateFrame("Frame", nil, parent)
	else
		inset = UI.Inset(parent)
	end
	inset:SetPoint("TOPLEFT", header, "BOTTOMLEFT", -2, -4)
	inset:SetPoint("BOTTOMRIGHT", composer, "TOPRIGHT", 0, 4)
	self.inset, self.header, self.top = inset, header, header

	local scrollBox = CreateFrame("Frame", nil, inset, "WowScrollBoxList")
	scrollBox:SetPoint("TOPLEFT", 4, -4)
	scrollBox:SetPoint("BOTTOMRIGHT", -20, 4)
	local scrollBar = CreateFrame("EventFrame", nil, inset, "MinimalScrollBar")
	scrollBar:SetPoint("TOPLEFT", scrollBox, "TOPRIGHT", 4, 0)
	scrollBar:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", 4, 0)

	local view = CreateScrollBoxListLinearView(4, 8, 0, 0, 4)
	view:SetElementFactory(function(factory, ed)
		if ed.kind == "msg" then factory("T3CodeMessageRowTemplate", InitMessage)
		elseif ed.kind == "md" then factory("T3CodeMarkdownRowTemplate", ns.Markdown.Init)
		elseif ed.kind == "image" then factory("T3CodeImageRowTemplate", ns.Markdown.InitImage)
		elseif ed.kind == "option" then factory("T3CodeOptionRowTemplate", InitOption)
		else factory("T3CodeNoteRowTemplate", InitNote) end
	end)
	view:SetElementExtentCalculator(function(_, ed) return ed.height or 24 end)
	ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, scrollBar, view)
	UI.StyleScrollBar(scrollBar)
	self.scrollBox, self.scrollBar, self.view = scrollBox, scrollBar, view

	scrollBox:SetScript("OnSizeChanged", function(_, w, h)
		local rw = math.floor(w or scrollBox:GetWidth() or 0)
		local rh = math.floor(h or scrollBox:GetHeight() or 0)
		if rw == T._boxW and rh == T._boxH then return end
		local widthChanged = rw ~= T._boxW
		T._boxW, T._boxH = rw, rh
		if not widthChanged and not T.hasImages then return end
		if not T._relayoutQueued then
			T._relayoutQueued = true
			C_Timer.After(0, function()
				T._relayoutQueued = nil
				T:Relayout()
			end)
		end
	end)
end

-- Drop the conversation's frames: the window is being rebuilt under another design.
function T:Teardown()
	self.inset, self.header, self.top = nil, nil, nil
	self.scrollBox, self.scrollBar, self.view = nil, nil, nil
	self.key, self.dp, self.items = nil, nil, nil
	self.lastBodyWidth, self.lastStyleStamp, self.lastContext = nil, nil, nil
	self._boxW, self._boxH, self.hasImages, self._relayoutQueued = nil, nil, nil, nil
	measureCur, measurePrev, measureCount = {}, {}, 0
	if ns.Markdown and ns.Markdown.ClearCache then ns.Markdown.ClearCache() end
end

-- What the conversation hangs under: the header, or the family bar while it's shown.
function T:SetTop(anchor)
	anchor = anchor or self.header
	if anchor == self.top then return end
	self.top = anchor
	self.inset:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", -2, -4)
end

function T:Relayout()
	self.key = nil
	if ns.Main.frame and ns.Main.frame:IsShown() then self:Refresh() end
end

-- The bridge reformats messages (markdown, escapes), so the echo is matched by
-- time, not text: it goes once a message of yours arrives that is newer than the
-- newest message shown when you sent it. Both times come from T3 Code's clock.
-- (Message numbers won't do: T3 Code sends a bounded window and renumbers it.)
function T:AddLocalEcho(threadId, text)
	local after
	local v = ns.Store.data.view
	if v and v.id == threadId and not v.loading then
		after = 0
		for _, m in ipairs(v.msgs or {}) do
			if type(m.at) == "number" and m.at > after then after = m.at end
		end
	end
	-- Show the same local formatting between Send and the bridge reply.
	-- This also keeps draft image destinations out of the temporary row.
	local blocks = ns.Draft.Parse(text)
	self.echo[threadId] = { text = text, blocks = blocks, at = time(), after = after }
	self.followBottom = true
	self:Refresh(true)
end

---------------------------------------------------------------------------
-- Building the element list

T.heightFix = {} -- corrected row heights, by text and width

-- Without the thread's messages at send time, compare with this PC's clock, with
-- slack for a T3 Code server whose clock differs.
local function EchoArrived(echo, m)
	if echo.after then return type(m.at) == "number" and m.at > echo.after end
	return type(m.at) == "number" and m.at >= echo.at - 30
end

local function MessageElement(msg, echo, width, bodyFont)
	-- Rich messages keep one header, timestamp and speaker. Their body
	-- scrolls as a sequence of independently measured blocks below it.
	if msg.b then return { kind = "msg", msg = msg, echo = echo, height = 22 } end
	local fixKey = math.floor(width) .. ":" .. msg.t
	local height = math.max(34 + Measure(msg.t, width, bodyFont, BODY_SPACING), T.heightFix[fixKey] or 0)
	return { kind = "msg", msg = msg, source = msg.actions and msg, echo = echo, height = height, fixKey = fixKey }
end

local function Note(text, icon, opts, width, noteFont)
	local e = { kind = "note", text = text, icon = icon, height = 14 + math.max(16, Measure(text, width - 22, noteFont)) }
	if opts then for k, v in pairs(opts) do e[k] = v end end
	return e
end

local function Option(label, onClick, desc, extra)
	local e = { kind = "option", label = label, onClick = onClick, desc = desc, height = 26 }
	if extra then for k, v in pairs(extra) do e[k] = v end end
	return e
end

function T:AnswerQuestion(view, pending, q, value)
	local req = self.answers[pending.id] or {}
	self.answers[pending.id] = req
	if q.multi then
		req[q.id] = req[q.id] or {}
		req[q.id][value] = not req[q.id][value] or nil
	else
		req[q.id] = { [value] = true }
	end
	-- Single question, single choice: answer right away.
	if #pending.questions == 1 and not q.multi then
		self:SubmitAnswers(view.id, pending)
	else
		self:Refresh(true)
	end
end

function T:SubmitAnswers(threadId, pending, customText)
	local req = self.answers[pending.id] or {}
	local args = {}
	for _, q in ipairs(pending.questions) do
		local chosen = req[q.id]
		if chosen then
			for value in pairs(chosen) do
				table.insert(args, q.id)
				table.insert(args, value)
			end
		elseif customText and customText ~= "" then
			table.insert(args, q.id)
			table.insert(args, customText)
		end
	end
	if #args == 0 then return false end
	ns.Transport:Send("answer", threadId, pending.id, unpack(args))
	self.answered = self.answered or {}
	self.answered[pending.id] = true
	self:Refresh(true)
	return true
end

-- Called by the composer when a question is open and the player types an answer.
function T:CustomAnswer(text)
	local v = ns.Store:View()
	local p = v and v.pending
	if not p or p.kind ~= "question" then return false end
	for _, q in ipairs(p.questions) do
		if q.custom then return self:SubmitAnswers(v.id, p, text) end
	end
	return false
end

function T:Elements()
	local list = {}
	local width = self:BodyWidth()
	local bodyFont = UI.Font(BODY_FONT)
	local noteFont = UI.Font("GameFontNormal")
	local main = ns.Main
	if ns.Draft.active then
		local blocks = ns.Draft:Blocks()
		local title = #blocks > 0 and "Draft preview" or "Start typing to preview your draft."
		list[1] = Note(ns.Color("gold", title), nil, nil, width, noteFont)
		ns.Markdown.Add(list, blocks, width, PAD_X, "draft")
		return list
	end
	if main.mode == "new" then
		table.insert(list, Note(ns.Color("gold", "Start a new thread") .. "\n\nPick the project above, describe the task in the box below and press "
			.. ns.Color("white", "Start") .. ". The agent runs on your computer with your T3 Code defaults.", "common-icon-forwardarrow", nil, width, noteFont))
		return list
	end
	local id = ns.viewId
	if not id then
		local b = ns.Store.data.bridge or {}
		local lines = { ns.Color("gold", "T3 Code") .. (b.host and ns.Color("grey", "  on " .. b.host) or "") }
		local active = ns.Store:Active()
		if #active > 0 then
			table.insert(lines, string.format("\n%d thread%s need%s you or %s working.", #active, #active == 1 and "" or "s", #active == 1 and "s" or "", #active == 1 and "is" or "are"))
		end
		table.insert(lines, "\nPick a thread on the left to read it and reply, or start a new one.")
		if ns.Gamepad:IsActive() then
			table.insert(lines, "\n" .. ns.Gamepad:HelpText())
		end
		table.insert(list, Note(table.concat(lines, "\n"), "common-icon-forwardarrow", nil, width, noteFont))
		return list
	end

	local t = ns.Store:Thread(id)
	local v = ns.Store:View()
	if not v then
		table.insert(list, Note(ns.Color("grey", "Loading…"), "common-icon-undo", { spin = true }, width, noteFont))
		return list
	end
	if v.loading then
		table.insert(list, Note(ns.Color("grey", "Loading…"), "common-icon-undo", { spin = true }, width, noteFont))
		return list
	end
	if v.more and v.browse then
		local key = v.msgs and v.msgs[1] and v.msgs[1].k or ""
		table.insert(list, Option("Earlier messages", function() ns.History:Request("older", key) end, nil, { navigation = true }))
	elseif v.more then
		table.insert(list, Note(ns.Color("grey", "Earlier messages are in T3 Code."), "common-icon-undo", nil, width, noteFont))
	end
	local echo = not v.history and self.echo[id]
	if not v.history and not echo and not v.pending and not v.err and (not v.msgs or #v.msgs == 0)
		and ns.Family:ChatParent() and t and t.s == "open" then
		table.insert(list, Note(ns.Color("agent", "Side chat") .. "\n\nAsk a question below. Switch to Main chat above to return to the conversation.",
			"common-icon-forwardarrow", nil, width, noteFont))
		return list
	end
	for _, m in ipairs(v.msgs or {}) do
		table.insert(list, MessageElement(m, nil, width, bodyFont))
		if v.history and v.history.focus and v.history.focus == m.k then
			table.insert(list, Note(ns.Color("agent", v.history.quote and "Quoted message   " or "Match   ") .. (v.history.match or ""),
				"common-icon-forwardarrow", nil, width, noteFont))
		end
		for _, q in ipairs(m.quotes or {}) do
			local label = "“" .. q.text .. "”"
			if q.comment then label = q.comment .. "  ·  " .. label end
			if q.key then
				table.insert(list, Option(label, function() ns.History:Jump(q) end,
					"Go to the quoted passage", { navigation = true, key = q.key }))
			else
				table.insert(list, Note(label, "common-icon-undo", nil, width, noteFont))
			end
		end
		if m.b then ns.Markdown.Add(list, m.b, width, PAD_X, m.k or m.n, m.actions and m) end
		if echo and m.r == "u" and EchoArrived(echo, m) then
			self.echo[id] = nil
			echo = nil
		end
	end
	if v.history then
		if v.history.newer then
			local key = v.msgs[#v.msgs].k
			table.insert(list, Option("Newer messages", function() ns.History:Request("newer", key) end, nil, { navigation = true }))
		end
		local label = v.history.waiting and "Latest messages · needs your answer" or "Back to latest messages"
		table.insert(list, Option(label, function() ns.History:Latest() end, nil, { navigation = true }))
		return list
	end
	if echo and time() - echo.at < 120 then
		local msg = { r = "u", t = echo.text:gsub("|", "||"), b = echo.blocks, at = echo.at }
		table.insert(list, MessageElement(msg, true, width, bodyFont))
		if msg.b then ns.Markdown.Add(list, msg.b, width, PAD_X, "outgoing") end
	end

	if v.err and t and t.s == "failed" then
		table.insert(list, Note(ns.Color("red", v.err), "common-icon-redx", nil, width, noteFont))
	end

	local p = v.pending
	if p and not (self.answered and self.answered[p.id]) then
		if p.kind == "approval" then
			local body = ns.Color("orange", "The agent wants to " .. p.what:lower() .. ":")
			if p.files then
				for _, f in ipairs(p.files) do
					local delta = ""
					if f.a or f.d then delta = "  " .. ns.Color("green", "+" .. (f.a or 0)) .. " " .. ns.Color("red", "-" .. (f.d or 0)) end
					body = body .. "\n" .. ns.Color("white", f.f) .. delta
				end
			elseif p.detail ~= "" then
				body = body .. "\n" .. ns.Color("white", p.detail)
			end
			table.insert(list, Note(body, "common-icon-forwardarrow", nil, width, noteFont))
			local function Approve(decision)
				return function()
					ns.Transport:Send("approve", id, p.id, decision)
					self.answered = self.answered or {}
					self.answered[p.id] = true
					self:Refresh(true)
				end
			end
			table.insert(list, Option("Approve", Approve("accept"), nil, { primary = true }))
			table.insert(list, Option("Approve for this session", Approve("acceptForSession")))
			if p.always then
				table.insert(list, Option("Always allow this", Approve("acceptAlways"), "Don't ask again for this command."))
			end
			table.insert(list, Option("Decline", Approve("decline")))
		elseif p.kind == "question" then
			local req = self.answers[p.id] or {}
			local custom = false
			for _, q in ipairs(p.questions) do
				local head = q.h and q.h ~= "" and ns.Color("gold", q.h)
				if q.b then
					if head then table.insert(list, Note(head, "common-icon-forwardarrow", nil, width, noteFont)) end
					ns.Markdown.Add(list, q.b, width, PAD_X, "q:" .. q.id)
				else
					table.insert(list, Note((head and head .. "\n" or "") .. ns.Color("white", q.q), "common-icon-forwardarrow", nil, width, noteFont))
				end
				for _, o in ipairs(q.opts) do
					local checked
					if q.multi or #p.questions > 1 then checked = (req[q.id] and req[q.id][o.v]) and true or false end
					table.insert(list, Option(o.l, function() T:AnswerQuestion(v, p, q, o.v) end, o.d, { checked = checked }))
				end
				if q.custom then custom = true end
			end
			if #p.questions > 1 or (p.questions[1] and p.questions[1].multi) then
				table.insert(list, Option("Submit answers", function() T:SubmitAnswers(id, p) end, nil, { primary = true }))
			end
			if custom then
				table.insert(list, Note(ns.Color("grey", "Or type your own answer below and press Send."), "common-icon-forwardarrow", nil, width, noteFont))
			end
		end
	elseif t and t.s == "plan" then
		if v.planKey then
			local plan = { r = "p", k = v.planKey, rev = v.planRev, t = v.plan, b = v.planBlocks, actions = true }
			table.insert(list, MessageElement(plan, nil, width, bodyFont))
			if v.planBlocks then ns.Markdown.Add(list, v.planBlocks, width, PAD_X, "plan", plan) end
		else
			local intro = ns.Color("orange", "The agent has a plan ready.")
			table.insert(list, Note(intro .. (v.plan and not v.planBlocks and ("\n\n" .. v.plan) or ""), "common-icon-forwardarrow", nil, width, noteFont))
			if v.planBlocks then ns.Markdown.Add(list, v.planBlocks, width, PAD_X, "plan") end
		end
		table.insert(list, Option("Read the plan aloud", function() ns.Speak(v.plan or "", id, "plan") end))
		table.insert(list, Option("Implement the plan", function() ns.Main:Send("Implement the plan.") end, nil, { primary = true }))
		table.insert(list, Option("Explain the plan more simply", function() ns.Main:Send("Explain the plan more simply.") end))
	end

	if v.sum then
		table.insert(list, Note(ns.Color("grey", v.sum), "common-icon-checkmark", nil, width, noteFont))
	end
	if v.queued then
		table.insert(list, Note(ns.Color("orange", v.queued .. (v.queued == 1 and " follow-up is" or " follow-ups are") .. " queued until this run finishes."), "common-icon-undo", nil, width, noteFont))
	end
	if t and (t.s == "working" or t.run) then
		table.insert(list, Note(ns.Color("agent", (t.run and t.l) or v.act or t.l or "Working"), "common-icon-undo", { spin = true, since = t.st, live = true }, width, noteFont))
	elseif t and (t.s == "open" or t.s == "failed" or t.s == "waiting") and ns.db.settings.quickReplies and not p then
		for _, text in ipairs(QUICK_REPLIES) do
			table.insert(list, Option(text:gsub("%.$", ""), function() ns.Main:Send(text) end))
		end
	end
	return list
end

-- Re-measure rows with the same elements (after a height correction).
function T:Reflow()
	if not self.scrollBox or not self.dp then return end
	local atBottom = not self.scrollBox:HasScrollableExtent() or self.scrollBox:GetScrollPercentage() > 0.97
	self.scrollBox:SetDataProvider(self.dp, ScrollBoxConstants.RetainScrollPosition)
	if atBottom then self.scrollBox:ScrollToEnd(ScrollBoxConstants.NoScrollInterpolation) end
end

function T:ShowReading()
	if not self.scrollBox then return end
	self.scrollBox:ForEachFrame(function(frame, ed)
		if ed.kind == "msg" and frame.Speak then ShowSpeak(frame.Speak, ed.msg) end
	end)
end

-- Update only the visible image row(s) for an HTML page (e.g. clicking a control),
-- without re-laying out the transcript or rebuilding the ScrollBox.
function T:RefreshImage(page)
	if not self.scrollBox then return end
	self.scrollBox:ForEachFrame(function(frame, ed)
		if ed.kind == "image" and (not page or ed.image.page == page) then
			ns.Markdown.UpdateImageAction(frame, ed)
			ns.Card.Sync(frame, ed.image)
		end
	end)
end

-- Patch elements in place when the row count, kinds, heights and gamepad keys
-- are unchanged, avoiding a full ScrollBox rebuild and hover churn on streaming
-- or HTML card updates.
local function PatchInPlace(self, list)
	local oldItems = self.items
	if not oldItems or #oldItems ~= #list then return false end
	for i = 1, #list do
		local o, n = oldItems[i], list[i]
		if o.kind ~= n.kind or o.height ~= n.height then return false end
		if o.kind == "image" and (o.key ~= n.key or (not not o.active) ~= (not not n.active)) then return false end
		if o.kind == "option" and (o.label ~= n.label or o.key ~= n.key or o.navigation ~= n.navigation) then return false end
		if o.kind == "msg" and o.msg.k ~= n.msg.k then return false end
	end

	local dirty, optionClickOnly
	local function mark(ed)
		if not dirty then dirty = {} end
		dirty[ed] = true
	end
	for i = 1, #list do
		local o, n = oldItems[i], list[i]
		local kind = o.kind
		local selectableChanged = (not not o.source) ~= (not not n.source)
		o.source, o.block = n.source, n.block
		if kind == "md" then
			o.key, o.tableBlock, o.files = n.key, n.tableBlock, n.files
			if selectableChanged or o.layout ~= n.layout or o._jumpSig ~= n._jumpSig then
				o.layout, o.labels, o.fills, o.hits, o.check, o._jumpSig = n.layout, n.labels, n.fills, n.hits, n.check, n._jumpSig
				mark(o)
			end
		elseif kind == "image" then
			local changed = o.image ~= n.image or o.x ~= n.x or o.width ~= n.width or o.iw ~= n.iw or o.ih ~= n.ih
			o.image, o.x, o.width, o.iw, o.ih, o.active = n.image, n.x, n.width, n.iw, n.ih, n.active
			if changed then mark(o) end
		elseif kind == "msg" then
			local om, nm = o.msg, n.msg
			local changed = o.echo ~= n.echo or om.r ~= nm.r or om.t ~= nm.t or om.at ~= nm.at
				or om.live ~= nm.live or (not not om.b) ~= (not not nm.b) or om.n ~= nm.n or om.actions ~= nm.actions or om.rev ~= nm.rev
			o.msg, o.echo, o.fixKey = nm, n.echo, n.fixKey
			if changed then mark(o) end
		elseif kind == "note" then
			if o.text ~= n.text or o.icon ~= n.icon or o.spin ~= n.spin or o.since ~= n.since or o.live ~= n.live then
				o.text, o.icon, o.spin, o.since, o.live = n.text, n.icon, n.spin, n.since, n.live
				mark(o)
			end
		elseif kind == "option" then
			o.onClick = n.onClick
			if o.desc ~= n.desc or o.primary ~= n.primary or o.checked ~= n.checked then
				o.desc, o.primary, o.checked = n.desc, n.primary, n.checked
				mark(o)
			else
				if not optionClickOnly then optionClickOnly = {} end
				optionClickOnly[o] = true
			end
		end
	end

	if dirty or optionClickOnly then
		self.scrollBox:ForEachFrame(function(frame, ed)
			if dirty and dirty[ed] then
				if ed.kind == "md" then ns.Markdown.Init(frame, ed)
				elseif ed.kind == "image" then ns.Markdown.InitImage(frame, ed)
				elseif ed.kind == "msg" then InitMessage(frame, ed)
				elseif ed.kind == "option" then InitOption(frame, ed)
				else InitNote(frame, ed) end
			elseif optionClickOnly and optionClickOnly[ed] then
				frame._t3OnClick = ed.onClick
			end
		end)
	end
	return true
end

function T:Refresh(force)
	if not self.scrollBox then return end
	local echo = ns.viewId and self.echo[ns.viewId]
	-- What the rows show besides the transcript itself: quick replies and the failed
	-- note follow the thread's status, and with no thread picked the note counts the
	-- active threads and names the machine. None of that is part of the transcript the
	-- bridge sends, so it goes in the key.
	local t = ns.Store:Thread(ns.viewId)
	local context
	if ns.viewId then
		context = t and ((t.s or "") .. "|" .. (t.run and "1" or "0")) or "gone"
		if ns.Family:ChatParent() then context = context .. "|side" end
	else
		context = (ns.Store.listKey or "") .. "|" .. tostring((ns.Store.data.bridge or {}).host or "")
			.. "|" .. tostring(ns.Gamepad and ns.Gamepad:IsActive()) .. "|" .. tostring(ns.db.settings.subagentRows)
	end
	local bodyWidth = math.floor(self:BodyWidth())
	local styleStamp = ns.Markdown.StyleStamp()
	local key = table.concat({
		tostring(ns.viewId), ns.Store.viewKey or "", ns.Main.mode, context,
		echo and time() - echo.at < 120 and echo.at or 0, bodyWidth,
	}, ":")
	if ns.Draft.active then context, key = "draft", "draft:" .. bodyWidth .. ":" .. ns.Draft.text end
	if key == self.key and styleStamp == self.lastStyleStamp and not force then
		-- Live status text (t.l) and elapsed duration can change every second while
		-- working without altering the transcript. Update the live note in place.
		if t and (t.s == "working" or t.run) and self.items then
			local last = self.items[#self.items]
			if last and last.live then
				local v = ns.Store:View()
				local liveText = ns.Color("agent", (t.run and t.l) or (v and v.act) or t.l or "Working")
				if last.text ~= liveText or last.since ~= t.st then
					last.text = liveText
					last.since = t.st
					local h = 14 + math.max(16, Measure(liveText, self:BodyWidth() - 22, UI.Font("GameFontNormal")))
					if h ~= last.height then
						last.height = h
						self:Reflow()
						return
					end
				end
			end
		end
		self.scrollBox:ForEachFrame(function(frame, ed)
			if ed.live then InitNote(frame, ed) end
		end)
		return
	end
	local viewChanged = self.lastViewId ~= ns.viewId
	self.key = key
	self.lastViewId = ns.viewId
	local list = self:Elements()
	local hasImages = false
	for i = 1, #list do
		if list[i].kind == "image" then hasImages = true break end
	end
	self.hasImages = hasImages
	if not viewChanged and not force and not self.followBottom and self.dp
		and context == self.lastContext and bodyWidth == self.lastBodyWidth and styleStamp == self.lastStyleStamp
		and PatchInPlace(self, list) then
		ns.Selection.Rebind()
		if not ns.Draft.active then ns.History:Position(ns.Store:View(), self.items, self.scrollBox) end
		return
	end
	local atBottom = viewChanged or self.followBottom or not self.scrollBox:HasScrollableExtent() or self.scrollBox:GetScrollPercentage() > 0.97
	self.followBottom = nil
	self.items = list
	self.lastBodyWidth = bodyWidth
	self.lastStyleStamp = styleStamp
	self.lastContext = context
	local dp = CreateDataProvider(list)
	self.dp = dp
	self.scrollBox:SetDataProvider(dp, atBottom and ScrollBoxConstants.DiscardScrollPosition or ScrollBoxConstants.RetainScrollPosition)
	if atBottom then self.scrollBox:ScrollToEnd(ScrollBoxConstants.NoScrollInterpolation) end
	if not ns.Draft.active then ns.History:Position(ns.Store:View(), list, self.scrollBox) end
	ns:Fire("TranscriptRebuilt")
end
