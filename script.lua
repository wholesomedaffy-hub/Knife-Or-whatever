-- KvG AutoShoot - Knife VS Gun DUELS
-- Menembak otomatis ke lawan duel yang terlihat, memakai Gun system bawaan game.
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local lp = Players.LocalPlayer

local genv = (getgenv and getgenv()) or _G
if genv.KvG_AutoShoot then
	pcall(genv.KvG_AutoShoot.Destroy)
	genv.KvG_AutoShoot = nil
end

local CFG = {
	START_ENABLED = true,
	-- dipakai hanya jika definisi senjata tidak punya range (belum dikalibrasi)
	FALLBACK_RANGE = 300,
	-- urutan bagian tubuh yang dicoba untuk dibidik
	AIM_PARTS = { "Head", "UpperTorso", "Torso", "HumanoidRootPart" },
	BUTTON_TEXT = "AutoShoot",
	-- tombol keyboard (PC) untuk ON/OFF; isi nil untuk menonaktifkan
	TOGGLE_KEY = Enum.KeyCode.K,
	-- saat shiftlock aktif: putar kamera ke musuh supaya crosshair tengah mengenai dia
	SHIFTLOCK_CAMERA_AIM = true,
}

local AIM_BIND_NAME = "KvGAutoShootAim"

local function req(inst)
	local ok, m = pcall(require, inst)
	return ok and m or nil
end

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

-- snapshot match dari server: { participants = { {userId, teamId, alive, connected, kills} }, teams = {...} }
local function participantsByUserId()
	local snap = MatchState.get()
	if type(snap) ~= "table" or type(snap.participants) ~= "table" then return nil end
	local byUser = {}
	for _, pt in pairs(snap.participants) do
		if type(pt) == "table" and pt.userId ~= nil then byUser[pt.userId] = pt end
	end
	return byUser
end

-- true jika garis dari origin ke part pertama kali mengenai karakter musuh
local function clear(origin, part, enemyChar, myChar)
	local dir = part.Position - origin
	if dir.Magnitude < 0.01 then return false end
	local hit = WeaponRaycast.cast(origin, dir + dir.Unit * 2, WeaponRaycast.parameters(myChar), true)
	return hit ~= nil and hit.Instance:IsDescendantOf(enemyChar)
end

local function findVisiblePart(cam, myChar, enemyChar, range)
	local camPos = cam.CFrame.Position
	local pivot = myChar:GetPivot().Position -- asal peluru hitscan (lihat Hitscan.capture)
	for _, name in ipairs(CFG.AIM_PARTS) do
		local part = enemyChar:FindFirstChild(name)
		if part and part:IsA("BasePart") then
			local v, onScreen = cam:WorldToViewportPoint(part.Position)
			if onScreen
				and (part.Position - pivot).Magnitude <= range
				and clear(camPos, part, enemyChar, myChar)
				and clear(pivot, part, enemyChar, myChar) then
				return part, Vector2.new(v.X, v.Y)
			end
		end
	end
	return nil
end

local lastStatus = "idle"
local fireCount = 0
local lastTeam = nil
-- bagian tubuh musuh yang sedang diikuti kamera (hanya di shiftlock); diisi step(), dipakai renderAim()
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
		-- di shiftlock game memaksa bidikan ke tengah layar (WeaponAim.point)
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

-- dipanggil tiap frame render, tepat setelah script kamera game
local function renderAim()
	local part = aimPart
	if not part or not part.Parent then return end
	local cam = workspace.CurrentCamera
	if not cam then return end
	cam.CFrame = CFrame.lookAt(cam.CFrame.Position, part.Position)
end

-- ===== kontrol on/off + tombol =====
local conn, gui, button, keyConn
local enabled = false

local function refreshButton()
	if button then
		local keyHint = CFG.TOGGLE_KEY and (" [" .. CFG.TOGGLE_KEY.Name .. "]") or ""
		button.Text = CFG.BUTTON_TEXT .. keyHint .. ": " .. (enabled and "ON" or "OFF")
		button.BackgroundColor3 = enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
	end
end

local M = {}
function M.Enable()
	if conn then return end
	enabled = true
	conn = RunService.Heartbeat:Connect(function()
		local ok, err = pcall(step)
		if not ok then lastStatus = "error: " .. tostring(err); aimPart = nil end
	end)
	RunService:BindToRenderStep(AIM_BIND_NAME, Enum.RenderPriority.Camera.Value + 1, renderAim)
	refreshButton()
end
function M.Disable()
	enabled = false
	if conn then conn:Disconnect(); conn = nil end
	pcall(RunService.UnbindFromRenderStep, RunService, AIM_BIND_NAME)
	aimPart = nil
	lastStatus = "disabled"
	refreshButton()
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
	if gui then gui:Destroy(); gui = nil; button = nil end
	if genv.KvG_AutoShoot == M then genv.KvG_AutoShoot = nil end
end

local okParent, parent = pcall(function() return gethui and gethui() end)
if not (okParent and parent) then parent = lp:WaitForChild("PlayerGui") end
gui = Instance.new("ScreenGui")
gui.Name = "KvGAutoShoot"
gui.ResetOnSpawn = false
gui.DisplayOrder = 100
gui.Parent = parent
button = Instance.new("TextButton")
button.Size = UDim2.fromOffset(170, 38)
button.Position = UDim2.new(0, 12, 0.5, 0)
button.TextColor3 = Color3.new(1, 1, 1)
button.Font = Enum.Font.GothamBold
button.TextSize = 14
button.BorderSizePixel = 0
button.Parent = gui
button.Activated:Connect(M.Toggle)

if CFG.TOGGLE_KEY then
	keyConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if not gameProcessed and input.KeyCode == CFG.TOGGLE_KEY then M.Toggle() end
	end)
end

genv.KvG_AutoShoot = M
if CFG.START_ENABLED then M.Enable() else M.Disable() end
return M
