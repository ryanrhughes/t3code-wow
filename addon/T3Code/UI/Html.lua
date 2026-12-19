-- Published HTML lives on the bridge. The addon gets a cropped texture
-- and control centers in its pixel coordinates, never a URL or script.
local _, ns = ...
local MD, UI = ns.Markdown, ns.UI
local H = {}
ns.Html = H

local panel
local pending = {}

function H.IsOpen()
	return panel and panel:IsShown() or false
end

function H.Close()
	if panel then panel:Hide() end
end

function H.Busy(image)
	local job = pending[image.page]
	if not job then return false end
	if image.done == job.id or image.error or GetTime() >= job.untilTime then
		pending[image.page] = nil
		return false
	end
	return true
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
	local scale = math.min(2, (UIParent:GetWidth() - 64) / image.w, (UIParent:GetHeight() - 130) / image.h)
	if p._t3TexN ~= image.n or p._t3TexW ~= image.w or p._t3TexH ~= image.h
		or p._t3TexTW ~= image.tw or p._t3TexTH ~= image.th or p._t3TexScale ~= scale then
		if not MD.PaintImage(p.Image, image, image.w * scale, image.h * scale) then return H.Close() end
		p._t3TexN, p._t3TexW, p._t3TexH = image.n, image.w, image.h
		p._t3TexTW, p._t3TexTH, p._t3TexScale = image.tw, image.th, scale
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
	local hint = "Click controls" .. ((image.up or image.down) and "  ·  Wheel to scroll" or "")
	if p.index then
		hint = (target and "D-pad to select  ·  A to click  ·  " or "")
			.. ((image.up or image.down) and "LB/RB to scroll  ·  " or "") .. "X to reset  ·  B to close"
	end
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
	ns.Interacted()
	local id = ns.Transport:Send("page", ns.viewId, image.page, image.n, action, ...)
	if not id then return end
	pending[image.page] = { id = id, untilTime = GetTime() + 15 }
	ns.Transcript:RefreshImage(image.page)
	Refresh()
end

function H.Click(image, texture, parent)
	local left, top = texture:GetLeft(), texture:GetTop()
	if not left or not top then return false end
	local scale = parent:GetEffectiveScale()
	local x, y = GetCursorPosition()
	x = math.floor((x / scale - left) * image.w / texture:GetWidth())
	y = math.floor((top - y / scale) * image.h / texture:GetHeight())
	if x < 0 or y < 0 or x >= image.w or y >= image.h then return false end
	Send(image, "click", x, y)
	return true
end

local function Scroll(up)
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
	p.Prev = UI.Button(p, "Page up", 90, function() Scroll(true) end)
	p.Next = UI.Button(p, "Page down", 90, function() Scroll(false) end)
	p.Reset = UI.Button(p, "Reset", 90, function() Send(p.image, "reset") end)
	p.Close = UI.Button(p, "Close", 90, H.Close, true)
	for i, b in ipairs({ p.Prev, p.Next, p.Reset, p.Close }) do
		b:SetPoint("BOTTOM", (i - 2.5) * 100, 18)
	end
	p:SetScript("OnClick", function(_, button)
		p.index = nil
		if button == "RightButton" or not H.Click(p.image, p.Image, p) then p:Hide() end
	end)
	p:SetScript("OnMouseWheel", function(_, delta) Scroll(delta > 0) end)
	p:SetScript("OnShow", function() ns:Fire("HtmlVisibility", true) end)
	p:SetScript("OnHide", function()
		p.Image:SetTexture(nil)
		p.image, p.index = nil, nil
		ClearRenderState(p)
		ns:Fire("HtmlVisibility", false)
	end)
	table.insert(UISpecialFrames, "T3CodeHtmlFrame")
	return p
end

function H.Open(image, fromPad)
	if not panel then panel = CreatePanel() end
	ClearRenderState(panel)
	panel.image, panel.index = image, fromPad and 1 or nil
	panel:Show()
	Refresh()
end

function H.Button(key)
	local p = panel
	local targets = p.image.targets or {}
	if key == "PAD2" then H.Close()
	elseif key == "PAD3" then Send(p.image, "reset")
	elseif key == "PADLSHOULDER" then Scroll(true)
	elseif key == "PADRSHOULDER" then Scroll(false)
	elseif key == "PAD1" and targets[p.index] then
		Send(p.image, "click", unpack(targets[p.index]))
	elseif #targets > 0 and (key == "PADDLEFT" or key == "PADDUP" or key == "PADDRIGHT" or key == "PADDDOWN") then
		local delta = (key == "PADDLEFT" or key == "PADDUP") and -1 or 1
		p.index = p.index and ((p.index - 1 + delta) % #targets + 1) or 1
		Refresh()
	end
end

local function FindPage(msgs, page, hintM, hintB)
	if not msgs then return nil end
	if hintM and hintB then
		local msg = msgs[hintM]
		local block = msg and msg.b and msg.b[hintB]
		if block and block.image and block.image.page == page then
			return block.image, hintM, hintB
		end
	end
	for m = 1, #msgs do
		local blocks = msgs[m].b
		if blocks then
			for b = 1, #blocks do
				local image = blocks[b].image
				if image and image.page == page then return image, m, b end
			end
		end
	end
end

ns:On("DataChanged", function()
	local open = H.IsOpen()
	local hasPending = next(pending) ~= nil
	if not open and not hasPending then return end
	local view = ns.Store:View()
	local msgs = view and view.msgs
	local selected
	if hasPending then
		local openPage = open and panel.image.page or nil
		for m = 1, #(msgs or {}) do
			local blocks = msgs[m].b
			if blocks then
				for b = 1, #blocks do
					local image = blocks[b].image
					if image and image.page then
						local wasPending = pending[image.page] ~= nil
						if wasPending and not H.Busy(image) then
							ns.Transcript:RefreshImage(image.page)
						end
						if openPage and image.page == openPage then
							selected = image
							panel._t3HintM, panel._t3HintB = m, b
						end
					end
				end
			end
		end
	elseif open then
		local hm, hb
		selected, hm, hb = FindPage(msgs, panel.image.page, panel._t3HintM, panel._t3HintB)
		panel._t3HintM, panel._t3HintB = hm, hb
	end
	if not open then return end
	if not selected or not selected.n then return H.Close() end
	panel.image = selected
	if panel.index and not (selected.targets and selected.targets[panel.index]) then panel.index = 1 end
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
