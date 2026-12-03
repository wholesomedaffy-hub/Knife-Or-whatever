-- KvG Menu - gabungan AutoShoot + AutoKnife, satu menu bertab, bisa disembunyikan lewat tombol kecil "KvG"
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local lp = Players.LocalPlayer
local genv = (getgenv and getgenv()) or _G

if genv.KvG_Menu then pcall(genv.KvG_Menu.Destroy); genv.KvG_Menu = nil end
if genv.KvG_AutoShoot then pcall(genv.KvG_AutoShoot.Destroy); genv.KvG_AutoShoot = nil end
if genv.KvG_AutoKnife then pcall(genv.KvG_AutoKnife.Destroy); genv.KvG_AutoKnife = nil end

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

	local function participantsByUserId()
		local snap = MatchState.get()
		if type(snap) ~= "table" or type(snap.participants) ~= "table" then return nil end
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
	local fireCount = 0
	local lastTeam = nil
	local aimPart = nil

	local function step()
		aimPart = nil
		local gunState = GunSys.get()
		if not (gunState and gunState.equipped) then lastStatus = "no gun equipped"; return end
		local tool = gunState.equipped
		local char = lp.Character
		if not isAlive(char) then lastStatus = "local character dead"; return end
		if tool:GetAttribute("CanUse") ~= true then lastStatus = "weapon not usable (CanUse false)"; return end
		if gunState.nextAttackAt and workspace:GetServerTimeNow() < gunState.nextAttackAt then
			lastStatus = "cooldown"; return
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

		if not best then lastStatus = "no visible enemy"; return end

		local aimScreen = best.screen
		if isInShiftlock() then
			if CFG.SHIFTLOCK_CAMERA_AIM then aimPart = best.part end
			local ray = cam:ViewportPointToRay(center.X, center.Y)
			local hit = WeaponRaycast.cast(ray.Origin, ray.Direction * range, WeaponRaycast.parameters(char), true)
			if not (hit and hit.Instance:IsDescendantOf(best.char)) then
				lastStatus = CFG.SHIFTLOCK_CAMERA_AIM and "turning camera to enemy (shiftlock)"
					or "enemy visible, crosshair not on enemy (shiftlock)"
				return
			end
			aimScreen = center
		end

		GunSys.primary(aimScreen)
		fireCount += 1
		lastStatus = "fired at " .. best.player.Name
	end

	local function renderAim()
		local part = aimPart
		if not part or not part.Parent then return end
		local cam = workspace.CurrentCamera
		if not cam then return end
		cam.CFrame = CFrame.lookAt(cam.CFrame.Position, part.Position)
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
		lastStatus = "disabled"
	end
	function M.Toggle()
		if enabled then M.Disable() else M.Enable() end
	end
	function M.Status()
		return { enabled = enabled, status = lastStatus, shots = fireCount, team = lastTeam }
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

