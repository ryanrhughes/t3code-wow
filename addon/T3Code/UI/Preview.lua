-- Transcript images and link/code copying. Only a bridge-assigned integer
-- can name a texture. Text and URLs never become commands or game links.
local _, ns = ...
local MD, UI, Theme = ns.Markdown, ns.UI, ns.Theme

local previewFiles = {}

function MD.PaintImage(texture, image, w, h)
	local n = image.n
	if not n or n < 1 or n > 128 or n % 1 ~= 0 then return false end
	local file = previewFiles[n]
	if not file then
		file = ns.media .. "Previews\\" .. string.format("%03d", n)
		previewFiles[n] = file
	end
	if texture:SetTexture(file) == false then return false end
	texture:SetSize(w, h)
	texture:SetTexCoord(0, image.w / image.tw, 0, image.h / image.th)
	return true
end

-- One overlay shared by all recycled rows. The owning window gives up
-- input as usual, and closing it never leaves the overlay on screen.
local panel
local function Panel()
	if not panel then
		local p = CreateFrame("Button", "T3CodePreviewFrame", UIParent)
		p:Hide()
		p:SetAllPoints(UIParent)
		p:SetFrameStrata("FULLSCREEN_DIALOG")
		p:SetToplevel(true)
		local shade = p:CreateTexture(nil, "BACKGROUND")
		shade:SetAllPoints()
		shade:SetColorTexture(0, 0, 0, 0.88)
		p.Image = p:CreateTexture(nil, "ARTWORK")
		p.Image:SetPoint("CENTER", 0, 12)
		p.Caption = p:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		p.Caption:SetPoint("BOTTOM", 0, 24)
		p.Caption:SetWidth(math.max(100, UIParent:GetWidth() - 80))
		p.Caption:SetWordWrap(false)
		p.Caption:SetTextColor(1, 1, 1)
		p.Scroll = CreateFrame("ScrollFrame", nil, p, "UIPanelScrollFrameTemplate")
		p.Scroll:SetPoint("CENTER", 0, 12)
		p.Box = CreateFrame("EditBox", nil, p.Scroll)
		p.Box:SetAutoFocus(false)
		p.Box:SetMultiLine(true)
		p.Box:SetFontObject("ChatFontNormal")
		p.Box:SetTextColor(1, 1, 1)
		p.Box:SetScript("OnEscapePressed", function() p:Hide() end)
		p.Scroll:SetScrollChild(p.Box)
		p:SetScript("OnClick", function() p:Hide() end)
		p:SetScript("OnHide", function()
			p.Box:ClearFocus()
			p.Box:SetText("")
			p.Image:SetTexture(nil)
		end)
		table.insert(UISpecialFrames, "T3CodePreviewFrame")
		panel = p
	end
	return panel
end

function MD.IsOpen()
	return (panel and panel:IsShown()) or ns.Html.IsOpen()
end

function MD.Close()
	if panel then panel:Hide() end
	ns.Html.Close()
end

ns:On("WindowHidden", MD.Close)
ns:On("PageChanged", MD.Close)
ns:On("ViewSelected", MD.Close)
ns:On("Combat", function(inCombat) if inCombat then MD.Close() end end)

function MD.Copy(text, title)
	local p = Panel()
	local w = math.min(740, UIParent:GetWidth() - 100)
	local h = math.min(420, UIParent:GetHeight() - 130)
	p.Image:Hide()
	p.Scroll:SetSize(w, h)
	p.Scroll:Show()
	p.Box:SetWidth(w)
	p.Box:SetText(text)
	p.Caption:SetText(title .. "  ·  " .. (IsMacClient and IsMacClient() and "Command+C" or "Ctrl+C") .. " to copy  ·  Esc to close")
	p:Show()
	p.Box:SetFocus()
	p.Box:HighlightText()
	p.Scroll:SetVerticalScroll(0)
end

local function Expand(image)
	local p = Panel()
	local scale = math.min((UIParent:GetWidth() - 80) / image.w, (UIParent:GetHeight() - 110) / image.h, 2)
	p.Scroll:Hide()
	MD.PaintImage(p.Image, image, image.w * scale, image.h * scale)
	p.Image:Show()
	p.Caption:SetText(image.alt .. "  ·  Click to close")
	p:Show()
end

local function ImageClick(self, button)
	local image = self.image
	if not image then return end
	if button == "RightButton" and image.href then
		MD.Copy(image.href, "Copy link")
	elseif image.load then
		ns.Transport:Send("image", ns.viewId, image.load)
	elseif image.n and self.Picture:IsShown() then
		if image.html then
			if button == "RightButton" or not ns.Html.Click(image, self.Picture, self) then ns.Html.Open(image) end
		else
			Expand(image)
		end
	end
end

local function ImageAction(image, loaded)
	local action = loaded and "Enlarge" or (image.load and "Load from " .. image.host)
		or (image.loading and "Loading…") or image.error or "Image unavailable"
	if image.html then
		if loaded then
			action = ns.Html.Busy(image) and "Updating…" or image.note or ((image.down or image.up) and "Enlarge to scroll" or "Enlarge")
		elseif image.load and image.error then
			action = image.error .. " · Retry"
		end
	end
	return action
