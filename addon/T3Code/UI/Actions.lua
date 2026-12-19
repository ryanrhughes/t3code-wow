-- Quotes belong to a draft. The floating actions use the selection already
-- painted in the transcript, without fetching a separate copy of the reply.
local _, ns = ...
local UI, Theme = ns.UI, ns.Theme
local A = { drafts = {}, sending = {}, pins = {} }
ns.Actions = A

function A.Link(parent, label, width, click)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(width, 18)
	b.Label = UI.Text(b, "GameFontHighlightSmall", "CENTER")
	b.Label:SetAllPoints()
	b.Label:SetWordWrap(false)
	b.Label:SetText(label)
	local theme = Theme.Get()
	if theme then Theme.SetText(b.Label, theme.accent) else b.Label:SetTextColor(0.5, 0.84, 1) end
	local hover = b:CreateTexture(nil, "HIGHLIGHT")
	if theme then Theme.Paint(hover, theme.hover) else hover:SetColorTexture(1, 1, 1, 0.12) end
	hover:SetAllPoints()
	b:SetScript("OnClick", click)
	return b
end

function A:Draft()
	return ns.Main.mode == "thread" and self.drafts[ns.viewId] or nil
end

-- One row, even when the player has selected several quotations.
function A:Create(right)
	local bar = CreateFrame("Frame", nil, right)
	self.bar = bar
	bar:SetPoint("BOTTOMLEFT", right.ComposerInset, "TOPLEFT", 0, 2)
	bar:SetPoint("BOTTOMRIGHT", right.ComposerInset, "TOPRIGHT", 0, 2)
	bar:SetHeight(26)
	bar:Hide()
	bar.Next = self.Link(bar, "", 56, function()
		local draft = A:Draft()
		if draft then draft.index = draft.index % #draft + 1 A:Refresh() end
	end)
	bar.Next:SetPoint("LEFT")
	UI.Tooltip(bar.Next, "Next quote")
	bar.Remove = self.Link(bar, "Remove", 62, function() A:Remove() end)
	bar.Remove:SetPoint("RIGHT")
	bar.Source = self.Link(bar, "Source", 56, function() A:Jump() end)
	bar.Source:SetPoint("RIGHT", bar.Remove, "LEFT", -2, 0)
	bar.Quote = self.Link(bar, "", 100, function() A:Comment() end)
	bar.Quote:SetPoint("LEFT", bar.Next, "RIGHT", 2, 0)
	bar.Quote:SetPoint("RIGHT", bar.Source, "LEFT", -4, 0)
	bar.Quote.Label:SetJustifyH("LEFT")
	UI.Tooltip(bar.Quote, "Edit quote comment", function() return bar.preview end)
	local edit = CreateFrame("EditBox", nil, bar, "InputBoxTemplate")
	bar.Edit = edit
	edit:SetPoint("LEFT", bar.Next, "RIGHT", 9, 0)
	edit:SetPoint("RIGHT", bar.Source, "LEFT", -8, 0)
	edit:SetHeight(22)
	edit:SetAutoFocus(false)
	edit:SetMaxLetters(500)
	edit:SetScript("OnEnterPressed", function() A:SaveComment() end)
	edit:SetScript("OnEscapePressed", function() A:SaveComment(true) end)
	edit:SetScript("OnEditFocusLost", function() A:SaveComment() end)
	edit:Hide()
end

