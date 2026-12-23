-- Published HTML lives on the bridge. The addon gets a cropped texture
-- and control centers in its pixel coordinates, never a URL or script.
local _, ns = ...
local MD, UI = ns.Markdown, ns.UI
local H = {}
ns.Html = H

local panel, cardPanel
local pending = {}

function H.IsOpen()
	return panel and panel.image ~= nil and panel:IsShown() or false
end

function H.Close()
	if panel then panel:Hide() end
end

function H.Busy(image)
	local job = pending[image.page]
	return job ~= nil and image.done ~= job.id and not image.error and GetTime() < job.untilTime
end

function H.SliderValue(image, range)
	local job = pending[image.page]
	if job and ns.Card.SameRange(range, job.range) then
		if job.nextDrag then return job.nextDrag.value end
		if H.Busy(image) then return job.value end
	end
end

local function ClearRenderState(p)
	p._t3TexN, p._t3TexW, p._t3TexH, p._t3TexTW, p._t3TexTH, p._t3TexScale = nil, nil, nil, nil, nil, nil
	p._t3PrevOn, p._t3NextOn, p._t3ResetOn = nil, nil, nil
	p._t3MarkerShown, p._t3MX, p._t3MY = nil, nil, nil
	p._t3Caption = nil
	p._t3HintM, p._t3HintB = nil, nil
end

local function Refresh()
	if not H.IsOpen() then return end
	local p, image = panel, panel.image
	local busy = H.Busy(image)
	if p.reader then return ns.Reader.Refresh(p, busy) end
	local editing = p.field ~= nil
	if p._t3Editing ~= editing then
		p._t3Editing = editing
		p.Prev:SetShown(not editing)
		p.Next:SetShown(not editing)
		p.Reset:SetShown(not editing)
		p.Close:SetShown(not editing)
		p.Play:SetShown(not editing)
		p.Editor:SetShown(editing)
	end
	if p._t3PlayBusy ~= busy then p.Play:SetEnabled(not busy) p._t3PlayBusy = busy end
	local scale = math.min(2, (UIParent:GetWidth() - 64) / image.w, (UIParent:GetHeight() - 130) / image.h)
	if p._t3TexN ~= image.n or p._t3TexW ~= image.w or p._t3TexH ~= image.h
		or p._t3TexTW ~= image.tw or p._t3TexTH ~= image.th or p._t3TexScale ~= scale then
		if not MD.PaintImage(p.Image, image, image.w * scale, image.h * scale) then return H.Close() end
		p._t3TexN, p._t3TexW, p._t3TexH = image.n, image.w, image.h
		p._t3TexTW, p._t3TexTH, p._t3TexScale = image.tw, image.th, scale
	end
	ns.Card.Bind(p, p.Image, image, true)
	ns.Card.Sync(p, image)
	if not p.playing then
		local playText = image.motion and not p.Card.paused and "Pause" or "Play"
		if p.Play:GetText() ~= playText then p.Play:SetText(playText) end
	end
	local prevOn = not busy and image.up == true
	local nextOn = not busy and image.down == true
	local resetOn = not busy
	if p._t3PrevOn ~= prevOn then
		p.Prev:SetEnabled(prevOn)
		p._t3PrevOn = prevOn
	end
	if p._t3NextOn ~= nextOn then
		p.Next:SetEnabled(nextOn)
		p._t3NextOn = nextOn
	end
	if p._t3ResetOn ~= resetOn then
		p.Reset:SetEnabled(resetOn)
		p._t3ResetOn = resetOn
	end
	local target = image.targets and image.targets[p.index]
	local showMarker = not not target
	if p._t3MarkerShown ~= showMarker then
		p.Marker:SetShown(showMarker)
		p._t3MarkerShown = showMarker
	end
	if target then
		local mx, my = target[1] * scale - 3, -target[2] * scale
		if p._t3MX ~= mx or p._t3MY ~= my then
			p.Marker:ClearAllPoints()
			p.Marker:SetPoint("RIGHT", p.Image, "TOPLEFT", mx, my)
			p._t3MX, p._t3MY = mx, my
		end
	end
	local hint = "Click or drag a control" .. ((image.up or image.down) and "  ·  Wheel to scroll" or "")
	if p.index then
		hint = (target and "D-pad to select  ·  A to click  ·  " or "")
			.. ((image.up or image.down) and "LB/RB to scroll  ·  " or "") .. "X to reset  ·  Y to "
			.. ((p.playing and "stop") or (image.motion and not p.Card.paused and "pause") or "play") .. "  ·  B to close"
	end
	if editing then hint = "Replace field text  ·  Enter to apply  ·  Esc to cancel" end
	local caption = (busy and "Updating…" or image.note or hint) .. "     " .. image.alt
	if p._t3Caption ~= caption then
		p.Caption:SetText(caption)
		p._t3Caption = caption
	end
