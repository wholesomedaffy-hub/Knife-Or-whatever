-- KvG Menu v8
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local lp = Players.LocalPlayer
local genv = (getgenv and getgenv()) or _G

for _, name in ipairs({ "KvG_Menu", "KvG_AutoShoot", "KvG_AutoKnife", "KvG_Aimbot", "KvG_MatchAudio", "KvG_Shared" }) do
	if genv[name] then pcall(function() if genv[name].Destroy then genv[name].Destroy() end end); genv[name] = nil end
end

local function req(inst)
	local ok, m = pcall(require, inst)
	return ok and m or nil
end

local Shared = {}
genv.KvG_Shared = Shared
Shared.internalFire = false

Shared.GunSys = req(RS.Client.Systems.Gun)
Shared.KnifeSys = req(RS.Client.Systems.Knife)
Shared.WeaponRaycast = req(RS.Shared.Util.WeaponRaycast)
Shared.WeaponCodec = req(RS.Shared.Util.WeaponCodec)
Shared.ShiftlockStates = req(RS.Client.Systems.Shiftlock.ShiftlockStates)
Shared.MatchState = req(RS.Client.Systems.Matches.MatchState)

assert(Shared.GunSys and Shared.GunSys.get and Shared.GunSys.primary, "KvG: Systems.Gun tidak punya get/primary")
assert(Shared.KnifeSys and Shared.KnifeSys.get and Shared.KnifeSys.primary, "KvG: Systems.Knife tidak punya get/primary")
assert(Shared.WeaponRaycast and Shared.WeaponRaycast.cast and Shared.WeaponRaycast.parameters, "KvG: WeaponRaycast tidak ditemukan")
assert(Shared.MatchState and Shared.MatchState.get, "KvG: Systems.Matches.MatchState tidak ditemukan")

Shared.ALL_BODY_PARTS = {
	"Head", "UpperTorso", "LowerTorso", "HumanoidRootPart",
	"LeftUpperArm", "LeftLowerArm", "LeftHand",
	"RightUpperArm", "RightLowerArm", "RightHand",
	"LeftUpperLeg", "LeftLowerLeg", "LeftFoot",
	"RightUpperLeg", "RightLowerLeg", "RightFoot",
}
Shared.BODY_PART_WEIGHTS = {
	Head = 1, UpperTorso = 3, LowerTorso = 3, HumanoidRootPart = 2,
	LeftUpperArm = 1, LeftLowerArm = 1, LeftHand = 1,
	RightUpperArm = 1, RightLowerArm = 1, RightHand = 1,
	LeftUpperLeg = 1, LeftLowerLeg = 1, LeftFoot = 1,
	RightUpperLeg = 1, RightLowerLeg = 1, RightFoot = 1,
}

do
	local cachedByUser, cachedAt = nil, -math.huge
	local GC_RESCAN_BASE, GC_RESCAN_MAX = 1.0, 8.0
	local gcInterval, gcEmptyStreak = GC_RESCAN_BASE, 0

	local function scanGC()
		if type(getgc) ~= "function" then return nil end
		local found
		pcall(function()
			for _, t in ipairs(getgc(true)) do
				if type(t) == "table" then
					local parts = rawget(t, "participants")
					if type(parts) == "table" then
						for _, pt in pairs(parts) do
							if type(pt) == "table" and rawget(pt, "userId") == lp.UserId then found = t; break end
						end
					end
				end
				if found then break end
			end
		end)
		return found
	end

	-- MatchState.get() balikin nil kalau tidak sedang dalam match (lobby) -- itu jawaban SAH, bukan
	-- tanda modul rusak. getgc(true) cuma dipakai kalau pcall(MatchState.get) itu sendiri ERROR.
	function Shared.GetParticipants()
		local okReq, s = pcall(Shared.MatchState.get)
		if okReq then
			gcInterval, gcEmptyStreak = GC_RESCAN_BASE, 0
			if type(s) == "table" and type(s.participants) == "table" then
				local byUser, foundSelf = {}, false
				for _, pt in pairs(s.participants) do
					if type(pt) == "table" and pt.userId ~= nil then
						byUser[pt.userId] = pt
						if pt.userId == lp.UserId then foundSelf = true end
					end
				end
				if foundSelf then
					cachedByUser, cachedAt = byUser, os.clock()
					return byUser
				end
			end
			cachedByUser, cachedAt = nil, os.clock()
			return nil
		end
		local now = os.clock()
		if not cachedByUser or (now - cachedAt) >= gcInterval then
			local snap = scanGC()
			cachedAt = now
			if snap then
				local byUser = {}
				for _, pt in pairs(snap.participants) do
					if type(pt) == "table" and pt.userId ~= nil then byUser[pt.userId] = pt end
				end
				cachedByUser = byUser
				gcInterval, gcEmptyStreak = GC_RESCAN_BASE, 0
			else
				cachedByUser = nil
				gcEmptyStreak += 1
				gcInterval = math.min(GC_RESCAN_MAX, GC_RESCAN_BASE * (2 ^ gcEmptyStreak))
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
	local hit = Shared.WeaponRaycast.cast(origin, dir + dir.Unit * 2, Shared.WeaponRaycast.parameters(myChar), true)
	return hit ~= nil and hit.Instance:IsDescendantOf(enemyChar)
end