function A:Refresh()
	local bar = self.bar
	if not bar then return end
	local draft = self:Draft()
	local show = draft ~= nil
	if bar:IsShown() ~= show then
		bar:SetShown(show)
		local composer = ns.Main.frame.Pages.threads.Right.ComposerInset
		ns.Transcript.inset:SetPoint("BOTTOMRIGHT", show and bar or composer, "TOPRIGHT", 0, 4)
	end
	local quote = draft and draft[draft.index]
	if bar.current == quote and bar.count == (draft and #draft) then return end
	if bar.editing and bar.editing ~= quote then self:SaveComment() end
	bar.current, bar.count = quote, draft and #draft
	if not quote then return end
	bar.Next:SetEnabled(#draft > 1)
	bar.Next.Label:SetText(#draft > 1 and (draft.index .. " / " .. #draft) or "Quote")
	bar.preview = quote.text:gsub("%s+", " ")
	local label = quote.comment ~= "" and (quote.comment .. "  ·  ") or ""
	bar.Quote.Label:SetText(label .. "“" .. bar.preview .. "”")
end

function A:Remove()
	local draft = self:Draft()
	if not draft then return end
	table.remove(draft, draft.index)
	draft.index = math.min(draft.index, #draft)
	if #draft == 0 then self.drafts[ns.viewId] = nil end
	self:Refresh()
end

function A:Jump()
	local quote = self.bar.current
	if quote then ns.History:Jump(quote) end
end

function A:Add(thread, quote)
	local draft = self.drafts[thread] or {}
	if #draft >= 8 then ns.Print("Send or remove a quote before adding another.") return end
	draft[#draft + 1] = quote
	draft.index = #draft
	self.drafts[thread] = draft
	if ns.viewId == thread and ns.Main.mode == "thread" then
		self:Refresh()
		ns.Main.composer:SetFocus()
		if ns.Gamepad.capturing then ns.Gamepad:Highlight(ns.Main.composer) end
	end
end

function A:Send(text)
	self:SaveComment()
	local thread = ns.viewId
	local draft = self:Draft()
	local args = { thread, text, ns.db.settings.steerFollowUps and "steer" or "auto" }
	for _, q in ipairs(draft) do
		args[#args + 1] = q.token
		args[#args + 1] = q.from
		args[#args + 1] = q.to
		args[#args + 1] = q.comment
	end
	local id = ns.Transport:Send("reply", unpack(args))
	if id then
		self.sending[id] = { thread = thread, draft = draft, text = text }
		self.drafts[thread] = nil
		self:Refresh()
	end
	return id
end

function A:Comment()
	local bar = self.bar
	if not bar.current then return end
	bar.editing = bar.current
	bar.Quote:Hide()
	bar.Edit:Show()
	bar.Edit:SetText(bar.current.comment)
	bar.Edit:SetFocus()
	bar.Edit:HighlightText()
end

function A:SaveComment(cancel)
	local bar = self.bar
	local q = bar and bar.editing
	if not q then return end
	bar.editing = nil
	if not cancel then q.comment = strtrim(bar.Edit:GetText() or "") end
	bar.Edit:ClearFocus()
	bar.Edit:Hide()
	bar.Quote:Show()
	bar.current = nil
	self:Refresh()
end

function A:Close()
	self.waiting = nil
	ns.Selection.Clear()
	local p = self.toolbar
	if p and p:IsShown() then
		p:Hide()
		p.Clip:ClearFocus()
		p.Clip:SetText("")
		ns:Fire("MessageVisibility", false)
	end
end

function A:IsOpen()
	return self.toolbar and self.toolbar:IsShown()
end

function A:OverToolbar()
	return self:IsOpen() and self.toolbar:IsMouseOver()
end

function A:Teardown()
	self:SaveComment()
	self:Close()
	self.toolbar, self.bar = nil, nil
end

local function Selected(doc)
	return doc.text:sub(doc.from + 1, doc.to)
end

function A:Choose(side)
	local doc = ns.Selection.doc
	if not doc or doc.dragging or (side and self.side) then return end
	local m, text = doc.message, Selected(doc)
	if m.r == "u" or not m.rev or strtrim(text) == "" then return end
	if strlenutf8(text) > 8000 then ns.Print("Select a shorter passage, up to 8,000 characters.") return end
	if not side and self:Draft() and #self:Draft() >= 8 then
		ns.Print("Send or remove a quote before adding another.")
		return
	end
	-- Pin the original text in the background. A Send queued immediately
	-- after this command uses its id, even in the same strip frame.
	local thread = ns.viewId
	local id = ns.Transport:Send(side and "side" or "cite", thread, m.k, m.rev, doc.from, doc.to, #doc.text)
	if not id then return end
	local q = { key = m.k, token = "q" .. id, thread = thread, from = doc.from, to = doc.to, text = text, comment = "" }
	self:Close()
	if side then
		self.side = { id = id, quote = q }
		ns.Main:ShowHint()
	else
		self.pins[id] = q
		self:Add(thread, q)
	end
end

local function InsertPrompt(text)
	local composer = ns.Main.composer
	local current = composer:GetInputText() or ""
	local edited = current ~= "" and (current .. "\n\n" .. text) or text
	if strlenutf8(edited) > 2000 then ns.Print("Select less text to fit the 2,000-character message box.") return end
	A:Close()
	ns.History:ForgetPrompt()
	composer:SetText(edited)
	composer:SetFocus()
	composer:GetEditBox():SetCursorPosition(#edited)
	ns.Main:UpdateCounter()
	if ns.Gamepad.capturing then ns.Gamepad:Highlight(composer) end
end

local function Inspect(raw)
	local doc = ns.Selection.doc
	if not doc or A.waiting then return end
	local id = ns.Transport:Send("inspect", ns.viewId, doc.message.k, raw and "raw" or "text")
	if id then
		A.waiting = { id = id, raw = raw }
		A.toolbar.Copy.Label:SetText("Loading…")
	end
end

function A:EditCopy()
	local doc = ns.Selection.doc
	if not doc then return end
	if doc.from == 0 and doc.to == #doc.text and doc.message.b then
		-- A full prompt should keep the user's Markdown, including links.
		Inspect(false)
	else
		InsertPrompt(Selected(doc))
	end
end

-- Clipboard writes are protected. Keep a native selection focused for
-- Ctrl+C while the toolbar is up. The EditBox doesn't cover the transcript,
-- take mouse input or accept a change as part of the selected passage.
local copyKey = IsMacClient and IsMacClient() and "Cmd+C" or "Ctrl+C"
local function CopyText(text)
	local p = A.toolbar
	p.Clip:SetText(text)
	p.Clip:SetFocus()
	p.Clip:HighlightText()
end

local function Toolbar()
	if A.toolbar then return A.toolbar end
	local p = CreateFrame("Frame", nil, ns.Main.frame)
	p:Hide()
	p:SetFrameStrata("DIALOG")
	p:SetClampedToScreen(true)
	p:EnableMouse(true)
	local theme = Theme.Get()
	if theme then
		Theme.Solid(p, theme.panelAlt):SetAllPoints()
		Theme.Edges(p, theme.controlBorder)
	else
		local bg = p:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints()
		bg:SetColorTexture(0.045, 0.04, 0.035, 0.98)
		Theme.Edges(p, { 0.55, 0.43, 0.2, 1 })
	end
	p.Cite = UI.Button(p, "Cite", 62, function() A:Choose() end, true)
	p.Side = A.Link(p, "Side chat", 74, function() A:Choose(true) end)
	UI.Tooltip(p.Side, "Ask in a side chat", "Open a new draft with this passage and keep this conversation intact.")
	p.Edit = UI.Button(p, "Edit copy", 92, function() A:EditCopy() end, true)
	UI.Tooltip(p.Edit, "Edit a copy", "Add this text to your draft. Your original messages stay in place.")
	p.Copy = A.Link(p, copyKey, 65, function()
		if ns.Selection.doc then CopyText(Selected(ns.Selection.doc)) p.Copy.Label:SetText(copyKey) end
	end)
	UI.Tooltip(p.Copy, "Copy selected text", "Press " .. copyKey .. " to copy.")
	p.Format = A.Link(p, "Markdown", 80, function() Inspect(true) end)
	UI.Tooltip(p.Format, "Copy Markdown", "Select the original Markdown for this entire reply, then press " .. copyKey .. ".")
	-- The client paints an EditBox selection independently of frame alpha.
	-- Keep that second highlight entirely outside the screen, including for
	-- multiline text. Only the FontString highlights should be visible.
	local box = CreateFrame("EditBox", nil, p)
	p.Clip = box
	box:SetPoint("TOPRIGHT", UIParent, "TOPLEFT", -1024, 0)
	box:SetWidth(640)
	box:SetFontObject("ChatFontNormal")
	box:SetAutoFocus(false)
	box:SetMultiLine(true)
	box:SetHighlightColor(0, 0, 0, 0)
	box:SetAlpha(0)
	box:EnableMouse(false)
	box:SetScript("OnEscapePressed", function() A:Close() end)
	box:SetScript("OnEnterPressed", function() A:Close() end)
	box:SetScript("OnTextChanged", function(_, user)
		if user then A:Close() end
	end)
	box:SetScript("OnKeyDown", function(_, key)
		if key == "C" and (IsControlKeyDown() or (IsMetaKeyDown and IsMetaKeyDown())) then
			C_Timer.After(0, function() if A.toolbar == p and p:IsShown() then A:Close() end end)
		end
	end)
	A.toolbar = p
	return p
end

function A:Offer(doc, anchor)
	ns.History:ForgetPrompt()
	local p, m = Toolbar(), doc.message
	local ro = ns.Store:Family() and ns.Store:Family().ro
	local choices = {}
	if m.r == "u" then
		if not ro then choices[#choices + 1] = p.Edit end
	elseif m.rev and not ro then
		choices[#choices + 1] = p.Cite
		choices[#choices + 1] = p.Side
	end
	choices[#choices + 1] = p.Copy
	if doc.from == 0 and doc.to == #doc.text and m.r ~= "u" then choices[#choices + 1] = p.Format end
	for _, b in ipairs({ p.Cite, p.Side, p.Edit, p.Copy, p.Format }) do b:Hide() b:UnlockHighlight() end
	p.Copy.Label:SetText(copyKey)
	p.Format.Label:SetText("Markdown")
	local width = 5
	for _, b in ipairs(choices) do
		b:ClearAllPoints()
		b:SetPoint("LEFT", width, 0)
		b:Show()
		width = width + b:GetWidth() + 3
	end
	p:SetSize(width + 2, 32)
	p:ClearAllPoints()
	local scale = p:GetEffectiveScale()
	local x, y = GetCursorPosition()
	if anchor and anchor:GetLeft() and anchor:GetTop() then
		x, y = anchor:GetLeft() * anchor:GetEffectiveScale(), anchor:GetTop() * anchor:GetEffectiveScale()
	end
	local box = ns.Transcript.scrollBox
	local left = (box:GetLeft() or 0) * box:GetEffectiveScale() / scale
	local right = left + box:GetWidth() * box:GetEffectiveScale() / scale
	x = math.max(left, math.min(x / scale - width / 2, right - width - 2))
	y = y / scale
	local ceiling = (box:GetTop() or 0) * box:GetEffectiveScale() / scale
	p:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x, y + (y + 46 > ceiling and -48 or 14))
	p.choices, p.focus = choices, 1
	p:Show()
	if ns.Gamepad.capturing then choices[1]:LockHighlight() end
	CopyText(Selected(doc))
	ns:Fire("MessageVisibility", true)
end

function A:Open(m, frame)
	if m and m.actions then ns.Selection.All(m, frame) end
end

-- Use the same highlight for a controller. This does not take input
-- outside the window or register any gamepad bindings.
function A:Button(key)
	local p, doc = self.toolbar, ns.Selection.doc
	if key == "PAD2" then self:Close() return end
	if not doc then return end
	local buttons = p.choices
	if key == "PADDLEFT" or key == "PADDRIGHT" then
		buttons[p.focus]:UnlockHighlight()
		p.focus = (p.focus - 1 + (key == "PADDLEFT" and -1 or 1)) % #buttons + 1
		buttons[p.focus]:LockHighlight()
	elseif key == "PAD1" then
		buttons[p.focus]:Click()
	elseif key == "PADDUP" or key == "PADDDOWN" then
		if not doc.lines then
			doc.lines = {}
			for from, line, to in doc.text:gmatch("()([^\n]+)()") do
				if strtrim(line) ~= "" then doc.lines[#doc.lines + 1] = { from - 1, to - 1 } end
			end
		end
		local count = #doc.lines
		if count == 0 then return end
		local step = key == "PADDUP" and -1 or 1
		doc.line = ((doc.line or (step == 1 and 0 or 1)) - 1 + step) % count + 1
		ns.Selection.Range(unpack(doc.lines[doc.line]))
		CopyText(Selected(doc))
	end
end

ns:On("DataChanged", function()
	local read, pending = ns.Store.data.reader, A.waiting
	if not pending or not read or pending.id ~= read.cmd or read.thread ~= ns.viewId then return end
	A.waiting = nil
	if not A:IsOpen() or not read.text then return end
	if pending.raw then
		A.toolbar.Copy.Label:SetText(copyKey)
		A.toolbar.Format.Label:SetText("Ready")
		CopyText(read.text)
	else
		InsertPrompt(read.text)
	end
end)

ns:On("CommandResult", function(r)
	if A.waiting and A.waiting.id == r.id and r.ok == false then A:Close() end
	local pin = A.pins[r.id]
	A.pins[r.id] = nil
	if pin and r.ok == false then
		local draft = A.drafts[pin.thread]
		if draft then
			for i, q in ipairs(draft) do
				if q == pin then
					table.remove(draft, i)
					draft.index = math.min(draft.index, #draft)
					if #draft == 0 then A.drafts[pin.thread] = nil end
					A:Refresh()
					break
				end
			end
		end
	end
	if A.side and A.side.id == r.id then
		local q = A.side.quote
		A.side = nil
		ns.Main:ShowHint()
		if r.ok and r.open then
			if ns.viewId == q.thread and ns.Main.mode == "thread" and ns.Main.page == "threads" and ns.windowOpen then
				ns.Family:RememberSide(q.thread, r.open)
				ns.Main:SelectThread(r.open)
			end
			A:Add(r.open, q)
		end
	end
	local sent = A.sending[r.id]
	if not sent then return end
	A.sending[r.id] = nil
	if r.ok then return end
	-- The source could expire during a bridge restart. Keep the player's
	-- words available for correction and never automatically resend them.
	local id = sent.thread
	ns.Transcript.echo[id] = nil
	local active = ns.Main.mode == "thread" and ns.viewId == id
	local text = active and ns.Main.composer:GetInputText() or ns.db.drafts[id]
	if not text or text == "" then
		ns.db.drafts[id] = sent.text
		if active then ns.Main:LoadDraft() end
	end
	if not A.drafts[id] then A.drafts[id] = sent.draft end
	if active then A:Refresh() end
end)

ns:On("WindowHidden", function() A:Close() end)
ns:On("PageChanged", function() A:Close() end)
ns:On("ViewSelected", function() A:Close() end)
ns:On("Combat", function(inCombat) if inCombat then A:Close() end end)
