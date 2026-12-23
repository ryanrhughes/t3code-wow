-- No timer or texture calls while a preview is paused or offscreen.
local _, ns = ...
local P = {}
ns.Playback = P

local function File(n)
	if type(n) == "number" and n >= 1 and n <= 128 and n % 1 == 0 then
		return ns.media .. "Previews\\" .. string.format("%03d", n)
	end
end

function P.Stop(p)
	if not p or not p.playing then return end
	if p.handle then StopSound(p.handle) end
	p.playing, p.elapsed, p.handle, p.sheet, p.frameNo = nil, nil, nil, nil, nil
	p.Clock:SetScript("OnUpdate", nil)
	p.Film:Hide()
	p.Progress:Hide()
	p.Play:SetText("Play")
end

local function Step(clock, elapsed)
	local p = clock.host
	local clip = p.playing
	p.elapsed = p.elapsed + elapsed
	if p.elapsed >= clip.seconds then
		if not p.loop then P.Stop(p) return end
		p.elapsed = p.elapsed % clip.seconds
	end
	if p.checkAudio and p.elapsed > 0.25 then
		p.checkAudio = false
		if not p.handle or not C_Sound.IsPlaying(p.handle) then
			p.Caption:SetText("No audio. Check game sound and restart WoW if you just installed preview support.")
		end
	end
	local f = math.floor(p.elapsed / clip.seconds * (clip.count or math.ceil(clip.seconds * 10)))
	if f == p.frameNo then return end
	p.frameNo = f
	p.Progress:SetWidth(math.max(1, p.Image:GetWidth() * p.elapsed / clip.seconds))
	if not clip.sheets then return end
	local n = clip.sheets[math.floor(f / 16) + 1]
	if n ~= p.sheet then
		local path = File(n)
		if not path or p.Film:SetTexture(path) == false then P.Stop(p) return end
		p.sheet = n
	end
	local x, y = f % 4 * clip.w, math.floor(f % 16 / 4) * clip.h
	p.Film:SetTexCoord((x + 0.5) / clip.tw, (x + clip.w - 0.5) / clip.tw,
		(y + 0.5) / clip.th, (y + clip.h - 0.5) / clip.th)
	p.Film:Show()
end

function P.Toggle(p)
	if p.playing then P.Stop(p) return end
	local clip = p.image and p.image.clip
	if not clip or clip.seconds <= 0 then return end
	p.playing, p.elapsed = clip, 0
	p.checkAudio = clip.sound and clip.seconds > 0.35
	local file = File(clip.sound)
	if file then
		local _, handle = PlaySoundFile(file .. ".wav", "Master")
		p.handle = handle
	end
	p.Play:SetText("Stop")
	p.Progress:Show()
	p.Clock:SetScript("OnUpdate", Step)
	Step(p.Clock, 0)
end

function P.Create(p, loop, action)
	p.loop = loop
	p.Play = ns.UI.Button(p, "Play", 90, action or function() P.Toggle(p) end)
	p.Play:Hide()
	p.Clock = CreateFrame("Frame", nil, p)
	p.Clock:SetAllPoints()
	p.Clock.host = p
	p.Film = p:CreateTexture(nil, "ARTWORK", nil, 1)
	p.Film:SetAllPoints(p.Image)
	p.Film:Hide()
	p.Progress = p:CreateTexture(nil, "OVERLAY")
	p.Progress:SetColorTexture(0.3, 0.84, 0.95, 1)
	p.Progress:SetPoint("TOPLEFT", p.Image, "BOTTOMLEFT", 0, -2)
	p.Progress:SetHeight(3)
	p.Progress:Hide()
end