end

function MD.UpdateImageAction(button, row, palette, stamp)
	local image = row.image
	local loaded = not not button._t3PicLoaded
	palette = palette or MD.Palette()
	stamp = stamp or MD.StyleStamp()
	local action = ImageAction(image, loaded)
	local active = not not (loaded or image.load)
	local mouse = active or not not image.href
	if button._t3Mouse ~= mouse then
		button:EnableMouse(mouse)
		button._t3Mouse = mouse
	end
	if button._t3ActActive ~= active or button._t3ActColorStyle ~= stamp then
		Theme.SetText(button.Action, active and palette.blue or palette.muted)
		button._t3ActActive, button._t3ActColorStyle = active, stamp
	end
	local measured = false
	if button._t3ActionText ~= action or button._t3ActionFontStyle ~= stamp then
		button.Action:SetWidth(0)
		button.Action:SetText(action)
		button._t3RawActionW = math.ceil(button.Action:GetStringWidth()) + 3
		button._t3ActionText = action
		button._t3ActionFontStyle = stamp
		measured = true
	end
	local actionWidth = math.min(row.width * 0.68, button._t3RawActionW)
	if button._t3ActX ~= row.x or button._t3ActIH ~= row.ih or button._t3ActW ~= row.width or button._t3ActAW ~= actionWidth then
		button.Action:ClearAllPoints()
		button.Action:SetPoint("TOPLEFT", row.x + row.width - actionWidth, -row.ih - 5)
		button.Action:SetWidth(actionWidth)
		button.Caption:ClearAllPoints()
		button.Caption:SetPoint("TOPLEFT", row.x, -row.ih - 5)
		button.Caption:SetWidth(math.max(1, row.width - actionWidth - 8))
		button._t3ActX, button._t3ActIH, button._t3ActW, button._t3ActAW = row.x, row.ih, row.width, actionWidth
	elseif measured then
		button.Action:SetWidth(actionWidth)
	end
	if button._t3Caption ~= image.alt then
		button.Caption:SetText(image.alt)
		button._t3Caption = image.alt
	end
end

function MD.InitImage(button, row)
	if not button.Picture then
		button.Picture = button:CreateTexture(nil, "ARTWORK")
		button.Caption = button:CreateFontString(nil, "ARTWORK", UI.Font("GameFontHighlightSmall"))
		button.Caption:SetJustifyH("LEFT")
		button.Caption:SetWordWrap(false)
		button.Action = button:CreateFontString(nil, "ARTWORK", UI.Font("GameFontHighlightSmall"))
		button.Action:SetJustifyH("RIGHT")
		button.Action:SetWordWrap(false)
		button.Glow = button:CreateTexture(nil, "HIGHLIGHT")
		button.Glow:SetAllPoints()
		button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		button:SetScript("OnClick", ImageClick)
		UI.Tooltip(button, function(self) return self.image and (self.image.title or self.image.alt) end, function(self)
			if not self.image then return end
			if self.image.html then
				if self.image.n then return "Click a control on the page. Right-click or select Enlarge for a larger view." end
				return self.image.error or "Render this page on your computer."
			end
			if self.image.href then return self.image.href .. "\nRight-click to copy the link." end
			if self.image.load then return "Load this image from " .. self.image.host .. " on your computer." end
		end)
	end
	local palette, stamp, image = MD.Palette(), MD.StyleStamp(), row.image
	button.image = image
	local tex = button.Picture
	if button._t3PicX ~= row.x then
		tex:ClearAllPoints()
		tex:SetPoint("TOPLEFT", row.x, 0)
		button._t3PicX = row.x
	end
	local loaded = false
	if image.n then
		if button._t3PicLoaded and button._t3PicN == image.n
			and button._t3PicW == image.w and button._t3PicH == image.h
			and button._t3PicTW == image.tw and button._t3PicTH == image.th
			and button._t3PicIW == row.iw and button._t3PicIH == row.ih then
			loaded = true
		else
			loaded = MD.PaintImage(tex, image, row.iw, row.ih)
			if loaded then
				button._t3PicLoaded, button._t3PicHasTex = true, true
				button._t3PicN = image.n
				button._t3PicW, button._t3PicH = image.w, image.h
				button._t3PicTW, button._t3PicTH = image.tw, image.th
				button._t3PicIW, button._t3PicIH = row.iw, row.ih
			end
		end
	end
	if not loaded then
		button._t3PicLoaded = false
		button._t3PicN = nil
		if button._t3PicHasTex ~= false then
			tex:SetTexture(nil)
			button._t3PicHasTex = false
		end
	end
	if button._t3PicShown ~= loaded then
		tex:SetShown(loaded)
		button._t3PicShown = loaded
	end
	if button._t3ImgStyle ~= stamp then
		Theme.Paint(button.Glow, palette.hover)
		Theme.SetText(button.Caption, palette.muted)
		button._t3ImgStyle = stamp
	end
	MD.UpdateImageAction(button, row, palette, stamp)
end