function Shared.FindVisiblePart(cam, myChar, enemyChar, range, partNames, weights)
	local camPos = cam.CFrame.Position
	local pivot = myChar:GetPivot().Position
	local candidates, totalWeight = {}, 0
	for _, name in ipairs(partNames) do
		local part = enemyChar:FindFirstChild(name)
		if part and part:IsA("BasePart") then
			local v, onScreen = cam:WorldToViewportPoint(part.Position)
			if onScreen
				and (part.Position - pivot).Magnitude <= range
				and Shared.ClearLine(camPos, part.Position, enemyChar, myChar)
				and Shared.ClearLine(pivot, part.Position, enemyChar, myChar) then
				local w = weights[name] or 1
				if w > 0 then
					totalWeight += w
					table.insert(candidates, { part = part, screen = Vector2.new(v.X, v.Y), weight = w })
				end
			end
		end
	end
	if #candidates == 0 or totalWeight <= 0 then return nil end
	local r = math.random() * totalWeight
	for _, c in ipairs(candidates) do
		r -= c.weight
		if r <= 0 then return c.part, c.screen end
	end
	local last = candidates[#candidates]
	return last.part, last.screen
end

function Shared.CallAsInternal(fn, ...)
	Shared.internalFire = true
	local ok, err = pcall(fn, ...)
	Shared.internalFire = false
	if not ok then error(err, 0) end
end

local function safeBuild(label, builder)
	local ok, result = pcall(builder)
	if ok then return result end
	warn("KvG: gagal membuat " .. label .. ": " .. tostring(result))
	return nil
end

------------------------------------------------------------------ AUTOSHOOT
local AutoShoot = safeBuild("AutoShoot", function() return (function()
	local CFG = {
		START_ENABLED = true,
		FALLBACK_RANGE = 300,
		AIM_PARTS = Shared.ALL_BODY_PARTS,
		AIM_PART_WEIGHTS = Shared.BODY_PART_WEIGHTS,
		TOGGLE_KEY = Enum.KeyCode.K,
		SHIFTLOCK_CAMERA_AIM = true,
		HIT_CHANCE_PERCENT = 100,
		MISS_OFFSET_STUDS = 1.5,
	}
	local AIM_BIND_NAME = "KvGAutoShootAim"

	local GunSys = Shared.GunSys
	local WeaponCodec = Shared.WeaponCodec
	local ShiftlockStates = Shared.ShiftlockStates

	local okVIM, VIM = pcall(function() return game:GetService("VirtualInputManager") end)
	if not okVIM then VIM = nil end
	local lastFallbackFireAt = -math.huge

	local function fallbackGunTool(char)
		local tool = char and char:FindFirstChildOfClass("Tool")
		if not tool then return nil end
		local attr = tool:GetAttribute("CombatDefinition")
		if typeof(attr) ~= "string" then return nil end
		local ok, decoded = pcall(WeaponCodec.decode, attr)
		if ok and type(decoded) == "table" and decoded.kind == "Gun" then return tool end
		return nil
	end

	local function clickAt(pos)
		if not VIM then return end
		pcall(function() VIM:SendMouseMoveEvent(pos.X, pos.Y, game) end)
		VIM:SendMouseButtonEvent(pos.X, pos.Y, 0, true, game, 0)
		VIM:SendMouseButtonEvent(pos.X, pos.Y, 0, false, game, 0)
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

	local function isInShiftlock()
		if not (ShiftlockStates and ShiftlockStates.States and ShiftlockStates.States.IsInShiftlock) then return false end
		local ok, v = pcall(ShiftlockStates.States.IsInShiftlock)
		return ok and v == true
	end

	local lastStatus = "idle"
	local fireCount, hitShots, missShots = 0, 0, 0
	local lastTeam = nil
	local aimPart, aimOffset = nil, Vector3.new()
	local pendingRoll, pendingOffset = nil, Vector3.new()
	local FALLBACK_FIRE_INTERVAL = 0.35

	local SCAN_HZ = 20
	local SCAN_INTERVAL = 1 / SCAN_HZ
	local lastScanAt = -math.huge
	local cachedBest, cachedBestDist = nil, nil

	local function step()
		aimPart = nil
		local char = lp.Character
		if not Shared.IsAlive(char) then lastStatus = "local character dead"; return end
		local gunState = GunSys.get()
		local tool = gunState and gunState.equipped
		local fallback = fallbackGunTool(char)
		local stateValid = tool ~= nil and (fallback == nil or tool == fallback)
		if not tool then tool = fallback end
		if not tool then lastStatus = "no gun equipped"; return end
		if tool:GetAttribute("CanUse") ~= true then lastStatus = "weapon not usable (CanUse false)"; return end
		if stateValid then
			if gunState.nextAttackAt and workspace:GetServerTimeNow() < gunState.nextAttackAt then
				lastStatus = "cooldown"; return
			end
		else
			if not VIM then lastStatus = "state GunSys kosong dan VirtualInputManager tidak ada"; return end
			if os.clock() - lastFallbackFireAt < FALLBACK_FIRE_INTERVAL then lastStatus = "cooldown (jeda klik)"; return end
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
		local center = cam.ViewportSize / 2

		local now0 = os.clock()
		if now0 - lastScanAt >= SCAN_INTERVAL then
			lastScanAt = now0
			cachedBest, cachedBestDist = nil, nil
			for _, p in ipairs(Players:GetPlayers()) do
				local pt = byUser[p.UserId]
				if p ~= lp and pt and pt.alive == true and pt.connected ~= false and pt.teamId ~= nil and pt.teamId ~= me.teamId then
					local ec = p.Character
					if Shared.IsAlive(ec) then
						local part, screen = Shared.FindVisiblePart(cam, char, ec, range, CFG.AIM_PARTS, CFG.AIM_PART_WEIGHTS)
						if part then
							local d = (screen - center).Magnitude
							if not cachedBestDist or d < cachedBestDist then
								cachedBest, cachedBestDist = { player = p, char = ec, part = part, screen = screen }, d
							end
						end
					end
				end
			end
		end
		local best, bestDist = cachedBest, cachedBestDist
		if best and not best.part.Parent then
			best, bestDist = nil, nil
			cachedBest, cachedBestDist = nil, nil
			lastScanAt = -math.huge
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
		local aimWorldPos = best.part.Position + pendingOffset

		local function fire(screenPos)
			if stateValid then
				Shared.CallAsInternal(GunSys.primary, screenPos)
			else
				lastFallbackFireAt = os.clock()
				Shared.internalFire = true
				clickAt(screenPos)
				Shared.internalFire = false
			end
		end

		if isInShiftlock() then
			if CFG.SHIFTLOCK_CAMERA_AIM then
				aimPart = best.part
				aimOffset = pendingOffset
			end
			local desired = aimWorldPos - cam.CFrame.Position
			if desired.Magnitude < 0.01 then lastStatus = "target too close"; return end
			if desired.Unit:Dot(cam.CFrame.LookVector) < 0.999 then
				lastStatus = "turning camera to aim point (shiftlock)"
				return
			end
			fire(center)
		else
			local v = cam:WorldToViewportPoint(aimWorldPos)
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
		cam.CFrame = CFrame.lookAt(cam.CFrame.Position, part.Position + aimOffset)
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
		return { enabled = enabled, status = lastStatus, shots = fireCount, hits = hitShots, misses = missShots,
			team = lastTeam, hitChance = CFG.HIT_CHANCE_PERCENT }
	end
	function M.GetHitChance() return CFG.HIT_CHANCE_PERCENT end
	function M.SetHitChance(n)
		n = math.clamp(math.floor(n + 0.5), 0, 100)
		CFG.HIT_CHANCE_PERCENT = n
		return n
	end
	function M.Destroy()
		M.Disable()
		if keyConn then keyConn:Disconnect(); keyConn = nil end
		if genv.KvG_AutoShoot == M then genv.KvG_AutoShoot = nil end
	end
	if CFG.TOGGLE_KEY then
		keyConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if not gameProcessed and input.KeyCode == CFG.TOGGLE_KEY then M.Toggle() end
		end)
	end
	if CFG.START_ENABLED then M.Enable() else M.Disable() end
	return M
end)() end)
if AutoShoot then genv.KvG_AutoShoot = AutoShoot end

