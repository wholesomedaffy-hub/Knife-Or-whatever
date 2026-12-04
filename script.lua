-- KvG Menu v2 - AutoShoot (persentase kena bisa diatur) + AutoKnife (tebas saja, lempar dihapus) + Aimbot (redirect klik manual)
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local lp = Players.LocalPlayer
local genv = (getgenv and getgenv()) or _G

for _, name in ipairs({ "KvG_Menu", "KvG_AutoShoot", "KvG_AutoKnife", "KvG_Aimbot" }) do
	if genv[name] then pcall(genv[name].Destroy); genv[name] = nil end
end

local function req(inst)
	local ok, m = pcall(require, inst)
	return ok and m or nil
end

-- ============================= ENGINE: AUTOSHOOT =============================
local AutoShoot = (function()
	local CFG = {
		START_ENABLED = true,
		FALLBACK_RANGE = 300,
		AIM_PARTS = { "Head", "UpperTorso", "Torso", "HumanoidRootPart" },
		AIM_PART_WEIGHTS = { Head = 1, UpperTorso = 3, Torso = 3, HumanoidRootPart = 2 },
		TOGGLE_KEY = Enum.KeyCode.K,
		SHIFTLOCK_CAMERA_AIM = true,
		-- peluang tiap tembakan "dibiarkan kena" (0-100); sisanya sengaja meleset supaya tidak 100% akurat
		HIT_CHANCE_PERCENT = 75,
		-- radius offset dunia (studs) saat sengaja meleset
		MISS_OFFSET_STUDS = 3,
	}
	local AIM_BIND_NAME = "KvGAutoShootAim"

	local GunSys = req(RS.Client.Systems.Gun)
	local WeaponRaycast = req(RS.Shared.Util.WeaponRaycast)
	local WeaponCodec = req(RS.Shared.Util.WeaponCodec)
	local ShiftlockStates = req(RS.Client.Systems.Shiftlock.ShiftlockStates)
	local MatchState = req(RS.Client.Systems.Matches.MatchState)
	assert(GunSys and GunSys.get and GunSys.primary, "KvG: Systems.Gun tidak punya get/primary")
	assert(WeaponRaycast and WeaponRaycast.cast and WeaponRaycast.parameters, "KvG: WeaponRaycast tidak ditemukan")
	assert(MatchState and MatchState.get, "KvG: Systems.Matches.MatchState tidak ditemukan")

	local okVIM, VIM = pcall(function() return game:GetService("VirtualInputManager") end)
	if not okVIM then VIM = nil end
	local lastFallbackFireAt = -math.huge

	-- cadangan kalau GunSys.get().equipped kosong (sebagian executor PC memberi state yang tidak
	-- tersambung ke game sungguhan): cari Tool di karakter yang CombatDefinition.kind == "Gun".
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

	local function isAlive(char)
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		return hum ~= nil and hum.Health > 0
	end

	-- snapshot match: lewat require() kalau datanya hidup; kalau kosong/stale (beberapa executor
	-- PC memberi salinan modul yang terputus dari game sungguhan), cari lewat getgc sebagai cadangan.
	local function participantsByUserId()
		local snap
		local okReq, s = pcall(MatchState.get)
		if okReq and type(s) == "table" and type(s.participants) == "table" then
			for _, pt in pairs(s.participants) do
				if type(pt) == "table" and pt.userId == lp.UserId then snap = s; break end
			end
		end
		if not snap and type(getgc) == "function" then
			pcall(function()
				for _, t in ipairs(getgc(true)) do
					if type(t) == "table" then
						local parts = rawget(t, "participants")
						if type(parts) == "table" then
							for _, pt in pairs(parts) do
								if type(pt) == "table" and rawget(pt, "userId") == lp.UserId then snap = t; break end
							end
						end
					end
					if snap then break end
				end
			end)
		end
		if not snap then return nil end
		local byUser = {}
		for _, pt in pairs(snap.participants) do
			if type(pt) == "table" and pt.userId ~= nil then byUser[pt.userId] = pt end
		end
		return byUser
	end

	local function clear(origin, part, enemyChar, myChar)
		local dir = part.Position - origin
		if dir.Magnitude < 0.01 then return false end
		local hit = WeaponRaycast.cast(origin, dir + dir.Unit * 2, WeaponRaycast.parameters(myChar), true)
		return hit ~= nil and hit.Instance:IsDescendantOf(enemyChar)
	end

	local function findVisiblePart(cam, myChar, enemyChar, range)
		local camPos = cam.CFrame.Position
		local pivot = myChar:GetPivot().Position
		local candidates, totalWeight = {}, 0
		for _, name in ipairs(CFG.AIM_PARTS) do
			local part = enemyChar:FindFirstChild(name)
			if part and part:IsA("BasePart") then
				local v, onScreen = cam:WorldToViewportPoint(part.Position)
				if onScreen
					and (part.Position - pivot).Magnitude <= range
					and clear(camPos, part, enemyChar, myChar)
					and clear(pivot, part, enemyChar, myChar) then
					local w = CFG.AIM_PART_WEIGHTS[name] or 1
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

	local lastStatus = "idle"
	local fireCount, hitShots, missShots = 0, 0, 0
	local lastTeam = nil
	local aimPart, aimOffset = nil, Vector3.new()
	local pendingRoll, pendingOffset = nil, Vector3.new()

	local FALLBACK_FIRE_INTERVAL = 0.35

	local function step()
		aimPart = nil
		local char = lp.Character
		if not isAlive(char) then lastStatus = "local character dead"; return end
		local gunState = GunSys.get()
		local tool = gunState and gunState.equipped
		-- stateValid = GunSys.get() memang mencerminkan game sungguhan (tool-nya cocok dengan yang
		-- benar-benar ada di karakter). Kalau tidak, pakai deteksi + cara tembak cadangan.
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
		local byUser = participantsByUserId()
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
		local best, bestDist

		for _, p in ipairs(Players:GetPlayers()) do
			local pt = byUser[p.UserId]
			if p ~= lp and pt and pt.alive == true and pt.connected ~= false and pt.teamId ~= nil and pt.teamId ~= me.teamId then
				local ec = p.Character
				if isAlive(ec) then
					local part, screen = findVisiblePart(cam, char, ec, range)
					if part then
						local d = (screen - center).Magnitude
						if not bestDist or d < bestDist then
							best, bestDist = { player = p, char = ec, part = part, screen = screen }, d
						end
					end
				end
			end
		end

		if not best then lastStatus = "no visible enemy"; pendingRoll = nil; return end

		-- satu roll per rencana tembakan (bukan per frame), supaya kamera tidak gonta-ganti titik
		-- incar sementara menunggu giliran tembak di mode shiftlock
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
			if stateValid then GunSys.primary(center) else lastFallbackFireAt = os.clock(); clickAt(center) end
		else
			local v = cam:WorldToViewportPoint(aimWorldPos)
			if stateValid then GunSys.primary(Vector2.new(v.X, v.Y)) else lastFallbackFireAt = os.clock(); clickAt(Vector2.new(v.X, v.Y)) end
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
	function M.Toggle()
		if enabled then M.Disable() else M.Enable() end
	end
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
end)()
genv.KvG_AutoShoot = AutoShoot

