-- Select the actual FontStrings. The client knows line breaks, glyph widths
-- and UI scale. The bridge only needs the two byte positions in the message.
local _, ns = ...
local S = {}
ns.Selection = S

-- Build this index for one message, only on mouse down or explicit selection.
-- Source spaces between differently styled labels and soft wraps must survive
-- copying, but bullets, repeated column headings and code controls must not.
local function Body(m)
	if not m.b then return m.t or "", {} end
	local parts, starts, bytes = {}, {}, 0
	local function line(text)
		if #parts > 0 then bytes = bytes + 1 end
		parts[#parts + 1] = text
		bytes = bytes + #text
	end
	local function runs(cell)
		local values = {}
		for i, run in ipairs(cell) do values[i] = run[1] end
		line(table.concat(values))
	end
	for i, b in ipairs(m.b) do
		starts[i] = bytes + (#parts > 0 and 1 or 0)
		if not b.omitted then
			if b.runs then runs(b.runs)
			elseif b.code then line((b.code:gsub("\t", "    ")))
			elseif b.rows then
				for _, row in ipairs(b.rows) do for _, cell in ipairs(row) do runs(cell) end end
			end
		end
	end
	return table.concat(parts, "\n"), starts
end

-- Only code labels contain ink tags. Record their positions once per drag.
-- Doubled pipes belong to the code itself, even when followed by 'c' or 'r'.
local function Tags(raw)
	local tags, at, skipped = {}, 1, 0
	while true do
		local i = raw:find("|", at, true)
		if not i then break end
		local nextByte = raw:sub(i + 1, i + 1)
		local n = nextByte == "c" and 10 or nextByte == "r" and 2 or 0
		if n > 0 then
			tags[#tags + 1] = { raw = i - 1, visible = i - 1 - skipped, length = n }
			skipped = skipped + n
		end
		at = i + (n > 0 and n or 2)
	end
	return tags
end

local function Document(m)
	local text, starts = Body(m)
	local rows, visible, gaps, cursor = {}, {}, {}, 1
	for _, ed in ipairs(ns.Transcript.items or {}) do
		if ed.source and ed.source.k == m.k and ed.source.rev == m.rev then
			local labels = {}
			if ed.kind == "msg" and not m.b then
				labels[1] = { start = 0, stop = #text }
			elseif ed.kind == "md" then
				cursor = math.max(cursor, (starts[ed.block] or 0) + (ed.layout.offset or 0) + 1)
				for i, spec in ipairs(ed.labels) do
					local value = spec.code or spec.text
					if not spec.decoration and value ~= "" then
						local a, b = text:find(value, cursor, true)
						if a then
							labels[#labels + 1] = { index = i, start = a - 1, stop = b, formula = spec.clip ~= nil,
								tags = spec.code and spec.code ~= spec.text and Tags(spec.text) or nil }
							cursor = b + 1
						end
					end
				end
			end
			if #labels > 0 then
				rows[ed] = labels
				if ed.block then visible[ed.block] = true end
			end
		end
	end
	-- A native citation is a contiguous range. Stop a drag at folded
	-- text instead of silently sending the words the player can't see.
	for i, b in ipairs(m.b or {}) do
		if not visible[i] and not b.omitted and (b.runs or b.rows or b.code) then
			gaps[#gaps + 1] = { start = math.max(0, starts[i] - 1), stop = starts[i + 1] or #text }
		end
	end
	return { message = m, revision = m.rev, text = text, rows = rows, gaps = gaps }
end

local function RawIndex(part, offset)
	local pos = offset - part.start
	if part.tags then
		for _, tag in ipairs(part.tags) do
			if tag.visible > offset - part.start then break end
			pos = pos + tag.length
		end
	end
	return pos + 1
end

local function TextIndex(doc, part, index)
	local pos = index - 1
	if part.tags then
		for _, tag in ipairs(part.tags) do
			if tag.raw >= index - 1 then break end
			pos = pos - math.min(tag.length, index - 1 - tag.raw)
		end
	end
	pos = math.max(part.start, math.min(part.stop, part.start + pos))
	while pos > part.start and doc.text:sub(pos + 1, pos + 1):find("[\128-\191]") do pos = pos - 1 end
	if doc.text:sub(pos, pos + 1) == "||" then
		local left = pos
		while left > part.start and doc.text:sub(left, left) == "|" do left = left - 1 end
		if (pos - left) % 2 == 1 then pos = pos - 1 end
	end
	return pos
end

local function Visit(doc, fn)
	ns.Transcript.scrollBox:ForEachFrame(function(frame, ed)
		local labels = doc.rows[ed]
		if not labels then return end
		for _, part in ipairs(labels) do
			local fs = part.formula and frame.Formulas and frame.Formulas[part.index] or part.index and frame.Labels[part.index] or frame.Body
			if fs and fn(frame, fs, part) then return end
		end
	end)
end

local function Position(doc, x, y, starting)
	local best, distance, inside
	Visit(doc, function(_, fs, part)
		if inside then return end
		if part.formula then
			local left, bottom = fs:GetLeft(), fs:GetBottom()
			if left and bottom and x >= left and x <= left + fs:GetWidth() and y >= bottom and y <= bottom + fs:GetHeight() then
				inside, best = true, x < left + fs:GetWidth() / 2 and part.start or part.stop
				return true
			end
			return
		end
		if not fs.FindCharacterIndexAtCoordinate then return end
		local index, hit = fs:FindCharacterIndexAtCoordinate(x, y)
		if not index then return end
		if hit then
			inside, best = true, TextIndex(doc, part, index)
			return true
		end
		local left, bottom = fs:GetLeft(), fs:GetBottom()
		if not left or not bottom then return end
		local dx = math.max(0, left - x, x - left - fs:GetWidth())
		local dy = math.max(0, bottom - y, y - bottom - fs:GetHeight())
		local d = dx * dx + dy * dy
		if starting and d > 25 then return end
		if not distance or d < distance then best, distance = TextIndex(doc, part, index), d end
	end)
	return best
end

local function ClearPaint()
	for _, frame in ipairs(S.painted or {}) do
		for _, t in ipairs(frame._selectionMarks) do t:Hide() end
		frame._selectionCount = 0
	end
	S.painted = {}
end

local function Paint()
	ClearPaint()
	local doc = S.doc
	if not doc or not doc.from or doc.from == doc.to then return end
	local ink = ns.Markdown.Palette().blue
	Visit(doc, function(frame, fs, part)
		local a, b = math.max(doc.from, part.start), math.min(doc.to, part.stop)
		if a >= b then return end
		local areas
		if part.formula then
			areas = { { left = 0, bottom = 0, width = fs:GetWidth(), height = fs:GetHeight() } }
		elseif fs.CalculateScreenAreaFromCharacterSpan then
			areas = fs:CalculateScreenAreaFromCharacterSpan(RawIndex(part, a), RawIndex(part, b))
		end
		for _, rect in ipairs(areas or {}) do
			local i = (frame._selectionCount or 0) + 1
			if i == 1 then S.painted[#S.painted + 1] = frame end
			frame._selectionCount = i
			frame._selectionMarks = frame._selectionMarks or {}
			local t = frame._selectionMarks[i]
			if not t then
				t = frame:CreateTexture(nil, "OVERLAY")
				frame._selectionMarks[i] = t
			end
			t:ClearAllPoints()
			t:SetPoint("BOTTOMLEFT", fs, "BOTTOMLEFT", rect.left, rect.bottom)
			t:SetSize(math.max(1, rect.width), math.max(1, rect.height))
			t:SetColorTexture(ink[1], ink[2], ink[3], 0.33)
			t:Show()
		end
	end)
end

local driver = CreateFrame("Frame")
driver:Hide()

function S.Clear()
	driver:Hide()
	S.doc = nil
	ClearPaint()
end

function S.Range(from, to)
	local doc = S.doc
	doc.from, doc.to = math.min(from, to), math.max(from, to)
	Paint()
end

function S.All(m, frame)
	ns.Actions:Close()
	local doc = Document(m)
	if not doc.text:find("%S") then return end
	S.doc = doc
	S.Range(0, #doc.text)
	driver:Show()
	ns.Actions:Offer(doc, frame)
end

local function Cursor()
	local scale = ns.Transcript.scrollBox:GetEffectiveScale()
	local x, y = GetCursorPosition()
	return x / scale, y / scale
end

local function Drag(doc, x, y)
	local index = Position(doc, x, y)
	if not index then return end
	for _, gap in ipairs(doc.gaps) do
		if doc.anchor <= gap.start then index = math.min(index, gap.start)
		elseif doc.anchor >= gap.stop then index = math.max(index, gap.stop) end
	end
	if index ~= doc.cursor then
		doc.cursor = index
		S.Range(doc.anchor, index)
	end
end

local function Release()
	local doc = S.doc
	if not doc or not doc.dragging then return end
	Drag(doc, Cursor())
	doc.dragging = nil
	if doc.from == doc.to or not doc.text:sub(doc.from + 1, doc.to):find("%S") then
		S.Clear()
		return
	end
	if doc.hit then doc.hit._t3Dragged = true end
	ns.Actions:Offer(doc)
end

local function Press(frame, button, hit)
	local ed = frame._selectionRow
	local m = ed and ed.source
	if not m or not m.actions then return end
	if button ~= "LeftButton" then return end
	ns.Actions:Close()
	local doc = Document(m)
	local x, y = Cursor()
	local at = Position(doc, x, y, true)
	if not at then return end
	doc.anchor, doc.cursor, doc.from, doc.to = at, at, at, at
	doc.dragging, doc.hit = true, hit
	S.doc = doc
	driver:Show()
end

function S.Bind(frame, row)
	frame._selectionRow = row
	local enabled = row.source and row.source.actions and true or false
	if frame._selectionEnabled ~= enabled then
		frame._selectionEnabled = enabled
		frame:EnableMouse(enabled)
		if enabled then
			frame:SetScript("OnMouseDown", function(self, button) Press(self, button) end)
			frame:SetScript("OnMouseUp", function(self, button)
				if button == "RightButton" then
					local m = self._selectionRow.source
					if m then S.All(m) end
				else
					Release()
				end
			end)
		end
	end
end

function S.BindHit(hit, frame)
	hit:SetScript("OnMouseDown", function(self, button)
		self._t3Dragged = nil
		Press(frame, button, self)
	end)
	hit:SetScript("OnMouseUp", Release)
end

-- Appending more words to a streaming reply can move it to new rows.
-- Keep the selection only if all text through its end still matches.
function S.Rebind()
	local doc = S.doc
	if not doc then return end
	local current
	for _, ed in ipairs(ns.Transcript.items or {}) do
		if ed.kind == "msg" and ed.msg.k == doc.message.k then current = ed.msg break end
	end
	if not current or not current.actions then ns.Actions:Close() return end
	local fresh = Document(current)
	if not next(fresh.rows) or fresh.text:sub(1, doc.to) ~= doc.text:sub(1, doc.to) then ns.Actions:Close() return end
	doc.rows, doc.message, doc.text, doc.lines, doc.gaps = fresh.rows, current, fresh.text, nil, fresh.gaps
	Paint()
end

driver:SetScript("OnUpdate", function(_, elapsed)
	local doc = S.doc
	if not doc then return end
	local box = ns.Transcript.scrollBox
	local scroll = box:GetScrollPercentage()
	local scrolled = scroll ~= doc.scroll
	doc.scroll = scroll
	if doc.dragging then
		if not IsMouseButtonDown("LeftButton") then Release() return end
		local x, y = Cursor()
		local top, bottom = box:GetTop(), box:GetBottom()
		if top and bottom and scroll > 0 and y > top and doc.cursor > 0 then
			box:ScrollDecrease(elapsed * 8)
		elseif top and bottom and scroll < 1 and y < bottom and doc.cursor < #doc.text then
			box:ScrollIncrease(elapsed * 8)
		end
		if scrolled or x ~= doc.x or y ~= doc.y then
			doc.x, doc.y = x, y
			Drag(doc, x, y)
		end
	elseif (IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton")) and not ns.Actions:OverToolbar() then
		ns.Actions:Close()
	end
	if scrolled and S.doc then Paint() end
end)

ns:On("TranscriptRebuilt", S.Rebind)