------------------------------------------------------------------ AUTOKNIFE
-- Asumsi belum diverifikasi: auto-equip pakai Humanoid:EquipTool (API Backpack/Tool standar).
local AutoKnife = safeBuild("AutoKnife", function() return (function()
	local CFG = {
		START_ENABLED = true,
		TOGGLE_KEY = Enum.KeyCode.J,
		AIM_PARTS = Shared.ALL_BODY_PARTS,
		AIM_PART_WEIGHTS = Shared.BODY_PART_WEIGHTS,
		FALLBACK_MELEE_RANGE = 6,
		FALLBACK_MELEE_WIDTH = 2.5,
		AUTO_EQUIP = true,
		AUTO_EQUIP_RANGE = 12,
		-- Dibuktikan via decompile Shared.Net.Knife / Classes.Knife: client cuma kirim
		-- {action, sequence, aimPoint} ke server, TANPA cek jarak/arc di client sama sekali.
		-- Server yang nentuin sah/nggaknya tebasan dari posisi asli. Padding di bawah ini
		-- HANYA ngatur kapan KITA mau nyoba nebas (biar gak spam tebas ke musuh yang jelas2
		-- kejauhan) -- ini BUKAN cara bikin jangkauan tebas beneran lebih jauh, karena itu di
		-- luar kendali client.
		TRY_DISTANCE_PADDING = 1.0,
	}

	local KnifeSys = Shared.KnifeSys
	local WeaponCodec = Shared.WeaponCodec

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
		if typeof(attr) ~= "string" then return false end
		local ok, decoded = pcall(WeaponCodec.decode, attr)
		return ok and type(decoded) == "table" and decoded.kind == "Knife"
	end

	local function backpackKnife()
		local backpack = lp:FindFirstChildOfClass("Backpack")
		if not backpack then return nil end
		for _, tool in ipairs(backpack:GetChildren()) do
			if tool:IsA("Tool") and isKnifeTool(tool) then return tool end
		end
		return nil
	end

	local function visiblePart(myChar, enemyChar, maxRange)
		local cam = workspace.CurrentCamera
		if not cam then return nil end
		return Shared.FindVisiblePart(cam, myChar, enemyChar, maxRange, CFG.AIM_PARTS, CFG.AIM_PART_WEIGHTS)
	end

	local function inMeleeArc(myChar, targetPos, def)
		local hrp = myChar:FindFirstChild("HumanoidRootPart")
		if not (hrp and hrp:IsA("BasePart")) then return false end
		if (hrp.Position - targetPos).Magnitude > def.meleeRange + CFG.TRY_DISTANCE_PADDING then return false end
		local local_ = hrp.CFrame:PointToObjectSpace(targetPos)
		if local_.Z > 1 then return false end
		return math.abs(local_.X) <= def.meleeWidth + 0.5 + CFG.TRY_DISTANCE_PADDING / 3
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

	local function findBest(char, byUser, me, maxRange)
		local best, bestPart, bestDist
		local hrp = char:FindFirstChild("HumanoidRootPart")
		if not hrp then return nil end
		for _, p in ipairs(Players:GetPlayers()) do
			local pt = byUser[p.UserId]
			if p ~= lp and pt and pt.alive == true and pt.connected ~= false and pt.teamId ~= nil and pt.teamId ~= me.teamId then
				local ec = p.Character
				if Shared.IsAlive(ec) then
					local part = visiblePart(char, ec, maxRange)
					if part then
						local d = (part.Position - hrp.Position).Magnitude
						if not bestDist or d < bestDist then best, bestPart, bestDist = p, part, d end
					end
				end
			end
		end
		return best, bestPart, bestDist
	end

	local lastStatus = "idle"
	local meleeCount, autoEquipCount = 0, 0
	local lastTeam = nil

	local SCAN_HZ = 20
	local SCAN_INTERVAL = 1 / SCAN_HZ
	local lastScanAt = -math.huge
	local cachedBest, cachedBestPart = nil, nil

	local function step()
		local char = lp.Character
		if not Shared.IsAlive(char) then lastStatus = "local character dead"; return end
		local state = KnifeSys.get()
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
						lastStatus = "auto-equip gagal (lihat catatan asumsi di source)"
					end
				end
			else
				lastStatus = "no knife equipped"
			end
			return
		end
		if not tool then lastStatus = "no knife equipped"; return end
		if tool:GetAttribute("CanUse") ~= true then lastStatus = "knife not usable (CanUse false)"; return end
		local def = weaponDef(tool)

		local now0 = os.clock()
		if now0 - lastScanAt >= SCAN_INTERVAL then
			lastScanAt = now0
			cachedBest, cachedBestPart = findBest(char, byUser, me, def.meleeRange + CFG.TRY_DISTANCE_PADDING)
		end
		local best, bestPart = cachedBest, cachedBestPart
		if bestPart and not bestPart.Parent then
			best, bestPart = nil, nil
			cachedBest, cachedBestPart = nil, nil
			lastScanAt = -math.huge
		end
		if not best then lastStatus = "no visible enemy in melee range"; return end

		if inMeleeArc(char, bestPart.Position, def) then
			-- PENTING: screenPos yang dikirim ke KnifeSys.primary dipakai server buat raycast
			-- arah tebasan (lihat WeaponAim.point). Kalau kita kirim nil, game fallback ke posisi
			-- MOUSE ASLI (bukan ke musuh) -- makanya tebasan sering "meleset padahal keliatan kena".
			-- Jadi screenPos WAJIB selalu valid, dihitung ulang persis sebelum nembak (bukan dari cache).
			local cam = workspace.CurrentCamera
			if cam then
				local v = cam:WorldToViewportPoint(bestPart.Position)
				Shared.CallAsInternal(KnifeSys.primary, Vector2.new(v.X, v.Y))
				meleeCount += 1
				lastStatus = "stabbed " .. best.Name
			else
				lastStatus = "no camera, tebasan dilewati"
			end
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
		return { enabled = enabled, status = lastStatus, melee = meleeCount, autoEquip = autoEquipCount, team = lastTeam,
			tryDistance = CFG.TRY_DISTANCE_PADDING }
	end
	function M.GetTryDistance() return CFG.TRY_DISTANCE_PADDING end
	function M.SetTryDistance(n)
		n = math.clamp(n, 0, 5)
		CFG.TRY_DISTANCE_PADDING = n
		return n
	end
	function M.Destroy()
		M.Disable()
		if keyConn then keyConn:Disconnect(); keyConn = nil end
		if genv.KvG_AutoKnife == M then genv.KvG_AutoKnife = nil end
	end
	if CFG.TOGGLE_KEY then
		keyConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if not gameProcessed and input.KeyCode == CFG.TOGGLE_KEY then M.Toggle() end
		end)
	end
	if CFG.START_ENABLED then M.Enable() else M.Disable() end
	return M
end)() end)
if AutoKnife then genv.KvG_AutoKnife = AutoKnife end