-- ============================= ENGINE: AUTOKNIFE (tebas saja, lempar dihapus) =============================
local AutoKnife = (function()
	local CFG = {
		START_ENABLED = true,
		TOGGLE_KEY = Enum.KeyCode.J,
		AIM_PARTS = { "UpperTorso", "Torso", "HumanoidRootPart", "Head" },
		FALLBACK_MELEE_RANGE = 6,
		FALLBACK_MELEE_WIDTH = 2.5,
	}

	local KnifeSys = req(RS.Client.Systems.Knife)
	local WeaponRaycast = req(RS.Shared.Util.WeaponRaycast)
	local WeaponCodec = req(RS.Shared.Util.WeaponCodec)
	local MatchState = req(RS.Client.Systems.Matches.MatchState)
	assert(KnifeSys and KnifeSys.get and KnifeSys.primary, "KvG: Systems.Knife tidak punya get/primary")
	assert(WeaponRaycast and WeaponRaycast.cast and WeaponRaycast.parameters, "KvG: WeaponRaycast tidak ditemukan")
	assert(MatchState and MatchState.get, "KvG: Systems.Matches.MatchState tidak ditemukan")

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

	local function isAlive(char)
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		return hum ~= nil and hum.Health > 0
	end

	-- snapshot match: lewat require() kalau datanya hidup; kalau kosong/stale (beberapa executor
	-- PC memberi salinan modul yang terputus dari game sungguhan), cari lewat getgc sebagai cadangan.
	local function participantsByUserId()
		local snap
		local okReq, s = pcall(MatchState.get)
		if okReq and type(s) == "table" and type(s.participants) == "table" then
			for _, pt in pairs(s.participants) do
				if type(pt) == "table" and pt.userId == lp.UserId then snap = s; break end
			end
		end
		if not snap and type(getgc) == "function" then
			pcall(function()
				for _, t in ipairs(getgc(true)) do
					if type(t) == "table" then
						local parts = rawget(t, "participants")
						if type(parts) == "table" then
							for _, pt in pairs(parts) do
								if type(pt) == "table" and rawget(pt, "userId") == lp.UserId then snap = t; break end
							end
						end
					end
					if snap then break end
				end
			end)
		end
		if not snap then return nil end
		local byUser = {}
		for _, pt in pairs(snap.participants) do
			if type(pt) == "table" and pt.userId ~= nil then byUser[pt.userId] = pt end
		end
		return byUser
	end

	local function clear(origin, part, enemyChar, myChar)
		local dir = part.Position - origin
		if dir.Magnitude < 0.01 then return false end
		local hit = WeaponRaycast.cast(origin, dir + dir.Unit * 2, WeaponRaycast.parameters(myChar), true)
		return hit ~= nil and hit.Instance:IsDescendantOf(enemyChar)
	end

	local function visiblePart(myChar, enemyChar, maxRange)
		local pivot = myChar:GetPivot().Position
		for _, name in ipairs(CFG.AIM_PARTS) do
			local part = enemyChar:FindFirstChild(name)
			if part and part:IsA("BasePart") then
				if (part.Position - pivot).Magnitude <= maxRange and clear(pivot, part, enemyChar, myChar) then
					return part
				end
			end
		end
		return nil
	end

	local function inMeleeArc(myChar, targetPos, def)
		local hrp = myChar:FindFirstChild("HumanoidRootPart")
		if not (hrp and hrp:IsA("BasePart")) then return false end
		if (hrp.Position - targetPos).Magnitude > def.meleeRange then return false end
		local local_ = hrp.CFrame:PointToObjectSpace(targetPos)
		if local_.Z > 1 then return false end
		return math.abs(local_.X) <= def.meleeWidth + 0.5
	end

	local function currentTool(state)
		local char = lp.Character
		local tool = state and state.equipped
		if not tool then
			tool = char and char:FindFirstChildOfClass("Tool")
			if tool then
				local attr = tool:GetAttribute("CombatDefinition")
				if typeof(attr) == "string" then
					local ok, decoded = pcall(WeaponCodec.decode, attr)
					if not (ok and type(decoded) == "table" and decoded.kind == "Knife") then tool = nil end
				else
					tool = nil
				end
			end
		end
		return tool
	end

	local function findBest(char, byUser, me, maxRange)
		local best, bestPart, bestDist
		local hrp = char:FindFirstChild("HumanoidRootPart")
		if not hrp then return nil end
		for _, p in ipairs(Players:GetPlayers()) do
			local pt = byUser[p.UserId]
			if p ~= lp and pt and pt.alive == true and pt.connected ~= false and pt.teamId ~= nil and pt.teamId ~= me.teamId then
				local ec = p.Character
				if isAlive(ec) then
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
	local meleeCount = 0
	local lastTeam = nil

	local function step()
		local char = lp.Character
		if not isAlive(char) then lastStatus = "local character dead"; return end
		local state = KnifeSys.get()
		local tool = currentTool(state)
		if not tool then lastStatus = "no knife equipped"; return end
		if tool:GetAttribute("CanUse") ~= true then lastStatus = "knife not usable (CanUse false)"; return end
		local def = weaponDef(tool)

		local byUser = participantsByUserId()
		if not byUser then lastStatus = "no match snapshot (not in a match)"; return end
		local me = byUser[lp.UserId]
		if not me then lastStatus = "local player not in match participants"; return end
		if me.alive ~= true then lastStatus = "local player eliminated"; return end
		if me.teamId == nil then lastStatus = "own teamId missing in snapshot"; return end
		lastTeam = tostring(me.teamId)

		local best, bestPart = findBest(char, byUser, me, def.meleeRange)
		if not best then lastStatus = "no visible enemy in melee range"; return end

		if inMeleeArc(char, bestPart.Position, def) then
			local cam = workspace.CurrentCamera
			local v, onScreen = cam and cam:WorldToViewportPoint(bestPart.Position)
			KnifeSys.primary(onScreen and Vector2.new(v.X, v.Y) or nil)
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
	function M.Toggle()
		if enabled then M.Disable() else M.Enable() end
	end
	function M.Status()
		return { enabled = enabled, status = lastStatus, melee = meleeCount, team = lastTeam }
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
end)()
genv.KvG_AutoKnife = AutoKnife

