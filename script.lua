-- KvG Menu v3.2 - PC/Laptop & HP (Mobile) Compatible
-- AutoShoot (OP) + AutoKnife (auto-equip + tebas) + Aimbot (redirect klik/tap manual, OP)
-- Fixes:
-- 1. Live module recovery via require() + getgc(true) (fix executor VM terpisah di HP/PC).
-- 2. Auto-detect ViewportPoint vs ScreenPoint (GuiInset) + snap kamera tepat saat tembak di shiftlock/first-person.
-- 3. Sampling ketat di dalam hitbox asli (hindari corner kosong 0.42) + prioritas UpperTorso/Torso + micro velocity lead.
-- 4. UI & kontrol ramah HP (mobile) & PC: posisi pill aman dari joystick kiri, tombol Close [X], toggle target Body/Head,
--    dan fallback touch/firesignal tombol Fire mobile jika VIM tidak didukung.

if not game:IsLoaded() then
	game.Loaded:Wait()
end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local lp = Players.LocalPlayer or Players.PlayerAdded:Wait()
local genv = (getgenv and getgenv()) or _G

local IS_MOBILE = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

for _, name in ipairs({ "KvG_Menu", "KvG_AutoShoot", "KvG_AutoKnife", "KvG_Aimbot", "KvG_Shared" }) do
	if genv[name] then
		pcall(function()
			if genv[name].Destroy then genv[name].Destroy() end
		end)
		genv[name] = nil
	end
end

local function findPath(root, timeout, ...)
	local cur = root
	for i = 1, select("#", ...) do
		if not cur then return nil end
		local seg = select(i, ...)
		cur = cur:FindFirstChild(seg) or cur:WaitForChild(seg, timeout or 5)
	end
	return cur
end

local function req(inst)
	if not inst then return nil end
	local ok, m = pcall(require, inst)
	return ok and m or nil
end

local function fnSource(fn)
	if type(fn) ~= "function" then return "" end
	if type(debug) == "table" and type(debug.info) == "function" then
		local ok, src = pcall(debug.info, fn, "s")
		if ok and type(src) == "string" then return src end
	end
	local gi = getinfo or (type(debug) == "table" and debug.getinfo)
	if type(gi) == "function" then
		local ok, info = pcall(gi, fn)
		if ok and type(info) == "table" and type(info.source) == "string" then return info.source end
	end
	return ""
end

local function detectScreenPointMode(fn)
	local gc = getconstants or (type(debug) == "table" and debug.getconstants)
	if type(gc) ~= "function" or type(fn) ~= "function" then return false end
	local foundScreen, foundViewport = false, false
	local function scan(f, depth)
		if depth > 2 or type(f) ~= "function" then return end
		local ok, consts = pcall(gc, f)
		if ok and type(consts) == "table" then
			for _, c in pairs(consts) do
				if c == "ScreenPointToRay" then foundScreen = true end
				if c == "ViewportPointToRay" then foundViewport = true end
			end
		end
		local gu = getupvalues or (type(debug) == "table" and debug.getupvalues)
		if type(gu) == "function" then
			local okU, ups = pcall(gu, f)
			if okU and type(ups) == "table" then
				for _, u in pairs(ups) do
					if type(u) == "function" then scan(u, depth + 1) end
				end
			end
		end
	end
	scan(fn, 0)
	if foundScreen and not foundViewport then return true end
	return false
end

-- Cari modul sistem game baik lewat require() maupun live table di getgc(true)
local function resolveSystemModule(modInst, keyword, requiredKeys)
	local reqMod = req(modInst)
	local reqValid = type(reqMod) == "table"
	if reqValid then
		for _, k in ipairs(requiredKeys) do
			if reqMod[k] == nil then reqValid = false; break end
		end
	end

	-- Jika require() sudah mengembalikan state hidup (mis. get() tidak nil), langsung pakai
	if reqValid and type(reqMod.get) == "function" then
		local okG, st = pcall(reqMod.get)
		if okG and type(st) == "table" and next(st) ~= nil then
			return reqMod, "REQ"
		end
	end

	-- Cari live table di GC jika executor mengisolasi require()
	if type(getgc) == "function" then
		local bestGC, fallbackGC
		pcall(function()
			for _, t in ipairs(getgc(true)) do
				if type(t) == "table" and t ~= reqMod then
					local hasKeys = true
					for _, k in ipairs(requiredKeys) do
						if rawget(t, k) == nil then hasKeys = false; break end
					end
					if hasKeys then
						local primaryFn = rawget(t, "primary") or rawget(t, requiredKeys[1])
						local src = fnSource(primaryFn)
						if src:find(keyword, 1, true) then
							bestGC = t
							break
						elseif not fallbackGC and type(t.get) == "function" then
							local okG, st = pcall(t.get)
							if okG and type(st) == "table" and (st.equipped ~= nil or st.nextAttackAt ~= nil) then
								fallbackGC = t
							end
						end
					end
				end
			end
		end)
		if bestGC then return bestGC, "GC" end
		if fallbackGC then return fallbackGC, "GC" end
	end

	if reqValid then return reqMod, "REQ" end
	return nil, "NONE"
end

----------------------------------------------------------------------------------------
-- SHARED: snapshot pertandingan + flag internalFire + visibility sampling akurat
----------------------------------------------------------------------------------------
local Shared = {}
genv.KvG_Shared = Shared
Shared.internalFire = false
Shared.useScreenPoint = false -- otomatis di-update jika GunSys memakai ScreenPointToRay

local MatchState = req(findPath(RS, 5, "Client", "Systems", "Matches", "MatchState"))
local WeaponRaycast = req(findPath(RS, 5, "Shared", "Util", "WeaponRaycast"))
local hasCustomRaycast = WeaponRaycast ~= nil and type(WeaponRaycast.cast) == "function" and type(WeaponRaycast.parameters) == "function"

if not (MatchState and type(MatchState.get) == "function") then
	warn("KvG: MatchState require gagal/kosong, memakai fallback scanGC()")
end
if not hasCustomRaycast then
	warn("KvG: WeaponRaycast require gagal/kosong, memakai fallback workspace:Raycast()")
end

function Shared.WorldToAimPoint(cam, worldPos)
	if Shared.useScreenPoint then
		return cam:WorldToScreenPoint(worldPos)
	end
	return cam:WorldToViewportPoint(worldPos)
end

function Shared.CenterAimPoint(cam)
	local vp = cam.ViewportSize / 2
	if Shared.useScreenPoint then
		local ok, inset = pcall(GuiService.GetGuiInset, GuiService)
		if ok and typeof(inset) == "Vector2" then
			return Vector2.new(vp.X, vp.Y - inset.Y * 0.5)
		end
	end
	return vp
end