------------------------------------------------------------------ AIMBOT
local Aimbot = safeBuild("Aimbot", function() return (function()
	local CFG = {
		START_ENABLED = true,
		TOGGLE_KEY = Enum.KeyCode.L,
		AIM_PARTS = Shared.ALL_BODY_PARTS,
		AIM_PART_WEIGHTS = Shared.BODY_PART_WEIGHTS,
		FALLBACK_RANGE = 300,
		HIT_CHANCE_PERCENT = 100,
		MISS_OFFSET_STUDS = 1.5,
	}

	local hookOk = type(hookfunction) == "function" and type(newcclosure) == "function"

	local GunSys = Shared.GunSys
	local WeaponCodec = Shared.WeaponCodec
	local ShiftlockStates = Shared.ShiftlockStates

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

	local function isInShiftlock()
		if not (ShiftlockStates and ShiftlockStates.States and ShiftlockStates.States.IsInShiftlock) then return false end
		local ok, v = pcall(ShiftlockStates.States.IsInShiftlock)
		return ok and v == true
	end

	local lastStatus = "idle (belum pernah klik manual)"
	local hitShots, missShots = 0, 0

	local function computeRedirect(originalScreenPos)
		local gunState = GunSys.get()
		local tool = gunState and gunState.equipped
		local char = lp.Character
		if not (tool and Shared.IsAlive(char)) then return originalScreenPos end
		local byUser = Shared.GetParticipants()
		if not byUser then return originalScreenPos end
		local me = byUser[lp.UserId]
		if not (me and me.alive == true and me.teamId ~= nil) then return originalScreenPos end
		local cam = workspace.CurrentCamera
		if not cam then return originalScreenPos end
		local range = weaponRange(tool)
		local center = cam.ViewportSize / 2
		local best, bestPart, bestDist

		for _, p in ipairs(Players:GetPlayers()) do
			local pt = byUser[p.UserId]
			if p ~= lp and pt and pt.alive == true and pt.connected ~= false and pt.teamId ~= nil and pt.teamId ~= me.teamId then
				local ec = p.Character
				if Shared.IsAlive(ec) then
					local part, screen = Shared.FindVisiblePart(cam, char, ec, range, CFG.AIM_PARTS, CFG.AIM_PART_WEIGHTS)
					if part then
						local d = (screen - center).Magnitude
						if not bestDist or d < bestDist then best, bestPart, bestDist = p, part, d end
					end
				end
			end
		end

		if not best then lastStatus = "klik manual, tidak ada target valid"; return originalScreenPos end

		local isHit = math.random(1, 100) <= CFG.HIT_CHANCE_PERCENT
		local offset = Vector3.new()
		if not isHit then
			local ang = math.random() * math.pi * 2
			local mag = CFG.MISS_OFFSET_STUDS * (0.5 + math.random() * 0.5)
			offset = cam.CFrame.RightVector * math.cos(ang) * mag + cam.CFrame.UpVector * math.sin(ang) * mag
		end
		local aimWorldPos = bestPart.Position + offset

		if isHit then hitShots += 1 else missShots += 1 end
		lastStatus = isHit and ("klik manual diarahkan ke " .. best.Name)
			or ("klik manual, sengaja meleset dekat " .. best.Name)

		if isInShiftlock() then
			cam.CFrame = CFrame.lookAt(cam.CFrame.Position, aimWorldPos)
			return center
		end

		local v = cam:WorldToViewportPoint(aimWorldPos)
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
		return { enabled = enabled, status = lastStatus, hits = hitShots, misses = missShots, hitChance = CFG.HIT_CHANCE_PERCENT }
	end
	function M.GetHitChance() return CFG.HIT_CHANCE_PERCENT end
	function M.SetHitChance(n)
		n = math.clamp(math.floor(n + 0.5), 0, 100)
		CFG.HIT_CHANCE_PERCENT = n
		return n
	end
	function M.Destroy()
		M.Disable()
		if keyConn then keyConn:Disconnect(); keyConn = nil end
		if genv.KvG_Aimbot == M then genv.KvG_Aimbot = nil end
	end
	if CFG.TOGGLE_KEY then
		keyConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if not gameProcessed and input.KeyCode == CFG.TOGGLE_KEY then M.Toggle() end
		end)
	end
	if CFG.START_ENABLED then M.Enable() else M.Disable() end
	return M
end)() end)
if Aimbot then genv.KvG_Aimbot = Aimbot end

------------------------------------------------------------------ MATCH AUDIO
-- Confirmed live: MatchState.onEliminated(fn) -> fn({revision,victimId,killerId,round,matchId,kind});
-- MatchState.get() balik snapshot tabel {participants,teams,phase,round,mapId,...} pas lagi dalam
-- match, dan nil pas di lobby. s.round = nomor ronde berjalan, s.teams[i].score = jumlah ronde yang
-- udah dimenangin tim itu (dikonfirmasi live: Red score=1, Blue score=3, s.round=5 -> 4 ronde kelar,
-- totalnya pas sama skor, BUKAN cuma dipake buat nentuin pemenang match di akhir doang).
local SOUND_CFG_FOLDER = "KvG_Menu"
local SOUND_CFG_PATH = "KvG_Menu/sounds.json"
local HttpService = game:GetService("HttpService")

local function loadSoundCfg()
	if type(isfile) ~= "function" or type(readfile) ~= "function" then return nil end
	local ok, exists = pcall(isfile, SOUND_CFG_PATH)
	if not (ok and exists) then return nil end
	local okR, raw = pcall(readfile, SOUND_CFG_PATH)
	if not okR then return nil end
	local okJ, data = pcall(HttpService.JSONDecode, HttpService, raw)
	if okJ and type(data) == "table" then return data end
	return nil
end

local function saveSoundCfg(data)
	if type(writefile) ~= "function" then return false end
	if type(makefolder) == "function" and type(isfolder) == "function" then
		pcall(function() if not isfolder(SOUND_CFG_FOLDER) then makefolder(SOUND_CFG_FOLDER) end end)
	end
	local okJ, encoded = pcall(HttpService.JSONEncode, HttpService, data)
	if not okJ then return false end
	local okW = pcall(writefile, SOUND_CFG_PATH, encoded)
	return okW
end

local function normalizeSoundId(s)
	s = tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then return "rbxassetid://0" end
	if s:match("^%d+$") then return "rbxassetid://" .. s end
	if s:match("^rbxassetid://%d+$") then return s end
	return nil
end

