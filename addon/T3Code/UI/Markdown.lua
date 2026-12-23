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
	local script = style:find("[pd]")
	if not bold and not italic and not script and not style:find("c", 1, true) then
		return curBodyFont or UI.Font("GameFontHighlight")
	end
	local family = italic and (bold and "BoldItalic" or "Italic") or (bold and "Bold" or "Regular")
	local size = sizes[heading] or 12
	if script then size = math.max(9, size - 3) end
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
	return hits[#hits]
end

local function Control(row, action, title, x, y, w, h)
	local hit = Hit(row, x, y, w, h)
	hit.kind, hit.title = action, title
end

local ALERT = { note = "blue", tip = "green", important = "accent", warning = "orange", caution = "red", insight = "blue" }

local function Ink(style, link, block, strong)
	if link or style:find("c", 1, true) then return "blue" end
	if block.alertTitle then return ALERT[block.alert] or "accent" end
	if block.h or strong then return "accent" end
	if style:find("s", 1, true) or style:find("m", 1, true) or (block.q and not block.alert and not style:find("b", 1, true)) then return "muted" end
	return "text"
end

-- A run is { escaped text, style letters, copy target, formula index, file index }.
-- Only the text is required. The indices are local to the message.
-- Use native wrapping for plain paragraphs. Mixed styles share measured
-- lines, drawing one FontString per run on a line, not one per word.
local function Paragraph(row, runs, x, top, width, block, strong, align, sheet)
	local lineHeight = (sizes[block.h] or 12) + 5
	if #runs == 1 and not runs[1][3] then
		local style = runs[1][2] or ""
		if not style:find("[cspdu]") then
			return math.max(lineHeight, Label(row, runs[1][1], x, top, width, Face(style, block.h, strong), Ink(style, nil, block, strong), align, true))
		end
	end

	local line, used, y = {}, 0, top
	local function Flush()
		local offset = align == "RIGHT" and width - used or align == "CENTER" and (width - used) / 2 or 0
		local base, below = lineHeight - 5, 5
		for _, part in ipairs(line) do
			if part.baseline then
				base = math.max(base, part.baseline)
				if part.h then below = math.max(below, part.h - part.baseline + 1) end
			end
		end
		local h = base + below
		for _, part in ipairs(line) do
			local left, w = x + offset + part.x, part.w
			local at = y + base - (part.baseline or lineHeight - 5)
			local pad = part.isCode and 3 or 0
			local region = part.h or lineHeight
			if part.clip then
				row.labels[#row.labels + 1] = { text = part.text, x = left, y = at, w = w, h = part.h,
					sheet = sheet, clip = part.clip, ink = part.ink }
			else
				local textHeight = Label(row, part.text, left + pad, at, w - pad * 2 + 2, part.font, part.ink, "LEFT", part.wrap)
				region = math.max(region, textHeight + 2)
				h = math.max(h, at - y + region)
			end
			if pad > 0 then Fill(row, left, at, w, region - 1, "hover") end
			if part.inserted and not part.link then Fill(row, left, at + region - 2, w, 1, "green") end
			if part.isStrike then Fill(row, left, at + math.floor(region / 2), w, 1, "muted") end
			if part.link then
				Fill(row, left, at + region - 2, w, 1, "blue")
				local hit = Hit(row, left, at, w, region, part.link, true)
				if part.file then hit.file, hit.title = part.file, "Open preview" end
			elseif pad > 0 or part.clip then
				Hit(row, left, at, w, region, part.source)
				if part.clip then row.hits[#row.hits].title = "Copy equation" end
			end
		end
		y, used, line = y + h, 0, {}
	end

	local gap = 0
	local function WalkSegment(segment, text, font, ink, link, isCode, isStrike, pad, style, file)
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
					local script = style:match("[pd]")
					part = { x = used + gap, w = math.min(width, w + pad * 2), text = word, source = text,
						baseline = script and (lineHeight - 5 + (script == "p" and 2 or -5)), inserted = style:find("u", 1, true),
						isCode = isCode, isStrike = isStrike, font = font, ink = ink, link = link, file = file, wrap = w + pad * 2 > width }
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
		local clip = sheet and run[4] and sheet.clips[run[4]]
		if clip then
			-- The browser measured the formula at 28 px. Keep it atomic at
			-- line breaks and align the baseline with the neighbouring text.
			local scale = math.min((lineHeight - 3) / 28, width / clip[3])
			local w = clip[3] * scale
			if used > 0 and used + gap + w > width then Flush() end
			if used == 0 then gap = 0 end
			line[#line + 1] = { x = used + gap, w = w, h = clip[4] * scale, baseline = clip[5] * scale,
				clip = clip, text = text, source = text, ink = Ink("", link, block, strong), link = link, file = run[5], isStrike = isStrike }
			used, gap = used + gap + w, 0
		elseif not text:find("\n", 1, true) then
			WalkSegment(text, text, font, ink, link, isCode, isStrike, pad, style, run[5])
		else
			local first = true
			for segment in (text .. "\n"):gmatch("([^\n]*)\n") do
				if not first then Flush() gap = 0 end
				first = false
				WalkSegment(segment, text, font, ink, link, isCode, isStrike, pad, style, run[5])
			end
		end
	end
	Flush()
	return y - top
end

local ALIGN = { l = "LEFT", c = "CENTER", r = "RIGHT" }

-- Allocate the spare width to longer columns. For a wide table on a narrow
-- window, stack each record under its column names instead of clipping it.
local function TableRows(out, block, x, width, sheet, smallFont)
	local cols, total = {}, 0
	local count = #block.align
	local stacked = width < count * 66
	for c = 1, count do
		local longest = 0
		for i, cells in ipairs(block.rows) do
			local w = 0
			for _, run in ipairs(cells[c]) do
				local clip = sheet and run[4] and sheet.clips[run[4]]
				w = w + (clip and clip[3] / 2 or Width(Face(run[2] or "", nil, i == 1), run[1]))
			end
			longest = math.max(longest, w)
		end
		cols[c] = math.min(320, longest + 14)
		total = total + cols[c]
	end
	if not stacked then
		for c = 1, count do cols[c] = 54 + (width - count * 54) * cols[c] / total end
	end
	local offset = 0
	for i, cells in ipairs(block.rows) do
		if not stacked or i > 1 or #block.rows == 1 then
			local row = LayoutRow()
			row.offset = offset
			local left, h = x, 0
			if i == 1 and not stacked then Fill(row, x, 0, width, 1, "hairline") end
			for c, cell in ipairs(cells) do
				if stacked then
					local keyWidth = math.floor(width * 0.34)
					local first = #row.labels + 1
					local key = Paragraph(row, block.rows[1][c], x + 6, h + 4, keyWidth - 12, block, true, nil, sheet)
					-- Repeated column headings aren't part of the data cell.
					if i > 1 then for j = first, #row.labels do row.labels[j].decoration = true end end
					local value = i > 1 and Paragraph(row, cell, x + keyWidth, h + 4, width - keyWidth - 6, block, nil, nil, sheet)
					h = h + math.max(key, value or 0) + 4
				else
					local align = ALIGN[block.align:sub(c, c)]
					h = math.max(h, Paragraph(row, cell, left + 6, 5, cols[c] - 12, block, i == 1, align, sheet))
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
		-- Stacked tables repeat column headings as decoration. A value
		-- identical to its heading still selects the right occurrence.
		for _, cell in ipairs(cells) do
			for _, run in ipairs(cell) do offset = offset + #run[1] end
			offset = offset + 1
		end
	end
	local last = out[#out]
	local y, right = last.height, x + width
	if width >= 207 then Label(last, "Copy table", x + 5, y + 4, width - 126, smallFont, "muted", nil, nil, true) end
	Label(last, "Markdown", right - 125, y + 4, 80, smallFont, "blue", "RIGHT", nil, true)
	Label(last, "CSV", right - 39, y + 4, 34, smallFont, "blue", "RIGHT", nil, true)
	Control(last, "table", "Copy as Markdown", right - 120, y, 80, 21)
	Control(last, "csv", "Copy as CSV", right - 39, y, 39, 21)
	last.height = y + 23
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

local COMMENT = {
	lua = "--", sql = "--", haskell = "--",
	py = "#", python = "#", rb = "#", ruby = "#", ps1 = "#", powershell = "#",
	bash = "#", sh = "#", shell = "#", zsh = "#", yaml = "#", yml = "#", toml = "#", r = "#",
}
local PLAIN = { md = true, markdown = true, txt = true, text = true, plaintext = true, math = true, tex = true, latex = true }

-- Preserve every byte of the original code underneath the generated
-- colors. A comment marker inside a URL or a string stays in the string.
local function PaintLine(line, comment, hex)
	local out, start, at = {}, 1, 1
	while at <= #line do
		local i = line:find("[\"'`%-%/#]", at)
		if not i then break end
		local ch = line:sub(i, i)
		if line:sub(i, i + #comment - 1) == comment then
			out[#out + 1] = line:sub(start, i - 1):gsub("[%w_]+", HighlightWord)
			out[#out + 1] = hex.muted .. line:sub(i) .. "|r"
			start = #line + 1
			break
		elseif ch == '"' or ch == "'" or ch == "`" then
			out[#out + 1] = line:sub(start, i - 1):gsub("[%w_]+", HighlightWord)
			local j = i + 1
			while j <= #line do
				local c = line:sub(j, j)
				if c == ch then break end
				j = j + (c == "\\" and 2 or 1)
			end
			local ink = line:find("^%s*:", j + 1) and hex.blue or hex.green
			out[#out + 1] = ink .. line:sub(i, j) .. "|r"
			start, at = j + 1, j + 1
		else at = i + 1 end
	end
	if start <= #line then out[#out + 1] = line:sub(start):gsub("[%w_]+", HighlightWord) end
	return table.concat(out)
end

local function CodeText(code, lang, palette, stamp)
	if not lang or lang == "" then return code end
	lang = lang:lower()
	if PLAIN[lang] then return code end
	local hex = CodeHex(palette, stamp)
	local isDiff = lang == "diff" or lang == "patch"
	local lines = {}
	for line in (code .. "\n"):gmatch("([^\n]*)\n") do
		if isDiff then
			local ink = DIFF_INK[line:sub(1, 1)]
			if ink then line = hex[ink] .. line .. "|r" end
		else
			line = PaintLine(line, COMMENT[lang] or "//", hex)
		end
		lines[#lines + 1] = line
	end
	return table.concat(lines, "\n")
end

local function CodeRow(row, block, x, width, smallFont, palette, stamp, mode)
	local font = Face("c")
	local heading = block.title and (block.title .. "  ·  " .. (block.lang or "Code")) or block.lang or "Code"
	Label(row, heading, x + 9, 6, width - (mode and 133 or 70), smallFont, "muted", nil, nil, true)
	Label(row, "Copy", x + width - 56, 6, 47, smallFont, "blue", "RIGHT", nil, true)
	Hit(row, x + width - 56, 0, 56, 22, block.code)
	if mode then
		local label = mode == "preview" and "Source" or "Preview"
		Label(row, label, x + width - 125, 6, 64, smallFont, "blue", "RIGHT", nil, true)
		Control(row, "toggle", label == "Source" and "Show Markdown source" or "Preview Markdown", x + width - 125, 0, 69, 22)
	end
	if mode == "preview" then
		row.height = 25
	else
		local literal = block.code:gsub("\t", "    ")
		local code = CodeText(literal, block.lang, palette, stamp)
		local height = Label(row, code, x + 9, 27, width - 18, font, "text", "LEFT", true)
		row.labels[#row.labels].code = literal
		row.height = 35 + math.max(14, height)
	end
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
	keyBuf = {}
	codeHexStamp = nil
end

local function PushRuns(buf, n, runs, sheet)
	n = n + 1; buf[n] = #runs
	for i = 1, #runs do
		local run = runs[i]
		local t, s, l = run[1], run[2] or "", run[3] or ""
		n = n + 1; buf[n] = #t
		n = n + 1; buf[n] = t
		n = n + 1; buf[n] = s
		n = n + 1; buf[n] = #l
		n = n + 1; buf[n] = l
		n = n + 1; buf[n] = run[5] or ""
		local clip = run[4] and sheet and sheet.clips[run[4]]
		n = n + 1; buf[n] = clip and sheet.n or ""
		if clip then n = n + 1; buf[n] = table.concat(clip, ",") end
	end
	return n
end

local function BlockKey(block, mode, sheet)
	local n = 10
	keyBuf[2] = block.d or ""
	keyBuf[3] = block.q or ""
	keyBuf[4] = block.lead ~= nil and ("1" .. block.lead) or "0"
	keyBuf[5] = block.h or ""
	keyBuf[6] = block.alert or ""
	keyBuf[7] = block.alertTitle and "1" or ""
	keyBuf[8] = block.level or ""
	keyBuf[9] = mode or ""
	keyBuf[10] = block.title or ""
	if block.runs then
		keyBuf[1] = "p"
		n = PushRuns(keyBuf, n, block.runs, sheet)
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
				n = PushRuns(keyBuf, n, cells[c], sheet)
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
		for level = 1, math.min(block.q or 0, 8) do
			Fill(row, pad + (level - 1) * 9, 0, 2, row.height, ALERT[block.alert] or "accent")
		end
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

-- Open/closed state belongs to a particular message, never to a shared
-- layout. Discard it when leaving the conversation.
local toggled = {}
ns:On("ViewSelected", function() toggled = {} end)
ns:On("WindowHidden", function() toggled = {} end)

local function Mode(block, key, nested, message)
	if block.summary then
		local open = (not not block.open) ~= (not not toggled[key])
		return open and "open" or "closed"
	end
	if not nested and block.code and not block.incomplete and not (message and message.live) then
		local language = (block.lang or ""):lower()
		if language == "markdown" or language == "md" then return toggled[key] and "preview" or "source" end
	end
end

local function Inset(block, width, smallFont)
	local indent = (block.d or 0) * 20 + (block.q or 0) * 12 + (block.level or 0) * 13
	local task = block.lead == "[x]" or block.lead == "[ ]"
	if block.lead and not task then indent = math.max(indent, Width(smallFont, block.lead) + 6) end
	return math.min(indent, width * 0.4), task
end

local function Layout(block, mode, width, pad, smallFont, palette, stamp, sheet)
	local key = BlockKey(block, mode, sheet)
	local cached = blockCur[key] or blockPrev[key]
	if not cached then
		local indent, task = Inset(block, width, smallFont)
		local x, w = pad + indent, width - indent
		local layouts = {}
		if block.rows then
			TableRows(layouts, block, x, w, sheet, smallFont)
		else
			local row = LayoutRow()
			if block.rule then
				row.height = 9
				Fill(row, x, 4, w, 1, "hairline")
			elseif block.code then
				CodeRow(row, block, x, w, smallFont, palette, stamp, mode)
			elseif block.summary then
				local open = mode == "open"
				Label(row, open and "–" or "+", x, 5, 17, smallFont, "accent", "CENTER", nil, true)
				row.height = Paragraph(row, block.runs, x + 20, 4, w - 24, block, true, nil, sheet) + 7
				-- A summary is one disclosure button, even with styled words.
				row.hits = {}
				Control(row, "toggle", open and "Collapse section" or "Expand section", x, 0, w, row.height)
				Fill(row, x, 0, w, row.height, "panel")
			else
				local above = block.h and 5 or 1
				row.height = Paragraph(row, block.runs, x, above, w, block, nil, nil, sheet) + above + (block.d and 0 or 3)
			end
			layouts[1] = row
		end
		Decorate(layouts, block, x, pad, indent, task, smallFont)
		cached = #layouts == 1 and layouts[1] or layouts
	end
	if not blockCur[key] then
		if blockCount >= 400 then blockPrev, blockCur, blockCount = blockCur, {}, 0 end
		blockCur[key] = cached
		blockCount = blockCount + 1
	end
	return cached
end

-- A fenced Markdown example can be previewed on demand. Parse it with
-- the local draft reader so code examples never trigger an image request.
local function Preview(list, block, key, width, pad)
	local body, large = curBodyFont, curLargeFont
	local cached = toggled[key]
	if type(cached) ~= "table" or cached.code ~= block.code or cached.level ~= block.level
		or cached.d ~= block.d or cached.q ~= block.q then
		local children = ns.Draft.Parse((block.code:gsub("||", "|")), true)
		for _, child in ipairs(children) do
			child.level = (child.level or 0) + (block.level or 0) + 1
			if block.d then child.d = (child.d or 0) + block.d end
			if block.q then child.q = (child.q or 0) + block.q end
		end
		cached = { code = block.code, level = block.level, q = block.q, d = block.d, children = children }
		toggled[key] = cached
	end
	MD.Add(list, cached.children, width, pad, key .. ":preview", nil, true)
	curBodyFont, curLargeFont = body, large
end

function MD.Add(list, blocks, width, pad, owner, message, nested)
	local palette = MD.Palette()
	local stamp = MD.StyleStamp()
	if blockWidth ~= width or blockPad ~= pad or blockStyle ~= stamp then
		blockWidth, blockPad, blockStyle = width, pad, stamp
		blockCur, blockPrev, blockCount = {}, {}, 0
	end
	curBodyFont = UI.Font("GameFontHighlight")
	curLargeFont = UI.Font("GameFontNormalLarge")
	local smallFont = UI.Font("GameFontHighlightSmall")
	-- Only cache the file index in a hit. Different messages can have
	-- identical layout but different previews, even after a frame is reused.
	local files
	for _, block in ipairs(blocks) do
		if block.file then
			files = files or {}
			files[block.file] = block.image
		end
	end
	local boxHeight, sheet, hidden, closed
	local anchors, first = nil, #list + 1
	local prefix = tostring(owner) .. ":"
	for index, block in ipairs(blocks) do
		if block.equations and block.equations.n and block.equations.clips then sheet = block.equations end
		local level = block.level or 0
		if hidden and level <= hidden then hidden = nil end
		local key = prefix .. index
		local mode = Mode(block, key, nested, message)
		if block.summary then
			closed = closed or {}
			closed[level] = mode == "closed" and key or nil
		end
		if block.anchor then
			anchors = anchors or {}
			if hidden then
				local target = { key = key }
				for n = 0, level - 1 do
					if closed[n] then target[#target + 1] = closed[n] end
				end
				anchors[block.anchor] = target
			else
				anchors[block.anchor] = #list + 1
			end
		end
		if not hidden and not block.file then
			local start = #list + 1
			if mode == "closed" then hidden = level end
			local image = block.image or (block.visual and block.visual.n and block.visual)
			if image then
				local indent = Inset(block, width, smallFont)
				local x, w = pad + indent, width - indent
				if block.visual then image.source = block.code or (block.runs and block.runs[1][1]) end
				if not boxHeight then boxHeight = ns.Transcript.scrollBox:GetHeight() end
				local cap = math.max(60, math.min(image.html and 460 or 254, boxHeight - 38))
				local scale = image.w and math.min(1, w / image.w, cap / image.h)
				local iw, ih = scale and image.w * scale or w, scale and image.h * scale or 0
				list[start] = { kind = "image", image = image, x = x, width = w, iw = iw, ih = ih, height = ih + 24,
					key = image.page or key, active = image.n or image.load }
			else
				local cached = Layout(block, mode, width, pad, smallFont, palette, stamp, sheet)
				if cached.height then EmitLayout(list, cached)
				else for i = 1, #cached do EmitLayout(list, cached[i]) end end
				for i = start, #list do
					local ed = list[i]
					if message and not block.omitted then ed.source, ed.block = message, index end
					if block.anchor or #ed.hits > 0 then
						ed.nested, ed.files = nested, files
						ed.key = i == start and key or (key .. ":" .. (i - start))
						ed.tableBlock = block.rows and block or nil
					end
				end
				if mode == "preview" then Preview(list, block, key, width, pad) end
			end
		end
	end
	-- Only navigate within the message that owns the link. The destination
	-- can be below it and need not have a frame on screen yet.
	if anchors then
		for i = first, #list do
			local row = list[i]
			local hits = row.hits
			if hits and #hits > 0 and row.nested == nested then
				local cloned
				for j = 1, #hits do
					local hit = hits[j]
					local target = hit.link and not hit.file and not hit.jump and anchors[hit.text]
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
						local sig = type(target) == "table" and target.key .. "+" .. table.concat(target, "+") or target
						row._jumpSig = (row._jumpSig or "") .. j .. ":" .. sig .. ";"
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

-- Build clipboard text only when requested. Table cells contain escaped
-- display text, so unescape once before quoting and escape the result once.
local function CellText(cell, csv)
	local parts = {}
	for _, run in ipairs(cell) do
		local value, style = run[1]:gsub("||", "|"), run[2] or ""
		if not csv then
			if style:find("c", 1, true) and not run[4] then
				local ticks = 1
				for mark in value:gmatch("`+") do ticks = math.max(ticks, #mark + 1) end
				local mark = ("`"):rep(ticks)
				if value:sub(1, 1) == "`" or value:sub(-1) == "`" then value = " " .. value .. " " end
				value = mark .. value .. mark
			elseif not run[4] then
				value = value:gsub("([\\%*`_%[%]~])", "\\%1")
			end
			if style:find("p", 1, true) then value = "<sup>" .. value .. "</sup>" end
			if style:find("d", 1, true) then value = "<sub>" .. value .. "</sub>" end
			if style:find("u", 1, true) then value = "<ins>" .. value .. "</ins>" end
			if style:find("b", 1, true) then value = "**" .. value .. "**" end
			if style:find("i", 1, true) then value = "*" .. value .. "*" end
			if style:find("s", 1, true) then value = "~~" .. value .. "~~" end
			if run[3] then value = "[" .. value .. "](<" .. run[3]:gsub("||", "|") .. ">)" end
		end
		parts[#parts + 1] = value
	end
	local text = table.concat(parts)
	if not csv then return (text:gsub("|", "\\|"):gsub("\n", "<br>")) end
	if text:find('[,"\r\n]') then return '"' .. text:gsub('"', '""') .. '"' end
	return text
end

local function TableText(block, csv)
	local rows = {}
	local function Add(cells)
		rows[#rows + 1] = csv and table.concat(cells, ",") or ("| " .. table.concat(cells, " | ") .. " |")
	end
	for i, row in ipairs(block.rows) do
		local cells = {}
		for c, cell in ipairs(row) do cells[c] = CellText(cell, csv) end
		Add(cells)
		if i == 1 and not csv then
			for c = 1, #row do
				local a = block.align:sub(c, c)
				cells[c] = a == "c" and ":---:" or a == "r" and "---:" or "---"
			end
			Add(cells)
		end
	end
	return (table.concat(rows, "\n"):gsub("|", "||"))
end

local function Toggle(key, reveal)
	if not key then return end
	for _, k in ipairs(reveal or { key }) do toggled[k] = not toggled[k] or nil end
	local box = ns.Transcript.scrollBox
	ns.Transcript:Refresh(true)
	for i, ed in ipairs(ns.Transcript.items) do
		if ed.kind == "md" and ed.key == key then
			box:ScrollToElementDataIndex(i, reveal and ScrollBoxConstants.AlignCenter or ScrollBoxConstants.AlignNearest, nil, true)
			break
		end
	end
end

local function CopyButton(frame)
	local button = CreateFrame("Button", nil, frame)
	local hl = button:CreateTexture(nil, "HIGHLIGHT")
	hl:SetAllPoints()
	hl:SetColorTexture(1, 1, 1, 0.12)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	UI.Tooltip(button, function(self) return self.action and self.action.title end, function(self)
		if self.action and self.action.file then
			local files = frame._selectionRow.files
			local image = files and files[self.action.file]
			if image then
				local note = image.error and (image.error .. (image.load and "  ·  Click to retry." or "")) or image.alt
				return note .. "\nRight-click to copy."
			end
		elseif self.action and self.action.link and not self.action.jump then return self.action.text end
	end)
	button:SetScript("OnClick", function(self, key)
		if self._t3Dragged then self._t3Dragged = nil return end
		if not self.action then return end
		local ed = frame._selectionRow
		if self.action.file then
			local image = ed.files and ed.files[self.action.file]
			if key == "RightButton" then MD.Copy(self.action.text, "Copy")
			elseif image then MD.OpenFile(image) end
		elseif key == "RightButton" then return
		elseif self.action.kind == "toggle" then
			Toggle(ed.key)
		elseif self.action.kind == "table" or self.action.kind == "csv" then
			if ed.tableBlock then MD.Copy(TableText(ed.tableBlock, self.action.kind == "csv"), self.action.title) end
		elseif type(self.action.jump) == "table" then
			Toggle(self.action.jump.key, self.action.jump)
		elseif self.action.jump then
			ns.Transcript.scrollBox:ScrollToElementDataIndex(self.action.jump, ScrollBoxConstants.AlignCenter, nil, true)
		else
			MD.Copy(self.action.text, self.action.title)
		end
	end)
	ns.Selection.BindHit(button, frame)
	return button
end

local function HideLabel(frame, i)
	local fs = frame.Labels[i]
	if fs and fs._t3Shown then fs:Hide() fs._t3Shown = false end
	local tex = frame.Formulas and frame.Formulas[i]
	if tex and tex._t3Shown then tex:Hide() tex._t3Shown = false end
end

local function PaintFormula(frame, i, s, palette)
	frame.Formulas = frame.Formulas or {}
	local tex = frame.Formulas[i]
	if not tex then
		tex = frame:CreateTexture(nil, "ARTWORK")
		tex:SetSnapToPixelGrid(false)
		tex:SetTexelSnappingBias(0)
		frame.Formulas[i] = tex
	end
	local page, clip = s.sheet, s.clip
	if tex._t3Page ~= page.n then
		if not MD.PaintImage(tex, page, s.w, s.h) then tex:Hide() return end
		tex._t3Page, tex._t3W, tex._t3H = page.n, s.w, s.h
	end
	tex:SetTexCoord(clip[1] / page.tw, (clip[1] + clip[3]) / page.tw,
		clip[2] / page.th, (clip[2] + clip[4]) / page.th)
	tex:SetVertexColor(unpack(palette[s.ink]))
	Place(tex, s)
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
		if s.clip then
			if fs and fs._t3Shown then fs:Hide() fs._t3Shown = false end
			PaintFormula(frame, i, s, palette)
		else
			local tex = frame.Formulas and frame.Formulas[i]
			if tex and tex._t3Shown then tex:Hide() tex._t3Shown = false end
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
	end
	for i = labelCount + 1, frame._t3ShownLabels do HideLabel(frame, i) end
	frame._t3ShownLabels = labelCount

	local hits = row.hits
	local hitCount = #hits
	for i = 1, hitCount do
		local s = hits[i]
		local btn = frame.Hits[i]
		if not btn then
			btn = CopyButton(frame)
			btn._markdownIndex = i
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