-- ============================= ENGINE: AIMBOT (redirect klik tembak manual) =============================
local Aimbot = (function()
	local CFG = {
		START_ENABLED = true,
		TOGGLE_KEY = Enum.KeyCode.L,
		AIM_PARTS = { "Head", "UpperTorso", "Torso", "HumanoidRootPart" },
		AIM_PART_WEIGHTS = { Head = 1, UpperTorso = 3, Torso = 3, HumanoidRootPart = 2 },
		FALLBACK_RANGE = 300,
		HIT_CHANCE_PERCENT = 75,
		MISS_OFFSET_STUDS = 3,
	}

	local hookOk = type(hookfunction) == "function" and type(newcclosure) == "function"

	local GunSys = req(RS.Client.Systems.Gun)
	local WeaponRaycast = req(RS.Shared.Util.WeaponRaycast)
	local WeaponCodec = req(RS.Shared.Util.WeaponCodec)
	local ShiftlockStates = req(RS.Client.Systems.Shiftlock.ShiftlockStates)
	local MatchState = req(RS.Client.Systems.Matches.MatchState)
	assert(GunSys and GunSys.get and GunSys.primary, "KvG: Systems.Gun tidak punya get/primary")
	assert(WeaponRaycast and WeaponRaycast.cast and WeaponRaycast.parameters, "KvG: WeaponRaycast tidak ditemukan")
	assert(MatchState and MatchState.get, "KvG: Systems.Matches.MatchState tidak ditemukan")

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

	local function isAlive(char)
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		return hum ~= nil and hum.Health > 0
	end

	-- snapshot match: lewat require() kalau datanya hidup; kalau kosong/stale (beberapa executor
	-- PC memberi salinan modul yang terputus dari game sungguhan), cari lewat getgc sebagai cadangan.
	local function participantsByUserId()
		local snap
		local okReq, s = pcall(MatchState.get)
		if okReq and type(s) == "table" and type(s.participants) == "table" then
			for _, pt in pairs(s.participants) do
				if type(pt) == "table" and pt.userId == lp.UserId then snap = s; break end
			end
		end
		if not snap and type(getgc) == "function" then
			pcall(function()
				for _, t in ipairs(getgc(true)) do
					if type(t) == "table" then
						local parts = rawget(t, "participants")
						if type(parts) == "table" then
							for _, pt in pairs(parts) do
								if type(pt) == "table" and rawget(pt, "userId") == lp.UserId then snap = t; break end
							end
						end
					end
					if snap then break end
				end
			end)
		end
		if not snap then return nil end
		local byUser = {}
		for _, pt in pairs(snap.participants) do
			if type(pt) == "table" and pt.userId ~= nil then byUser[pt.userId] = pt end
		end
		return byUser
	end

	local function clear(origin, part, enemyChar, myChar)
		local dir = part.Position - origin
		if dir.Magnitude < 0.01 then return false end
		local hit = WeaponRaycast.cast(origin, dir + dir.Unit * 2, WeaponRaycast.parameters(myChar), true)
		return hit ~= nil and hit.Instance:IsDescendantOf(enemyChar)
	end

	local function findVisiblePart(cam, myChar, enemyChar, range)
		local camPos = cam.CFrame.Position
		local pivot = myChar:GetPivot().Position
		local candidates, totalWeight = {}, 0
		for _, name in ipairs(CFG.AIM_PARTS) do
			local part = enemyChar:FindFirstChild(name)
			if part and part:IsA("BasePart") then
				local v, onScreen = cam:WorldToViewportPoint(part.Position)
				if onScreen
					and (part.Position - pivot).Magnitude <= range
					and clear(camPos, part, enemyChar, myChar)
					and clear(pivot, part, enemyChar, myChar) then
					local w = CFG.AIM_PART_WEIGHTS[name] or 1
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

	local lastStatus = "idle (belum pernah klik manual)"
	local hitShots, missShots = 0, 0

	-- dipanggil DARI DALAM hook, pada saat pemain benar-benar menembak manual (klik asli diproses game)
	local function computeRedirect(originalScreenPos)
		local gunState = GunSys.get()
		local tool = gunState and gunState.equipped
		local char = lp.Character
		if not (tool and isAlive(char)) then return originalScreenPos end
		local byUser = participantsByUserId()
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
				if isAlive(ec) then
					local part, screen = findVisiblePart(cam, char, ec, range)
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
			-- game memaksa arah tembak lewat tengah layar saat shiftlock; satu-satunya cara mengarahkan
			-- tembakan manual adalah memutar kamera TEPAT SEBELUM tembakan asli diproses (snap instan).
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
		originalFn = hookfunction(GunSys.primary, newcclosure(function(screenPos)
			local ok, result = pcall(computeRedirect, screenPos)
			local redirected = ok and result or screenPos
			if not ok then lastStatus = "error saat redirect: " .. tostring(result) end
			return originalFn(redirected)
		end))
		hooked = true
	end

	local function removeHook()
		if not hooked then return end
		pcall(hookfunction, GunSys.primary, originalFn)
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
	function M.Toggle()
		if enabled then M.Disable() else M.Enable() end
	end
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
end)()
genv.KvG_Aimbot = Aimbot