end

-- A command acknowledgement can arrive before its screenshot, and the
-- screenshot can be pixel-identical. Match the completed action by id.
local function Send(image, action, ...)
	if H.Busy(image) then return end
	if H.IsOpen() then ns.Playback.Stop(panel) end
	ns.Interacted()
	local id, job = nil, { untilTime = GetTime() + 20 }
	if action == "slider" then
		local g = ...
		job.range, job.value = g.range, g.value
		id = ns.Transport:Send("page", ns.viewId, image.page, image.n, "drag", g.x, g.y, g.finish, g.mid)
	else
		id = ns.Transport:Send("page", ns.viewId, image.page, image.n, action, ...)
	end
	if id then
		job.id = id
		pending[image.page] = job
	end
	if id and action == "animate" then panel.playRequest = id end
	ns.Transcript:RefreshImage(image.page)
	Refresh()
	return id
end

local function Position(image, texture, parent)
	local left, top = texture:GetLeft(), texture:GetTop()
	if not left or not top then return false end
	local scale = parent:GetEffectiveScale()
	local x, y = GetCursorPosition()
	x = math.floor((x / scale - left) * image.w / texture:GetWidth())
	y = math.floor((top - y / scale) * image.h / texture:GetHeight())
	if x < 0 or y < 0 or x >= image.w or y >= image.h then return false end
	return x, y
end

function H.Begin(image, texture, parent)
	parent.grab = nil
	if not image.n or image.media then return end
	local x, y = Position(image, texture, parent)
	if not x then return end
	local job = H.Busy(image) and pending[image.page]
	parent.grab = { n = image.n, page = image.page, x = x, y = y, released = job and not job.range }
	if not parent.grab.released then ns.Card.Press(parent, image, parent.grab, job) end
	if job and not parent.grab.range then parent.grab.released = true end
end

-- Mouse-up can land outside a short slider. Clamp to the range and send
-- one gesture. A following OnClick must not send it a second time.
function H.Release(image, parent)
	local g = parent.grab
	if g and g.released then return end
	local job = H.Busy(image) and pending[image.page]
	local valid = g and g.n == image.n and g.page == image.page and (not job or ns.Card.SameRange(g.range, job.range))
	local x, y = ns.Card.Release(parent, not valid)
	if g and g.range then
		g.released = true
		if not x or not valid then return end
		local gesture = { range = g.range, value = g.slider.value, x = g.x, y = g.y, finish = x, mid = y }
		if job then
			-- The pointer remains live even if the previous release has
			-- not come back. Keep just the last destination for that slider.
			job.nextDrag = gesture
		else
			Send(image, "slider", gesture)
		end
	end
end

local function Edit(image, x, y)
	for _, r in ipairs(image.fields or {}) do
		if x >= r[1] and x < r[3] and y >= r[2] and y < r[4] then
			if not H.IsOpen() then H.Open(image) end
			ns.Playback.Stop(panel)
			panel.field = { x = x, y = y, n = image.n }
			panel.Editor.Box:SetText("")
			Refresh()
			panel.Editor.Box:SetFocus()
			return true
		end
	end
end

local function EndEdit(apply)
	local p = panel
	local field = p.field
	if not field then return end
	p.field = nil
	local text = p.Editor.Box:GetText()
	p.Editor.Box:ClearFocus()
	p.Editor.Box:SetText("")
	if apply and p.image and p.image.n == field.n then Send(p.image, "text", field.x, field.y, text) end
	Refresh()
end

