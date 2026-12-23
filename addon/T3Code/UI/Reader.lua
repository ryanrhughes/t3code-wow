-- Files open in the conversation pane. Keep the same transcript, scroll
-- position and draft underneath it. Only a page turn needs the bridge.
local _, ns = ...
local UI, Theme = ns.UI, ns.Theme
local R = {}
ns.Reader = R

local HEADER, PAD = 36, 8

-- The normal Escape entry belongs to the main window. While reading,
-- Escape should dismiss only this child and leave the chat where it was.
local function SetEscapeTarget(from, to)
	for i, name in ipairs(UISpecialFrames) do
		if name == from then UISpecialFrames[i] = to return end
	end
end

local function Surface(parent, name)
	local p = CreateFrame("Frame", name, parent)
	p:Hide()
	p:SetFrameLevel(parent:GetFrameLevel() + 40)
	p:EnableMouse(true)
	local theme = Theme.Get()
	Theme.Solid(p, theme and theme.overlay or { 0.055, 0.055, 0.065 }):SetAllPoints()
	Theme.Edges(p, theme and theme.hairline or { 0.36, 0.3, 0.16 })
	p:HookScript("OnShow", function() SetEscapeTarget("T3CodeFrame", name) end)
	p:HookScript("OnHide", function() SetEscapeTarget(name, "T3CodeFrame") end)
	return p
end

-- Leave the chat visible while a file is being fetched. The notice
-- lives on the pane, so it also follows a sidebar or theme change.
function R.Notice(onHide)
	local right = ns.Main.frame.Pages.threads.Right
	if right.FileNotice then return right.FileNotice end
	local p = Surface(right, "T3CodeFileNotice")
	right.FileNotice = p
	p:SetPoint("TOPLEFT", 3, -2)
	p:SetPoint("TOPRIGHT", -3, -2)
	p:SetHeight(34)
	p.Close = UI.Button(p, "Cancel", 76, function() p:Hide() end)
	p.Close:SetPoint("RIGHT", -6, 0)
	p.Status = UI.Text(p, "GameFontHighlight")
	p.Status:SetWordWrap(false)
	p.Status:SetPoint("LEFT", 12, 0)
	p.Status:SetPoint("RIGHT", p.Close, "LEFT", -8, 0)
	p:HookScript("OnHide", onHide)
	return p
end

local function UpdateControls(p)
	local image, busy = p.image, p.busy
	local pages = image.pagination
	local up = image.up == true or (not pages and p.offset > 0)
	local down = image.down == true or (not pages and p.offset < p.limit)
	p.Prev:SetEnabled(not busy and up)
	p.Next:SetEnabled(not busy and down)
	p.Reset:SetEnabled(not busy and (p.offset > 0 or image.up == true))
	p.Play:SetEnabled(not busy)
	local caption = busy and "Updating…" or image.note or (pages and "Page " .. pages) or ""
	if image.clip then caption = string.format("%.1f s", image.clip.seconds) end
	p.Caption:SetText(caption)
end

-- A preview texture may contain padding. Crop only the displayed rows
-- within its content, keeping the same scale on both axes.
local function Move(p, offset)
	local image = p.image
	p.offset = math.max(0, math.min(p.limit, offset))
	p.Image:SetTexCoord(0, image.w / image.tw, p.offset / image.th, (p.offset + p.visible) / image.th)
	if p.range > 0 then
		local travel = p.Image:GetHeight() - p.Thumb:GetHeight()
		local progress = math.min(1, ((image.top or 0) + p.offset) / p.range)
		p.Thumb:SetPoint("TOP", p.Track, "TOP", 0, -travel * progress)
	end
	UpdateControls(p)
end