-- ============================= MENU UI =============================
local okParent, parent = pcall(function() return gethui and gethui() end)
if not (okParent and parent) then parent = lp:WaitForChild("PlayerGui") end

local gui = Instance.new("ScreenGui")
gui.Name = "KvGMenu"
gui.ResetOnSpawn = false
gui.DisplayOrder = 100
gui.Parent = parent

local pill = Instance.new("TextButton")
pill.Size = UDim2.fromOffset(46, 46)
pill.Position = UDim2.new(0, 12, 0.5, -23)
pill.Text = "KvG"
pill.Font = Enum.Font.GothamBold
pill.TextSize = 14
pill.TextColor3 = Color3.new(1, 1, 1)
pill.BackgroundColor3 = Color3.fromRGB(35, 35, 40)
pill.BorderSizePixel = 0
pill.Parent = gui
Instance.new("UICorner", pill).CornerRadius = UDim.new(1, 0)

local panel = Instance.new("Frame")
panel.Size = UDim2.fromOffset(260, 230)
panel.AnchorPoint = Vector2.new(0.5, 0.5)
panel.Position = UDim2.new(0.5, 0, 0.5, 0)
panel.BackgroundColor3 = Color3.fromRGB(24, 24, 28)
panel.BorderSizePixel = 0
panel.Parent = gui
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 10)

