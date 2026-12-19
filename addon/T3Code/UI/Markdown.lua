-- The bridge supplies paragraphs, headings, code, tables, rules and images.
-- The game knows the actual fonts and the available width. Measure here, then
-- let the ScrollBox create widgets only for the rows in view.

local _, ns = ...
local UI, Theme = ns.UI, ns.Theme
local MD = {}
ns.Markdown = MD

local CLASSIC = {
	text = { 1, 1, 1 }, muted = { 0.71, 0.71, 0.71 }, accent = { 1, 0.82, 0 },
	blue = { 0.44, 0.84, 1 }, green = { 0.35, 1, 0.38 }, red = { 1, 0.42, 0.42 },
	orange = { 1, 0.62, 0.25 }, panel = { 0, 0, 0, 0.36 }, selected = { 1, 0.82, 0, 0.14 },
	hairline = { 1, 0.9, 0.7, 0.22 }, hover = { 1, 1, 1, 0.09 }, overlay = { 0.07, 0.06, 0.05, 1 },
}

function MD.Palette()
	return Theme.Get() and Theme.MARKDOWN or CLASSIC
end

-- Changes whenever the active design, palette or accent changes.
function MD.StyleStamp()
	return Theme.Get() and Theme.palette or CLASSIC
end

local fonts = {}
local sizes = { 18, 16, 15, 14, 13, 12 }

-- Active fonts resolved once per MD.Add call to avoid repeated Theme.Get lookups.
local curBodyFont, curLargeFont

-- Use the same bundled family as the modern window. The classic design
-- keeps the game's body font for ordinary prose.
local function Face(style, heading, strong)
	local bold = strong or heading or style:find("b", 1, true)
	local italic = style:find("i", 1, true)
	if not bold and not italic and not style:find("c", 1, true) then
		return curBodyFont or UI.Font("GameFontHighlight")
	end
	local family = italic and (bold and "BoldItalic" or "Italic") or (bold and "Bold" or "Regular")
	local size = sizes[heading] or 12
	local name = "T3ModernMarkdown" .. family .. size
	if fonts[name] == nil then
		local font = CreateFont(name)
		local file = ns.media .. "fonts\\JetBrainsMono-" .. family .. ".ttf"
		fonts[name] = font:SetFont(file, size, "") ~= false and font:GetFont() ~= nil
		if fonts[name] then font:SetShadowOffset(0, 0) end
	end
	if not fonts[name] then
		return heading and (curLargeFont or UI.Font("GameFontNormalLarge")) or (curBodyFont or UI.Font("GameFontHighlight"))
	end
	return name
end

-- Dedicated rulers so width and height measurements never fight over wrap/width state.
local widthRuler, widthRulerFont
local heightRuler, heightRulerFont, heightRulerWidth
local widths, widthCount = {}, 0
local hhWidths, lineHeights = {}, {}

local function WidthRuler(font)
	if not widthRuler then
		widthRuler = UIParent:CreateFontString(nil, "BACKGROUND", "GameFontHighlight")
		widthRuler:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -5000, 5000)
		widthRuler:SetJustifyH("LEFT")
		widthRuler:SetAlpha(0)
		widthRuler:SetWidth(0)
		widthRuler:SetWordWrap(false)
	end
	if widthRulerFont ~= font then
		widthRuler:SetFontObject(font)
		widthRulerFont = font
	end
	return widthRuler
end

local function HeightRuler(font, width)
	if not heightRuler then
		heightRuler = UIParent:CreateFontString(nil, "BACKGROUND", "GameFontHighlight")
		heightRuler:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -5000, 5000)
		heightRuler:SetJustifyH("LEFT")
		heightRuler:SetAlpha(0)
		heightRuler:SetWordWrap(true)
		heightRuler:SetNonSpaceWrap(true)
		heightRuler:SetSpacing(2)
	end
	if heightRulerFont ~= font then
		heightRuler:SetFontObject(font)
		heightRulerFont = font
	end
	if heightRulerWidth ~= width then
		heightRuler:SetWidth(width)
		heightRulerWidth = width
	end
	return heightRuler