local MatchAudio = safeBuild("MatchAudio", function() return (function()
	local saved = loadSoundCfg()
	local CFG = {
		ENABLED = true,
		VOLUME = 0.6,
		SOUND_FIRST_BLOOD = "rbxassetid://0",
		SOUND_WIN = "rbxassetid://0",
		SOUND_LOSE = "rbxassetid://0",
		POLL_INTERVAL = 0.5,
	}
	if saved then
		if type(saved.volume) == "number" then CFG.VOLUME = math.clamp(saved.volume, 0, 1) end
		if saved.enabled ~= nil then CFG.ENABLED = saved.enabled == true end
		if type(saved.firstBlood) == "string" then CFG.SOUND_FIRST_BLOOD = saved.firstBlood end
		if type(saved.win) == "string" then CFG.SOUND_WIN = saved.win end
		if type(saved.lose) == "string" then CFG.SOUND_LOSE = saved.lose end
	end

	local MatchState = Shared.MatchState

	local function makeSound(id)
		local s = Instance.new("Sound")
		s.SoundId = id
		s.Volume = CFG.VOLUME
		s.Parent = workspace
		return s
	end

	local sndFirstBlood = makeSound(CFG.SOUND_FIRST_BLOOD)
	local sndWin = makeSound(CFG.SOUND_WIN)
	local sndLose = makeSound(CFG.SOUND_LOSE)
	local sndPreview = makeSound("rbxassetid://0") -- dipakai khusus buat fitur "dengerin dulu"

	local function playSafe(snd)
		if not CFG.ENABLED then return end
		if not snd.SoundId or snd.SoundId == "" or snd.SoundId == "rbxassetid://0" then return end
		snd.Volume = CFG.VOLUME
		pcall(function() snd:Play() end)
	end

	-- v13: "first blood" sebelumnya cuma sekali per MATCH (dikunci ke data.matchId doang), makanya
	-- gak bunyi lagi pas ronde 2, 3, dst. Field onEliminated sudah konfirmasi live punya data.round
	-- (lihat catatan di atas), jadi sekarang dikunci ke kombinasi (matchId, round): begitu elimination
	-- pertama dari ronde itu masuk (round baru ATAU matchId baru), baru dibunyiin, biar "first blood"
	-- bener-bener nandain kill pertama TIAP RONDE, bukan cuma kill pertama di seluruh match.
	local lastFirstBloodMatchId = nil
	local lastFirstBloodRound = nil
	local unsubEliminated = nil
	local function installEliminatedHook()
		local ok, unsub = pcall(function()
			return MatchState.onEliminated(function(data)
				if type(data) ~= "table" then return end
				if data.matchId ~= lastFirstBloodMatchId or data.round ~= lastFirstBloodRound then
					lastFirstBloodMatchId = data.matchId
					lastFirstBloodRound = data.round
					playSafe(sndFirstBlood)
				end
			end)
		end)
		if ok and type(unsub) == "function" then unsubEliminated = unsub end
	end

	local myTeamId = nil
	local lastTeamScores = nil -- {teamId -> score}, direset tiap kali keluar match (s == nil)
	local lastRound = nil
	local lastStatus = "idle"
	local lastPreviewInfo = "belum ada ID yang dicoba"

	-- v12: mainin win/lose TIAP RONDE, dideteksi dari kenaikan s.teams[i].score dibanding tick
	-- sebelumnya. Dikonfirmasi LIVE lewat Superbia (bukan tebakan): s.round (nomor ronde berjalan)
	-- naik tiap ronde abis, dan jumlah s.teams[i].score di semua tim persis sama dengan jumlah
	-- ronde yang udah kelar (s.round - 1) -- jadi tiap ronde kelar, SATU tim doang yang score-nya
	-- naik persis 1. lastRound dicatat cuma buat status/debug, bukan buat nentuin menang/kalah --
	-- yang nentuin tetep perbandingan skor, biar tahan walau s.round sempat keskip/delay sejenak.
	local function pollOnce()
		local okReq, s = pcall(MatchState.get)
		if not okReq then return end

		if s == nil then
			lastStatus = lastTeamScores and "lobby (match selesai)" or "lobby"
			lastTeamScores = nil
			myTeamId = nil
			lastRound = nil
			return
		end

		if type(s) ~= "table" then
			lastStatus = "MatchState.get() balikin tipe tak terduga, tick ini dilewati"
			return
		end

		if type(s.participants) == "table" then
			for _, pt in pairs(s.participants) do
				if type(pt) == "table" and pt.userId == lp.UserId and pt.teamId ~= nil then
					myTeamId = pt.teamId
				end
			end
		end

		if type(s.round) == "number" then lastRound = s.round end

		if type(s.teams) ~= "table" then
			lastStatus = "in match (ronde=" .. tostring(s.round) .. ", phase=" .. tostring(s.phase) .. "), teams belum ada"
			return
		end

		local roundStatus = nil
		if lastTeamScores then
			for _, team in pairs(s.teams) do
				if type(team) == "table" and team.id ~= nil and type(team.score) == "number" then
					local prev = lastTeamScores[team.id]
					if prev and team.score > prev then
						if myTeamId and team.id == myTeamId then
							roundStatus = "ronde " .. tostring(s.round) .. " selesai: MENANG (skor " .. tostring(team.score) .. ")"
							playSafe(sndWin)
						elseif myTeamId then
							roundStatus = "ronde " .. tostring(s.round) .. " selesai: KALAH (skor lawan " .. tostring(team.score) .. ")"
							playSafe(sndLose)
						else
							roundStatus = "ronde selesai tapi teamId lokal belum diketahui, suara dilewati"
						end
					end
				end
			end
		end

		local newScores = {}
		for _, team in pairs(s.teams) do
			if type(team) == "table" and team.id ~= nil and type(team.score) == "number" then
				newScores[team.id] = team.score
			end
		end
		lastTeamScores = newScores

		lastStatus = roundStatus or ("in match (ronde=" .. tostring(s.round) .. ", phase=" .. tostring(s.phase) .. ")")
	end

	local function persist()
		saveSoundCfg({
			volume = CFG.VOLUME,
			enabled = CFG.ENABLED,
			firstBlood = CFG.SOUND_FIRST_BLOOD,
			win = CFG.SOUND_WIN,
			lose = CFG.SOUND_LOSE,
		})
	end

	local conn
	local lastPollAt = -math.huge
	local M = {}
	function M.Enable()
		if conn then return end
		installEliminatedHook()
		conn = RunService.Heartbeat:Connect(function()
			local now = os.clock()
			if now - lastPollAt >= CFG.POLL_INTERVAL then
				lastPollAt = now
				local ok, err = pcall(pollOnce)
				if not ok then lastStatus = "error: " .. tostring(err) end
			end
		end)
	end
	function M.Disable()
		if conn then conn:Disconnect(); conn = nil end
		if unsubEliminated then pcall(unsubEliminated); unsubEliminated = nil end
	end
	function M.Toggle()
		CFG.ENABLED = not CFG.ENABLED
		persist()
	end
	function M.Status()
		return { enabled = CFG.ENABLED, status = lastStatus, volume = CFG.VOLUME,
			firstBlood = CFG.SOUND_FIRST_BLOOD, win = CFG.SOUND_WIN, lose = CFG.SOUND_LOSE,
			previewInfo = lastPreviewInfo }
	end
	function M.GetVolume() return CFG.VOLUME end
	function M.SetVolume(v)
		v = math.clamp(v, 0, 1)
		CFG.VOLUME = v
		persist()
		return v
	end
	-- kind: "firstBlood" | "win" | "lose". Terima ID angka polos atau "rbxassetid://<id>".
	function M.SetSoundId(kind, raw)
		local normalized = normalizeSoundId(raw)
		if not normalized then return false, "format tidak valid" end
		if kind == "firstBlood" then
			CFG.SOUND_FIRST_BLOOD = normalized
			sndFirstBlood.SoundId = normalized
		elseif kind == "win" then
			CFG.SOUND_WIN = normalized
			sndWin.SoundId = normalized
		elseif kind == "lose" then
			CFG.SOUND_LOSE = normalized
			sndLose.SoundId = normalized
		else
			return false, "kind tidak dikenal"
		end
		persist()
		return true, normalized
	end
	function M.GetSoundId(kind)
		if kind == "firstBlood" then return CFG.SOUND_FIRST_BLOOD end
		if kind == "win" then return CFG.SOUND_WIN end
		if kind == "lose" then return CFG.SOUND_LOSE end
		return nil
	end
	-- Dengerin dulu sebelum di-"Set": mainin ID yang lagi diketik, terlepas dari CFG.ENABLED
	-- (ini aksi eksplisit dari menu, bukan event otomatis), dan gak ngubah sound resmi.
	-- IsPlaying selalu true begitu :Play() dipanggil walau asetnya gagal kebuka (ID salah,
	-- bukan audio, atau gak approved) -- jadi tunggu IsLoaded sampai 2 detik buat tau beneran
	-- valid apa nggak, bukan cuma asumsi dari IsPlaying.
	function M.Preview(raw)
		local normalized = normalizeSoundId(raw)
		if not normalized or normalized == "rbxassetid://0" then
			lastPreviewInfo = "ID kosong/format tidak valid"
			return false, lastPreviewInfo
		end
		sndPreview.SoundId = normalized
		sndPreview.Volume = CFG.VOLUME
		local ok = pcall(function()
			sndPreview:Stop()
			sndPreview:Play()
		end)
		if not ok then
			lastPreviewInfo = normalized .. ": gagal play (cek ID valid & approved)"
			return false, lastPreviewInfo
		end
		local loaded = false
		for _ = 1, 20 do
			if sndPreview.IsLoaded then loaded = true; break end
			task.wait(0.1)
		end
		if loaded then
			lastPreviewInfo = normalized .. ": OK, durasi " .. string.format("%.1f", sndPreview.TimeLength) .. "s"
			return true, normalized
		end
		lastPreviewInfo = normalized .. ": GAK KEBUKA (ID salah / bukan audio / gak approved)"
		return false, normalized
	end
	function M.LastPreviewInfo() return lastPreviewInfo end
	function M.Destroy()
		M.Disable()
		pcall(function() sndFirstBlood:Destroy() end)
		pcall(function() sndWin:Destroy() end)
		pcall(function() sndLose:Destroy() end)
		pcall(function() sndPreview:Destroy() end)
		if genv.KvG_MatchAudio == M then genv.KvG_MatchAudio = nil end
	end
	M.Enable()
	return M
end)() end)
if MatchAudio then genv.KvG_MatchAudio = MatchAudio end