-- ============================= ENGINE: AUTOKNIFE =============================
local AutoKnife = (function()
	local CFG = {
		START_ENABLED = true,
		TOGGLE_KEY = Enum.KeyCode.J,
		AIM_PARTS = { "UpperTorso", "Torso", "HumanoidRootPart", "Head" },
		LEAD_ITERATIONS = 4,
		FALLBACK_MELEE_RANGE = 6,
		FALLBACK_MELEE_WIDTH = 2.5,
		FALLBACK_THROW_RANGE = 2000,
		FALLBACK_THROW_SPEED = 96,
		PING_MARGIN = 0.05,
	}

	local KnifeSys = req(RS.Client.Systems.Knife)
	local WeaponRaycast = req(RS.Shared.Util.WeaponRaycast)
	local WeaponCodec = req(RS.Shared.Util.WeaponCodec)
	local MatchState = req(RS.Client.Systems.Matches.MatchState)
	assert(KnifeSys and KnifeSys.get and KnifeSys.primary and KnifeSys.charge and KnifeSys.throw,
		"KvG: Systems.Knife tidak punya get/primary/charge/throw")
	assert(WeaponRaycast and WeaponRaycast.cast and WeaponRaycast.parameters, "KvG: WeaponRaycast tidak ditemukan")
	assert(MatchState and MatchState.get, "KvG: Systems.Matches.MatchState tidak ditemukan")

	local defCache = setmetatable({}, { __mode = "k" })
	local function weaponDef(tool)
		local cached = defCache[tool]
		if cached then return cached end
		local def = {
			meleeRange = CFG.FALLBACK_MELEE_RANGE,
			meleeWidth = CFG.FALLBACK_MELEE_WIDTH,
			throwRange = CFG.FALLBACK_THROW_RANGE,
			throwSpeed = CFG.FALLBACK_THROW_SPEED,
		}
		local attr = tool:GetAttribute("CombatDefinition")
		if typeof(attr) == "string" and WeaponCodec and WeaponCodec.decode then
			local ok, decoded = pcall(WeaponCodec.decode, attr)
			if ok and type(decoded) == "table" then
				if type(decoded.primary) == "table" then
					if type(decoded.primary.range) == "number" then def.meleeRange = decoded.primary.range end
					if type(decoded.primary.meleeWidth) == "number" then def.meleeWidth = decoded.primary.meleeWidth end
				end
				if type(decoded.secondary) == "table" then
					if type(decoded.secondary.range) == "number" then def.throwRange = decoded.secondary.range end
					if type(decoded.secondary.projectileSpeed) == "number" and decoded.secondary.projectileSpeed > 0 then
						def.throwSpeed = decoded.secondary.projectileSpeed
					end
				end
			end
		end
		defCache[tool] = def
		return def
	end

	local function isAlive(char)
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		return hum ~= nil and hum.Health > 0
	end

	local function participantsByUserId()
		local snap = MatchState.get()
		if type(snap) ~= "table" or type(snap.participants) ~= "table" then return nil end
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

	local function predictThrowPoint(originPos, targetPart, speed)
		local targetPos = targetPart.Position
		local vel = Vector3.new()
		local targetChar = targetPart.Parent
		local targetHrp = targetChar and targetChar:FindFirstChild("HumanoidRootPart")
		if targetHrp and targetHrp:IsA("BasePart") then vel = targetHrp.AssemblyLinearVelocity end
		local predicted = targetPos
		for _ = 1, CFG.LEAD_ITERATIONS do
			local dist = (predicted - originPos).Magnitude
			local t = dist / speed + CFG.PING_MARGIN
			predicted = targetPos + vel * t
		end
		return predicted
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
	local meleeCount, throwCount = 0, 0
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

		if state.charging then
			if not state.readyToThrow then lastStatus = "charging throw"; return end
			local best, bestPart = findBest(char, byUser, me, def.throwRange)
			local handle = tool:FindFirstChild("Handle")
			local cam = workspace.CurrentCamera
			if best and bestPart and handle and cam then
				local predicted = predictThrowPoint(handle.Position, bestPart, def.throwSpeed)
				local v, onScreen = cam:WorldToViewportPoint(predicted)
				KnifeSys.throw(onScreen and Vector2.new(v.X, v.Y) or nil)
				throwCount += 1
				lastStatus = "thrown at " .. best.Name
			else
				KnifeSys.throw()
				lastStatus = "thrown (target hilang, melepas charge)"
			end
			return
		end

		local best, bestPart, bestDist = findBest(char, byUser, me, def.throwRange)
		if not best then lastStatus = "no visible enemy"; return end

		if inMeleeArc(char, bestPart.Position, def) then
			local cam = workspace.CurrentCamera
			local v, onScreen = cam and cam:WorldToViewportPoint(bestPart.Position)
			KnifeSys.primary(onScreen and Vector2.new(v.X, v.Y) or nil)
			meleeCount += 1
			lastStatus = "stabbed " .. best.Name
		elseif bestDist and bestDist <= def.throwRange then
			KnifeSys.charge(true)
			lastStatus = "start charging throw at " .. best.Name
		else
			lastStatus = "enemy out of range"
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
		return { enabled = enabled, status = lastStatus, melee = meleeCount, throws = throwCount, team = lastTeam }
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
panel.Size = UDim2.fromOffset(240, 200)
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

local tabShoot = Instance.new("TextButton")
tabShoot.Size = UDim2.new(0.5, -3, 1, 0)
tabShoot.Text = "AutoShoot"
tabShoot.Font = Enum.Font.GothamBold
tabShoot.TextSize = 13
tabShoot.TextColor3 = Color3.new(1, 1, 1)
tabShoot.BackgroundColor3 = Color3.fromRGB(45, 45, 52)
tabShoot.BorderSizePixel = 0
tabShoot.Parent = tabBar
Instance.new("UICorner", tabShoot).CornerRadius = UDim.new(0, 6)

local tabKnife = Instance.new("TextButton")
tabKnife.Size = UDim2.new(0.5, -3, 1, 0)
tabKnife.Position = UDim2.new(0.5, 3, 0, 0)
tabKnife.Text = "AutoKnife"
tabKnife.Font = Enum.Font.GothamBold
tabKnife.TextSize = 13
tabKnife.TextColor3 = Color3.new(1, 1, 1)
tabKnife.BackgroundColor3 = Color3.fromRGB(45, 45, 52)
tabKnife.BorderSizePixel = 0
tabKnife.Parent = tabBar
Instance.new("UICorner", tabKnife).CornerRadius = UDim.new(0, 6)

local function makePage(engine, keyLabel, name)
	local page = Instance.new("Frame")
	page.Size = UDim2.new(1, -16, 1, -48)
	page.Position = UDim2.new(0, 8, 0, 46)
	page.BackgroundTransparency = 1
	page.Parent = panel

	local toggleBtn = Instance.new("TextButton")
	toggleBtn.Size = UDim2.new(1, 0, 0, 34)
	toggleBtn.Font = Enum.Font.GothamBold
	toggleBtn.TextSize = 14
	toggleBtn.TextColor3 = Color3.new(1, 1, 1)
	toggleBtn.BorderSizePixel = 0
	toggleBtn.Parent = page
	Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(0, 6)
	toggleBtn.Activated:Connect(engine.Toggle)

	local status = Instance.new("TextLabel")
	status.Size = UDim2.new(1, 0, 1, -42)
	status.Position = UDim2.new(0, 0, 0, 42)
	status.BackgroundTransparency = 1
	status.TextColor3 = Colo