do
	local cachedByUser, cachedAt = nil, -math.huge
	local GC_RESCAN_INTERVAL = 1.0

	local function scanGC()
		if type(getgc) ~= "function" then return nil end
		local found
		pcall(function()
			for _, t in ipairs(getgc(true)) do
				if type(t) == "table" then
					local parts = rawget(t, "participants")
					if type(parts) == "table" then
						for _, pt in pairs(parts) do
							if type(pt) == "table" and rawget(pt, "userId") == lp.UserId then
								found = t
								break
							end
						end
					end
				end
				if found then break end
			end
		end)
		return found
	end

	function Shared.GetParticipants()
		if MatchState and type(MatchState.get) == "function" then
			local okReq, s = pcall(MatchState.get)
			if okReq and type(s) == "table" and type(s.participants) == "table" then
				for _, pt in pairs(s.participants) do
					if type(pt) == "table" and pt.userId == lp.UserId then
						local byUser = {}
						for _, p2 in pairs(s.participants) do
							if type(p2) == "table" and p2.userId ~= nil then byUser[p2.userId] = p2 end
						end
						cachedByUser, cachedAt = byUser, os.clock()
						return byUser
					end
				end
			end
		end
		local now = os.clock()
		if not cachedByUser or (now - cachedAt) >= GC_RESCAN_INTERVAL then
			local snap = scanGC()
			cachedAt = now
			if snap then
				local byUser = {}
				for _, pt in pairs(snap.participants) do
					if type(pt) == "table" and pt.userId ~= nil then byUser[pt.userId] = pt end
				end
				cachedByUser = byUser
			else
				cachedByUser = nil
			end
		end
		return cachedByUser
	end
end

function Shared.IsAlive(char)
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	return hum ~= nil and hum.Health > 0
end

function Shared.ClearLine(origin, pos, enemyChar, myChar)
	local dir = pos - origin
	if dir.Magnitude < 0.01 then return false end
	local rayDir = dir + dir.Unit * 2
	if hasCustomRaycast then
		local hit = WeaponRaycast.cast(origin, rayDir, WeaponRaycast.parameters(myChar), true)
		return hit ~= nil and hit.Instance ~= nil and hit.Instance:IsDescendantOf(enemyChar)
	end

	local ignore = {}
	if myChar then table.insert(ignore, myChar) end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true

	for _ = 1, 6 do
		params.FilterDescendantsInstances = ignore
		local hit = workspace:Raycast(origin, rayDir, params)
		if not hit or not hit.Instance then return false end
		if hit.Instance:IsDescendantOf(enemyChar) then return true end
		if hit.Instance.CanCollide == false and hit.Instance.Transparency >= 0.85 then
			table.insert(ignore, hit.Instance)
		else
			return false
		end
	end
	return false
end

-- Sampling ketat di dalam mesh asli agar tidak meleset ke tepi bounding-box kosong
local SAMPLE_FRACTIONS = {
	Vector3.new(0, 0, 0),
	Vector3.new(0, 0.20, 0), Vector3.new(0, -0.20, 0),
	Vector3.new(0.20, 0, 0), Vector3.new(-0.20, 0, 0),
	Vector3.new(0.26, 0.24, 0), Vector3.new(-0.26, 0.24, 0),
	Vector3.new(0.26, -0.24, 0), Vector3.new(-0.26, -0.24, 0),
}

function Shared.PredictOffset(part)
	local ok, vel = pcall(function() return part.AssemblyLinearVelocity end)
	if not ok or typeof(vel) ~= "Vector3" then return Vector3.new() end
	local flatVel = Vector3.new(vel.X, vel.Y * 0.35, vel.Z)
	if flatVel.Magnitude < 1.5 then return Vector3.new() end
	local lead = flatVel * 0.035
	if lead.Magnitude > 1.25 then
		lead = lead.Unit * 1.25
	end
	return lead
end