------------------------------------------------------------------ MENU UI
local okParent, parent = pcall(function() return gethui and gethui() end)
if not (okParent and parent) then parent = lp:WaitForChild("PlayerGui") end

local gui = Instance.new("ScreenGui")
gui.Name = "KvGMenu"
gui.ResetOnSpawn = false
gui.DisplayOrder = 100
gui.Parent = parent

local ACCENT = Color3.fromRGB(86, 147, 255)
local BG_PANEL = Color3.fromRGB(20, 20, 25)
local BG_ROW = Color3.fromRGB(32, 32, 39)
local BG_CONTROL = Color3.fromRGB(44, 44, 52)
local GREEN = Color3.fromRGB(58, 180, 105)
local RED = Color3.fromRGB(200, 70, 70)

local pill = Instance.new("TextButton")
pill.Size = UDim2.fromOffset(48, 48)
pill.Position = UDim2.new(0, 12, 0.5, -24)
pill.Text = "KvG"
pill.Font = Enum.Font.GothamBold
pill.TextSize = 14
pill.TextColor3 = Color3.new(1, 1, 1)
pill.BackgroundColor3 = Color3.fromRGB(28, 28, 34)
pill.BorderSizePixel = 0
pill.AutoButtonColor = false
pill.Parent = gui
Instance.new("UICorner", pill).CornerRadius = UDim.new(1, 0)
do
	local stroke = Instance.new("UIStroke")
	stroke.Color = ACCENT
	stroke.Thickness = 1.5
	stroke.Transparency = 0.3
	stroke.Parent = pill
end

local panel = Instance.new("Frame")
panel.Size = UDim2.fromOffset(300, 340)
panel.AnchorPoint = Vector2.new(0.5, 0.5)
panel.Position = UDim2.new(0.5, 0, 0.5, 0)
panel.BackgroundColor3 = BG_PANEL
panel.BorderSizePixel = 0
panel.Parent = gui
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 12)
do
	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(55, 55, 65)
	stroke.Thickness = 1
	stroke.Parent = panel
end

local titleBar = Instance.new("TextLabel")
titleBar.Size = UDim2.new(1, -16, 0, 22)
titleBar.Position = UDim2.new(0, 8, 0, 4)
titleBar.BackgroundTransparency = 1
titleBar.Text = "KvG Menu"
titleBar.Font = Enum.Font.GothamBold
titleBar.TextSize = 13
titleBar.TextColor3 = Color3.fromRGB(160, 170, 190)
titleBar.TextXAlignment = Enum.TextXAlignment.Left
titleBar.Parent = panel

local tabBar = Instance.new("Frame")
tabBar.Size = UDim2.new(1, -16, 0, 30)
tabBar.Position = UDim2.new(0, 8, 0, 30)
tabBar.BackgroundTransparency = 1
tabBar.Parent = panel

local TAB_NAMES = { "AutoShoot", "AutoKnife", "Aimbot", "Sounds" }
local tabButtons = {}
local function makeTabButton(text, posX, w)
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(w, -4, 1, 0)
	b.Position = UDim2.new(posX, 2, 0, 0)
	b.Text = text
	b.Font = Enum.Font.GothamBold
	b.TextSize = 11
	b.TextColor3 = Color3.new(1, 1, 1)
	b.BackgroundColor3 = BG_CONTROL
	b.AutoButtonColor = false
	b.BorderSizePixel = 0
	b.Parent = tabBar
	Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
	return b
end
for i, name in ipairs(TAB_NAMES) do
	tabButtons[name] = makeTabButton(name, (i - 1) / 4, 1 / 4)
end

local function roundedRow(parentFrame, yPos, height)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, height)
	row.Position = UDim2.new(0, 0, 0, yPos)
	row.BackgroundColor3 = BG_ROW
	row.BorderSizePixel = 0
	row.Parent = parentFrame
	Instance.new("UICorner", row).CornerRadius = UDim.new(0, 6)
	return row
end