end

-- A FontString can discard leading/trailing spaces. Measure between two
-- known glyphs so a space between differently styled runs survives.
local function Width(font, text)
	local byFont = widths[font]
	if byFont then
		local hit = byFont[text]
		if hit then return hit end
	else
		byFont = {}
		widths[font] = byFont
	end
	local probe = WidthRuler(font)
	local hh = hhWidths[font]
	if not hh then
		probe:SetText("HH")
		hh = probe:GetStringWidth()
		hhWidths[font] = hh
	end
	probe:SetText("H" .. text .. "H")
	local w = math.max(0, probe:GetStringWidth() - hh)
	if widthCount >= 4096 then
		widths, widthCount = { [font] = {} }, 0
		byFont = widths[font]
	end
	byFont[text] = w
	widthCount = widthCount + 1
	return w
end

local function LineHeight(font)
	local h = lineHeights[font]
	if h then return h end
	local probe = WidthRuler(font)
	probe:SetText("Hg")
	h = math.ceil(probe:GetStringHeight())
	lineHeights[font] = h
	return h
end

local function Height(font, text, width)
	local probe = HeightRuler(font, width)
	probe:SetText(text)
	return math.ceil(probe:GetStringHeight())
end

local function LayoutRow()
	return { labels = {}, fills = {}, hits = {} }
end