function Shared.FindVisiblePart(cam, myChar, enemyChar, range, partNames, weights, fromPivot)
	local origin = fromPivot and myChar:GetPivot().Position or cam.CFrame.Position
	local pivot = myChar:GetPivot().Position
	local candidates, totalWeight = {}, 0
	for _, name in ipairs(partNames) do
		local part = enemyChar:FindFirstChild(name)
		if part and part:IsA("BasePart") then
			if (part.Position - pivot).Magnitude <= range then
				local size = part.Size
				local cf = part.CFrame
				local bestScreen, bestWorld, bestLocal
				for _, frac in ipairs(SAMPLE_FRACTIONS) do
					local localOffset = Vector3.new(frac.X * size.X, frac.Y * size.Y, frac.Z * size.Z)
					local samplePos = cf:PointToWorldSpace(localOffset)
					local v, onScreen = Shared.WorldToAimPoint(cam, samplePos)
					local visible = (fromPivot or (onScreen and v.Z > 0)) and Shared.ClearLine(origin, samplePos, enemyChar, myChar)
					if visible then
						bestScreen = Vector2.new(v.X, v.Y)
						bestWorld = samplePos
						bestLocal = localOffset
						break
					end
				end
				if bestScreen then
					local w = weights[name] or 1
					if w > 0 then
						totalWeight += w
						table.insert(candidates, {
							part = part,
							screen = bestScreen,
							world = bestWorld,
							localOffset = bestLocal,
							weight = w,
						})
					end
				end
			end
		end
	end
	if #candidates == 0 or totalWeight <= 0 then return nil end
	local r = math.random() * totalWeight
	for _, c in ipairs(candidates) do
		r -= c.weight
		if r <= 0 then return c.part, c.screen, c.world, c.localOffset end
	end
	local last = candidates[#candidates]
	return last.part, last.screen, last.world, last.localOffset
end

function Shared.CallAsInternal(fn, ...)
	Shared.internalFire = true
	local ok, err = pcall(fn, ...)
	Shared.internalFire = false
	if not ok then error(err, 0) end
end

local buildErrors = {}
local function safeBuild(label, builder)
	local ok, result = pcall(builder)
	if ok then return result end
	local msg = label .. ": " .. tostring(result)
	table.insert(buildErrors, msg)
	warn("KvG: gagal membuat " .. msg)
	return nil
end

----------------------------------------------------------------------------------------
-- ENGINE: AUTOSHOOT (PC & HP Compatible)
----------------------------------------------------------------------------------------
local AutoShoot = safeBuild("AutoShoot", function()
	local CFG = {
		START_ENABLED = true,
		FALLBACK_RANGE = 300,
		AIM_PARTS = { "UpperTorso", "Torso", "HumanoidRootPart", "Head" },
		AIM_PART_WEIGHTS = { UpperTorso = 5, Torso = 5, HumanoidRootPart = 3, Head = 1 },
		TOGGLE_KEY = Enum.KeyCode.K,
		SHIFTLOCK_CAMERA_AIM = true,
		HIT_CHANCE_PERCENT = 100,
		MISS_OFFSET_STUDS = 1.5,
		HEAD_ONLY = false,
	}
	local AIM_BIND_NAME = "KvGAutoShootAim"

	local gunInst = findPath(RS, 5, "Client", "Systems", "Gun")
	local GunSys, gunSource = resolveSystemModule(gunInst, "Gun", { "get", "primary" })
	local WeaponCodec = req(findPath(RS, 5, "Shared", "Util", "WeaponCodec"))
	local ShiftlockStates = req(findPath(RS, 3, "Client", "Systems", "Shiftlock", "ShiftlockStates"))
	assert(GunSys and type(GunSys.primary) == "function", "Systems.Gun tidak ditemukan (cek game/executor)")

	if detectScreenPointMode(GunSys.primary) then
		Shared.useScreenPoint = true
	end

	local okVIM, VIM = pcall(function() return game:GetService("VirtualInputManager") end)
	if not okVIM then VIM = nil end
	local lastFallbackFireAt = -math.huge

	local function fallbackGunTool(char)
		local tool = char and char:FindFirstChildOfClass("Tool")
		if not tool then return nil end
		local attr = tool:GetAttribute("CombatDefinition")
		if typeof(attr) ~= "string" then
			-- Jika codec tidak tersedia di executor, anggap tool yang bukan pisau sebagai gun saat CanUse true
			return not (WeaponCodec and WeaponCodec.decode) and tool or nil
		end
		if WeaponCodec and WeaponCodec.decode then
			local ok, decoded = pcall(WeaponCodec.decode, attr)
			if ok and type(decoded) == "table" and decoded.kind == "Gun" then return tool end
			return nil
		end
		return tool
	end

	-- Fallback klik PC maupun tap tombol Fire di HP
	local cachedMobileBtn = nil
	local function findMobileFireButton()
		if cachedMobileBtn and cachedMobileBtn.Parent and cachedMobileBtn.Visible then
			return cachedMobileBtn
		end
		local pg = lp:FindFirstChildOfClass("PlayerGui")
		if not pg then return nil end
		for _, d in ipairs(pg:GetDescendants()) do
			if d:IsA("GuiButton") and d.Visible then
				local n = d.Name:lower()
				if n:find("fire", 1, true) or n:find("shoot", 1, true) or n:find("attack", 1, true) then
					cachedMobileBtn = d
					return d
				end
			end
		end
		return nil
	end

	local function triggerFallbackFire(pos)
		if IS_MOBILE and type(firesignal) == "function" then
			local btn = findMobileFireButton()
			if btn then
				pcall(firesignal, btn.MouseButton1Down)
				pcall(firesignal, btn.Activated)
				pcall(firesignal, btn.MouseButton1Up)
				return
			end
		end
		if VIM and not IS_MOBILE then
			pcall(function() VIM:SendMouseMoveEvent(pos.X, pos.Y, game) end)
			VIM:SendMouseButtonEvent(pos.X, pos.Y, 0, true, game, 0)
			VIM:SendMouseButtonEvent(pos.X, pos.Y, 0, false, game, 0)
		end
	end

	local rangeCache = setmetatable({}, { __mode = "k" })
	local function weaponRange(tool)
		local cached = rangeCache[tool]
		if cached then return cached end
		local range = CFG.FALLBACK_RANGE
		local attr = tool:GetAttribute("CombatDefinition")
		if typeof(attr) == "string" and WeaponCodec and WeaponCodec.decode then
			local ok, def = pcall(WeaponCodec.decode, attr)
			if ok and type(def) == "table" and type(def.primary) == "table" and type(def.primary.range) == "number" then
				range = def.primary.range
			end
		end
		rangeCache[tool] = range
		return range
	end

	local function isLockedCameraAim(cam)
		if ShiftlockStates and ShiftlockStates.States and ShiftlockStates.States.IsInShiftlock then
			local ok, v = pcall(ShiftlockStates.States.IsInShiftlock)
			if ok and v == true then return true end
		end
		if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter then
			return true
		end
		if cam and (cam.Focus.Position - cam.CFrame.Position).Magnitude < 1.5 then
			return true
		end
		return false
	end

	local lastStatus = "idle"
	local fireMode = gunSource
	local fireCount, hitShots, missShots = 0, 0, 0
	local lastTeam = nil
	local aimPart, aimLocalOffset, aimWorldOffset = nil, Vector3.new(), Vector3.new()
	local pendingRoll, pendingOffset = nil, Vector3.new()
	local FALLBACK_FIRE_INTERVAL = 0.28

	local function step()
		aimPart = nil
		local char = lp.Character
		if not Shared.IsAlive(char) then lastStatus = "local character dead"; return end

		local gunState
		if type(GunSys.get) == "function" then
			local okG, st = pcall(GunSys.get)
			if okG and type(st) == "table" then gunState = st end
		end

		local tool = gunState and gunState.equipped
		local fallback = fallbackGunTool(char)
		local hasGunState = tool ~= nil and (fallback == nil or tool == fallback)
		if not tool then tool = fallback end
		if not tool then lastStatus = "no gun equipped"; return end
		if tool:GetAttribute("CanUse") == false then lastStatus = "weapon not usable (CanUse false)"; return end

		-- Prioritaskan GunSys.primary langsung (bekerja di PC & HP meski GunSys.get() kosong)
		local canDirectSys = type(GunSys.primary) == "function"
		fireMode = canDirectSys and ("SYS/" .. gunSource) or (IS_MOBILE and "TOUCH" or "VIM")

		if hasGunState then
			if gunState.nextAttackAt and workspace:GetServerTimeNow() < gunState.nextAttackAt then
				lastStatus = "cooldown"
				return
			end
		else
			if os.clock() - lastFallbackFireAt < FALLBACK_FIRE_INTERVAL then
				lastStatus = "cooldown"
				return
			end
		end

		local byUser = Shared.GetParticipants()
		if not byUser then lastStatus = "no match snapshot (not in a match)"; return end
		local me = byUser[lp.UserId]
		if not me then lastStatus = "local player not in match participants"; return end
		if me.alive ~= true then lastStatus = "local player eliminated"; return end
		if me.teamId == nil then lastStatus = "own teamId missing in snapshot"; return end
		lastTeam = tostring(me.teamId)

		local cam = workspace.CurrentCamera
		if not cam then lastStatus = "no camera"; return end

		local range = weaponRange(tool)
		local center = Shared.CenterAimPoint(cam)
		local partsList = CFG.HEAD_ONLY and { "Head" } or CFG.AIM_PARTS
		local best, bestDist

		for _, p in ipairs(Players:GetPlayers()) do
			local pt = byUser[p.UserId]
			if p ~= lp and pt and pt.alive == true and pt.connected ~= false and pt.teamId ~= nil and pt.teamId ~= me.teamId then
				local ec = p.Character
				if Shared.IsAlive(ec) then
					local part, screen, worldPos, localOffset = Shared.FindVisiblePart(cam, char, ec, range, partsList, CFG.AIM_PART_WEIGHTS, false)
					if part then
						local d = (screen - center).Magnitude
						if not bestDist or d < bestDist then
							best, bestDist = {
								player = p,
								char = ec,
								part = part,
								screen = screen,
								worldPos = worldPos,
								localOffset = localOffset,
							}, d
						end
					end
				end
			end
		end

		if not best then lastStatus = "no visible enemy"; pendingRoll = nil; return end

		if pendingRoll == nil then
			pendingRoll = math.random(1, 100) <= CFG.HIT_CHANCE_PERCENT
			if pendingRoll then
				pendingOffset = Vector3.new()
			else
				local ang = math.random() * math.pi * 2
				local mag = CFG.MISS_OFFSET_STUDS * (0.5 + math.random() * 0.5)
				pendingOffset = cam.CFrame.RightVector * math.cos(ang) * mag + cam.CFrame.UpVector * math.sin(ang) * mag
			end
		end

		local leadOffset = pendingRoll and Shared.PredictOffset(best.part) or Vector3.new()
		local aimWorldPos = best.worldPos + leadOffset + pendingOffset

		local function fire(screenPos)
			if not hasGunState then
				lastFallbackFireAt = os.clock()
			end
			if canDirectSys then
				Shared.CallAsInternal(GunSys.primary, screenPos)
			else
				Shared.internalFire = true
				triggerFallbackFire(screenPos)
				Shared.internalFire = false
			end
		end

		if isLockedCameraAim(cam) then
			if CFG.SHIFTLOCK_CAMERA_AIM then
				aimPart = best.part
				aimLocalOffset = best.localOffset
				aimWorldOffset = leadOffset + pendingOffset
			end
			local desired = aimWorldPos - cam.CFrame.Position
			if desired.Magnitude < 0.01 then lastStatus = "target too close"; return end
			-- Snap kamera tepat di frame tembak agar ray center tidak tertahan oleh CameraModule
			cam.CFrame = CFrame.lookAt(cam.CFrame.Position, aimWorldPos)
			fire(center)
		else
			local v, onScreen = Shared.WorldToAimPoint(cam, aimWorldPos)
			if not onScreen or v.Z <= 0 then lastStatus = "target offscreen"; return end
			fire(Vector2.new(v.X, v.Y))
		end

		fireCount += 1
		if pendingRoll then
			hitShots += 1
			lastStatus = "fired at " .. best.player.Name
		else
			missShots += 1
			lastStatus = "fired (sengaja meleset) near " .. best.player.Name
		end
		pendingRoll = nil
	end

	local function renderAim()
		local part = aimPart
		if not part or not part.Parent then return end
		local cam = workspace.CurrentCamera
		if not cam then return end
		local targetPoint = part.CFrame:PointToWorldSpace(aimLocalOffset) + aimWorldOffset
		cam.CFrame = CFrame.lookAt(cam.CFrame.Position, targetPoint)
	end

	local conn, keyConn
	local enabled = false
	local M = {}
	function M.Enable()
		if conn then return end
		enabled = true
		conn = RunService.Heartbeat:Connect(function()
			local ok, err = pcall(step)
			if not ok then lastStatus = "error: " .. tostring(err); aimPart = nil end
		end)
		RunService:BindToRenderStep(AIM_BIND_NAME, Enum.RenderPriority.Camera.Value + 1, renderAim)
	end
	function M.Disable()
		enabled = false
		if conn then conn:Disconnect(); conn = nil end
		pcall(RunService.UnbindFromRenderStep, RunService, AIM_BIND_NAME)
		aimPart = nil
		pendingRoll = nil
		lastStatus = "disabled"
	end
	function M.Toggle() if enabled then M.Disable() else M.Enable() end end
	function M.Status()
		return {
			enabled = enabled,
			status = lastStatus,
			mode = fireMode,
			shots = fireCount,
			hits = hitShots,
			misses = missShots,
			team = lastTeam,
			hitChance = CFG.HIT_CHANCE_PERCENT,
			headOnly = CFG.HEAD_ONLY,
		}
	end
	function M.GetHitChance() return CFG.HIT_CHANCE_PERCENT end
	function M.SetHitChance(n)
		n = math.clamp(math.floor(n + 0.5), 0, 100)
		CFG.HIT_CHANCE_PERCENT = n
		return n
	end
	function M.ToggleHeadOnly()
		CFG.HEAD_ONLY = not CFG.HEAD_ONLY
		return CFG.HEAD_ONLY
	end
	function M.Destroy()
		M.Disable()
		if keyConn then keyConn:Disconnect(); keyConn = nil end
		if genv.KvG_AutoShoot == M then genv.KvG_AutoShoot = nil end
	end
	if CFG.TOGGLE_KEY and UserInputService.KeyboardEnabled then
		keyConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if not gameProcessed and input.KeyCode == CFG.TOGGLE_KEY then M.Toggle() end
		end)
	end
	if CFG.START_ENABLED then M.Enable() else M.Disable() end
	return M
end)
if AutoShoot then genv.KvG_AutoShoot = AutoShoot end

