-- KvG Menu v5
-- Perubahan dari v4 (lihat komentar "LAGFIX" di tiap bagian):
--   LAGFIX (akar masalah lobby lag + menu kerasa lambat kebuka): Shared.GetParticipants() dulu
--           jatuh ke scanGC() -- scan SELURUH heap Lua (getgc(true)) -- setiap kali MatchState.get()
--           valid tapi kosong (persis kondisi di lobby: belum ada match, participants memang kosong).
--           Karena AutoKnife manggil GetParticipants() TIAP FRAME tanpa syarat (buat auto-equip),
--           di lobby ini jadi scan getgc(true) penuh tiap ~1 detik TERUS MENERUS selama menu aktif --
--           itu yang bikin lobby lag dan kenapa klik tombol kerasa delay (thread utama ke-blok
--           scanGC). Fix: kalau require() MatchState masih hidup dan balikin tabel participants yang
--           valid (walau kosong), itu DIPERCAYA sebagai "memang belum ada match" -- tidak usah
--           scanGC sama sekali. scanGC cuma dipanggil kalau require()-nya sendiri yang rusak/stale
--           (sesuai niat aslinya di v1), dan sekarang pakai backoff (1s -> 2s -> 4s -> cap 8s) biar
--           tidak nge-spam getgc(true) kalau kasus itu beneran kejadian.
--   LAGFIX (akar masalah duel lag): AIM_PARTS sekarang 16 part (v4, buat tangan+kaki), dan tiap part
--           butuh 2 raycast (ClearLine dari kamera + dari pivot) = sampai 32 raycast per musuh per
--           frame, dikali jumlah musuh, dikali 60 frame/detik kalau dijalanin tiap Heartbeat -- berat
--           banget pas duel rame. Fix: loop pencarian musuh (FindVisiblePart) di AutoShoot dan
--           AutoKnife sekarang di-throttle ke SCAN_HZ (default 20x/detik) terpisah dari Heartbeat,
--           pakai os.clock(). Target yang dipilih di-cache di antara dua scan, tapi posisi part-nya
--           tetap dibaca LIVE tiap tembak/tebas (part.Position dibaca ulang, bukan ikut di-cache),
--           jadi akurasi tembak tidak berkurang, cuma FREKUENSI nyari ulang "siapa musuh terdekat
--           yang kelihatan" yang diturunkan -- selisih maksimal 50ms, tidak kerasa di gameplay.
--           Aimbot punyaku TIDAK ikut ditaruh throttle ini karena cuma jalan sekali per klik beneran
--           (bukan tiap frame), jadi bukan sumber lag per-frame.

-- KvG Menu v4
-- Perubahan dari v3 (lihat komentar "FIX"/"REVERT"/"OP" di tiap bagian):
--   REVERT: visibility check AutoShoot/Aimbot balik ke v2 (satu titik Position, garis bersih dari
--           KAMERA *dan* dari BADAN wajib dua-duanya, bukan sampling 7 titik yang kemarin "ampas").
--   OP:     "kelihatan dikit langsung kena" sekarang dicapai dengan memperluas daftar part yang
--           dianggap valid target (tangan + kaki, R15, sudah dicek ke karakter asli lewat Superbia
--           Eval: LeftHand/RightHand, LeftFoot/RightFoot, dst - bukan ngarang), bukan dengan
--           melonggarkan syarat visibility.
--   FIX:    bug menu kebuka/ketutup sendiri pas klik di layar manapun. Akar masalah yang kebukti
--           lewat Superbia Eval (lihat chat): AutoShoot fallback-fire (VIM:SendMouseButtonEvent)
--           beneran mengirim klik sistem di posisi layar manapun targetnya berada, dan executor di
--           PC kamu (Delta) sering masuk fallback ini karena GunSys.get().equipped sering kosong/
--           tidak sinkron dengan Tool asli. Klik sintetis itu bisa kebetulan jatuh di atas tombol
--           KvG dan keanggep "klik tombol" oleh Roblox -> toggle panel. Fix: pill menu sekarang
--           mengabaikan input selama Shared.internalFire true (ditandai oleh fire sintetis kita
--           sendiri), ditambah verifikasi manual posisi klik beneran di dalam kotak tombol, ditambah
--           debounce kecil sebagai jaring pengaman tambahan. Ini juga yang bikin drag tombol di PC
--           lebih baik, karena drag gak lagi ke-interupsi oleh klik sintetis yang nyasar.
--   FIX:    loading lebih cepat - semua module (Gun/Knife/WeaponRaycast/WeaponCodec/Shiftlock/
--           MatchState) sekarang direquire SEKALI di Shared dan dipakai bersama oleh ketiga engine
--           (dulu Gun & WeaponCodec direquire ulang terpisah di AutoShoot dan Aimbot), plus sampling
--           7 titik yang berat dihapus (balik ke 1 titik) -> step() per frame jauh lebih ringan.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local lp = Players.LocalPlayer
local genv = (getgenv and getgenv()) or _G