local tabBar = Instance.new("Frame")
tabBar.Size = UDim2.new(1, -16, 0, 30)
tabBar.Position = UDim2.new(0, 8, 0, 8)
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

-- baris +/- untuk atur persentase kena (0-100)
local function makeHitChanceRow(parentFrame, yPos, engine)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, 28)
	row.Position = UDim2.new(0, 0, 0, yPos)
	row.BackgroundTransparency = 1
	row.Parent = parentFrame

	local minus = Instance.new("TextButton")
	minus.Size = UDim2.fromOffset(28, 28)
	minus.Text = "-5"
	minus.Font = Enum.Font.GothamBold
	minus.TextSize = 13
	minus.TextColor3 = Color3.new(1, 1, 1)
	minus.BackgroundColor3 = Color3.fromRGB(55, 55, 62)
	minus.BorderSizePixel = 0
	minus.Parent = row
	Instance.new("UICorner", minus).CornerRadius = UDim.new(0, 6)

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, -124, 1, 0)
	label.Position = UDim2.new(0, 32, 0, 0)
	label.BackgroundTransparency = 1
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Font = Enum.Font.GothamBold
	label.TextSize = 13
	label.Text = "Persen kena: " .. engine.GetHitChance() .. "%"
	label.Parent = row

	local plus = Instance.new("TextButton")
	plus.Size = UDim2.fromOffset(28, 28)
	plus.Position = UDim2.new(1, -28, 0, 0)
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