----------------------------------------------------------------------------------------
-- ENGINE: AUTOKNIFE (PC & HP Compatible)
----------------------------------------------------------------------------------------
local AutoKnife = safeBuild("AutoKnife", function()
	local CFG = {
		START_ENABLED = true,
		TOGGLE_KEY = Enum.KeyCode.J,
		AIM_PARTS = { "UpperTorso", "Torso", "HumanoidRootPart", "Head" },
		AIM_PART_WEIGHTS = { UpperTorso = 3, Torso = 3, HumanoidRootPart = 2, Head = 1 },
		FALLBACK_MELEE_RANGE = 6.5,
		FALLBACK_MELEE_WIDTH = 2.8,
		AUTO_EQUIP = true,
		AUTO_EQUIP_RANGE = 12,
	}

	local knifeInst = findPath(RS, 5, "Client", "Systems", "Knife")
	local KnifeSys = resolveSystemModule(knifeInst, "Knife", { "get", "primary" })
	local WeaponCodec = req(findPath(RS, 5, "Shared", "Util", "WeaponCodec"))
	assert(KnifeSys and type(KnifeSys.primary) == "function", "Systems.Knife tidak ditemukan (cek game/executor)")

	local defCache = setmetatable({}, { __mode = "k" })
	local function weaponDef(tool)
		local cached = defCache[tool]
		if cached then return cached end
		local def = { meleeRange = CFG.FALLBACK_MELEE_RANGE, meleeWidth = CFG.FALLBACK_MELEE_WIDTH }
		local attr = tool:GetAttribute("CombatDefinition")
		if typeof(attr) == "string" and WeaponCodec and WeaponCodec.decode then
			local ok, decoded = pcall(WeaponCodec.decode, attr)
			if ok and type(decoded) == "table" and type(decoded.primary) == "table" then
				if type(decoded.primary.range) == "number" then def.meleeRange = decoded.primary.range end
				if type(decoded.primary.meleeWidth) == "number" then def.meleeWidth = decoded.primary.meleeWidth end
			end
		end
		defCache[tool] = def
		return def
	end

	local function isKnifeTool(tool)
		local attr = tool:GetAttribute("CombatDefinition")
		if typeof(attr) == "string" and WeaponCodec and WeaponCodec.decode then
			local ok, decoded = pcall(WeaponCodec.decode, attr)
			if ok and type(decoded) == "table" then
				return decoded.kind == "Knife"
			end
		end
		local n = tool.Name:lower()
		return n:find("knife", 1, true) ~= nil or n:find("blade", 1, true) ~= nil or n:find("dagger", 1, true) ~= nil
	end

	local function backpackKnife()
		local backpack = lp:FindFirstChildOfClass("Backpack")
		if not backpack then return nil end
		for _, tool in ipairs(backpack:GetChildren()) do
			if tool:IsA("Tool") and isKnifeTool(tool) then return tool end
		end
		return nil
	end

	local function inMeleeArc(myChar, targetPos, def)
		local hrp = myChar:FindFirstChild("HumanoidRootPart")
		if not (hrp and hrp:IsA("BasePart")) then return false end
		if (hrp.Position - targetPos).Magnitude > def.meleeRange then return false end
		local local_ = hrp.CFrame:PointToObjectSpace(targetPos)
		if local_.Z > 1.2 then return false end
		return math.abs(local_.X) <= def.meleeWidth + 0.6
	end

	local function currentTool(state)
		local char = lp.Character
		local tool = state and state.equipped
		if not tool then
			tool = char and char:FindFirstChildOfClass("Tool")
			if tool and not isKnifeTool(tool) then tool = nil end
		end
		return tool
	end

	local function nearestEnemyDist(char, byUser, me)
		local hrp = char:FindFirstChild("HumanoidRootPart")
		if not hrp then return nil end
		local best
		for _, p in ipairs(Players:GetPlayers()) do
			local pt = byUser[p.UserId]
			if p ~= lp and pt and pt.alive == true and pt.connected ~= false and pt.teamId ~= nil and pt.teamId ~= me.teamId then
				local ec = p.Character
				if Shared.IsAlive(ec) then
					local ehrp = ec:FindFirstChild("HumanoidRootPart")
					if ehrp then
						local d = (ehrp.Position - hrp.Position).Magnitude
						if not best or d < best then best = d end
					end
				end
			end
		end
		return best
	end

	local function findBest(cam, char, byUser, me, maxRange)
		local best, bestWorld, bestDist
		local hrp = char:FindFirstChild("HumanoidRootPart")
		if not hrp then return nil end
		for _, p in ipairs(Players:GetPlayers()) do
			local pt = byUser[p.UserId]
			if p ~= lp and pt and pt.alive == true and pt.connected ~= false and pt.teamId ~= nil and pt.teamId ~= me.teamId then
				local ec = p.Character
				if Shared.IsAlive(ec) then
					local part, _, worldPos = Shared.FindVisiblePart(cam, char, ec, maxRange, CFG.AIM_PARTS, CFG.AIM_PART_WEIGHTS, true)
					if part and worldPos then
						local d = (worldPos - hrp.Position).Magnitude
						if not bestDist or d < bestDist then best, bestWorld, bestDist = p, worldPos, d end
					end
				end
			end
		end
		return best, bestWorld, bestDist
	end

	local lastStatus = "idle"
	local meleeCount, autoEquipCount = 0, 0
	local lastTeam = nil

	local function step()
		local char = lp.Character
		if not Shared.IsAlive(char) then lastStatus = "local character dead"; return end
		local state
		if type(KnifeSys.get) == "function" then
			local okG, st = pcall(KnifeSys.get)
			if okG and type(st) == "table" then state = st end
		end
		local tool = currentTool(state)

		local byUser = Shared.GetParticipants()
		if not byUser then lastStatus = "no match snapshot (not in a match)"; return end
		local me = byUser[lp.UserId]
		if not me then lastStatus = "local player not in match participants"; return end
		if me.alive ~= true then lastStatus = "local player eliminated"; return end
		if me.teamId == nil then lastStatus = "own teamId missing in snapshot"; return end
		lastTeam = tostring(me.teamId)

		if not tool and CFG.AUTO_EQUIP then
			local dist = nearestEnemyDist(char, byUser, me)
			if dist and dist <= CFG.AUTO_EQUIP_RANGE then
				local knife = backpackKnife()
				local hum = char:FindFirstChildOfClass("Humanoid")
				if knife and hum then
					local ok = pcall(function() hum:EquipTool(knife) end)
					if ok then
						autoEquipCount += 1
						lastStatus = "auto-equip pisau (musuh " .. string.format("%.1f", dist) .. " studs)"
					else
						lastStatus = "auto-equip gagal"
					end
				end
			else
				lastStatus = "no knife equipped"
			end
			return
		end
		if not tool then lastStatus = "no knife equipped"; return end
		if tool:GetAttribute("CanUse") == false then lastStatus = "knife not usable (CanUse false)"; return end
		local def = weaponDef(tool)
		local cam = workspace.CurrentCamera
		if not cam then lastStatus = "no camera"; return end

		local best, bestWorld = findBest(cam, char, byUser, me, def.meleeRange)
		if not best then lastStatus = "no visible enemy in melee range"; return end

		if inMeleeArc(char, bestWorld, def) then
			local v, onScreen = Shared.WorldToAimPoint(cam, bestWorld)
			local targetScreen = (onScreen and v.Z > 0) and Vector2.new(v.X, v.Y) or Shared.CenterAimPoint(cam)
			Shared.CallAsInternal(KnifeSys.primary, targetScreen)
			meleeCount += 1
			lastStatus = "stabbed " .. best.Name
		else
			lastStatus = "enemy visible but outside stab arc"
		end
	end

	local conn, keyConn
	local enabled = false
	local M = {}
	function M.Enable()
		if conn then return end
		enabled = true
		conn = RunService.Heartbeat:Connect(function()
			local ok, err = pcall(step)
			if not ok then lastStatus = "error: " .. tostring(err) end
		end)
	end
	function M.Disable()
		enabled = false
		if conn then conn:Disconnect(); conn = nil end
		lastStatus = "disabled"
	end
	function M.Toggle() if enabled then M.Disable() else M.Enable() end end
	function M.Status()
		return { enabled = enabled, status = lastStatus, melee = meleeCount, autoEquip = autoEquipCount, team = lastTeam }
	end
	function M.Destroy()
		M.Disable()
		if keyConn then keyConn:Disconnect(); keyConn = nil end
		if genv.KvG_AutoKnife == M then genv.KvG_AutoKnife = nil end
	end
	if CFG.TOGGLE_KEY and UserInputService.KeyboardEnabled then
		keyConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if not gameProcessed and input.KeyCode == CFG.TOGGLE_KEY then M.Toggle() end
		end)
	end
	if CFG.START_ENABLED then M.Enable() else M.Disable() end
	return M