for _, name in ipairs({ "KvG_Menu", "KvG_AutoShoot", "KvG_AutoKnife", "KvG_Aimbot", "KvG_Shared" }) do
	if genv[name] then pcall(function() if genv[name].Destroy then genv[name].Destroy() end end); genv[name] = nil end
end

local function req(inst)
	local ok, m = pcall(require, inst)
	return ok and m or nil
end

----------------------------------------------------------------------------------------
-- SHARED: module di-require sekali di sini (FIX loading), snapshot pertandingan di-cache,
-- flag internalFire (dipakai juga oleh FIX menu di bawah), daftar part R15 lengkap (tangan+kaki),
-- dan visibility check versi v2 (satu titik, dua syarat garis bersih wajib semua).
----------------------------------------------------------------------------------------
local Shared = {}
genv.KvG_Shared = Shared
Shared.internalFire = false -- true selagi AutoShoot/AutoKnife memanggil GunSys.primary/KnifeSys.primary
                             -- ATAU VIM fallback sendiri, supaya (a) hook Aimbot cuma lewatkan saja,
                             -- (b) menu KvG tidak ikut ke-toggle oleh klik sintetis itu.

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

-- Daftar part R15 (dicek langsung ke karakter kamu lewat Superbia Eval: RigType R15, semua nama di
-- bawah ini memang ada). Kalau suatu saat ketemu musuh R6 (part "Left Arm"/"Right Arm"/dst, satu
-- part per anggota badan), FindVisiblePart otomatis skip nama yang tidak ada lewat FindFirstChild,
-- jadi tidak error, tapi hitbox tangan/kaki R6 TIDAK akan kena sampai list ini ditambah nama R6-nya.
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
	local GC_RESCAN_BASE = 1.0   -- interval awal scanGC kalau require() MatchState beneran rusak/stale
	local GC_RESCAN_MAX = 8.0    -- LAGFIX: backoff naik tiap scan kosong berturut-turut, dicap di sini
	local gcInterval = GC_RESCAN_BASE
	local gcEmptyStreak = 0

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

	-- Mengembalikan { [userId] = participantTable }, atau nil kalau tidak ada info match sama sekali.
	--
	-- LAGFIX: dulu, begitu loop di bawah tidak menemukan userId kita di dalam 's.participants' --
	-- yang SAH terjadi di lobby/intermission karena memang belum ada match -- kode jatuh ke scanGC(),
	-- yaitu getgc(true) scan SELURUH heap Lua, diulang tiap ~1 detik selama di lobby TANPA BATAS
	-- WAKTU (karena tetap tidak ketemu, cache tetap nil, jadi tetap dicoba lagi tiap interval). Itu
	-- sumber utama lobby lag + menu kerasa delay (thread utama ke-blok scan berat itu).
	--
	-- Sekarang: kalau require() MatchState masih HIDUP dan balikin struktur yang valid (s adalah
	-- tabel, s.participants adalah tabel -- walau isinya kosong atau tidak memuat kita), itu
	-- DIPERCAYA sebagai jawaban sah "memang belum ada match" dan TIDAK memicu scanGC sama sekali.
	-- scanGC() cuma jadi fallback untuk skenario yang benar-benar dimaksud semula: require() ERROR
	-- atau balikin sesuatu yang bukan struktur match sama sekali (modul stale/disconnected di
	-- sebagian executor PC, sesuai catatan v1 asli).
	function Shared.GetParticipants()
		local okReq, s = pcall(Shared.MatchState.get)
		local structurallyValid = okReq and type(s) == "table" and type(s.participants) == "table"

		if structurallyValid then
			local byUser, foundSelf = {}, false
			for _, pt in pairs(s.participants) do
				if type(pt) == "table" and pt.userId ~= nil then
					byUser[pt.userId] = pt
					if pt.userId == lp.UserId then foundSelf = true end
				end
			end
			-- require() terbukti hidup & valid -> reset backoff, tidak perlu scanGC apapun hasilnya.
			gcInterval, gcEmptyStreak = GC_RESCAN_BASE, 0
			if foundSelf then
				cachedByUser, cachedAt = byUser, os.clock()
				return byUser
			else
				cachedByUser, cachedAt = nil, os.clock()
				return nil -- sah: memang belum/tidak sedang dalam match, bukan tanda modul rusak
			end
		end

		-- Hanya sampai sini kalau require() MatchState beneran error atau balikin struktur asing.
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

