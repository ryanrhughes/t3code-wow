-- Drafts and fenced Markdown examples never leave the game. Build the
-- same blocks the transcript uses, with captions in place of any media.
local _, ns = ...
local D = {}
ns.Draft = D

local tick = string.char(96)
local function Literal(s)
	return (s:gsub("|", "||"))
end

local entities = {
	amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " ", copy = "©", reg = "®",
	mdash = "—", ndash = "–", hellip = "…", laquo = "«", raquo = "»", bull = "•", middot = "·",
	times = "×", le = "≤", ge = "≥", rarr = "->", larr = "<-", lsquo = "‘", rsquo = "’", ldquo = "“", rdquo = "”",
}

local function Decode(s)
	return (s:gsub("&(#?[%w]+);", function(key)
		local num = key:match("^#(%d+)$")
		local hex = key:match("^#[xX](%x+)$")
		local n = num and tonumber(num) or hex and tonumber(hex, 16)
		if not n then return entities[key] end
		if n < 32 or n > 1114111 or (n >= 55296 and n <= 57343) then return "�" end
		if n < 128 then return string.char(n) end
		local a, b, c = math.floor(n / 64), math.floor(n / 4096), math.floor(n / 262144)
		if n < 2048 then return string.char(192 + a, 128 + n % 64) end
		if n < 65536 then return string.char(224 + b, 128 + a % 64, 128 + n % 64) end
		return string.char(240 + c, 128 + b % 64, 128 + a % 64, 128 + n % 64)
	end))
end

local function Ref(label)
	return (strtrim(label):lower():gsub("%s+", " "))
end

local function Destination(value)
	local url = strtrim(value):gsub('%s+"[^"]*"$', ""):gsub("%s+'[^']*'$", "")
	return Decode(url:match("^<(.*)>$") or url)
end

local blocked = { javascript = true, data = true, vbscript = true, ["t3-context"] = true, ["t3-citation"] = true, attachment = true }
local function Target(url)
	if not url or url == "" or #url > 2048 or url:find("%c") or blocked[url:lower():match("^%s*([%w%-]+):")] then return end
	return Literal(url)
end

local function CodeSpan(s, pos)
	local mark = s:match("^" .. tick .. "+", pos)
	local start = pos + #mark
	local at = start
	while at < #s do
		local a, b = s:find(mark, at, true)
		if not a then break end
		if s:sub(b + 1, b + 1) ~= tick then
			local value = s:sub(start, a - 1):gsub("\n", " ")
			if value:match("^ .* $") and value:find("%S") then value = value:sub(2, -2) end
			return b + 1, value, "c"
		end
		at = b + 1
		while s:sub(at, at) == tick do at = at + 1 end
	end
	return start, mark, ""
end