end)
if AutoKnife then genv.KvG_AutoKnife = AutoKnife end

----------------------------------------------------------------------------------------
-- ENGINE: AIMBOT (Redirect klik PC & tap tombol tembak HP)
----------------------------------------------------------------------------------------
local Aimbot = safeBuild("Aimbot", function()
	local CFG = {
		START_ENABLED = true,
		TOGGLE_KEY = Enum.KeyCode.L,
		AIM_PARTS = { "UpperTorso", "Torso", "HumanoidRootPart", "Head" },
		AIM_PART_WEIGHTS = { UpperTorso = 5, Torso = 5, HumanoidRootPart = 3, Head = 1 },
		FALLBACK_RANGE = 300,
		HIT_CHANCE_PERCENT = 100,
		MISS_OFFSET_STUDS = 1.5,
		HEAD_ONLY = false,
	}

	local hookOk = type(hookfunction) == "function" and type(newcclosure) == "function"

	local gunInst = findPath(RS, 5, "Client", "Systems", "Gun")
	local GunSys, gunSource = resolveSystemModule(gunInst, "Gun", { "get", "primary" })
	local WeaponCodec = req(findPath(RS, 5, "Shared", "Util", "WeaponCodec"))
	local ShiftlockStates = req(findPath(RS, 3, "Client", "Systems", "Shiftlock", "ShiftlockStates"))
	assert(GunSys and type(GunSys.primary) == "function", "Systems.Gun tidak ditemukan (cek game/executor)")

	local rangeCache = setmetatable({}, { __mode = "k" })
	local function weaponRange(tool)
		local cached = rangeCache[tool]
		if cached then return cached end
		local range = CFG.FALLBACK_RANGE
		local attr = tool:GetAttribute("CombatDefinition")
		if typeof(attr) == "string" and WeaponCodec and WeaponCodec.decode then
			local ok, def = pcall(WeaponCodec.decode, attr)
			if ok and type(def) == "table" and type(def.primary) == "table" and type(def.primary.range) == "number" then
				range = def.primary.range
			end
		end
		rangeCache[tool] = range
		return range
	end

	local function isLockedCameraAim(cam)
		if ShiftlockStates and ShiftlockStates.States and ShiftlockStates.States.IsInShiftlock then
			local ok, v = pcall(ShiftlockStates.States.IsInShiftlock)
			if ok and v == true then return true end
		end
		if UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter then
			return true
		end
		if cam and (cam.Focus.Position - cam.CFrame.Position).Magnitude < 1.5 then
			return true
		end
		return false
	end

	local lastStatus = "idle [" .. gunSource .. "] (belum tembak manual)"
	local hitShots, missShots = 0, 0

	local function computeRedirect(originalScreenPos)
		local char = lp.Character
		if not Shared.IsAlive(char) then return originalScreenPos end

		local tool
		if type(GunSys.get) == "function" then
			local okG, gs = pcall(GunSys.get)
			if okG and type(gs) == "table" then tool = gs.equipped end
		end
		if not tool then
			tool = char:FindFirstChildOfClass("Tool")
		end
		if not tool then return originalScreenPos end

		local byUser = Shared.GetParticipants()
		if not byUser then return originalScreenPos end
		local me = byUser[lp.UserId]
		if not (me and me.alive == true and me.teamId ~= nil) then return originalScreenPos end
		local cam = workspace.CurrentCamera
		if not cam then return originalScreenPos end

		local range = weaponRange(tool)
		local center = Shared.CenterAimPoint(cam)
		local partsList = CFG.HEAD_ONLY and { "Head" } or CFG.AIM_PARTS
		local best, bestPart, bestWorldPos, bestDist

		for _, p in ipairs(Players:GetPlayers()) do
			local pt = byUser[p.UserId]
			if p ~= lp and pt and pt.alive == true and pt.connected ~= false and pt.teamId ~= nil and pt.teamId ~= me.teamId then
				local ec = p.Character
				if Shared.IsAlive(ec) then
					local part, screen, worldPos = Shared.FindVisiblePart(cam, char, ec, range, partsList, CFG.AIM_PART_WEIGHTS, false)
					if part then
						local d = (screen - center).Magnitude
						if not bestDist or d < bestDist then
							best, bestPart, bestWorldPos, bestDist = p, part, worldPos, d
						end
					end
				end
			end
		end

		if not best then lastStatus = "tembak manual, tidak ada target valid"; return originalScreenPos end

		local isHit = math.random(1, 100) <= CFG.HIT_CHANCE_PERCENT
		local offset = Vector3.new()
		if not isHit then
			local ang = math.random() * math.pi * 2
			local mag = CFG.MISS_OFFSET_STUDS * (0.5 + math.random() * 0.5)
			offset = cam.CFrame.RightVector * math.cos(ang) * mag + cam.CFrame.UpVector * math.sin(ang) * mag
		end
		local leadOffset = isHit and Shared.PredictOffset(bestPart) or Vector3.new()
		local aimWorldPos = bestWorldPos + leadOffset + offset

		if isHit then hitShots += 1 else missShots += 1 end
		lastStatus = isHit and ("redirect ke " .. best.Name)
			or ("redirect, sengaja meleset dekat " .. best.Name)

		-- Di HP atau Shiftlock/First-Person, jika tombol fire mengirim titik tengah layar, arahkan kamera juga
		local isCenterShot = typeof(originalScreenPos) == "Vector2" and (originalScreenPos - center).Magnitude < 12
		if isLockedCameraAim(cam) or (IS_MOBILE and isCenterShot) then
			cam.CFrame = CFrame.lookAt(cam.CFrame.Position, aimWorldPos)
			return center
		end

		local v, onScreen = Shared.WorldToAimPoint(cam, aimWorldPos)
		if not onScreen or v.Z <= 0 then return originalScreenPos end
		return Vector2.new(v.X, v.Y)
	end

	local enabled = false
	local keyConn
	local hooked, originalFn = false, nil

	local function installHook()
		if hooked then return end
		originalFn = hookfunction(GunSys.primary, newcclosure(function(screenPos, ...)
			if Shared.internalFire then
				return originalFn(screenPos, ...)
			end
			local ok, result = pcall(computeRedirect, screenPos)
			local redirected = ok and result or screenPos
			if not ok then lastStatus = "error saat redirect: " .. tostring(result) end
			return originalFn(redirected, ...)
		end))
		hooked = true
	end

	local function removeHook()
		if not hooked then return end
		if type(restorefunction) == "function" then
			pcall(restorefunction, GunSys.primary)
		else
			pcall(hookfunction, GunSys.primary, originalFn)
		end
		hooked, originalFn = false, nil
	end

	local M = {}
	function M.Enable()
		if enabled then return end
		if not hookOk then lastStatus = "executor tidak punya hookfunction/newcclosure"; return end
		enabled = true
		local ok, err = pcall(installHook)
		if not ok then
			enabled = false
			lastStatus = "gagal pasang hook: " .. tostring(err)
		end
	end
	function M.Disable()
		enabled = false
		removeHook()
	end
	function M.Toggle() if enabled then M.Disable() else M.Enable() end end
	function M.Status()
		return {
			enabled = enabled,
			status = lastStatus,
			hits = hitShots,
			misses = missShots,
			hitChance = CFG.HIT_CHANCE_PERCENT,
			headOnly = CFG.HEAD_ONLY,
		}
	end
	function M.GetHitChance() return CFG.HIT_CHANCE_PERCENT end
	function M.SetHitChance(n)
		n = math.clamp(math.floor(n + 0.5), 0, 100)
		CFG.HIT_CHANCE_PERCENT = n
		return n
	end
	function M.ToggleHeadOnly()
		CFG.HEAD_ONLY = not CFG.HEAD_ONLY
		return CFG.HEAD_ONLY
	end
	function M.Destroy()
		M.Disable()
		if keyConn then keyConn:Disconnect(); keyConn = nil end
		if genv.KvG_Aimbot == M then genv.KvG_Aimbot = nil end
	end
	if CFG.TOGGLE_KEY and UserInputService.KeyboardEnabled then
		keyConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if not gameProcessed and input.KeyCode == CFG.TOGGLE_KEY then M.Toggle() end
		end)
	end
	if CFG.START_ENABLED then M.Enable() else M.Disable() end
	return M