function H.Click(image, texture, parent)
	local grab = parent.grab
	if grab then H.Release(image, parent) end
	parent.grab = nil
	if grab and grab.released then return true end
	local x, y = Position(image, texture, parent)
	if not x then return false end
	if image.media or H.Busy(image) then return true end
	if grab and (grab.n ~= image.n or grab.page ~= image.page) then return true end
	if grab and (math.abs(x - grab.x) > 4 or math.abs(y - grab.y) > 4) then
		Send(image, "drag", grab.x, grab.y, x, y)
	elseif not Edit(image, x, y) then
		Send(image, "click", x, y)
	end
	return true
end

local function Play()
	local p = panel
	if p.field or H.Busy(p.image) then return end
	if p.image.motion then ns.Card.Pause(p) Refresh()
	elseif p.image.clip then ns.Playback.Toggle(p) else Send(p.image, "animate") end
end

local function Scroll(up)
	if panel.field then return end
	local image = panel.image
	if (up and image.up) or (not up and image.down) then Send(image, up and "prev" or "next") end
end

local function CreatePanel()
	local p = CreateFrame("Button", "T3CodeHtmlFrame", UIParent)
	p:Hide()
	p:SetAllPoints(UIParent)
	p:SetFrameStrata("FULLSCREEN_DIALOG")
	p:SetToplevel(true)
	p:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	p:EnableMouseWheel(true)
	local shade = p:CreateTexture(nil, "BACKGROUND")
	shade:SetAllPoints()
	shade:SetColorTexture(0, 0, 0, 0.9)
	p.Image = p:CreateTexture(nil, "ARTWORK")
	p.Image:SetPoint("CENTER", 0, 30)
	p.Marker = p:CreateTexture(nil, "OVERLAY")
	p.Marker:SetAtlas("common-icon-forwardarrow")
	p.Marker:SetSize(24, 24)
	p.Caption = p:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	p.Caption:SetPoint("BOTTOM", 0, 54)
	p.Caption:SetWidth(math.max(100, UIParent:GetWidth() - 80))
	p.Caption:SetWordWrap(false)
	p.Caption:SetTextColor(1, 1, 1)
	ns.Playback.Create(p, true, Play)
	UI.Tooltip(p.Play, "Card animation", "Pause or resume local motion. For other cards, Play records a short loop.")
	local editor = CreateFrame("Frame", nil, p)
	editor:SetSize(math.min(UIParent:GetWidth() - 80, 660), 28)
	editor:SetPoint("BOTTOM", 0, 16)
	editor:Hide()
	p.Editor = editor
	editor.Cancel = UI.Button(editor, "Cancel", 80, function() EndEdit(false) end)
	editor.Cancel:SetPoint("RIGHT")
	editor.Apply = UI.Button(editor, "Apply", 80, function() EndEdit(true) end, true)
	editor.Apply:SetPoint("RIGHT", editor.Cancel, "LEFT", -8, 0)
	local field = CreateFrame("EditBox", nil, editor, "InputBoxTemplate")
	editor.Box = field
	field:SetPoint("LEFT", 8, 0)
	field:SetPoint("RIGHT", editor.Apply, "LEFT", -12, 0)
	field:SetHeight(24)
	field:SetMaxLetters(500)
	field:SetAutoFocus(false)
	field:SetScript("OnEscapePressed", function() EndEdit(false) end)
	field:SetScript("OnEnterPressed", function() EndEdit(true) end)
	p.Prev = UI.Button(p, "Page up", 90, function() Scroll(true) end)
	p.Next = UI.Button(p, "Page down", 90, function() Scroll(false) end)
	p.Reset = UI.Button(p, "Reset", 90, function() Send(p.image, "reset") end)
	p.Close = UI.Button(p, "Close", 90, H.Close, true)
	for i, b in ipairs({ p.Prev, p.Next, p.Reset, p.Play, p.Close }) do
		b:SetPoint("BOTTOM", (i - 3) * 100, 18)
	end
	p:SetScript("OnMouseUp", function(_, button)
		if button == "LeftButton" and p.image then H.Release(p.image, p) end
	end)
	p:SetScript("OnMouseDown", function(_, button)
		if button == "LeftButton" and not p.field and not p.playing then H.Begin(p.image, p.Image, p) end
	end)
	p:SetScript("OnClick", function(_, button)
		if p.field then EndEdit(false) return end
		if p.playing then ns.Playback.Stop(p) return end
		p.index = nil
		if button == "RightButton" or not H.Click(p.image, p.Image, p) then p:Hide() end
	end)
	p:SetScript("OnMouseWheel", function(_, delta) Scroll(delta > 0) end)
	p:SetScript("OnShow", function() ns:Fire("HtmlVisibility", true) end)
	p:SetScript("OnHide", function()
		ns.Playback.Stop(p)
		ns.Card.Unbind(p)
		p.grab, p.playRequest = nil, nil
		EndEdit(false)
		p.Image:SetTexture(nil)
		p.image, p.index = nil, nil
		p._t3Editing = nil
		ClearRenderState(p)
		ns:Fire("HtmlVisibility", false)
	end)
	table.insert(UISpecialFrames, "T3CodeHtmlFrame")
	return p
