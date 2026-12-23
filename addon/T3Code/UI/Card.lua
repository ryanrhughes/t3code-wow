-- The right margin of a page texture can hold small moving parts. The
-- bridge supplies positions sampled from the original browser animation.
-- Playback and dragging are local. Only a released gesture uses the strip.
local _, ns = ...
local C = {}
ns.Card = C

local function Inside(r, x, y)
	return x >= r[1] and x < r[3] and y >= r[2] and y < r[4]
end

local function At(t, image, x, y)
	t:SetPoint("TOPLEFT", image, "TOPLEFT", x, -y)
end

-- Actors contain x, y, width, height, texture x/y, track index and
-- phase offset in milliseconds. Track points are tenths of a pixel.
local function Move(s)
	local elapsed = ((s.paused or GetTime()) - s.shift) * 1000
	for i, a in ipairs(s.motion.actors) do
		local track = s.motion.tracks[a[7]]
		local path = track.points
		local phase = ((elapsed + a[8]) % track.duration) * (#path / 2) / track.duration
		local index = math.floor(phase)
		local j, k, f = index * 2 + 1, (index * 2 + 2) % #path + 1, phase - index
		local x = a[1] + (path[j] + (path[k] - path[j]) * f) / 10
		local y = a[2] + (path[j + 1] + (path[k + 1] - path[j + 1]) * f) / 10
		At(s.sprites[i], s.image, x * s.sx, y * s.sy)
	end
end

local function Slider(owner)
	local slider = {}
	slider.base = owner:CreateTexture(nil, "ARTWORK", nil, 2)
	slider.base:SetColorTexture(0.34, 0.36, 0.4, 1)
	slider.fill = owner:CreateTexture(nil, "ARTWORK", nil, 3)
	slider.thumb = owner:CreateTexture(nil, "ARTWORK", nil, 4)
	slider.thumb:SetTexture(ns.UI.LineIcon("switch-knob"))
	return slider
end

-- Ranges contain left, top, right, bottom, min, max, step, value, RGB
-- and a control identity local to the open browser document.
local function Draw(s, slider, r, value)
	local f = math.max(0, math.min(1, (value - r[5]) / (r[6] - r[5])))
	local width = (r[3] - r[1] - 16) * s.sx
	local x, y = (r[1] + 8) * s.sx, (r[2] + r[4]) * 0.5 * s.sy
	local size = math.max(9, 16 * s.sx)
	slider.fill:SetSize(math.max(1, width * f), size * 0.38)
	slider.fill:SetShown(f > 0)
	slider.thumb:SetPoint("CENTER", s.image, "TOPLEFT", x + f * width, -y)
	slider.value = value
end

local function SetSlider(s, slider, r)
	local x, y = (r[1] + 8) * s.sx, (r[2] + r[4]) * 0.5 * s.sy
	local size = math.max(9, 16 * s.sx)
	slider.base:SetPoint("LEFT", s.image, "TOPLEFT", x, -y)
	slider.base:SetSize((r[3] - r[1] - 16) * s.sx, size * 0.38)
	slider.fill:SetPoint("LEFT", slider.base)
	slider.fill:SetColorTexture(r[9] / 255, r[10] / 255, r[11] / 255, 1)
	slider.thumb:SetVertexColor(r[9] / 255, r[10] / 255, r[11] / 255, 1)
	slider.thumb:SetSize(size, size)
	slider.base:Show()
	slider.thumb:Show()
	Draw(s, slider, r, ns.Html.SliderValue(s.owner.image, r) or r[8])
end

local function Drag(s)
	local g = s.drag
	local r = g.range
	local left = s.image:GetLeft()
	if not left then return end
	local raw = (GetCursorPosition() / s.owner:GetEffectiveScale() - left) / s.sx
	local x = math.min(r[3] - 8, math.max(r[1] + 8, raw))
	local fraction = (x - r[1] - 8) / (r[3] - r[1] - 16)
	local v = r[5] + fraction * (r[6] - r[5])
	if r[7] > 0 then
		local last = math.floor((r[6] - r[5]) / r[7] + 1e-8)
		v = r[5] + r[7] * math.min(last, math.floor((v - r[5]) / r[7] + 0.5))
	end
	g.finish = math.floor(x + 0.5)
	if v ~= g.slider.value then Draw(s, g.slider, r, v) end
	if v ~= s.label then
		s.label = v
		s.readout:SetText(string.format("%.4g", v))
	end
end

-- Only carry a gesture across an update when the same slider is still
-- under the pointer. A replacement page or changed bounds cancel it.
function C.SameRange(r, other)
	if not r or not other or r[12] ~= other[12] then return false end
	for i = 1, 7 do
		if r[i] ~= other[i] then return false end
	end
	return true
end

local function StartDrag(s, g, r, i)
	g.range, g.slider, g.n = r, s.sliders[i], s.n
	s.drag = g
	s.readout:SetPoint("BOTTOM", g.slider.thumb, "TOP", 0, 2)
	s.readout:Show()
	Drag(s)
end

local function Tick(s, dt)
	if s.drag then Drag(s) end
	if not s.motion or s.paused or (not s.enlarged and ns.Html.IsOpen()) then return end
	s.elapsed = s.elapsed + dt
	if s.elapsed < 1 / 30 then return end
	s.elapsed = s.elapsed % (1 / 30)
	Move(s)
end

local function UpdateClock(s)
	s:SetScript("OnUpdate", (s.drag or (s.motion and not s.paused)) and Tick or nil)
end

local function Clear(s)
	s.drag, s.motion, s.page, s.n, s.done = nil, nil, nil, nil, nil
	s.flash:Hide()
	s.readout:Hide()
	for _, tex in ipairs(s.sprites) do tex:Hide() end
	for _, slider in ipairs(s.sliders) do
		slider.thumb:Hide()
		slider.base:Hide()
		slider.fill:Hide()
	end
	UpdateClock(s)
end

function C.Unbind(owner)
	local s = owner.Card
	if s and s.page then
		Clear(s)
		for _, tex in ipairs(s.sprites) do
			tex:SetTexture(nil)
			tex.index = nil
		end
	end
	owner.grab = nil
end

local function Create(owner, picture, enlarged)
	local s = CreateFrame("Frame", nil, owner)
	s:SetAllPoints(picture)
	s:EnableMouse(false)
	s.owner, s.image, s.enlarged = owner, picture, enlarged
	s.sprites, s.sliders, s.elapsed = {}, {}, 0
	s.flash = owner:CreateTexture(nil, "OVERLAY")
	s.flash:SetColorTexture(0.7, 0.9, 1, 0.26)
	s.flash:Hide()
	s.readout = owner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	s.readout:SetShadowOffset(1, -1)
	s.readout:SetShadowColor(0, 0, 0, 1)
	s.readout:Hide()
	owner.Card = s
	owner:HookScript("OnHide", function()
		owner.grab, s.drag = nil, nil
		s.flash:Hide()
		s.readout:Hide()
		s:SetScript("OnUpdate", nil)
	end)
	owner:HookScript("OnShow", function()
		if owner.image then C.Sync(owner, owner.image) end
		UpdateClock(s)
	end)
	return s
end

function C.Bind(owner, picture, image, enlarged)
	if not image or not image.html or not image.n or image.media then C.Unbind(owner) return end
	local s = owner.Card or Create(owner, picture, enlarged)
	local w, h = picture:GetWidth(), picture:GetHeight()
	if s.page == image.page and s.n == image.n and s.done == image.done and s.w == w and s.h == h then return end
	if s.page ~= image.page then s.paused, s.shift = nil, 0 end
	local drag = s.page == image.page and s.drag
	Clear(s)
	s.page, s.n, s.done, s.w, s.h = image.page, image.n, image.done, w, h
	s.sx, s.sy, s.motion = w / image.w, h / image.h, image.motion
	if s.motion then
		for i, a in ipairs(s.motion.actors) do
			local tex = s.sprites[i]
			if not tex then
				tex = owner:CreateTexture(nil, "ARTWORK", nil, 1)
				tex:SetSnapToPixelGrid(false)
				tex:SetTexelSnappingBias(0)
				s.sprites[i] = tex
			end
			-- The same validated texture as the page. Only the UVs differ.
			if tex.index ~= image.n then
				if ns.Markdown.PaintImage(tex, image, a[3] * s.sx, a[4] * s.sy) then tex.index = image.n end
			else
				tex:SetSize(a[3] * s.sx, a[4] * s.sy)
			end
			tex:SetTexCoord(a[5] / image.tw, (a[5] + a[3]) / image.tw, a[6] / image.th, (a[6] + a[4]) / image.th)
			tex:SetShown(tex.index == image.n)
		end
		Move(s)
	end
	for i, r in ipairs(image.ranges or {}) do
		s.sliders[i] = s.sliders[i] or Slider(owner)
		SetSlider(s, s.sliders[i], r)
		if drag and C.SameRange(r, drag.range) then StartDrag(s, drag, r, i) end
	end
	UpdateClock(s)
end

function C.Sync(owner, image)
	local s = owner.Card
	if not s or s.page ~= image.page or s.n ~= image.n or s.drag then return end
	for i, r in ipairs(image.ranges or {}) do
		local value = ns.Html.SliderValue(image, r) or r[8]
		if s.sliders[i] and s.sliders[i].value ~= value then Draw(s, s.sliders[i], r, value) end
	end
end

function C.Pause(owner)
	local s = owner.Card
	if not s or not s.motion then return end
	if s.paused then
		s.shift = s.shift + (GetTime() - s.paused)
		s.paused = nil
	else
		s.paused = GetTime()
	end
	UpdateClock(s)
end

function C.Press(owner, image, g, waiting)
	local s = owner.Card
	if not s or not g or s.page ~= image.page then return end
	for i, r in ipairs(image.ranges or {}) do
		if Inside(r, g.x, g.y) and (not waiting or C.SameRange(r, waiting.range)) then
			StartDrag(s, g, r, i)
			UpdateClock(s)
			return
		end
	end
	if waiting then return end
	for _, box in ipairs(image.buttons or {}) do
		if Inside(box, g.x, g.y) then
			At(s.flash, s.image, box[1] * s.sx, box[2] * s.sy)
			s.flash:SetSize((box[3] - box[1]) * s.sx, (box[4] - box[2]) * s.sy)
			s.flash:Show()
			return
		end
	end
end

function C.Release(owner, cancel)
	local s = owner.Card
	if not s then return end
	s.flash:Hide()
	if not s.drag then return end
	local g = s.drag
	if cancel then Draw(s, g.slider, g.range, ns.Html.SliderValue(owner.image, g.range) or g.range[8]) else Drag(s) end
	s.drag = nil
	s.readout:Hide()
	UpdateClock(s)
	return g.finish, math.floor((g.range[2] + g.range[4]) / 2)
end