end)
if Aimbot then genv.KvG_Aimbot = Aimbot end

----------------------------------------------------------------------------------------
-- MENU UI (PC & HP / Mobile Friendly)
----------------------------------------------------------------------------------------
local okParent, parent = pcall(function() return gethui and gethui() end)
if not (okParent and parent) then
	local okCore, coreGui = pcall(function() return game:GetService("CoreGui") end)
	parent = (okCore and coreGui) or lp:WaitForChild("PlayerGui")
end

local gui = Instance.new("ScreenGui")
gui.Name = "KvGMenu"
gui.ResetOnSpawn = false
gui.DisplayOrder = 100
gui.IgnoreGuiInset = false
gui.Parent = parent

local pill = Instance.new("TextButton")
pill.Size = UDim2.fromOffset(48, 48)
-- Posisi aman di atas-kanan-tengah agar tidak bertabrakan dengan joystick kiri maupun tombol tembak kanan di HP
pill.Position = IS_MOBILE and UDim2.new(0.5, -24, 0, 8) or UDim2.new(0, 14, 0.5, -24)
pill.Text = "KvG"
pill.Font = Enum.Font.GothamBold
pill.TextSize = 14
pill.TextColor3 = Color3.new(1, 1, 1)
pill.BackgroundColor3 = Color3.fromRGB(35, 35, 42)
pill.BorderSizePixel = 0
pill.Active = true
pill.Parent = gui
Instance.new("UICorner", pill).CornerRadius = UDim.new(1, 0)