local function Layout(p)
	local image = p.image
	if not image then return end
	-- The New Thread button can extend past a narrowed sidebar.
	local f = ns.Main.frame
	local list = f.Pages.threads.Left
	if list:IsShown() and list:GetWidth() < 300 then
		p.Close:SetPoint("LEFT", f.Bar.New, "RIGHT", 12, 0)
	else
		p.Close:SetPoint("LEFT", f.Bar.Back, "LEFT")
	end
	local w = math.max(1, p:GetWidth() - 2 * PAD)
	local h = math.max(1, p:GetHeight() - HEADER - 2 * PAD)
	local widthScale = math.min(1, w / image.w)
	local tall = image.h * widthScale > h
	local scale = (p.fit or not image.html) and math.min(widthScale, h / image.h) or widthScale
	p.scale = scale
	p.visible = math.min(image.h, h / scale)
	p.limit = math.max(0, image.h - p.visible)
	if p.limit < 0.01 then p.limit, p.visible = 0, image.h end
	local height = p.visible * scale
	p.Image:SetSize(image.w * scale, height)
	local center = not image.html or image.pagination
	local gap = center and (h - height) / 2 or 0
	p.Image:SetPoint("TOP", p, "TOP", 0, -HEADER - PAD - gap)
	local full = math.max(image.full or 0, image.h)
	p.range = full - p.visible
	p.Track:SetShown(p.range > 0)
	p.Thumb:SetShown(p.range > 0)
	if p.range > 0 then
		p.Track:SetHeight(height)
		p.Thumb:SetHeight(math.min(height, math.max(18, height * p.visible / full)))
	end
	p.Fit:SetShown(image.html and tall or false)
	p.Fit:SetText(p.fit and "Fit width" or "Fit page")
	local reserved = (image.html and tall and 86 or 0) + (image.markdown and 84 or 0)
	p.Title:SetPoint("RIGHT", p, "TOPRIGHT", -12 - reserved, -HEADER / 2)
	if image.markdown then p.Play:SetPoint("RIGHT", p, "TOPRIGHT", tall and -94 or -8, -HEADER / 2) end
	Move(p, p.offset)
end

local function Fit(p)
	if p.fit then
		p.fit, p.offset = false, p.savedOffset or 0
	else
		p.fit, p.savedOffset, p.offset = true, p.offset, 0
	end
	Layout(p)
end

local function Turn(p, up, wheel)
	if p.busy or not p.image.html then return end
	local image = p.image
	local step = wheel and math.min(p.visible * 0.8, 64 / p.scale) or p.visible * 0.9
	if wheel or not image.pagination then
		if up and p.offset > 0 then return Move(p, p.offset - step) end
		if not up and p.offset < p.limit then return Move(p, p.offset + step) end
	end
	if (up and image.up) or (not up and image.down) then
		local id = p.send(image, up and "prev" or "next")
		if id and not image.pagination then
			-- The last capture often moves less than a full screen. Keep
			-- moving forward instead of showing the same lines again.
			p.seek = { id = id, y = (image.top or 0) + p.offset + (up and -step or step) }
		end
	end
end

local function Reset(p)
	if p.busy or not p.image.html then return end
	if p.image.up then p.send(p.image, "reset") else Move(p, 0) end
end

local function Switch(p)
	if p.busy then return end
	if p.image.markdown then p.send(p.image, "source")
	elseif p.image.clip then ns.Playback.Toggle(p) end
end

function R.Button(p, key)
	if key == "PAD2" then ns.Html.Close()
	elseif key == "PAD4" or (key == "PAD1" and p.image.clip) then Switch(p)
	elseif key == "PAD1" and p.Fit:IsShown() then Fit(p)
	elseif key == "PAD3" then Reset(p)
	elseif key == "PADLSHOULDER" then Turn(p, true)
	elseif key == "PADRSHOULDER" then Turn(p, false)
	elseif key == "PADDUP" then Turn(p, true, true)
	elseif key == "PADDDOWN" then Turn(p, false, true) end
end

-- Rebuild only with the main window. An unrelated snapshot need not
-- rebind a texture, reset the scroll offset or interrupt playback.
function R.Refresh(p, busy)
	local image = p.image
	local changed = p.n ~= image.n or p.done ~= image.done or p.raw ~= image.raw
	if not changed and p.busy == busy and p.title == image.alt then return end
	p.busy = busy
	if p.title ~= image.alt then p.Title:SetText(image.alt) p.title = image.alt end
	if changed then
		if p.n ~= image.n and not ns.Markdown.SetImageTexture(p.Image, image) then return ns.Html.Close() end
		p.n, p.done, p.raw = image.n, image.done, image.raw
		p.offset = p.seek and p.seek.id == image.done and image.top and (p.seek.y - image.top) or 0
		p.seek, p.savedOffset = nil, nil
		if image.markdown then p.Play:SetText(image.raw and "Preview" or "Source") end
		Layout(p)
	else
		UpdateControls(p)
	end
end