local function Fill(row, x, y, w, h, ink)
	local fills = row.fills
	fills[#fills + 1] = { x = x, y = y, w = w, h = h, ink = ink }
end

local function Label(row, text, x, y, w, font, ink, align, wrap, noMeasure)
	local labels = row.labels
	labels[#labels + 1] = { x = x, y = y, w = w, font = font, ink = ink, text = text, align = align, wrap = wrap, decoration = noMeasure }
	if noMeasure then return 0 end
	if not wrap and not text:find("\n", 1, true) then return LineHeight(font) end
	return Height(font, text, w)
end

local function Hit(row, x, y, w, h, text, link)
	local hits = row.hits
	hits[#hits + 1] = { x = x, y = y, w = w, h = h, text = text, link = link, title = link and "Copy link" or "Copy code" }
end

local function Ink(style, link, block, strong)
	if link or style:find("c", 1, true) then return "blue" end
	if block.h or strong then return "accent" end
	if style:find("s", 1, true) or style:find("m", 1, true) or (block.q and not style:find("b", 1, true)) then return "muted" end
	return "text"
end

-- A run is { escaped text, optional style letters, optional copy target }.
-- Use native wrapping for plain paragraphs. Mixed styles share measured
-- lines, drawing one FontString per run on a line, not one per word.
local function Paragraph(row, runs, x, top, width, block, strong, align)
	local lineHeight = (sizes[block.h] or 12) + 5
	if #runs == 1 and not runs[1][3] then
		local style = runs[1][2] or ""
		if not style:find("c", 1, true) and not style:find("s", 1, true) then
			return math.max(lineHeight, Label(row, runs[1][1], x, top, width, Face(style, block.h, strong), Ink(style, nil, block, strong), align, true))
		end
	end

	local line, used, y = {}, 0, top
	local function Flush()
		local offset = align == "RIGHT" and width - used or align == "CENTER" and (width - used) / 2 or 0
		local h = lineHeight
		for _, part in ipairs(line) do
			local left, w = x + offset + part.x, part.w
			local pad = part.isCode and 3 or 0
			local textHeight = Label(row, part.text, left + pad, y, w - pad * 2 + 2, part.font, part.ink, "LEFT", part.wrap)
			h = math.max(h, textHeight + 2)
			if pad > 0 then Fill(row, left, y, w, lineHeight - 1, "hover") end
			if part.isStrike then Fill(row, left, y + math.floor(lineHeight / 2), w, 1, "muted") end
			if part.link then
				Fill(row, left, y + lineHeight - 2, w, 1, "blue")
				Hit(row, left, y, w, h, part.link, true)
			elseif pad > 0 then
				Hit(row, left, y, w, h, part.source)
			end
		end
		y, used, line = y + h, 0, {}
	end

	local gap = 0
	local function WalkSegment(segment, text, font, ink, link, isCode, isStrike, pad)
		local part
		for word, spaces in segment:gmatch("(%S*)(%s*)") do
			if word ~= "" then
				local w = Width(font, word)
				if used > 0 and used + gap + w + (part and 0 or pad * 2) > width - 2 then
					Flush()
					part = nil
				end
				if used == 0 then gap = 0 end
				if part then
					part.text = part.text .. part.spaces .. word
					part.w = part.w + gap + w
				else
					part = { x = used + gap, w = math.min(width, w + pad * 2), text = word, source = text,
						isCode = isCode, isStrike = isStrike, font = font, ink = ink, link = link, wrap = w + pad * 2 > width }
					line[#line + 1] = part
				end
				used, gap = part.x + part.w, 0
			end
			if spaces ~= "" then
				gap = Width(font, spaces)
				if part then part.spaces = spaces end
			end
		end
	end

	for _, run in ipairs(runs) do
		local text, style, link = run[1], run[2] or "", run[3]
		local font = Face(style, block.h, strong)
		local ink = Ink(style, link, block, strong)
		local isCode = style:find("c", 1, true) ~= nil
		local isStrike = style:find("s", 1, true) ~= nil
		local pad = isCode and 3 or 0
		if not text:find("\n", 1, true) then
			WalkSegment(text, text, font, ink, link, isCode, isStrike, pad)
		else
			local first = true
			for segment in (text .. "\n"):gmatch("([^\n]*)\n") do
				if not first then Flush() gap = 0 end
				first = false
				WalkSegment(segment, text, font, ink, link, isCode, isStrike, pad)
			end
		end
	end
	Flush()
	return y - top
end

local ALIGN = { l = "LEFT", c = "CENTER", r = "RIGHT" }

-- Allocate the spare width to longer columns. For a wide table on a narrow
-- window, stack each record under its column names instead of clipping it.
local function TableRows(out, block, x, width)
	local cols, total = {}, 0
	local count = #block.align
	local stacked = width < count * 66
	for c = 1, count do
		local longest = 0
		for i, cells in ipairs(block.rows) do
			local w = 0
			for _, run in ipairs(cells[c]) do
				w = w + Width(Face(run[2] or "", nil, i == 1), run[1])
			end
			longest = math.max(longest, w)
		end
		cols[c] = math.min(320, longest + 14)
		total = total + cols[c]
	end
	if not stacked then
		for c = 1, count do cols[c] = 54 + (width - count * 54) * cols[c] / total end
	end
	for i, cells in ipairs(block.rows) do
		if not stacked or i > 1 or #block.rows == 1 then
			local row = LayoutRow()
			local left, h = x, 0
			if i == 1 and not stacked then Fill(row, x, 0, width, 1, "hairline") end
			for c, cell in ipairs(cells) do
				if stacked then
					local keyWidth = math.floor(width * 0.34)
					local first = #row.labels + 1
					local key = Paragraph(row, block.rows[1][c], x + 6, h + 4, keyWidth - 12, block, true)
					-- Repeated column headings aren't part of the data cell.
					if i > 1 then for j = first, #row.labels do row.labels[j].decoration = true end end
					local value = i > 1 and Paragraph(row, cell, x + keyWidth, h + 4, width - keyWidth - 6, block)
					h = h + math.max(key, value or 0) + 4
				else
					local align = ALIGN[block.align:sub(c, c)]
					h = math.max(h, Paragraph(row, cell, left + 6, 5, cols[c] - 12, block, i == 1, align))
					left = left + cols[c]
				end
			end
			row.height = h + (stacked and 4 or 9)
			if (i == 1 or i % 2 == 0) and not stacked then
				Fill(row, x, 0, width, row.height, i == 1 and "selected" or "panel")
			end
			Fill(row, x, row.height - 1, width, 1, "hairline")
			out[#out + 1] = row
		end
	end
end

local keywords = {}
for k in ("and as async await break case catch class const continue def do else elseif end export false for from function if import in let local new nil not null of or pass repeat return select then throw true try until var while yield"):gmatch("%S+") do
	keywords[k] = true
end

local DIFF_INK = { ["+"] = "green", ["-"] = "red", ["@"] = "blue" }
local codeHexStamp, codeHex = nil, {}

local function CodeHex(palette, stamp)
	if codeHexStamp ~= stamp then
		codeHexStamp = stamp
		codeHex.accent = "|c" .. Theme.Hex(palette.accent)
		codeHex.green = "|c" .. Theme.Hex(palette.green)
		codeHex.red = "|c" .. Theme.Hex(palette.red)
		codeHex.blue = "|c" .. Theme.Hex(palette.blue)
		codeHex.muted = "|c" .. Theme.Hex(palette.muted)
	end
	return codeHex
end

local function HighlightWord(word)
	if keywords[word] then return codeHex.accent .. word .. "|r" end
	if tonumber(word) then return codeHex.green .. word .. "|r" end
end

local function CodeText(code, lang, palette, stamp)
	if not lang or lang == "" then return code end
	local hex = CodeHex(palette, stamp)
	local isDiff = lang == "diff" or lang == "patch"
	local lines = {}
	for line in (code .. "\n"):gmatch("([^\n]*)\n") do
		if isDiff then
			local ink = DIFF_INK[line:sub(1, 1)]
			if ink then line = hex[ink] .. line .. "|r" end
		elseif line:find("^%s*//") or line:find("^%s*%-%-") or line:find("^%s*#") then
			line = hex.muted .. line .. "|r"
		else
			line = line:gsub("[%w_]+", HighlightWord)
		end
		lines[#lines + 1] = line
	end
	return table.concat(lines, "\n")
end

local function CodeRow(row, block, x, width, smallFont, palette, stamp)
	local font = Face("c")
	local code = CodeText(block.code:gsub("\t", "    "), block.lang, palette, stamp)
	Label(row, block.lang or "Code", x + 9, 6, width - 70, smallFont, "muted", nil, nil, true)
	Label(row, "Copy", x + width - 56, 6, 47, smallFont, "blue", "RIGHT", nil, true)
	Hit(row, x + width - 56, 0, 56, 22, block.code)
	local height = Label(row, code, x + 9, 27, width - 18, font, "text", "LEFT", true)
	row.labels[#row.labels].code = block.code:gsub("\t", "    ")
	row.height = 35 + math.max(14, height)
	Fill(row, x, 0, width, row.height, "panel")
	Fill(row, x, 21, width, 1, "hairline")
end

-- Two-bucket bounded layout cache for non-image blocks. Unchanged messages and
-- completed blocks during streaming reuse their measured rows instead of
-- re-running FontString measurements and syntax highlighting on every snapshot.
local blockWidth, blockPad, blockStyle
local blockCur, blockPrev, blockCount = {}, {}, 0
local keyBuf = {}

function MD.ClearCache()
	widths, widthCount = {}, 0
	hhWidths, lineHeights = {}, {}
	blockWidth, blockPad, blockStyle = nil, nil, nil
	blockCur, blockPrev, blockCount = {}, {}, 0
	codeHexStamp = nil
end

local function PushRuns(buf, n, runs)
	n = n + 1; buf[n] = #runs
	for i = 1, #runs do
		local run = runs[i]
		local t, s, l = run[1], run[2] or "", run[3] or ""
		n = n + 1; buf[n] = #t
		n = n + 1; buf[n] = t
		n = n + 1; buf[n] = s
		n = n + 1; buf[n] = #l
		n = n + 1; buf[n] = l
	end
	return n
end

local function BlockKey(block)
	local n = 5
	keyBuf[2] = block.d or ""
	keyBuf[3] = block.q or ""
	keyBuf[4] = block.lead ~= nil and ("1" .. block.lead) or "0"
	keyBuf[5] = block.h or ""
	if block.runs then
		keyBuf[1] = "p"
		n = PushRuns(keyBuf, n, block.runs)
	elseif block.code then
		keyBuf[1] = "c"
		n = n + 1; keyBuf[n] = block.lang ~= nil and ("1" .. block.lang) or "0"
		n = n + 1; keyBuf[n] = block.code
	elseif block.rows then
		keyBuf[1] = "t"
		n = n + 1; keyBuf[n] = block.align
		local rows = block.rows
		n = n + 1; keyBuf[n] = #rows
		for i = 1, #rows do
			local cells = rows[i]
			n = n + 1; keyBuf[n] = #cells
			for c = 1, #cells do
				n = PushRuns(keyBuf, n, cells[c])
			end
		end
	elseif block.rule then
		keyBuf[1] = "r"
	else
		keyBuf[1] = "e"
	end
	return table.concat(keyBuf, "\0", 1, n)
end

local function Decorate(layouts, block, x, pad, indent, task, smallFont)
	for i = 1, #layouts do
		local row = layouts[i]
		if task and i == 1 then
			local left = x - 17
			if block.lead == "[x]" then
				Fill(row, left, 2, 12, 12, "green")
				row.check = left
			else
				Fill(row, left, 2, 12, 1, "muted")
				Fill(row, left, 13, 12, 1, "muted")
				Fill(row, left, 3, 1, 10, "muted")
				Fill(row, left + 11, 3, 1, 10, "muted")
			end
		elseif block.lead and i == 1 then
			Label(row, block.lead, pad, 1, indent - 5, smallFont, "accent", "RIGHT", nil, true)
		end
		if block.q then Fill(row, pad, 0, 2, row.height, "accent") end
	end
end

local function EmitLayout(list, layout)
	list[#list + 1] = {
		kind = "md",
		layout = layout,
		height = layout.height,
		labels = layout.labels,
		fills = layout.fills,
		hits = layout.hits,
		check = layout.check,
	}
end

function MD.Add(list, blocks, width, pad, owner, message)
	local palette = MD.Palette()
	local stamp = MD.StyleStamp()
	if blockWidth ~= width or blockPad ~= pad or blockStyle ~= stamp then
		blockWidth, blockPad, blockStyle = width, pad, stamp
		blockCur, blockPrev, blockCount = {}, {}, 0
	end
	curBodyFont = UI.Font("GameFontHighlight")
	curLargeFont = UI.Font("GameFontNormalLarge")
	local smallFont = UI.Font("GameFontHighlightSmall")
	local boxHeight
	local anchors, hasAnchors, first = nil, false, #list + 1

	for index, block in ipairs(blocks) do
		local start = #list + 1
		if block.anchor then
			if not anchors then anchors = {} end
			anchors[block.anchor] = start
			hasAnchors = true
		end
		if block.image then
			local indent = math.min((block.d or 0) * 20 + (block.q or 0) * 12, width * 0.4)
			local task = block.lead == "[x]" or block.lead == "[ ]"
			if block.lead and not task then
				indent = math.max(indent, math.min(width * 0.4, Width(smallFont, block.lead) + 6))
			end
			local x, w = pad + indent, width - indent
			local image = block.image
			if not boxHeight then boxHeight = ns.Transcript.scrollBox:GetHeight() end
			local cap = math.max(60, math.min(image.html and 460 or 254, boxHeight - 38))
			local scale = image.w and math.min(1, w / image.w, cap / image.h)
			local iw, ih = scale and image.w * scale or w, scale and image.h * scale or 0
			list[start] = { kind = "image", image = image, x = x, width = w, iw = iw, ih = ih, height = ih + 24,
				key = image.page or tostring(owner) .. ":" .. index, active = image.n or image.load }
		else
			local key = BlockKey(block)
			local cached = blockCur[key]
			if not cached then
				cached = blockPrev[key]
				if cached then
					blockCur[key] = cached
					blockCount = blockCount + 1
				end
			end
			if not cached then
				local indent = math.min((block.d or 0) * 20 + (block.q or 0) * 12, width * 0.4)
				local task = block.lead == "[x]" or block.lead == "[ ]"
				if block.lead and not task then
					indent = math.max(indent, math.min(width * 0.4, Width(smallFont, block.lead) + 6))
				end
				local x, w = pad + indent, width - indent
				local layouts
				if block.rows then
					layouts = {}
					TableRows(layouts, block, x, w)
				else
					local row = LayoutRow()
					if block.rule then
						row.height = 9
						Fill(row, x, 4, w, 1, "hairline")
					elseif block.code then
						CodeRow(row, block, x, w, smallFont, palette, stamp)
					elseif block.runs then
						local above = block.h and 5 or 1
						row.height = Paragraph(row, block.runs, x, above, w, block) + above + (block.d and 0 or 3)
					end
					layouts = { row }
				end
				-- Indent wrapped lines and continuation blocks under the text, not
				-- under the bullet. Quotes keep their rule through a whole table.
				Decorate(layouts, block, x, pad, indent, task, smallFont)
				cached = #layouts == 1 and layouts[1] or layouts
				if blockCount >= 400 then
					blockPrev, blockCur, blockCount = blockCur, {}, 0
				end
				blockCur[key] = cached
				blockCount = blockCount + 1
			end
			if cached.height then
				EmitLayout(list, cached)
			else
				for i = 1, #cached do EmitLayout(list, cached[i]) end
			end
			if message and not block.omitted then
				for i = start, #list do list[i].source, list[i].block = message, index end
			end
		end
	end
	-- Only navigate within the message that owns the link. The destination
	-- can be below it and need not have a frame on screen yet.
	if hasAnchors then
		for i = first, #list do
			local row = list[i]
			local hits = row.hits
			if hits and #hits > 0 then
				local cloned
				for j = 1, #hits do
					local hit = hits[j]
					local target = hit.link and anchors[hit.text]
					if target then
						if not cloned then
							cloned = {}
							for m = 1, #hits do cloned[m] = hits[m] end
							row.hits = cloned
						end
						cloned[j] = {
							x = hit.x, y = hit.y, w = hit.w, h = hit.h,
							text = hit.text, link = hit.link,
							jump = target, title = "Go to section",
						}
						row._jumpSig = (row._jumpSig or "") .. j .. ":" .. target .. ";"
					end
				end
			end
		end
	end
	curBodyFont, curLargeFont = nil, nil
end

-- ScrollBox recycles a frame for another block of the same template.
-- Reuse regions and disable every hit area the new block doesn't need.
local function Place(widget, spec)
	local w = math.max(1, spec.w)
	if widget._t3X ~= spec.x or widget._t3Y ~= spec.y then
		widget:ClearAllPoints()
		widget:SetPoint("TOPLEFT", spec.x, -spec.y)
		widget._t3X, widget._t3Y = spec.x, spec.y
	end
	if widget._t3W ~= w then
		widget:SetWidth(w)
		widget._t3W = w
	end
	if spec.h and widget._t3H ~= spec.h then
		widget:SetHeight(spec.h)
		widget._t3H = spec.h
	end
	if widget._t3Shown ~= true then
		widget:Show()
		widget._t3Shown = true
	end
end

local function CopyButton(frame)
	local button = CreateFrame("Button", nil, frame)
	local hl = button:CreateTexture(nil, "HIGHLIGHT")
	hl:SetAllPoints()
	hl:SetColorTexture(1, 1, 1, 0.12)
	UI.Tooltip(button, function(self) return self.action and self.action.title end, function(self)
		if self.action and self.action.link and not self.action.jump then return self.action.text end
	end)
	button:SetScript("OnClick", function(self)
		if self._t3Dragged then self._t3Dragged = nil return end
		if not self.action then return end
		if self.action.jump then
			ns.Transcript.scrollBox:ScrollToElementDataIndex(self.action.jump, ScrollBoxConstants.AlignCenter, nil, true)
		else
			MD.Copy(self.action.text, self.action.title)
		end
	end)
	ns.Selection.BindHit(button, frame)
	return button
end

function MD.Init(frame, row)
	ns.Selection.Bind(frame, row)
	local stamp = MD.StyleStamp()
	local layoutId = row.layout or row
	if frame._t3Layout == layoutId and frame._t3JumpSig == row._jumpSig and frame._t3Style == stamp then
		return
	end
	frame._t3Layout = layoutId
	frame._t3JumpSig = row._jumpSig
	frame._t3Style = stamp

	local palette = MD.Palette()
	if not frame.Labels then
		frame.Labels, frame.Fills, frame.Hits = {}, {}, {}
		frame._t3ShownFills, frame._t3ShownLabels, frame._t3ShownHits = 0, 0, 0
	end
	local fills = row.fills
	local fillCount = #fills
	for i = 1, fillCount do
		local s = fills[i]
		local t = frame.Fills[i]
		if not t then
			t = frame:CreateTexture(nil, "BACKGROUND")
			frame.Fills[i] = t
		end
		if t._t3Ink ~= s.ink or t._t3Style ~= stamp then
			Theme.Paint(t, palette[s.ink])
			t._t3Ink, t._t3Style = s.ink, stamp
		end
		Place(t, s)
	end
	for i = fillCount + 1, frame._t3ShownFills do
		local t = frame.Fills[i]
		t:Hide()
		t._t3Shown = false
	end
	frame._t3ShownFills = fillCount

	if row.check then
		local ck = frame.Check
		if not ck then
			ck = frame:CreateTexture(nil, "ARTWORK")
			ck:SetTexture(UI.LineIcon("check"))
			ck:SetSize(12, 12)
			frame.Check = ck
		end
		if ck._t3X ~= row.check then
			ck:ClearAllPoints()
			ck:SetPoint("TOPLEFT", row.check, -2)
			ck._t3X = row.check
		end
		if ck._t3Style ~= stamp then
			ck:SetVertexColor(unpack(palette.overlay))
			ck._t3Style = stamp
		end
		if ck._t3Shown ~= true then
			ck:Show()
			ck._t3Shown = true
		end
	elseif frame.Check and frame.Check._t3Shown ~= false then
		frame.Check:Hide()
		frame.Check._t3Shown = false
	end

	local labels = row.labels
	local labelCount = #labels
	for i = 1, labelCount do
		local s = labels[i]
		local fs = frame.Labels[i]
		if not fs then
			fs = frame:CreateFontString(nil, "ARTWORK")
			fs:SetSpacing(2)
			fs:SetJustifyV("TOP")
			fs:SetNonSpaceWrap(true)
			frame.Labels[i] = fs
		end
		if fs._t3Font ~= s.font then
			fs:SetFontObject(s.font)
			fs._t3Font = s.font
		end
		local align = s.align or "LEFT"
		if fs._t3Align ~= align then
			fs:SetJustifyH(align)
			fs._t3Align = align
		end
		local wrap = not not s.wrap
		if fs._t3Wrap ~= wrap then
			fs:SetWordWrap(wrap)
			fs._t3Wrap = wrap
		end
		if fs._t3Ink ~= s.ink or fs._t3Style ~= stamp then
			Theme.SetText(fs, palette[s.ink])
			fs._t3Ink, fs._t3Style = s.ink, stamp
		end
		Place(fs, s)
		if fs._t3Text ~= s.text then
			fs:SetText(s.text)
			fs._t3Text = s.text
		end
	end
	for i = labelCount + 1, frame._t3ShownLabels do
		local fs = frame.Labels[i]
		fs:Hide()
		fs._t3Shown = false
	end
	frame._t3ShownLabels = labelCount

	local hits = row.hits
	local hitCount = #hits
	for i = 1, hitCount do
		local s = hits[i]
		local btn = frame.Hits[i]
		if not btn then
			btn = CopyButton(frame)
			frame.Hits[i] = btn
		end
		btn.action = s
		Place(btn, s)
	end
	for i = hitCount + 1, frame._t3ShownHits do
		local btn = frame.Hits[i]
		btn:Hide()
		btn._t3Shown = false
		btn.action = nil
	end
	frame._t3ShownHits = hitCount
end