local function Link(s, pos, refs)
	local a, b, label = s:find("^(%b[])", pos)
	if not a then return end
	label = label:sub(2, -2)
	local raw = s:match("^%b()", b + 1)
	if raw then return b + #raw + 1, label, Destination(raw:sub(2, -2)) end
	local name = s:match("^%b[]", b + 1)
	local url = refs[Ref(name and name ~= "[]" and name:sub(2, -2) or label)]
	if url then return b + 1 + (name and #name or 0), label, url end
end

-- Pair delimiter runs after isolating code, escapes and links. Unmatched
-- punctuation stays visible while the player is still typing.
local function Delimit(out, stack, char, n, before, after)
	local left = after ~= "" and not after:match("%s") and (not after:match("%p") or before == "" or before:match("[%s%p]"))
	local right = before ~= "" and not before:match("%s") and (not before:match("%p") or after == "" or after:match("[%s%p]"))
	local canOpen = left and (char ~= "_" or not right or before:match("%p"))
	if right and (char ~= "_" or not left or after:match("%p")) then
		local i = #stack
		while i > 0 and n > 0 do
			local op = stack[i]
			local pair = op.char == char and op.index < #out and (char ~= "~" or op.n == n)
			if pair and char ~= "~" and (canOpen or op.close) and (op.n + n) % 3 == 0 and (op.n % 3 ~= 0 or n % 3 ~= 0) then pair = false end
			if pair then
				local count = math.min(n, op.n, 2)
				local flag = char == "~" and "s" or count == 2 and "b" or "i"
				for j = op.index + 1, #out do
					if not out[j][2]:find(flag, 1, true) then out[j][2] = out[j][2] .. flag end
				end
				n, op.n = n - count, op.n - count
				out[op.index][1] = char:rep(op.n)
				for j = #stack, i + (op.n > 0 and 1 or 0), -1 do stack[j] = nil end
				i = #stack
			else i = i - 1 end
		end
	end
	if n > 0 then
		out[#out + 1] = { char:rep(n), "" }
		if canOpen and #stack < 64 then stack[#stack + 1] = { char = char, n = n, index = #out, close = right } end
	end
end

local styles = {
	b = "b", strong = "b", i = "i", em = "i", var = "i", del = "s", s = "s", strike = "s", ins = "u",
	sup = "p", sub = "d", kbd = "c", code = "c", tt = "c", samp = "c",
}

local function Inline(s, ctx, depth)
	depth = depth or 0
	local out, stack = {}, {}
	local function Add(text, flags, url)
		if text ~= "" then out[#out + 1] = { Literal(text), flags or "", Target(url) } end
	end
	local function Nested(text, url, style)
		for _, part in ipairs(Inline(text, ctx, depth + 1)) do
			if url then part[3] = Target(url) end
			if style and not part[2]:find(style, 1, true) then part[2] = part[2] .. style end
			out[#out + 1] = part
		end
	end
	local i, start, scans = 1, 1, 0
	local function Flush()
		if i > start then Add(Decode(s:sub(start, i - 1))) end
	end
	while i <= #s and depth < 6 and scans < 600 do
		local ch, pair = s:sub(i, i), s:sub(i, i + 1)
		local nextAt
		if ch == "\\" and pair == "\\(" and s:find("\\)", i + 2, true) then
			nextAt = s:find("\\)", i + 2, true) + 2
			Flush()
			Add(s:sub(i, nextAt - 1), not ctx.user and "c" or "")
		elseif ch == "\\" and pair:sub(2):match("[%p\n]") then
			Flush()
			Add(pair:sub(2))
			nextAt = i + 2
		elseif ch == tick then
			Flush()
			local at, value, style = CodeSpan(s, i)
			Add(value, style)
			nextAt = at
		elseif ch == "$" then
			local formula = s:match("^%$%S[^$\n]-%$", i)
			if formula and not formula:match("%s%$$") and not s:sub(i + #formula, i + #formula):match("%d") then
				Flush()
				Add(formula, not ctx.user and "c" or "")
				nextAt = i + #formula
			end
		elseif ch == "[" or pair == "![" then
			local at, label, url = Link(s, ch == "!" and i + 1 or i, ctx.refs)
			if at then
				Flush()
				if ch == "!" then Add("[Image] " .. Decode(label), "m")
				elseif label:sub(1, 1) == "^" then Add("[" .. label:sub(2) .. "]", "", url)
				else Nested(label ~= "" and label or url, url) end
				nextAt = at
			end
		elseif ch == "*" or ch == "_" or ch == "~" then
			Flush()
			nextAt = i + 1
			while s:sub(nextAt, nextAt) == ch do nextAt = nextAt + 1 end
			local n = nextAt - i
			if n > 32 or (ch == "~" and (n > 2 or (ctx.user and n == 1))) then Add(ch:rep(n))
			else Delimit(out, stack, ch, n, s:sub(i - 1, i - 1), s:sub(nextAt, nextAt)) end
		elseif ch == "<" then
			local tag = not ctx.user and s:match("^<([%a]+)>", i)
			local style = tag and styles[tag:lower()]
			local stop = style and s:find("</" .. tag .. ">", i + #tag + 2, true)
			local br = not ctx.user and s:match("^<[bB][rR]%s*/?>", i)
			local auto = s:match("^<(https?://[^<>%s]+)>", i) or s:match("^<([%w_.+%-]+@[%w.%-]+)>", i)
			if stop then
				Flush()
				local inner = s:sub(i + #tag + 2, stop - 1)
				if style == "c" then Add(Decode(inner), "c") else Nested(inner, nil, style) end
				nextAt = stop + #tag + 3
			elseif br then Flush() Add("\n") nextAt = i + #br
			elseif auto then
				Flush()
				Add(Decode(auto), "", auto:find(":", 1, true) and Decode(auto) or "mailto:" .. auto)
				nextAt = i + #auto + 2
			end
		elseif i == 1 or s:sub(i - 1, i - 1):match("[%s%(]") then
			local auto = s:match("^https?://[^<>%s]+", i) or s:match("^www%.[^<>%s]+", i)
			if auto then
				Flush()
				auto = auto:gsub("[.,:;!?*~'\"]+$", "")
				if auto:sub(-1) == ")" and not auto:find("(", 1, true) then auto = auto:sub(1, -2) end
				Add(Decode(auto), "", Decode(auto:match("^www%.") and "https://" .. auto or auto))
				nextAt = i + #auto
			end
		end
		if nextAt then i, start, scans = nextAt, nextAt, scans + 1 else i = i + 1 end
	end
	i = #s + 1
	Flush()
	local runs = {}
	for _, run in ipairs(out) do
		local last = runs[#runs]
		if run[1] ~= "" then
			if last and last[2] == run[2] and last[3] == run[3] then last[1] = last[1] .. run[1]
			else runs[#runs + 1] = run end
		end
	end
	return runs
end

local function Cells(line)
	local value = strtrim(line):gsub("^|", "")
	if value:sub(-1) == "|" and value:sub(-2) ~= "\\|" then value = value:sub(1, -2) end
	local cells = {}
	for cell in (value:gsub("\\|", "\1") .. "|"):gmatch("([^|]*)|") do
		cells[#cells + 1] = strtrim((cell:gsub("\1", "|")))
	end
	return cells
end

local function Columns(line, nextLine)
	if not nextLine or not line:find("|", 1, true) or not nextLine:match("^[%s|:%-]+$") then return end
	local align = ""
	for _, cell in ipairs(Cells(nextLine)) do
		if not cell:match("^:?-+:?$") then return end
		align = align .. (cell:sub(-1) == ":" and (cell:sub(1, 1) == ":" and "c" or "r") or "l")
	end
	if #align >= 1 and #align <= 20 and #Cells(line) == #align then return align end
end

local function Fence(line)
	local marker = line:match("^ ? ? ?(" .. tick .. tick .. tick .. "+)") or line:match("^ ? ? ?(~~~+)")
	if not marker then return end
	local info = strtrim(line:sub((line:find(marker, 1, true)) + #marker))
	if marker:sub(1, 1) ~= tick or not info:find(tick, 1, true) then return marker, info end
end

local function List(line)
	local indent, lead, rest = line:match("^( ? ? ?)([-*+])(%s+.*)$")
	if not lead then indent, lead, rest = line:match("^( ? ? ?)(%d+[.)])(%s+.*)$") end
	if not lead then return end
	return lead, strtrim(rest), #indent + #lead + #rest:match("^%s+")
end

local function Rule(line)
	local s = line:gsub("%s", "")
	return s:match("^%-%-%-+$") or s:match("^%*%*%*+$") or s:match("^___+$")
end

local function Starts(line)
	return line:match("^ ? ? ?>") or line:match("^ ? ? ?#+%s") or line:match("^ ? ? ?<details[%s>]")
		or line:match("^ ? ? ?%$%$") or line:match("^ ? ? ?\\%[") or Fence(line) or Rule(line) or List(line)
end

local function Lines(text)
	local lines = {}
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
	return lines
end

local function Details(lines, i, tag)
	local body, depth = {}, 1
	local start = i
	while lines[i] do
		local line = i == start and strtrim(lines[i]):sub(#tag + 1) or lines[i]
		if line:match("^%s*<details[%s>]") then depth = depth + 1 end
		local tail = line:match("^(.*)</details>%s*$")
		if tail then
			depth = depth - 1
			if depth == 0 then
				body[#body + 1] = tail
				local text = strtrim(table.concat(body, "\n"))
				local label, first = text:match("^<summary>(.-)</summary>()")
				return i + 1, label or "Details", Lines(text:sub(first or 1))
			end
		end
		body[#body + 1] = line
		i = i + 1
	end
end

local alerts = { note = "Note", tip = "Tip", warning = "Warning", important = "Important", caution = "Caution", insight = "Insight" }

-- Collect the structure first so link references defined after their use
-- also work. Limit recursion when pasting a deeply nested document.
local function Blocks(lines, out, ctx, depth, d, q, level, alert)
	local refs = ctx.refs
	local function Put(b)
		b.d, b.q, b.level, b.alert = d > 0 and d or nil, q > 0 and q or nil, level > 0 and level or nil, alert
		out[#out + 1] = b
	end
	if depth > 8 then Put({ text = table.concat(lines, "\n") }) return end
	local i, lastClose = 1, 0
	for j = #lines, 1, -1 do
		if lines[j]:find("</details>", 1, true) then lastClose = j break end
	end
	while i <= #lines do
		local line = lines[i]:gsub("^\t", "    ")
		local s = strtrim(line)
		local marker, info = Fence(line)
		local item, body, indent = List(line)
		local align = Columns(line, lines[i + 1])
		local def, target = s:match("^%[([^%]]+)%]:%s*(.+)$")
		local tag = s:match("^(<details>)") or s:match("^(<details%s[^<>]*>)")
		local nextAt, label, inside
		if not ctx.user and tag and i <= lastClose then nextAt, label, inside = Details(lines, i, tag) end
		i = i + 1
		if s == "" then
			-- Blank lines separate blocks.
		elseif marker then
			local code = {}
			local closing = "^ ? ? ?" .. marker .. marker:sub(1, 1) .. "*%s*$"
			local spaces = #line:match("^ *")
			while lines[i] and not lines[i]:match(closing) do
				code[#code + 1] = lines[i]:sub(1 + math.min(spaces, #lines[i]:match("^ *")))
				i = i + 1
			end
			local lang = info:match("^(%S+)")
			local title = info:match('%stitle="([^"]+)"') or info:match('%sfilename="([^"]+)"') or info:match("%sfile=(%S+)") or info:match("%s([%w_@./%-]+%.%w+)$")
			Put({ code = Literal(table.concat(code, "\n")), lang = lang and Literal(lang), title = title and Literal(title), incomplete = not lines[i] or nil })
			i = i + 1
		elseif line:sub(1, 4) == "    " then
			local code = { line:sub(5) }
			while lines[i] and (lines[i]:match("^    ") or lines[i] == "") do code[#code + 1] = lines[i]:sub(5) i = i + 1 end
			while code[#code] == "" do code[#code] = nil end
			Put({ code = Literal(table.concat(code, "\n")) })
		elseif nextAt then
			Put({ summary = true, open = tag:find("%sopen[%s=>]") ~= nil, text = label })
			Blocks(inside, out, ctx, depth + 1, d, q, level + 1, alert)
			i = nextAt
		elseif s:sub(1, 1) == ">" then
			local inner = { (s:gsub("^> ?", "")) }
			while lines[i] and lines[i]:match("^ ? ? ?>") do
				inner[#inner + 1] = lines[i]:gsub("^ ? ? ?> ?", "")
				i = i + 1
			end
			local kind = inner[1]:match("^%[!(%a+)%]")
			kind = kind and kind:lower()
			if alerts[kind] then
				Put({ alertTitle = true, text = "**" .. alerts[kind] .. "**" })
				out[#out].alert, out[#out].q = kind, q + 1
				inner[1] = inner[1]:gsub("^%[!%a+%]%s*", "")
			else kind = alert end
			Blocks(inner, out, ctx, depth + 1, d, q + 1, level, kind)
		elseif s:match("^#+%s") and #s:match("^#+") <= 6 then
			local h = #s:match("^#+")
			Put({ h = h, text = strtrim(s:sub(h + 1)):gsub("%s+#+$", "") })
		elseif Rule(line) then
			Put({ rule = true })
		elseif item then
			local task = body:match("^(%[[ xX]%])%s") or body:match("^(%[[ xX]%])$")
			local lead = task and task:lower() or #item == 1 and "•" or item
			local inner, first = { task and strtrim(body:sub(4)) or body }, #out + 1
			while lines[i] do
				local more = lines[i]
				if #more:match("^ *") >= indent then inner[#inner + 1] = more:sub(indent + 1)
				elseif not more:find("%S") then inner[#inner + 1] = ""
				elseif inner[#inner] ~= "" and not Starts(more) then inner[#inner + 1] = more
				else break end
				i = i + 1
			end
			Blocks(inner, out, ctx, depth + 1, d + 1, q, level, alert)
			if not out[first] then Put({ text = " " }) out[first].d = d + 1 end
			out[first].lead = lead
		elseif def then
			local name = Ref(def)
			if name:sub(1, 1) == "^" then
				local anchor = "#fn-" .. name:sub(2)
				refs[name] = anchor
				Put({ text = target, lead = Literal("[" .. def:sub(2) .. "]"), anchor = Literal(anchor) })
				out[#out].d = d + 1
			elseif not refs[name] then refs[name] = Destination(target) end
		elseif align then
			local rows = { Cells(line) }
			i = i + 1
			while lines[i] and lines[i]:find("|", 1, true) and not Starts(lines[i]) do
				rows[#rows + 1] = Cells(lines[i])
				i = i + 1
			end
			Put({ rows = rows, align = align })
		elseif not ctx.user and (s:sub(1, 2) == "$$" or s:sub(1, 2) == "\\[") then
			local close = s:sub(1, 2) == "$$" and "$$" or "\\]"
			local code = { s:sub(3) }
			local j = i
			while code[#code]:sub(-2) ~= close and lines[j] and j - i < 120 do
				local part = strtrim(lines[j])
				if part ~= close and part:sub(1, 2) == s:sub(1, 2) then break end
				code[#code + 1] = part
				j = j + 1
			end
			if code[#code]:sub(-2) == close then
				Put({ code = Literal(strtrim(table.concat(code, "\n"):sub(1, -3))), lang = "math" })
				i = j
			else Put({ text = s }) end
		else
			local h, paragraph, previous = nil, { s }, line
			while lines[i] and lines[i]:find("%S") and not s:match("^!%[") do
				local nextLine = strtrim(lines[i])
				if nextLine:match("^=+$") or nextLine:match("^%-+$") then
					h = nextLine:sub(1, 1) == "=" and 1 or 2
					i = i + 1
					break
				end
				if Starts(lines[i]) or Columns(lines[i], lines[i + 1]) or nextLine:match("^!%[") then break end
				local hard = ctx.user or previous:match("  $") or previous:match("\\$")
				if previous:match("\\$") then paragraph[#paragraph] = paragraph[#paragraph]:sub(1, -2) end
				paragraph[#paragraph + 1] = (hard and "\n" or " ") .. nextLine
				previous, i = lines[i], i + 1
			end
			Put({ text = table.concat(paragraph), h = h })
		end
	end
end

function D.Parse(text, example)
	local out, ctx, anchors = {}, { refs = {}, user = not example }, {}
	Blocks(Lines(text:gsub("\r\n?", "\n"):gsub("%z", "�")), out, ctx, 0, 0, 0, 0)
	for _, b in ipairs(out) do
		if b.rows then
			for i, cells in ipairs(b.rows) do
				local row = {}
				for c = 1, #b.align do row[c] = Inline(cells[c] or "", ctx) end
				b.rows[i] = row
			end
		elseif b.text then
			b.runs = Inline(b.text, ctx)
			b.text = nil
			if b.h then
				local parts = {}
				for _, run in ipairs(b.runs) do parts[#parts + 1] = run[1] end
				local slug = "#" .. strtrim(table.concat(parts)):lower():gsub("[^%w_ \128-\255%-]", ""):gsub(" ", "-")
				local anchor, count = slug, 0
				while anchors[anchor] do count = count + 1 anchor = slug .. "-" .. count end
				anchors[anchor], b.anchor = true, anchor
			end
		end
	end
	return out
end

function D:Blocks()
	if self.parsedText ~= self.text then
		self.parsedText, self.parsed = self.text, D.Parse(self.text)
	end
	return self.parsed
end

function D:Create(right)
	local b = ns.Actions.Link(right.ComposerInset, "Preview", 66, function() D:Toggle() end)
	b:SetPoint("LEFT", ns.History.toggle, "RIGHT", 4, 0)
	ns.UI.Tooltip(b, "Preview Markdown", "Check formatting while typing. No message is sent.")
	self.button = b
	right.Hint:SetPoint("BOTTOMLEFT", b, "BOTTOMRIGHT", 6, 3)
end

function D:Close()
	if not self.active then return end
	self.active, self.text, self.parsed, self.parsedText = nil, nil, nil, nil
	self.button.Label:SetText("Preview")
	ns.History:Refresh()
	ns.Transcript:Refresh(true)
end

function D:Toggle()
	if self.active then self:Close() return end
	ns.Actions:Close()
	ns.History:Show(false)
	self.active, self.text = true, ns.Main.composer:GetInputText() or ""
	self.button.Label:SetText("Back")
	ns.Transcript:Refresh(true)
end

function D:Changed()
	if not self.active or self.scheduled then return end
	self.scheduled = true
	C_Timer.After(0.10, function()
		D.scheduled = nil
		if not D.active then return end
		local text = ns.Main.composer:GetInputText() or ""
		if D.text ~= text then D.text = text ns.Transcript:Refresh() end
	end)
end

ns:On("WindowHidden", function() D:Close() end)
ns:On("PageChanged", function() D:Close() end)
ns:On("ViewSelected", function() D:Close() end)