local function makeStepperRow(parentFrame, yPos, label, getFn, setFn, step, fmt)
	local row = roundedRow(parentFrame, yPos, 30)

	local minus = Instance.new("TextButton")
	minus.Size = UDim2.fromOffset(26, 22)
	minus.Position = UDim2.new(0, 4, 0.5, -11)
	minus.Text = "-"
	minus.Font = Enum.Font.GothamBold
	minus.TextSize = 16
	minus.TextColor3 = Color3.new(1, 1, 1)
	minus.BackgroundColor3 = BG_CONTROL
	minus.AutoButtonColor = false
	minus.BorderSizePixel = 0
	minus.Parent = row
	Instance.new("UICorner", minus).CornerRadius = UDim.new(0, 5)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -128, 1, 0)
	lbl.Position = UDim2.new(0, 34, 0, 0)
	lbl.BackgroundTransparency = 1
	lbl.TextColor3 = Color3.fromRGB(225, 228, 235)
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 12
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Text = label .. ": " .. fmt(getFn())
	lbl.Parent = row

	local plus = Instance.new("TextButton")
	plus.Size = UDim2.fromOffset(26, 22)
	plus.Position = UDim2.new(1, -30, 0.5, -11)
	plus.Text = "+"
	plus.Font = Enum.Font.GothamBold
	plus.TextSize = 16
	plus.TextColor3 = Color3.new(1, 1, 1)
	plus.BackgroundColor3 = BG_CONTROL
	plus.AutoButtonColor = false
	plus.BorderSizePixel = 0
	plus.Parent = row
	Instance.new("UICorner", plus).CornerRadius = UDim.new(0, 5)

	minus.Activated:Connect(function()
		local n = setFn(getFn() - step)
		lbl.Text = label .. ": " .. fmt(n)
	end)
	plus.Activated:Connect(function()
		local n = setFn(getFn() + step)
		lbl.Text = label .. ": " .. fmt(n)
	end)
end

-- kind dipakai sebagai argumen pertama ke setFn(kind, text). previewFn(text) opsional,
-- buat "dengerin dulu" ID yang lagi diketik sebelum di-Set.
local function makeTextInputRow(parentFrame, yPos, label, kind, getFn, setFn, previewFn)
	local row = roundedRow(parentFrame, yPos, 30)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(0, 72, 1, 0)
	lbl.Position = UDim2.new(0, 8, 0, 0)
	lbl.BackgroundTransparency = 1
	lbl.TextColor3 = Color3.fromRGB(225, 228, 235)
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 11
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Text = label
	lbl.Parent = row

	local box = Instance.new("TextBox")
	box.Size = UDim2.new(1, -178, 1, -8)
	box.Position = UDim2.new(0, 80, 0, 4)
	box.BackgroundColor3 = BG_CONTROL
	box.TextColor3 = Color3.new(1, 1, 1)
	box.PlaceholderText = "rbxassetid:// atau angka ID"
	box.PlaceholderColor3 = Color3.fromRGB(130, 130, 140)
	box.Font = Enum.Font.Code
	box.TextSize = 11
	box.ClearTextOnFocus = false
	box.Text = getFn(kind) or ""
	box.Parent = row
	Instance.new("UICorner", box).CornerRadius = UDim.new(0, 5)
	do
		local pad = Instance.new("UIPadding")
		pad.PaddingLeft = UDim.new(0, 6)
		pad.PaddingRight = UDim.new(0, 6)
		pad.Parent = box
	end

	local previewBtn = Instance.new("TextButton")
	previewBtn.Size = UDim2.new(0, 26, 1, -8)
	previewBtn.Position = UDim2.new(1, -94, 0, 4)
	previewBtn.Text = "\240\159\148\138"
	previewBtn.Font = Enum.Font.GothamBold
	previewBtn.TextSize = 13
	previewBtn.TextColor3 = Color3.new(1, 1, 1)
	previewBtn.BackgroundColor3 = BG_CONTROL
	previewBtn.AutoButtonColor = false
	previewBtn.BorderSizePixel = 0
	previewBtn.Parent = row
	Instance.new("UICorner", previewBtn).CornerRadius = UDim.new(0, 5)

	local setBtn = Instance.new("TextButton")
	setBtn.Size = UDim2.new(0, 60, 1, -8)
	setBtn.Position = UDim2.new(1, -64, 0, 4)
	setBtn.Text = "Set"
	setBtn.Font = Enum.Font.GothamBold
	setBtn.TextSize = 12
	setBtn.TextColor3 = Color3.new(1, 1, 1)
	setBtn.BackgroundColor3 = ACCENT
	setBtn.AutoButtonColor = false
	setBtn.BorderSizePixel = 0
	setBtn.Parent = row
	Instance.new("UICorner", setBtn).CornerRadius = UDim.new(0, 5)

	local function apply()
		local ok, result = setFn(kind, box.Text)
		if ok then
			box.Text = result
			setBtn.BackgroundColor3 = GREEN
		else
			setBtn.BackgroundColor3 = RED
		end
		task.delay(0.6, function() if setBtn.Parent then setBtn.BackgroundColor3 = ACCENT end end)
	end
	setBtn.Activated:Connect(apply)
	box.FocusLost:Connect(function(enterPressed) if enterPressed then apply() end end)

	if previewFn then
		previewBtn.Activated:Connect(function()
			local ok = previewFn(box.Text)
			previewBtn.BackgroundColor3 = ok and GREEN or RED
			task.delay(0.6, function() if previewBtn.Parent then previewBtn.BackgroundColor3 = BG_CONTROL end end)
		end)
	end
end

local function makePage(engine, rows)
	local page = Instance.new("Frame")
	page.Size = UDim2.new(1, -16, 1, -72)
	page.Position = UDim2.new(0, 8, 0, 68)
	page.BackgroundTransparency = 1
	page.Parent = panel

	local toggleBtn = Instance.new("TextButton")
	toggleBtn.Size = UDim2.new(1, 0, 0, 32)
	toggleBtn.Font = Enum.Font.GothamBold
	toggleBtn.TextSize = 14
	toggleBtn.TextColor3 = Color3.new(1, 1, 1)
	toggleBtn.AutoButtonColor = false
	toggleBtn.BorderSizePixel = 0
	toggleBtn.Parent = page
	Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(0, 7)
	toggleBtn.Activated:Connect(engine.Toggle)

	local y = 38
	for _, row in ipairs(rows or {}) do
		if row.kind == "text" then
			makeTextInputRow(page, y, row.label, row.id, row.get, row.set, row.preview)
		else
			makeStepperRow(page, y, row.label, row.get, row.set, row.step, row.fmt)
		end
		y += 34
	end

	local status = Instance.new("TextLabel")
	status.Size = UDim2.new(1, 0, 1, -y)
	status.Position = UDim2.new(0, 0, 0, y)
	status.BackgroundTransparency = 1
	status.TextColor3 = Color3.fromRGB(180, 185, 195)
	status.Font = Enum.Font.Code
	status.TextSize = 11
	status.TextXAlignment = Enum.TextXAlignment.Left
	status.TextYAlignment = Enum.TextYAlignment.Top
	status.TextWrapped = true
	status.Parent = page

	return page, toggleBtn, status
end

local pct = function(n) return n .. "%" end
local studs = function(n) return string.format("%.1f studs", n) end

local pages = {}
if AutoShoot then
	local p, b, s = makePage(AutoShoot, { { kind = "stepper", label = "Persen kena", get = AutoShoot.GetHitChance, set = AutoShoot.SetHitChance, step = 5, fmt = pct } })
	pages.AutoShoot = { page = p, btn = b, status = s }