-- REVERT ke v2: satu titik (part.Position), WAJIB garis bersih dari kamera DAN dari pivot badan kita
-- (dua-duanya, "and" bukan "or"). OP didapat dari Shared.ALL_BODY_PARTS yang sudah mencakup
-- tangan+kaki, bukan dari melonggarkan syarat ini.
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

----------------------------------------------------------------------------------------
-- ENGINE: AUTOSHOOT
----------------------------------------------------------------------------------------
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

	-- CATATAN: ini mengirim klik SISTEM beneran (VIM:SendMouseButtonEvent), bukan cuma panggilan
	-- fungsi lokal. Makanya dibungkus Shared.internalFire di 'fire()' bawah -> dipakai menu KvG
	-- buat tahu klik ini bukan klik manual kamu.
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

	-- LAGFIX: 16 part x 2 raycast/part x jumlah musuh, kalau dijalanin tiap Heartbeat (60Hz), berat
	-- banget pas duel rame. Scan musuh di-throttle ke SCAN_HZ, target yang KETEMU di-cache di antara
	-- dua scan, tapi posisinya (best.part.Position) tetap dibaca live tiap tembak -- akurasi tetap,
	-- cuma frekuensi "cari ulang siapa yang paling kelihatan" yang diturunkan.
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

		-- LAGFIX: loop raycast berat ini sekarang maksimal SCAN_HZ x/detik, bukan tiap Heartbeat.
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
		-- LAGFIX safety: sama seperti AutoKnife, kalau target hasil cache sudah hilang part-nya
		-- (mati/respawn di antara dua scan), jangan pakai, paksa scan ulang detik ini juga.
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

----------------------------------------------------------------------------------------
-- ENGINE: AUTOKNIFE (auto-equip pisau saat musuh deket + tebas; list part ikut diperluas)
----------------------------------------------------------------------------------------
-- CATATAN ASUMSI (belum diverifikasi di build sekarang): auto-equip pakai Humanoid:EquipTool(tool),
-- API Backpack/Tool standar Roblox. Game ini punya Systems.Gun/Systems.Knife dengan get()/primary()
-- sendiri, jadi ganti senjata BISA SAJA sebenarnya lewat remote custom, bukan Backpack biasa, dan
-- EquipTool() bisa tidak berefek/di-reject server. Cara cek cepat: equip manual pisau sekali lewat
-- tombol game asli, lalu cek remote apa yang terpanggil saat itu (lihat RS.Client.Systems.Knife di
-- Explorer); kalau beda, auto-equip harus manggil remote itu, bukan EquipTool.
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

	-- REVERT: satu titik + dua syarat garis bersih wajib (lewat Shared.FindVisiblePart v2),
	-- dipakai juga buat nyari target tebas yang valid (jarak melee ditentukan terpisah di bawah).
	local function visiblePart(myChar, enemyChar, maxRange)
		local cam = workspace.CurrentCamera
		if not cam then return nil end
		local part = Shared.FindVisiblePart(cam, myChar, enemyChar, maxRange, CFG.AIM_PARTS, CFG.AIM_PART_WEIGHTS)
		return part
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

	-- LAGFIX: findBest() raycast lewat Shared.FindVisiblePart (16 part x 2 raycast/musuh dalam
	-- melee range) juga di-throttle, konsisten dengan AutoShoot.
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
			cachedBest, cachedBestPart = findBest(char, byUser, me, def.meleeRange)
		end
		local best, bestPart = cachedBest, cachedBestPart
		-- LAGFIX safety: target hasil cache bisa saja mati/part-nya hilang di antara dua scan (interval
		-- maks 50ms). Kalau begitu, jangan pakai, paksa scan ulang detik ini juga.
		if bestPart and not bestPart.Parent then
			best, bestPart = nil, nil
			cachedBest, cachedBestPart = nil, nil
			lastScanAt = -math.huge
		end
		if not best then lastStatus = "no visible enemy in melee range"; return end

		if inMeleeArc(char, bestPart.Position, def) then
			local cam = workspace.CurrentCamera
			local v, onScreen
			if cam then v, onScreen = cam:WorldToViewportPoint(bestPart.Position) end
			Shared.CallAsInternal(KnifeSys.primary, onScreen and Vector2.new(v.X, v.Y) or nil)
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
	if CFG.TOGGLE_KEY then
		keyConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if not gameProcessed and input.KeyCode == CFG.TOGGLE_KEY then M.Toggle() end
		end)
	end
	if CFG.START_ENABLED then M.Enable() else M.Disable() end
	return M