local panel = Instance.new("Frame")
panel.Size = UDim2.fromOffset(276, 268)
panel.AnchorPoint = Vector2.new(0.5, 0.5)
panel.Position = UDim2.new(0.5, 0, 0.5, 0)
panel.BackgroundColor3 = Color3.fromRGB(24, 24, 28)
panel.BorderSizePixel = 0
panel.Active = true
panel.Parent = gui
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 10)

local topHeader = Instance.new("Frame")
topHeader.Size = UDim2.new(1, -16, 0, 24)
topHeader.Position = UDim2.new(0, 8, 0, 6)
topHeader.BackgroundTransparency = 1
topHeader.Parent = panel

local titleLbl = Instance.new("TextLabel")
titleLbl.Size = UDim2.new(1, -30, 1, 0)
titleLbl.BackgroundTransparency = 1
titleLbl.Text = ("KvG v3.2 [%s]"):format(IS_MOBILE and "HP" or "PC")
titleLbl.Font = Enum.Font.GothamBold
titleLbl.TextSize = 12
titleLbl.TextColor3 = Color3.fromRGB(190, 200, 215)
titleLbl.TextXAlignment = Enum.TextXAlignment.Left
titleLbl.Parent = topHeader

local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.fromOffset(24, 24)
closeBtn.Position = UDim2.new(1, -24, 0, 0)
closeBtn.Text = "X"
closeBtn.Font = Enum.Font.GothamBold
closeBtn.TextSize = 12
closeBtn.TextColor3 = Color3.new(1, 1, 1)
closeBtn.BackgroundColor3 = Color3.fromRGB(140, 45, 45)
closeBtn.BorderSizePixel = 0
closeBtn.Parent = topHeader
Instance.new("UICorner", closeBtn).CornerRadius = UDim.new(0, 6)
closeBtn.Activated:Connect(function()
	panel.Visible = false
end)

local tabBar = Instance.new("Frame")
tabBar.Size = UDim2.new(1, -16, 0, 30)
tabBar.Position = UDim2.new(0, 8, 0, 34)
tabBar.BackgroundTransparency = 1
tabBar.Parent = panel

local function makeTabButton(text, posX)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(1 / 3, -4, 1, 0)
	b.Position = UDim2.new(posX, 2, 0, 0)
	b.Text = text
	b.Font = Enum.Font.GothamBold
	b.TextSize = 12
	b.TextColor3 = Color3.new(1, 1, 1)
	b.BackgroundColor3 = Color3.fromRGB(45, 45, 52)
	b.BorderSizePixel = 0
	b.Parent = tabBar
	Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
	return b
end
local tabShoot = makeTabButton("AutoShoot", 0)
local tabKnife = makeTabButton("AutoKnife", 1 / 3)
local tabAimbot = makeTabButton("Aimbot", 2 / 3)

local function makeHitChanceRow(parentFrame, yPos, engine)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, 28)
	row.Position = UDim2.new(0, 0, 0, yPos)
	row.BackgroundTransparency = 1
	row.Parent = parentFrame

	local minus = Instance.new("TextButton")
	minus.Size = UDim2.fromOffset(30, 28)
	minus.Text = "-5"
	minus.Font = Enum.Font.GothamBold
	minus.TextSize = 13
	minus.TextColor3 = Color3.new(1, 1, 1)
	minus.BackgroundColor3 = Color3.fromRGB(55, 55, 62)
	minus.BorderSizePixel = 0
	minus.Parent = row
	Instance.new("UICorner", minus).CornerRadius = UDim.new(0, 6)

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, -68, 1, 0)
	label.Position = UDim2.new(0, 34, 0, 0)
	label.BackgroundTransparency = 1
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Font = Enum.Font.GothamBold
	label.TextSize = 12
	label.Text = "Persen kena: " .. engine.GetHitChance() .. "%"
	label.Parent = row

	local plus = Instance.new("TextButton")
	plus.Size = UDim2.fromOffset(30, 28)
	plus.Position = UDim2.new(1, -30, 0, 0)
	plus.Text = "+5"
	plus.Font = Enum.Font.GothamBold
	plus.TextSize = 13
	plus.TextColor3 = Color3.new(1, 1, 1)
	plus.BackgroundColor3 = Color3.fromRGB(55, 55, 62)
	plus.BorderSizePixel = 0
	plus.Parent = row
	Instance.new("UICorner", plus).CornerRadius = UDim.new(0, 6)

	minus.Activated:Connect(function()
		local n = engine.SetHitChance(engine.GetHitChance() - 5)
		label.Text = "Persen kena: " .. n .. "%"
	end)
	plus.Activated:Connect(function()
		local n = engine.SetHitChance(engine.GetHitChance() + 5)
		label.Text = "Persen kena: " .. n .. "%"
	end)
	return label
end

local function makeTargetRow(parentFrame, yPos, engine)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, 26)
	row.Position = UDim2.new(0, 0, 0, yPos)
	row.BackgroundTransparency = 1
	row.Parent = parentFrame

	local partBtn = Instance.new("TextButton")
	partBtn.Size = UDim2.new(0.5, -2, 1, 0)
	partBtn.Text = "Target: Body+Head"
	partBtn.Font = Enum.Font.GothamBold
	partBtn.TextSize = 11
	partBtn.TextColor3 = Color3.new(1, 1, 1)
	partBtn.BackgroundColor3 = Color3.fromRGB(55, 55, 65)
	partBtn.BorderSizePixel = 0
	partBtn.Parent = row
	Instance.new("UICorner", partBtn).CornerRadius = UDim.new(0, 6)
	partBtn.Activated:Connect(function()
		local headOnly = engine.ToggleHeadOnly()
		partBtn.Text = headOnly and "Target: Head Only" or "Target: Body+Head"
	end)

	local coordBtn = Instance.new("TextButton")
	coordBtn.Size = UDim2.new(0.5, -2, 1, 0)
	coordBtn.Position = UDim2.new(0.5, 2, 0, 0)
	coordBtn.Text = Shared.useScreenPoint and "Ray: Screen" or "Ray: Viewport"
	coordBtn.Font = Enum.Font.GothamBold
	coordBtn.TextSize = 11
	coordBtn.TextColor3 = Color3.new(1, 1, 1)
	coordBtn.BackgroundColor3 = Color3.fromRGB(55, 55, 65)
	coordBtn.BorderSizePixel = 0
	coordBtn.Parent = row
	Instance.new("UICorner", coordBtn).CornerRadius = UDim.new(0, 6)
	coordBtn.Activated:Connect(function()
		Shared.useScreenPoint = not Shared.useScreenPoint
		coordBtn.Text = Shared.useScreenPoint and "Ray: Screen" or "Ray: Viewport"
	end)

	return coordBtn
end

local coordButtons = {}