end

function H.Open(image, fromPad)
	MD.CancelOpening()
	if H.IsOpen() then H.Close() end
	if image.media then
		panel = ns.Reader.Panel(Send)
		panel.offset = 0
	else
		if not cardPanel then cardPanel = CreatePanel() end
		panel = cardPanel
	end
	ClearRenderState(panel)
	panel.image, panel.index = image, fromPad and 1 or nil
	panel:Show()
	Refresh()
end

function H.Button(key)
	local p = panel
	if p.reader then return ns.Reader.Button(p, key) end
	local targets = p.image.targets or {}
	if p.field then
		if key == "PAD2" then EndEdit(false) elseif key == "PAD1" then EndEdit(true) end
	elseif key == "PAD2" then H.Close()
	elseif key == "PAD4" then Play()
	elseif key == "PAD3" then Send(p.image, "reset")
	elseif key == "PADLSHOULDER" then Scroll(true)
	elseif key == "PADRSHOULDER" then Scroll(false)
	elseif key == "PAD1" and targets[p.index] then
		if not H.Busy(p.image) and not Edit(p.image, unpack(targets[p.index])) then Send(p.image, "click", unpack(targets[p.index])) end
	elseif #targets > 0 and (key == "PADDLEFT" or key == "PADDUP" or key == "PADDRIGHT" or key == "PADDDOWN") then
		local delta = (key == "PADDLEFT" or key == "PADDUP") and -1 or 1
		p.index = p.index and ((p.index - 1 + delta) % #targets + 1) or 1
		Refresh()
	end
end

ns:On("DataChanged", function()
	local open = H.IsOpen()
	local hasPending = next(pending) ~= nil
	if not open and not hasPending then return end
	local view = ns.Store:View()
	for key, job in pairs(pending) do
		local image = MD.FindPreview(view, key)
		if not image or not H.Busy(image) then
			pending[key] = nil
			local nextDrag = job.nextDrag
			if nextDrag and image and image.n and image.done == job.id and not image.note
				and not image.error and GetTime() < job.untilTime then
				for _, range in ipairs(image.ranges or {}) do
					if ns.Card.SameRange(range, nextDrag.range) and range[8] ~= nextDrag.value then
						Send(image, "slider", nextDrag)
						break
					end
				end
			end
			ns.Transcript:RefreshImage(key)
		end
	end
	if not open then return end
	local key = panel.image.page or panel.image.resource
	if not key then return end
	local selected
	selected, panel._t3HintM, panel._t3HintB = MD.FindPreview(view, key, panel._t3HintM, panel._t3HintB)
	if not selected or not selected.n then return H.Close() end
	if panel.image.n ~= selected.n or panel.image.done ~= selected.done then
		ns.Playback.Stop(panel)
		EndEdit(false)
	end
	panel.image = selected
	if panel.playRequest and selected.done == panel.playRequest then
		panel.playRequest = nil
		if selected.clip then ns.Playback.Toggle(panel) end
	end
	if not panel.reader and panel.index and not (selected.targets and selected.targets[panel.index]) then panel.index = 1 end
	Refresh()
end)

ns:On("CommandResult", function(result)
	if result.ok ~= false then return end
	for key, job in pairs(pending) do
		if result.id == job.id then
			pending[key] = nil
			ns.Transcript:RefreshImage(key)
			if H.IsOpen() and panel.image and panel.image.page == key then Refresh() end
			break
		end
	end
end)

ns:On("ViewSelected", function() pending = {} end)
ns:On("WindowHidden", function() pending = {} end)