else
	tabButtons.AutoShoot.Visible = false
end
if AutoKnife then
	local p, b, s = makePage(AutoKnife, { { kind = "stepper", label = "Jarak coba tebas +", get = AutoKnife.GetTryDistance, set = AutoKnife.SetTryDistance, step = 0.5, fmt = studs } })
	pages.AutoKnife = { page = p, btn = b, status = s }
else
	tabButtons.AutoKnife.Visible = false
end
if Aimbot then
	local p, b, s = makePage(Aimbot, { { kind = "stepper", label = "Persen kena", get = Aimbot.GetHitChance, set = Aimbot.SetHitChance, step = 5, fmt = pct } })
	pages.Aimbot = { page = p, btn = b, status = s }
else
	tabButtons.Aimbot.Visible = false
end
if MatchAudio then
	local p, b, s = makePage(MatchAudio, {
		{ kind = "stepper", label = "Volume", get = MatchAudio.GetVolume, set = MatchAudio.SetVolume, step = 0.1, fmt = function(n) return math.floor(n * 100) .. "%" end },
		{ kind = "text", label = "First blood", id = "firstBlood", get = MatchAudio.GetSoundId, set = MatchAudio.SetSoundId, preview = MatchAudio.Preview },
		{ kind = "text", label = "Menang", id = "win", get = MatchAudio.GetSoundId, set = MatchAudio.SetSoundId, preview = MatchAudio.Preview },
		{ kind = "text", label = "Kalah", id = "lose", get = MatchAudio.GetSoundId, set = MatchAudio.SetSoundId, preview = MatchAudio.Preview },
	})
	pages.Sounds = { page = p, btn = b, status = s }
else
	tabButtons.Sounds.Visible = false
end

for _, p in pairs(pages) do p.page.Visible = false end

local activeTab = nil
local function setTab(name)
	if not pages[name] then return end
	for n, p in pairs(pages) do p.page.Visible = (n == name) end
	for n, b in pairs(tabButtons) do
		b.BackgroundColor3 = (n == name) and ACCENT or BG_CONTROL
	end
	activeTab = name
end
for name, b in pairs(tabButtons) do
	b.Activated:Connect(function() if pages[name] then setTab(name) end end)
end
for _, name in ipairs(TAB_NAMES) do
	if pages[name] then setTab(name); break end
end

local dragBeganConn, dragChangedConn, dragEndedConn
do
	local dragging = false
	local moved = false
	local dragStart, startPos
	local DRAG_THRESHOLD = 6
	local TOGGLE_DEBOUNCE = 0.2
	local lastToggleAt = -math.huge

	dragBeganConn = pill.InputBegan:Connect(function(input)
		if Shared.internalFire then return end
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		dragging = true
		moved = false
		dragStart = input.Position
		startPos = pill.Position
	end)

	dragChangedConn = UserInputService.InputChanged:Connect(function(input)
		if not dragging then return end
		if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		local delta = input.Position - dragStart
		if delta.Magnitude > DRAG_THRESHOLD then moved = true end
		pill.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
	end)

	-- UserInputService.InputEnded (bukan pill.InputEnded atau input.Changed per-objek): .Changed
	-- per-InputObject kebukti gak reliable di executor ini (1 klik asli numbuk ~18x di debug test),
	-- dan bandingin identitas InputObject tombol vs gerakan mouse itu dua objek beda yang gak
	-- pernah match -- itu sebabnya drag versi lama gak pernah jalan sama sekali. Sekarang cuma
	-- gate pake flag dragging biasa, jauh lebih tahan banting.
	dragEndedConn = UserInputService.InputEnded:Connect(function(input)
		if not dragging then return end
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		dragging = false
		if not moved and not Shared.internalFire then
			local now = os.clock()
			if now - lastToggleAt >= TOGGLE_DEBOUNCE then
				lastToggleAt = now
				panel.Visible = not panel.Visible
			end
		end
	end)
end

local hbConn
hbConn = RunService.Heartbeat:Connect(function()
	if pages.AutoShoot then
		local ss = AutoShoot.Status()
		pages.AutoShoot.btn.Text = ("AutoShoot [K]: %s"):format(ss.enabled and "ON" or "OFF")
		pages.AutoShoot.btn.BackgroundColor3 = ss.enabled and GREEN or RED
		pages.AutoShoot.status.Text = ("status: %s\nshots: %d (kena %d / meleset %d)\nteam: %s")
			:format(tostring(ss.status), ss.shots or 0, ss.hits or 0, ss.misses or 0, tostring(ss.team))
	end
	if pages.AutoKnife then
		local ks = AutoKnife.Status()
		pages.AutoKnife.btn.Text = ("AutoKnife [J]: %s"):format(ks.enabled and "ON" or "OFF")
		pages.AutoKnife.btn.BackgroundColor3 = ks.enabled and GREEN or RED
		pages.AutoKnife.status.Text = ("status: %s\ntebasan: %d | auto-equip: %d\nteam: %s")
			:format(tostring(ks.status), ks.melee or 0, ks.autoEquip or 0, tostring(ks.team))
	end
	if pages.Aimbot then
		local as = Aimbot.Status()
		pages.Aimbot.btn.Text = ("Aimbot [L]: %s"):format(as.enabled and "ON" or "OFF")
		pages.Aimbot.btn.BackgroundColor3 = as.enabled and GREEN or RED
		pages.Aimbot.status.Text = ("status: %s\nredirect: %d (kena %d / meleset %d)")
			:format(tostring(as.status), (as.hits or 0) + (as.misses or 0), as.hits or 0, as.misses or 0)
	end
	if pages.Sounds then
		local ms = MatchAudio.Status()
		pages.Sounds.btn.Text = ("Sounds: %s"):format(ms.enabled and "ON" or "MUTED")
		pages.Sounds.btn.BackgroundColor3 = ms.enabled and GREEN or RED
		pages.Sounds.status.Text = ("status: %s\ncek ID terakhir: %s"):format(tostring(ms.status), tostring(ms.previewInfo))
	end
end)

local MenuM = {}
function MenuM.Destroy()
	if hbConn then hbConn:Disconnect(); hbConn = nil end
	if dragBeganConn then dragBeganConn:Disconnect(); dragBeganConn = nil end
	if dragChangedConn then dragChangedConn:Disconnect(); dragChangedConn = nil end
	if dragEndedConn then dragEndedConn:Disconnect(); dragEndedConn = nil end
	if AutoShoot then pcall(AutoShoot.Destroy) end
	if AutoKnife then pcall(AutoKnife.Destroy) end
	if Aimbot then pcall(Aimbot.Destroy) end
	if MatchAudio then pcall(MatchAudio.Destroy) end
	if gui then gui:Destroy(); gui = nil end
	if genv.KvG_Menu == MenuM then genv.KvG_Menu = nil end
	genv.KvG_Shared = nil
end
genv.KvG_Menu = MenuM
return MenuM