local function makePage(engine, withHitChance)
	local page = Instance.new("Frame")
	page.Size = UDim2.new(1, -16, 1, -48)
	page.Position = UDim2.new(0, 8, 0, 46)
	page.BackgroundTransparency = 1
	page.Parent = panel

	local toggleBtn = Instance.new("TextButton")
	toggleBtn.Size = UDim2.new(1, 0, 0, 32)
	toggleBtn.Font = Enum.Font.GothamBold
	toggleBtn.TextSize = 14
	toggleBtn.TextColor3 = Color3.new(1, 1, 1)
	toggleBtn.BorderSizePixel = 0
	toggleBtn.Parent = page
	Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(0, 6)
	toggleBtn.Activated:Connect(engine.Toggle)

	local hitChanceLabel
	local statusY = 38
	if withHitChance then
		hitChanceLabel = makeHitChanceRow(page, 38, engine)
		statusY = 70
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

local shootPage, shootBtn, shootStatus = makePage(AutoShoot, true)
local knifePage, knifeBtn, knifeStatus = makePage(AutoKnife, false)
local aimbotPage, aimbotBtn, aimbotStatus = makePage(Aimbot, true)
knifePage.Visible = false
aimbotPage.Visible = false

local function setTab(active)
	shootPage.Visible = active == "shoot"
	knifePage.Visible = active == "knife"
	aimbotPage.Visible = active == "aimbot"
	tabShoot.BackgroundColor3 = active == "shoot" and Color3.fromRGB(70, 130, 180) or Color3.fromRGB(45, 45, 52)
	tabKnife.BackgroundColor3 = active == "knife" and Color3.fromRGB(70, 130, 180) or Color3.fromRGB(45, 45, 52)
	tabAimbot.BackgroundColor3 = active == "aimbot" and Color3.fromRGB(70, 130, 180) or Color3.fromRGB(45, 45, 52)
end
tabShoot.Activated:Connect(function() setTab("shoot") end)
tabKnife.Activated:Connect(function() setTab("knife") end)
tabAimbot.Activated:Connect(function() setTab("aimbot") end)
setTab("shoot")

-- tombol KvG bisa diseret; kalau tidak bergeser (cuma tap/klik), panel ditoggle
do
	local dragging = false
	local dragInput, dragStart, startPos
	local moved = false
	local DRAG_THRESHOLD = 6
	local function update(input)
		local delta = input.Position - dragStart
		if delta.Magnitude > DRAG_THRESHOLD then moved = true end
		pill.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
	end
	pill.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			moved = false
			dragStart = input.Position
			startPos = pill.Position
			dragInput = input
			input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
					if not moved then
						panel.Visible = not panel.Visible
					end
				end
			end)
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if dragging and input == dragInput and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			update(input)
		end
	end)
end

local hbConn
hbConn = RunService.Heartbeat:Connect(function()
	local ss = AutoShoot.Status()
	shootBtn.Text = ("AutoShoot [K]: %s"):format(ss.enabled and "ON" or "OFF")
	shootBtn.BackgroundColor3 = ss.enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
	shootStatus.Text = ("status: %s\nshots: %d (kena %d / meleset %d)\nteam: %s")
		:format(tostring(ss.status), ss.shots or 0, ss.hits or 0, ss.misses or 0, tostring(ss.team))

	local ks = AutoKnife.Status()
	knifeBtn.Text = ("AutoKnife [J]: %s"):format(ks.enabled and "ON" or "OFF")
	knifeBtn.BackgroundColor3 = ks.enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
	knifeStatus.Text = ("status: %s\ntebasan: %d\nteam: %s"):format(tostring(ks.status), ks.melee or 0, tostring(ks.team))

	local as = Aimbot.Status()
	aimbotBtn.Text = ("Aimbot [L]: %s"):format(as.enabled and "ON" or "OFF")
	aimbotBtn.BackgroundColor3 = as.enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
	aimbotStatus.Text = ("status: %s\nredirect: %d (kena %d / meleset %d)")
		:format(tostring(as.status), (as.hits or 0) + (as.misses or 0), as.hits or 0, as.misses or 0)
end)

local MenuM = {}
function MenuM.Destroy()
	if hbConn then hbConn:Disconnect(); hbConn = nil end
	pcall(AutoShoot.Destroy)
	pcall(AutoKnife.Destroy)
	pcall(Aimbot.Destroy)
	if gui then gui:Destroy(); gui = nil end
	if genv.KvG_Menu == MenuM then genv.KvG_Menu = nil end
end
genv.KvG_Menu = MenuM
return MenuM