local function makePage(engine, withGunControls)
	local page = Instance.new("Frame")
	page.Size = UDim2.new(1, -16, 1, -72)
	page.Position = UDim2.new(0, 8, 0, 68)
	page.BackgroundTransparency = 1
	page.Parent = panel

	local toggleBtn = Instance.new("TextButton")
	toggleBtn.Size = UDim2.new(1, 0, 0, 32)
	toggleBtn.Font = Enum.Font.GothamBold
	toggleBtn.TextSize = 13
	toggleBtn.TextColor3 = Color3.new(1, 1, 1)
	toggleBtn.BorderSizePixel = 0
	toggleBtn.Parent = page
	Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(0, 6)
	toggleBtn.Activated:Connect(engine.Toggle)

	local statusY = 38
	if withGunControls then
		makeHitChanceRow(page, 36, engine)
		local cb = makeTargetRow(page, 68, engine)
		table.insert(coordButtons, cb)
		statusY = 98
	end

	local status = Instance.new("TextLabel")
	status.Size = UDim2.new(1, 0, 1, -statusY)
	status.Position = UDim2.new(0, 0, 0, statusY)
	status.BackgroundTransparency = 1
	status.TextColor3 = Color3.new(1, 1, 1)
	status.Font = Enum.Font.Code
	status.TextSize = 12
	status.TextXAlignment = Enum.TextXAlignment.Left
	status.TextYAlignment = Enum.TextYAlignment.Top
	status.TextWrapped = true
	status.Parent = page

	return page, toggleBtn, status
end

local shootPage, shootBtn, shootStatus
if AutoShoot then shootPage, shootBtn, shootStatus = makePage(AutoShoot, true) else tabShoot.Visible = false end
local knifePage, knifeBtn, knifeStatus
if AutoKnife then knifePage, knifeBtn, knifeStatus = makePage(AutoKnife, false) else tabKnife.Visible = false end
local aimbotPage, aimbotBtn, aimbotStatus
if Aimbot then aimbotPage, aimbotBtn, aimbotStatus = makePage(Aimbot, true) else tabAimbot.Visible = false end
if knifePage then knifePage.Visible = false end
if aimbotPage then aimbotPage.Visible = false end

if not (AutoShoot or AutoKnife or Aimbot) then
	tabBar.Visible = false
	local errLabel = Instance.new("TextLabel")
	errLabel.Size = UDim2.new(1, -16, 1, -40)
	errLabel.Position = UDim2.new(0, 8, 0, 34)
	errLabel.BackgroundTransparency = 1
	errLabel.TextColor3 = Color3.fromRGB(255, 110, 110)
	errLabel.Font = Enum.Font.Code
	errLabel.TextSize = 12
	errLabel.TextXAlignment = Enum.TextXAlignment.Left
	errLabel.TextYAlignment = Enum.TextYAlignment.Top
	errLabel.TextWrapped = true
	errLabel.Text = "KvG gagal init semua engine:\n" .. table.concat(buildErrors, "\n")
	errLabel.Parent = panel
end

local function setTab(active)
	if shootPage then shootPage.Visible = active == "shoot" end
	if knifePage then knifePage.Visible = active == "knife" end
	if aimbotPage then aimbotPage.Visible = active == "aimbot" end
	tabShoot.BackgroundColor3 = active == "shoot" and Color3.fromRGB(70, 130, 180) or Color3.fromRGB(45, 45, 52)
	tabKnife.BackgroundColor3 = active == "knife" and Color3.fromRGB(70, 130, 180) or Color3.fromRGB(45, 45, 52)
	tabAimbot.BackgroundColor3 = active == "aimbot" and Color3.fromRGB(70, 130, 180) or Color3.fromRGB(45, 45, 52)
end
tabShoot.Activated:Connect(function() if shootPage then setTab("shoot") end end)
tabKnife.Activated:Connect(function() if knifePage then setTab("knife") end end)
tabAimbot.Activated:Connect(function() if aimbotPage then setTab("aimbot") end end)
setTab(AutoShoot and "shoot" or (AutoKnife and "knife") or "aimbot")

local dragChangedConn, dragInputChangedConn
do
	local dragging = false
	local dragInput, dragStart, startPos
	local moved = false
	local DRAG_THRESHOLD = IS_MOBILE and 10 or 6
	local function update(input)
		local delta = input.Position - dragStart
		if delta.Magnitude > DRAG_THRESHOLD then moved = true end
		local cam = workspace.CurrentCamera
		local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
		local newX = math.clamp(startPos.X.Scale * vp.X + startPos.X.Offset + delta.X, 4, math.max(4, vp.X - 52))
		local newY = math.clamp(startPos.Y.Scale * vp.Y + startPos.Y.Offset + delta.Y, 4, math.max(4, vp.Y - 52))
		pill.Position = UDim2.fromOffset(newX, newY)
	end
	pill.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			moved = false
			dragStart = input.Position
			startPos = pill.Position
			dragInput = input
			if dragChangedConn then dragChangedConn:Disconnect() end
			dragChangedConn = input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
					if not moved then panel.Visible = not panel.Visible end
				end
			end)
		end
	end)
	dragInputChangedConn = UserInputService.InputChanged:Connect(function(input)
		if dragging and input == dragInput and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			update(input)
		end
	end)
end

local hbConn
hbConn = RunService.Heartbeat:Connect(function()
	for _, cb in ipairs(coordButtons) do
		if cb and cb.Parent then
			cb.Text = Shared.useScreenPoint and "Ray: Screen" or "Ray: Viewport"
		end
	end

	if AutoShoot and shootBtn then
		local ss = AutoShoot.Status()
		local keyHint = IS_MOBILE and "" or " [K]"
		shootBtn.Text = ("AutoShoot%s: %s"):format(keyHint, ss.enabled and "ON" or "OFF")
		shootBtn.BackgroundColor3 = ss.enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
		shootStatus.Text = ("status: %s\nshots: %d [%s] (kena %d / miss %d)\nteam: %s")
			:format(tostring(ss.status), ss.shots or 0, tostring(ss.mode), ss.hits or 0, ss.misses or 0, tostring(ss.team))
	end

	if AutoKnife and knifeBtn then
		local ks = AutoKnife.Status()
		local keyHint = IS_MOBILE and "" or " [J]"
		knifeBtn.Text = ("AutoKnife%s: %s"):format(keyHint, ks.enabled and "ON" or "OFF")
		knifeBtn.BackgroundColor3 = ks.enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
		knifeStatus.Text = ("status: %s\ntebasan: %d | auto-equip: %d\nteam: %s")
			:format(tostring(ks.status), ks.melee or 0, ks.autoEquip or 0, tostring(ks.team))
	end

	if Aimbot and aimbotBtn then
		local as = Aimbot.Status()
		local keyHint = IS_MOBILE and "" or " [L]"
		aimbotBtn.Text = ("Aimbot%s: %s"):format(keyHint, as.enabled and "ON" or "OFF")
		aimbotBtn.BackgroundColor3 = as.enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
		aimbotStatus.Text = ("status: %s\nredirect: %d (kena %d / miss %d)")
			:format(tostring(as.status), (as.hits or 0) + (as.misses or 0), as.hits or 0, as.misses or 0)
	end
end)

local MenuM = {}
function MenuM.Destroy()
	if hbConn then hbConn:Disconnect(); hbConn = nil end
	if dragChangedConn then dragChangedConn:Disconnect(); dragChangedConn = nil end
	if dragInputChangedConn then dragInputChangedConn:Disconnect(); dragInputChangedConn = nil end
	if AutoShoot then pcall(AutoShoot.Destroy) end
	if AutoKnife then pcall(AutoKnife.Destroy) end
	if Aimbot then pcall(Aimbot.Destroy) end
	if gui then gui:Destroy(); gui = nil end
	if genv.KvG_Menu == MenuM then genv.KvG_Menu = nil end
	genv.KvG_Shared = nil
end
genv.KvG_Menu = MenuM
return MenuM