end)() end)
if AutoKnife then genv.KvG_AutoKnife = AutoKnife end

----------------------------------------------------------------------------------------
-- ENGINE: AIMBOT (redirect klik manual)
----------------------------------------------------------------------------------------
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

----------------------------------------------------------------------------------------
-- MENU UI
-- FIX: pill mengabaikan input selama Shared.internalFire true (akar masalah "menu kebuka/ketutup
-- sendiri" - itu klik sintetis dari AutoShoot fallback, bukan klik kamu), ditambah verifikasi
-- manual posisi klik di dalam kotak tombol, ditambah debounce kecil. Drag tombol pakai jalur yang
-- sama, jadi gak lagi ke-interupsi klik sintetis -> drag di PC jadi lebih reliable.
----------------------------------------------------------------------------------------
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

	local statusY = 38
	if withHitChance then
		makeHitChanceRow(page, 38, engine)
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

local shootPage, shootBtn, shootStatus
if AutoShoot then shootPage, shootBtn, shootStatus = makePage(AutoShoot, true) else tabShoot.Visible = false end
local knifePage, knifeBtn, knifeStatus
if AutoKnife then knifePage, knifeBtn, knifeStatus = makePage(AutoKnife, false) else tabKnife.Visible = false end
local aimbotPage, aimbotBtn, aimbotStatus
if Aimbot then aimbotPage, aimbotBtn, aimbotStatus = makePage(Aimbot, true) else tabAimbot.Visible = false end
if knifePage then knifePage.Visible = false end
if aimbotPage then aimbotPage.Visible = false end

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
	local DRAG_THRESHOLD = 6
	local TOGGLE_DEBOUNCE = 0.2
	local lastToggleAt = -math.huge

	local function update(input)
		local delta = input.Position - dragStart
		if delta.Magnitude > DRAG_THRESHOLD then moved = true end
		pill.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
	end

	pill.InputBegan:Connect(function(input)
		-- FIX akar masalah: abaikan total kalau ini klik sintetis dari AutoShoot fallback (VIM).
		if Shared.internalFire then return end
		if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		-- FIX tambahan (defense in depth): verifikasi manual posisi klik beneran di dalam kotak
		-- tombol, jangan percaya penuh ke event routing GuiButton bawaan.
		local apos, asize = pill.AbsolutePosition, pill.AbsoluteSize
		local inBounds = input.Position.X >= apos.X and input.Position.X <= apos.X + asize.X
			and input.Position.Y >= apos.Y and input.Position.Y <= apos.Y + asize.Y
		if not inBounds then return end

		dragging = true
		moved = false
		dragStart = input.Position
		startPos = pill.Position
		dragInput = input
		if dragChangedConn then dragChangedConn:Disconnect() end
		dragChangedConn = input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End then
				dragging = false
				if not moved and not Shared.internalFire then
					local now = os.clock()
					if now - lastToggleAt >= TOGGLE_DEBOUNCE then
						lastToggleAt = now
						panel.Visible = not panel.Visible
					end
				end
			end
		end)
	end)
	dragInputChangedConn = UserInputService.InputChanged:Connect(function(input)
		if dragging and input == dragInput and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			update(input)
		end
	end)
end

local hbConn
hbConn = RunService.Heartbeat:Connect(function()
	if AutoShoot and shootBtn then
		local ss = AutoShoot.Status()
		shootBtn.Text = ("AutoShoot [K]: %s"):format(ss.enabled and "ON" or "OFF")
		shootBtn.BackgroundColor3 = ss.enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
		shootStatus.Text = ("status: %s\nshots: %d (kena %d / meleset %d)\nteam: %s")
			:format(tostring(ss.status), ss.shots or 0, ss.hits or 0, ss.misses or 0, tostring(ss.team))
	end

	if AutoKnife and knifeBtn then
		local ks = AutoKnife.Status()
		knifeBtn.Text = ("AutoKnife [J]: %s"):format(ks.enabled and "ON" or "OFF")
		knifeBtn.BackgroundColor3 = ks.enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
		knifeStatus.Text = ("status: %s\ntebasan: %d | auto-equip: %d\nteam: %s")
			:format(tostring(ks.status), ks.melee or 0, ks.autoEquip or 0, tostring(ks.team))
	end

	if Aimbot and aimbotBtn then
		local as = Aimbot.Status()
		aimbotBtn.Text = ("Aimbot [L]: %s"):format(as.enabled and "ON" or "OFF")
		aimbotBtn.BackgroundColor3 = as.enabled and Color3.fromRGB(40, 160, 80) or Color3.fromRGB(160, 50, 50)
		aimbotStatus.Text = ("status: %s\nredirect: %d (kena %d / meleset %d)")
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