function R.Panel(send)
	local f = ns.Main.frame
	local right = f.Pages.threads.Right
	if right.Reader then return right.Reader end
	local p = Surface(right, "T3CodeReaderFrame")
	right.Reader = p
	p.reader, p.send = true, send
	p:SetAllPoints(right)
	local theme = Theme.Get()
	local head = Theme.Solid(p, theme and theme.panelAlt or { 0.12, 0.105, 0.085 }, "BORDER")
	head:SetPoint("TOPLEFT", 1, -1)
	head:SetPoint("TOPRIGHT", -1, -1)
	head:SetHeight(HEADER - 1)
	p.Title = UI.Text(p, "GameFontNormal")
	p.Title:SetPoint("LEFT", p, "TOPLEFT", 12, -HEADER / 2)
	p.Title:SetWordWrap(false)
	p.Fit = UI.Button(p, "Fit page", 80, function() Fit(p) end)
	p.Fit:SetPoint("RIGHT", p, "TOPRIGHT", -8, -HEADER / 2)
	UI.Tooltip(p.Fit, "Page size", "Switch between the full page and the width of the reader. Controller A.")
	p.Image = p:CreateTexture(nil, "ARTWORK")
	p.Track = Theme.Solid(p, theme and theme.track or { 1, 1, 1, 0.15 }, "BORDER")
	p.Track:SetWidth(3)
	p.Track:SetPoint("TOPRIGHT", -3, -HEADER - PAD)
	p.Thumb = Theme.Solid(p, theme and theme.accent or { 1, 0.82, 0 }, "ARTWORK")
	p.Thumb:SetWidth(3)

	-- Use the window's button row so no chat action can fire underneath
	-- the document. Its anchors already follow the resizable sidebar.
	p.Close = UI.Button(p, "Back to chat", 102, ns.Html.Close, true)
	p.Next = UI.Button(p, "Next", 58, function() Turn(p, false) end)
	p.Next:SetPoint("RIGHT", f.Bar.Send, "RIGHT")
	p.Prev = UI.Button(p, "Prev", 58, function() Turn(p, true) end)
	p.Prev:SetPoint("RIGHT", p.Next, "LEFT", -4, 0)
	p.Reset = UI.Button(p, "First", 56, function() Reset(p) end)
	p.Reset:SetPoint("RIGHT", p.Prev, "LEFT", -4, 0)
	p.Caption = UI.Text(p, "GameFontHighlightSmall", "CENTER")
	p.Caption:SetPoint("LEFT", p.Close, "RIGHT", 4, 0)
	p.Caption:SetWordWrap(false)
	UI.Tooltip(p.Close, "Return to the conversation", "Press Esc or B.")
	UI.Tooltip(p.Reset, "Go to the beginning", "Controller X")
	UI.Tooltip(p.Prev, "Previous page", "Use the mouse wheel or D-pad to scroll. LB goes back a page.")
	UI.Tooltip(p.Next, "Next page", "Use the mouse wheel or D-pad to scroll. RB goes forward a page.")
	ns.Playback.Create(p, false, function() Switch(p) end)
	UI.Tooltip(p.Play, function() return p.image and p.image.markdown and "Switch Markdown view" or "Play or stop preview" end, "Controller Y")
	p:EnableMouseWheel(true)
	p:SetScript("OnMouseWheel", function(_, delta) Turn(p, delta > 0, true) end)
	p:SetScript("OnSizeChanged", Layout)
	p:HookScript("OnShow", function()
		local image = p.image
		p.fit = image.pagination ~= nil
		ns.Main.composer:ClearFocus()
		ns.Main:ShowConversationBar(false)
		p.Play:ClearAllPoints()
		p.Play:SetShown(not not (image.markdown or image.clip))
		p.Reset:SetShown(not not image.html)
		p.Prev:SetShown(not not image.html)
		p.Next:SetShown(not not image.html)
		if not image.html then
			p.Play:SetText("Play")
			p.Play:SetPoint("RIGHT", f.Bar.Send, "RIGHT")
		end
		p.Play:SetWidth(image.markdown and 78 or 90)
		p.Caption:SetPoint("RIGHT", image.html and p.Reset or p.Play, "LEFT", -4, 0)
		ns:Fire("HtmlVisibility", true)
	end)
	p:HookScript("OnHide", function()
		ns.Playback.Stop(p)
		p.Image:SetTexture(nil)
		p.image, p.n, p.done, p.seek, p.savedOffset = nil, nil, nil, nil, nil
		ns.Main:ShowConversationBar(ns.Main.page == "threads")
		ns:Fire("HtmlVisibility", false)
	end)
	return p
end
