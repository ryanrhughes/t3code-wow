-- Image-space coordinates, including marks, are independent of zoom and
-- of the WoW UI scale. Pan by cropping the texture inside a fixed viewport.
local _, ns = ...
local I = {}
ns.Inspect = I

local function Clamp(n, limit) return math.max(0, math.min(limit, n)) end

local function Point(p, outside)
	local x, y = GetCursorPosition()
	local s, tex = p:GetEffectiveScale(), p.Image
	if not tex:GetLeft() or not tex:GetTop() then return end
	x, y = x / s - tex:GetLeft(), tex:GetTop() - y / s
	if not outside and (x < 0 or x > tex:GetWidth() or y < 0 or y > tex:GetHeight()) then return end
	return p.left + Clamp(x, tex:GetWidth()) / p.scale, p.top + Clamp(y, tex:GetHeight()) / p.scale
end

local function Marks(p)
	local w, h = p.Image:GetWidth(), p.Image:GetHeight()
	local count = #p.marks + (p.box and 1 or 0)
	for i = 1, math.max(count, #p.edges) do
		local rect = p.marks[i] or (i == count and p.box)
		local edges = p.edges[i]
		if not edges then
			edges = {}
			for n = 1, 4 do
				local line = p:CreateTexture(nil, "OVERLAY")
				line:SetColorTexture(1, 0.69, 0.15, 1)
				edges[n] = line
			end
			p.edges[i] = edges
		end
		for _, edge in ipairs(edges) do edge:Hide() end
		if rect then
			local l, t = (rect[1] - p.left) * p.scale, (rect[2] - p.top) * p.scale
			local r, b = (rect[3] - p.left) * p.scale, (rect[4] - p.top) * p.scale
			local function Edge(n, x, y, dx, dy)
				local x1, y1 = Clamp(x, w), Clamp(y, h)
				local x2, y2 = Clamp(x + dx, w), Clamp(y + dy, h)
				if x2 > x1 and y2 > y1 then
					local edge = edges[n]
					edge:SetPoint("TOPLEFT", p.Image, "TOPLEFT", x1, -y1)
					edge:SetSize(x2 - x1, y2 - y1)
					edge:Show()
				end
			end
			Edge(1, l, t, r - l, 3)
			Edge(2, l, b - 3, r - l, 3)
			Edge(3, l, t, 3, b - t)
			Edge(4, r - 3, t, 3, b - t)
		end
	end
	p.Tools.Attach:SetEnabled(#p.marks > 0 and not p.pending)
	p.Tools.Undo:SetEnabled(#p.marks > 0 and not p.pending)
end

local function Paint(p)
	local m, s = p.image, p.scale
	local w, h = math.min(m.w, p.maxW / s), math.min(m.h, p.maxH / s)
	p.left, p.top = Clamp(p.left, m.w - w), Clamp(p.top, m.h - h)
	p.Image:SetSize(w * s, h * s)
	p.Image:SetTexCoord(p.left / m.tw, (p.left + w) / m.tw, p.top / m.th, (p.top + h) / m.th)
	p.Tools.Fit:SetText(math.floor(s * 100 + 0.5) .. "%")
	p.Tools.Plus:SetEnabled(s < p.fit * 8)
	p.Tools.Minus:SetEnabled(s > p.fit)
	Marks(p)
end

local function Zoom(p, delta, mouse)
	local x, y
	if mouse then x, y = Point(p) end
	x = x or p.left + p.Image:GetWidth() / (2 * p.scale)
	y = y or p.top + p.Image:GetHeight() / (2 * p.scale)
	local nextScale = delta == 0 and p.fit or math.max(p.fit, math.min(p.fit * 8, p.scale * 1.4 ^ delta))
	p.left, p.top = x - (x - p.left) * p.scale / nextScale, y - (y - p.top) * p.scale / nextScale
	p.scale = nextScale
	Paint(p)
end

local function Mark(p)
	p.marking = not p.marking
	p.Tools.Mark:SetText(p.marking and "Pan" or "Mark")
	p.Caption:SetText(p.marking and "Drag around an area  ·  Attach adds a copy to your draft" or p.hint)
end

local function Attach(p)
	if not p.image or #p.marks == 0 or p.pending then return end
	local args = {}
	for i, box in ipairs(p.marks) do args[i] = table.concat(box, ",") end
	p.pending = ns.Transport:Send("annotate", ns.viewId, p.image.n, unpack(args))
	Marks(p)
end

local function Drag(p)
	local d = p.drag
	if not d then return end
	local x, y = Point(p, true)
	if not x then return end
	if p.marking then
		p.box = { math.floor(math.min(x, d.x)), math.floor(math.min(y, d.y)), math.ceil(math.max(x, d.x)), math.ceil(math.max(y, d.y)) }
		Marks(p)
	else
		p.left, p.top = p.left + d.x - x, p.top + d.y - y
		Paint(p)
	end
end

function I:Create(p)
	local ui = ns.UI
	p.Cursor = p:CreateTexture(nil, "OVERLAY")
	p.Cursor:SetSize(10, 10)
	p.Cursor:SetColorTexture(1, 0.8, 0.15, 1)
	p.Cursor:Hide()
	local tools = CreateFrame("Frame", nil, p)
	p.Tools, p.edges = tools, {}
	tools:SetSize(518, 28)
	tools:SetPoint("BOTTOM", 0, 18)
	tools.Minus = ui.Button(tools, "−", 36, function() Zoom(p, -1) end)
	tools.Fit = ui.Button(tools, "Fit", 70, function() Zoom(p, 0) end)
	tools.Plus = ui.Button(tools, "+", 36, function() Zoom(p, 1) end)
	tools.Mark = ui.Button(tools, "Mark", 74, function() Mark(p) end)
	tools.Undo = ui.Button(tools, "Undo", 68, function() table.remove(p.marks) Marks(p) end)
	tools.Attach = ui.Button(tools, "Attach", 86, function() Attach(p) end, true)
	tools.Close = ui.Button(tools, "Close", 76, function() p:Hide() end)
	ui.Tooltip(tools.Fit, "Fit the picture")
	ui.Tooltip(tools.Mark, "Mark an area", "Drag to draw up to eight rectangles.")
	ui.Tooltip(tools.Attach, "Attach a marked copy", "The original stays unchanged. Press Send to share the copy.")
	local x = 0
	for _, b in ipairs({ tools.Minus, tools.Fit, tools.Plus, tools.Mark, tools.Undo, tools.Attach, tools.Close }) do
		b:SetPoint("LEFT", x, 0)
		x = x + b:GetWidth() + 8
	end
	tools:Hide()
	p:SetScript("OnMouseWheel", function(_, delta) if p.image then Zoom(p, delta, true) end end)
	p:SetScript("OnMouseDown", function(_, button)
		if not p.image or p.pending or button == "RightButton" then return end
		local px, py = Point(p)
		if not px then return end
		if p.marking and #p.marks >= 8 then p.Caption:SetText("Undo a mark before adding another.") return end
		p.drag = { x = px, y = py }
		p:SetScript("OnUpdate", Drag)
	end)
	p:SetScript("OnMouseUp", function()
		if not p.drag then return end
		Drag(p)
		p:SetScript("OnUpdate", nil)
		local box = p.box
		if box and box[3] - box[1] >= 2 and box[4] - box[2] >= 2 then table.insert(p.marks, box) end
		p.drag, p.box = nil, nil
		Marks(p)
	end)
	p:SetScript("OnClick", function()
		if not p.image or (not p.marking and #p.marks == 0 and (p.scale == p.fit or not Point(p))) then p:Hide() end
	end)
end

function I:Open(p, image)
	self:Reset(p)
	if not ns.Markdown.PaintImage(p.Image, image, image.w, image.h) then return end
	self.active, p.image = p, image
	p.maxW, p.maxH = UIParent:GetWidth() - 80, UIParent:GetHeight() - 150
	p.fit = math.min(p.maxW / image.w, p.maxH / image.h, 2)
	p.left, p.top, p.scale, p.marks = 0, 0, p.fit, {}
	p.Tools.Mark:SetText("Mark")
	p.hint = image.alt .. "  ·  " .. (ns.Gamepad.capturing and "LB/RB zoom  ·  D-pad pan  ·  X mark  ·  Y attach  ·  B close" or "Wheel to zoom  ·  Drag to pan")
	p.Caption:SetPoint("BOTTOM", 0, 54)
	p.Caption:SetText(p.hint)
	p.Image:SetPoint("CENTER", 0, 26)
	p.Scroll:Hide()
	p.Tools:Show()
	p.Image:Show()
	p:EnableMouseWheel(true)
	Paint(p)
	p:Show()
end

function I:Reset(p)
	p.Cursor:Hide()
	p.pad = nil
	p:EnableMouseWheel(false)
	p:SetScript("OnUpdate", nil)
	p.Tools:Hide()
	p.Caption:SetPoint("BOTTOM", 0, 24)
	for _, box in ipairs(p.edges) do for _, edge in ipairs(box) do edge:Hide() end end
	self.active, p.image, p.pending, p.marking, p.drag, p.box, p.marks = nil, nil, nil, nil, nil, nil, nil
end

-- Pick two corners with A. The cursor moves within the visible crop.
local function PadMark(p, key)
	local d = p.pad or { x = 0.5, y = 0.5 }
	p.pad = d
	if key == "PAD2" or key == "PAD3" and p.Cursor:IsShown() then
		p.pad, p.box = nil, nil
		p.Cursor:Hide()
		p.Caption:SetText(p.hint)
		Marks(p)
		return
	end
	if key == "PADDLEFT" then d.x = Clamp(d.x - 0.04, 1)
	elseif key == "PADDRIGHT" then d.x = Clamp(d.x + 0.04, 1)
	elseif key == "PADDUP" then d.y = Clamp(d.y - 0.04, 1)
	elseif key == "PADDDOWN" then d.y = Clamp(d.y + 0.04, 1)
	elseif key == "PADLSHOULDER" and #p.marks > 0 then table.remove(p.marks)
	elseif key == "PAD4" then Attach(p) return end
	local dx, dy = d.x * p.Image:GetWidth(), d.y * p.Image:GetHeight()
	local x, y = p.left + dx / p.scale, p.top + dy / p.scale
	p.Cursor:SetPoint("CENTER", p.Image, "TOPLEFT", dx, -dy)
	p.Cursor:Show()
	if d.x0 then
		p.box = { math.floor(math.min(x, d.x0)), math.floor(math.min(y, d.y0)),
			math.ceil(math.max(x, d.x0)), math.ceil(math.max(y, d.y0)) }
		if key == "PAD1" and math.abs(d.x0 - x) >= 2 and math.abs(d.y0 - y) >= 2 then
			table.insert(p.marks, p.box)
			p.box, d.x0, d.y0 = nil, nil, nil
		end
	elseif key == "PAD1" and #p.marks < 8 then
		d.x0, d.y0 = x, y
	end
	p.Caption:SetText((d.x0 and "A finish" or "A start") .. "  ·  D-pad move  ·  LB undo  ·  Y attach  ·  B done")
	Marks(p)
end

function I:Button(key)
	local p = self.active
	if p.pending then if key == "PAD2" then p:Hide() end return end
	if p.pad then PadMark(p, key)
	elseif key == "PAD2" then p:Hide()
	elseif key == "PAD3" then PadMark(p, key)
	elseif key == "PAD4" then Attach(p)
	elseif key == "PAD1" then Zoom(p, 0)
	elseif key == "PADLSHOULDER" then Zoom(p, -1)
	elseif key == "PADRSHOULDER" then Zoom(p, 1)
	else
		local step = 100 / p.scale
		if key == "PADDUP" then p.top = p.top - step
		elseif key == "PADDDOWN" then p.top = p.top + step
		elseif key == "PADDLEFT" then p.left = p.left - step
		elseif key == "PADDRIGHT" then p.left = p.left + step end
		Paint(p)
	end
end

ns:On("CommandResult", function(r)
	local p = I.active
	if not p or not p.pending or r.id ~= p.pending then return end
	p.pending = nil
	if r.ok then p:Hide() ns.Main.composer:SetFocus() else Marks(p) end
end)
