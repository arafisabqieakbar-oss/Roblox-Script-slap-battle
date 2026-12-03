--[[
    Slap Battles Companion (mobile GUI) + 20 optional toggles
    Target: Delta Executor (Android) - Roblox Luau

    What it does : shows your slap count + target progress, tracks badges you own,
                   lists nearby players with distance and optional highlight.
                   NEW: Auto & FPS tabs with 20 on/off features + master switch
                   (event alerts, optional auto-press of event prompts/buttons in
                   range, FPS boosters, FPS/ping overlay, anti-AFK, saved settings).
    What it does NOT do : change stats, unlock badges, attack, move your character,
                   or touch any remote/server data. Automation is OFF by default.

    NOTE: Written without being run in-game. Treat it as untested until you try it.
]]

if not game:IsLoaded() then game.Loaded:Wait() end

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local BadgeService = game:GetService("BadgeService")
local HttpService = game:GetService("HttpService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
	warn("[SlapCompanion] LocalPlayer not found.")
	return
end

-- Remove a previous copy if the script is executed twice
local env = (getgenv and getgenv()) or _G
if env.SlapCompanionUnload then
	pcall(env.SlapCompanionUnload)
end

----------------------------------------------------------------------
-- CONFIG
----------------------------------------------------------------------
local CONFIG = {
	MaxTarget = 300000000,
	DefaultTarget = 1000000,
	BadgeInterval = 120, -- seconds between automatic badge re-checks
	MaxHighlights = 8, -- Roblox caps simultaneous Highlights, keep this low
	MaxRows = 20, -- max rows in the player list
	-- Optional: add badge IDs here if the badge list cannot be downloaded
	-- (some executors block HTTP). Example: ExtraBadgeIds = {123456789, 987654321}
	ExtraBadgeIds = {},
}

local State = {
	running = true,
	autoMonitor = true,
	notify = true,
	highlight = true,
	target = CONFIG.DefaultTarget,
	targetNotified = false,
	radius = 100,
	playerInterval = 1,
	badgeFilter = "All",
}

local C = {
	bg = Color3.fromRGB(22, 24, 31),
	panel = Color3.fromRGB(33, 36, 46),
	panel2 = Color3.fromRGB(46, 50, 64),
	accent = Color3.fromRGB(88, 140, 255),
	good = Color3.fromRGB(70, 200, 120),
	bad = Color3.fromRGB(230, 90, 90),
	text = Color3.fromRGB(235, 238, 245),
	sub = Color3.fromRGB(150, 157, 175),
}

----------------------------------------------------------------------
-- UTILITIES
----------------------------------------------------------------------
local connections = {}
local function track(conn)
	connections[#connections + 1] = conn
	return conn
end

local function safe(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		warn("[SlapCompanion] " .. tostring(err))
	end
	return ok
end

local function new(class, props, children)
	local inst = Instance.new(class)
	for k, v in pairs(props or {}) do
		if k ~= "Parent" then
			inst[k] = v
		end
	end
	for _, child in ipairs(children or {}) do
		child.Parent = inst
	end
	if props and props.Parent then
		inst.Parent = props.Parent
	end
	return inst
end

local function corner(r)
	return new("UICorner", { CornerRadius = UDim.new(0, r) })
end

local function tween(inst, time, props, style, dir)
	local t = TweenService:Create(
		inst,
		TweenInfo.new(time, style or Enum.EasingStyle.Quad, dir or Enum.EasingDirection.Out),
		props
	)
	t:Play()
	return t
end

local function fmt(n)
	n = math.floor(tonumber(n) or 0)
	local s = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (s:gsub("^,", ""))
end

local function parseAmount(str)
	str = string.lower((tostring(str):gsub("[%s,]", "")))
	local num, suffix = string.match(str, "^(%d+%.?%d*)([kmb]?)$")
	if not num then
		return nil
	end
	local v = tonumber(num)
	if suffix == "k" then
		v *= 1e3
	elseif suffix == "m" then
		v *= 1e6
	elseif suffix == "b" then
		v *= 1e9
	end
	return math.floor(v)
end

local function esc(s)
	return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local function getGuiParent()
	local ok, result = pcall(function()
		if gethui then
			return gethui()
		end
	end)
	if ok and result then
		return result
	end
	return LocalPlayer:WaitForChild("PlayerGui")
end

----------------------------------------------------------------------
-- FORWARD DECLARATIONS
----------------------------------------------------------------------
local updateStats, bindStat, setTarget, resetSession
local refreshBadges, applyBadgeFilter, updateBadgeSummary
local updatePlayers, clearAllHighlights, unload
local featOnStats, featureCleanup

----------------------------------------------------------------------
-- ROOT GUI
----------------------------------------------------------------------
local gui = new("ScreenGui", {
	Name = "SlapBattlesCompanion",
	ResetOnSpawn = false,
	IgnoreGuiInset = true,
	DisplayOrder = 50,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
})
gui.Parent = getGuiParent()

local camera = Workspace.CurrentCamera
local vp = camera and camera.ViewportSize or Vector2.new(800, 400)
local W = math.clamp(math.floor(vp.X * 0.5), 330, 400)
local H = math.clamp(math.floor(vp.Y * 0.72), 230, 330)

local function clampPos(x, y, w, h)
	local v = (Workspace.CurrentCamera and Workspace.CurrentCamera.ViewportSize) or vp
	return math.clamp(x, 0, math.max(v.X - w, 0)), math.clamp(y, 0, math.max(v.Y - h, 0))
end

local function text(parent, props)
	local base = {
		BackgroundTransparency = 1,
		TextColor3 = C.text,
		Font = Enum.Font.Gotham,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "",
		Parent = parent,
	}
	for k, v in pairs(props) do
		base[k] = v
	end
	return new("TextLabel", base)
end

local function button(parent, label, size, color, callback)
	local b = new("TextButton", {
		Text = label,
		Size = size,
		BackgroundColor3 = color or C.panel2,
		TextColor3 = C.text,
		Font = Enum.Font.GothamMedium,
		TextSize = 14,
		AutoButtonColor = false,
		Parent = parent,
	}, { corner(8) })
	local scale = new("UIScale", { Parent = b })
	track(b.Activated:Connect(function()
		scale.Scale = 0.93
		tween(scale, 0.15, { Scale = 1 })
		if callback then
			safe(callback)
		end
	end))
	return b
end

local function card(parent, height, order)
	return new("Frame", {
		BackgroundColor3 = C.panel,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, height),
		LayoutOrder = order,
		Parent = parent,
	}, {
		corner(8),
		new("UIPadding", {
			PaddingLeft = UDim.new(0, 8),
			PaddingRight = UDim.new(0, 8),
			PaddingTop = UDim.new(0, 6),
			PaddingBottom = UDim.new(0, 6),
		}),
	})
end

local function buttonRow(parent, order, defs)
	local row = new("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 34),
		LayoutOrder = order,
		Parent = parent,
	})
	local n = #defs
	for i, d in ipairs(defs) do
		local b = button(row, d[1], UDim2.new(1 / n, -4, 1, 0), d[3], d[2])
		b.Position = UDim2.new((i - 1) / n, 2, 0, 0)
	end
	return row
end

----------------------------------------------------------------------
-- TOASTS (in-GUI notifications, visible even when minimized)
----------------------------------------------------------------------
local toastHolder = new("Frame", {
	BackgroundTransparency = 1,
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 44),
	Size = UDim2.fromOffset(280, 200),
	Parent = gui,
}, {
	new("UIListLayout", {
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
	}),
})

local function toast(title, message, color)
	if not State.notify or not gui.Parent then
		return
	end
	local g = new("CanvasGroup", {
		BackgroundColor3 = C.panel,
		Size = UDim2.new(1, 0, 0, 52),
		GroupTransparency = 1,
		Parent = toastHolder,
	}, {
		corner(10),
		new("UIStroke", { Color = color or C.accent, Thickness = 1.5 }),
	})
	text(g, {
		Text = title,
		Font = Enum.Font.GothamBold,
		TextSize = 14,
		Position = UDim2.fromOffset(10, 6),
		Size = UDim2.new(1, -20, 0, 18),
	})
	text(g, {
		Text = message,
		TextSize = 12,
		TextColor3 = C.sub,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(10, 26),
		Size = UDim2.new(1, -20, 0, 20),
	})
	tween(g, 0.25, { GroupTransparency = 0 })
	task.delay(4, function()
		if g.Parent then
			tween(g, 0.3, { GroupTransparency = 1 })
			task.wait(0.35)
			if g.Parent then
				g:Destroy()
			end
		end
	end)
end

----------------------------------------------------------------------
-- MAIN WINDOW
----------------------------------------------------------------------
local main = new("Frame", {
	Name = "Window",
	BackgroundColor3 = C.bg,
	BackgroundTransparency = 0.04,
	BorderSizePixel = 0,
	Active = true, -- sinks touches so they don't rotate the camera through the window
	ClipsDescendants = true,
	Position = UDim2.fromOffset(70, 50),
	Size = UDim2.fromOffset(W, 0),
	Parent = gui,
}, {
	corner(12),
	new("UIStroke", { Color = C.panel2, Thickness = 1 }),
})

local titleBar = new("Frame", {
	BackgroundColor3 = C.panel,
	BorderSizePixel = 0,
	Size = UDim2.new(1, 0, 0, 34),
	Parent = main,
})
text(titleBar, {
	Text = "Slap Battles Companion",
	Font = Enum.Font.GothamBold,
	TextSize = 14,
	Position = UDim2.fromOffset(12, 0),
	Size = UDim2.new(1, -80, 1, 0),
})

local tabBar = new("Frame", {
	BackgroundTransparency = 1,
	Position = UDim2.fromOffset(0, 34),
	Size = UDim2.new(1, 0, 0, 34),
	Parent = main,
})
local pageHolder = new("Frame", {
	BackgroundTransparency = 1,
	Position = UDim2.fromOffset(0, 68),
	Size = UDim2.new(1, 0, 1, -68),
	Parent = main,
})

-- Floating bubble shown while minimized
local bubble = new("TextButton", {
	Text = "SB",
	Font = Enum.Font.GothamBold,
	TextSize = 16,
	TextColor3 = Color3.new(1, 1, 1),
	BackgroundColor3 = C.accent,
	AutoButtonColor = false,
	Size = UDim2.fromOffset(46, 46),
	Position = UDim2.fromOffset(70, 50),
	Visible = false,
	Parent = gui,
}, { corner(23), new("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.7, Thickness = 1.5 }) })

-- Dragging (mouse + touch). onTap fires if the finger barely moved.
local function makeDraggable(handle, target, onTap)
	local dragging, dragInput, dragStart, startPos, moved = false, nil, nil, nil, false
	track(handle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging, moved = true, false
			dragInput = input
			dragStart = input.Position
			startPos = Vector2.new(target.Position.X.Offset, target.Position.Y.Offset)
			local c
			c = input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
					if c then
						c:Disconnect()
					end
					if not moved and onTap then
						safe(onTap)
					end
				end
			end)
		end
	end))
	track(UserInputService.InputChanged:Connect(function(input)
		if not dragging then
			return
		end
		if input == dragInput or input.UserInputType == Enum.UserInputType.MouseMovement then
			local delta = input.Position - dragStart
			if delta.Magnitude > 6 then
				moved = true
			end
			if moved then
				local x, y = clampPos(
					startPos.X + delta.X,
					startPos.Y + delta.Y,
					target.AbsoluteSize.X,
					math.max(target.AbsoluteSize.Y, 36)
				)
				target.Position = UDim2.fromOffset(x, y)
			end
		end
	end))
end

local minimized = false
local function setMinimized(min)
	if min == minimized then
		return
	end
	minimized = min
	if min then
		tween(main, 0.2, { Size = UDim2.fromOffset(W, 0) }, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		task.delay(0.2, function()
			if minimized and gui.Parent then
				bubble.Position = UDim2.fromOffset(main.Position.X.Offset, main.Position.Y.Offset)
				main.Visible = false
				bubble.Visible = true
			end
		end)
	else
		local x, y = clampPos(bubble.Position.X.Offset, bubble.Position.Y.Offset, W, H)
		main.Position = UDim2.fromOffset(x, y)
		main.Size = UDim2.fromOffset(W, 0)
		main.Visible = true
		bubble.Visible = false
		tween(main, 0.25, { Size = UDim2.fromOffset(W, H) }, Enum.EasingStyle.Back)
		task.defer(function()
			if updatePlayers then
				safe(updatePlayers)
			end
		end)
	end
end

makeDraggable(titleBar, main)
makeDraggable(bubble, bubble, function()
	setMinimized(false)
end)

local btnMin = button(titleBar, "–", UDim2.fromOffset(28, 26), C.panel2, function()
	setMinimized(true)
end)
btnMin.Position = UDim2.new(1, -66, 0.5, -13)
local btnClose = button(titleBar, "×", UDim2.fromOffset(28, 26), C.bad, function()
	tween(main, 0.15, { Size = UDim2.fromOffset(W, 0) })
	task.delay(0.16, function()
		unload()
	end)
end)
btnClose.Position = UDim2.new(1, -34, 0.5, -13)

----------------------------------------------------------------------
-- TABS + PAGES
----------------------------------------------------------------------
local tabNames = { "Stats", "Badges", "Players", "Auto", "FPS", "Settings" }
local tabButtons, pages = {}, {}
local currentTab = "Stats"

for i, name in ipairs(tabNames) do
	tabButtons[name] = new("TextButton", {
		Text = name,
		Font = Enum.Font.GothamMedium,
		TextSize = 11,
		TextColor3 = C.text,
		BackgroundColor3 = C.panel2,
		AutoButtonColor = false,
		Size = UDim2.new(1 / #tabNames, -4, 1, -6),
		Position = UDim2.new((i - 1) / #tabNames, 2, 0, 3),
		Parent = tabBar,
	}, { corner(8) })

	pages[name] = new("ScrollingFrame", {
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 1, 0),
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 3,
		Visible = false,
		Parent = pageHolder,
	}, {
		new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }),
		new("UIPadding", {
			PaddingLeft = UDim.new(0, 8),
			PaddingRight = UDim.new(0, 8),
			PaddingTop = UDim.new(0, 4),
			PaddingBottom = UDim.new(0, 8),
		}),
	})
end

local function showTab(name)
	currentTab = name
	for n, pg in pairs(pages) do
		local active = n == name
		tween(tabButtons[n], 0.2, { BackgroundColor3 = active and C.accent or C.panel2 })
		if active then
			pg.Position = UDim2.fromOffset(14, 0)
			pg.Visible = true
			tween(pg, 0.2, { Position = UDim2.fromOffset(0, 0) })
		else
			pg.Visible = false
		end
	end
	if name == "Players" and updatePlayers then
		safe(updatePlayers)
	end
end

for _, name in ipairs(tabNames) do
	track(tabButtons[name].Activated:Connect(function()
		showTab(name)
	end))
end

----------------------------------------------------------------------
-- STATS PAGE
----------------------------------------------------------------------
local pStats = pages.Stats

local c1 = card(pStats, 78, 1)
text(c1, { Text = "YOUR SLAPS", TextSize = 11, TextColor3 = C.sub, Size = UDim2.new(1, 0, 0, 14) })
local slapValue = text(c1, {
	Text = "--",
	TextSize = 28,
	Font = Enum.Font.GothamBold,
	Position = UDim2.fromOffset(0, 16),
	Size = UDim2.new(1, 0, 0, 34),
})
local statStatus = text(c1, {
	Text = "Looking for slap stat...",
	TextSize = 11,
	TextColor3 = C.sub,
	Position = UDim2.fromOffset(0, 52),
	Size = UDim2.new(1, 0, 0, 14),
})

local c2 = card(pStats, 66, 2)
local targetLabel = text(c2, { Text = "Target: --", TextSize = 13, Size = UDim2.new(1, 0, 0, 16) })
local barBg = new("Frame", {
	BackgroundColor3 = C.panel2,
	BorderSizePixel = 0,
	Position = UDim2.fromOffset(0, 22),
	Size = UDim2.new(1, 0, 0, 14),
	ClipsDescendants = true,
	Parent = c2,
}, { corner(7) })
local barFill = new("Frame", {
	BackgroundColor3 = C.accent,
	BorderSizePixel = 0,
	Size = UDim2.new(0, 0, 1, 0),
	Parent = barBg,
}, { corner(7) })
local pctLabel = text(c2, {
	Text = "0%",
	TextSize = 12,
	Position = UDim2.fromOffset(0, 40),
	Size = UDim2.new(0.4, 0, 0, 16),
})
local remainLabel = text(c2, {
	Text = "",
	TextSize = 12,
	TextColor3 = C.sub,
	TextXAlignment = Enum.TextXAlignment.Right,
	Position = UDim2.new(0.4, 0, 0, 40),
	Size = UDim2.new(0.6, 0, 0, 16),
})

local c3 = card(pStats, 54, 3)
local sessionLabel = text(c3, { Text = "Session: +0 slaps", TextSize = 12, TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top, Size = UDim2.new(1, 0, 1, 0) })

local c4 = card(pStats, 46, 4)
local targetBox = new("TextBox", {
	PlaceholderText = "Target (e.g. 5m, 250k)",
	PlaceholderColor3 = C.sub,
	Text = "",
	ClearTextOnFocus = false,
	TextColor3 = C.text,
	Font = Enum.Font.Gotham,
	TextSize = 14,
	BackgroundColor3 = C.panel2,
	Size = UDim2.new(1, -70, 1, 0),
	Parent = c4,
}, { corner(8), new("UIPadding", { PaddingLeft = UDim.new(0, 8) }) })
local btnSetTarget = button(c4, "Set", UDim2.fromOffset(62, 34), C.accent, function()
	local v = parseAmount(targetBox.Text)
	if v then
		setTarget(v)
		targetBox.Text = ""
	else
		toast("Invalid target", "Use numbers like 5000000, 250k or 5m.", C.bad)
	end
end)
btnSetTarget.Position = UDim2.new(1, -62, 0, 0)
track(targetBox.FocusLost:Connect(function(enter)
	if enter and targetBox.Text ~= "" then
		local v = parseAmount(targetBox.Text)
		if v then
			setTarget(v)
			targetBox.Text = ""
		end
	end
end))

buttonRow(pStats, 5, {
	{ "1M", function() setTarget(1000000) end },
	{ "10M", function() setTarget(10000000) end },
	{ "100M", function() setTarget(100000000) end },
	{ "300M", function() setTarget(300000000) end },
})
buttonRow(pStats, 6, {
	{ "Refresh", function()
		bindStat()
		updateStats(true)
	end },
	{ "Reset session", function()
		resetSession()
	end },
})

----------------------------------------------------------------------
-- STATS LOGIC
----------------------------------------------------------------------
local slapStat, statConn
local startSlaps, startTime = nil, os.clock()
local lastStatUI = 0

local function findSlapStat()
	local ls = LocalPlayer:FindFirstChild("leaderstats")
	if not ls then
		return nil
	end
	local direct = ls:FindFirstChild("Slaps")
	if direct and direct:IsA("ValueBase") then
		return direct
	end
	for _, child in ipairs(ls:GetChildren()) do
		if child:IsA("ValueBase") and string.find(string.lower(child.Name), "slap", 1, true) then
			return child
		end
	end
	return nil
end

local function readSlaps()
	if slapStat and slapStat.Parent then
		return tonumber(slapStat.Value)
	end
	return nil
end

function bindStat()
	if statConn then
		statConn:Disconnect()
		statConn = nil
	end
	slapStat = findSlapStat()
	if slapStat then
		local cur = readSlaps()
		if cur and not startSlaps then
			startSlaps, startTime = cur, os.clock()
		end
		statStatus.Text = "Tracking leaderstats." .. slapStat.Name
		statConn = slapStat:GetPropertyChangedSignal("Value"):Connect(function()
			if State.autoMonitor then
				updateStats(false)
			end
		end)
	else
		statStatus.Text = "Slap stat not found yet..."
	end
end

function updateStats(force)
	local now = os.clock()
	if not force and now - lastStatUI < 0.1 then
		return
	end
	lastStatUI = now

	local cur = readSlaps()
	targetLabel.Text = "Target: " .. fmt(State.target)
	if not cur then
		slapValue.Text = "--"
		pctLabel.Text = "0%"
		remainLabel.Text = ""
		return
	end
	if not State.autoMonitor then
		statStatus.Text = "Monitoring paused (manual refresh only)"
	elseif slapStat then
		statStatus.Text = "Tracking leaderstats." .. slapStat.Name
	end

	slapValue.Text = fmt(cur)
	local ratio = math.clamp(cur / State.target, 0, 1)
	tween(barFill, 0.3, { Size = UDim2.new(ratio, 0, 1, 0) })
	pctLabel.Text = string.format("%.2f%%", ratio * 100)
	remainLabel.Text = cur >= State.target and "Target reached!" or ("Remaining: " .. fmt(State.target - cur))

	if startSlaps then
		local gained = cur - startSlaps
		local elapsed = os.clock() - startTime
		local rate = elapsed > 5 and (gained / elapsed * 60) or 0
		sessionLabel.Text = string.format("Session: %s%s slaps  |  %s/min", gained >= 0 and "+" or "", fmt(gained), fmt(rate))
	end

	if cur >= State.target and not State.targetNotified then
		State.targetNotified = true
		barFill.BackgroundColor3 = C.good
		toast("Target reached!", fmt(cur) .. " slaps (target " .. fmt(State.target) .. ")", C.good)
	elseif cur < State.target then
		barFill.BackgroundColor3 = C.accent
	end

	if featOnStats then
		safe(featOnStats, cur)
	end
end

function setTarget(n)
	local capped = false
	if n > CONFIG.MaxTarget then
		n, capped = CONFIG.MaxTarget, true
	end
	n = math.max(1, n)
	State.target = n
	State.targetNotified = false
	updateStats(true)
	if capped then
		toast("Target capped", "Maximum target is " .. fmt(CONFIG.MaxTarget) .. ".", C.accent)
	end
end

function resetSession()
	startSlaps = readSlaps()
	startTime = os.clock()
	sessionLabel.Text = "Session: +0 slaps"
	updateStats(true)
end

----------------------------------------------------------------------
-- BADGES PAGE
----------------------------------------------------------------------
local pBadges = pages.Badges
local cb = card(pBadges, 52, 1)
local badgeSummary = text(cb, {
	Text = "Owned 0 / 0",
	Font = Enum.Font.GothamBold,
	TextSize = 13,
	Size = UDim2.new(1, 0, 0, 18),
})
local badgeStatus = text(cb, {
	Text = "Loading badge list...",
	TextSize = 11,
	TextColor3 = C.sub,
	TextTruncate = Enum.TextTruncate.AtEnd,
	Position = UDim2.fromOffset(0, 20),
	Size = UDim2.new(1, 0, 0, 16),
})
buttonRow(pBadges, 2, {
	{ "All", function() State.badgeFilter = "All"; applyBadgeFilter() end },
	{ "Owned", function() State.badgeFilter = "Owned"; applyBadgeFilter() end },
	{ "Missing", function() State.badgeFilter = "Missing"; applyBadgeFilter() end },
})
buttonRow(pBadges, 3, {
	{ "Check badges now", function()
		badgeStatus.Text = "Checking..."
		refreshBadges()
	end, C.accent },
})

local badges, badgeById = {}, {}
local badgeBusy = false

local function updateBadgeRow(b)
	local label, hex
	if b.owned == true then
		label, hex = "OWNED", "#46c878"
	elseif b.owned == false then
		label, hex = "MISSING", "#e65a5a"
	else
		label, hex = "UNKNOWN", "#969daf"
	end
	b.nameLbl.Text = string.format('<font color="%s">[%s]</font> %s', hex, label, esc(b.name))
end

function applyBadgeFilter()
	local f = State.badgeFilter
	for _, b in ipairs(badges) do
		b.row.Visible = f == "All" or (f == "Owned" and b.owned == true) or (f == "Missing" and b.owned ~= true)
	end
	updateBadgeSummary()
end

function updateBadgeSummary()
	local owned = 0
	for _, b in ipairs(badges) do
		if b.owned == true then
			owned += 1
		end
	end
	badgeSummary.Text = string.format("Owned %d / %d  |  Filter: %s", owned, #badges, State.badgeFilter)
end

local function addBadge(id, name, desc)
	if badgeById[id] then
		return
	end
	local b = { id = id, name = name or ("Badge " .. id), desc = desc or "", owned = nil }
	local row = card(pBadges, 0, 100 + #badges)
	row.AutomaticSize = Enum.AutomaticSize.Y
	row.Size = UDim2.new(1, 0, 0, 0)
	new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder, Parent = row })
	b.row = row
	b.nameLbl = text(row, {
		RichText = true,
		Font = Enum.Font.GothamBold,
		TextSize = 13,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(1, 0, 0, 18),
		LayoutOrder = 1,
	})
	local req = (b.desc ~= "" and b.desc) or "not listed by the developer"
	b.descLbl = text(row, {
		Text = "Requirement: " .. req,
		TextSize = 12,
		TextColor3 = C.sub,
		TextWrapped = true,
		TextYAlignment = Enum.TextYAlignment.Top,
		AutomaticSize = Enum.AutomaticSize.Y,
		Size = UDim2.new(1, 0, 0, 0),
		LayoutOrder = 2,
	})
	updateBadgeRow(b)
	badges[#badges + 1] = b
	badgeById[id] = b
end

local function httpGet(url)
	local ok, res = pcall(function()
		return game:HttpGet(url)
	end)
	if ok and type(res) == "string" and #res > 0 then
		return res
	end
	local req = (syn and syn.request) or (http and http.request) or http_request or request
	if req then
		local ok2, r = pcall(req, { Url = url, Method = "GET" })
		if ok2 and type(r) == "table" and (r.StatusCode == 200 or r.Success == true) and r.Body then
			return r.Body
		end
	end
	return nil
end

local function loadBadgeList()
	badgeStatus.Text = "Downloading badge list..."
	local cursor = ""
	local loadedAny = false
	for _ = 1, 10 do
		local url = "https://badges.roblox.com/v1/universes/" .. tostring(game.GameId) .. "/badges?limit=100&sortOrder=Asc"
		if cursor ~= "" then
			url ..= "&cursor=" .. HttpService:UrlEncode(cursor)
		end
		local body = httpGet(url)
		if not body then
			break
		end
		local ok, data = pcall(function()
			return HttpService:JSONDecode(body)
		end)
		if not ok or type(data) ~= "table" or type(data.data) ~= "table" then
			break
		end
		for i, entry in ipairs(data.data) do
			if entry.id and entry.enabled ~= false then
				addBadge(entry.id, entry.name, entry.description)
				loadedAny = true
			end
			if i % 20 == 0 then
				task.wait()
			end
		end
		if type(data.nextPageCursor) ~= "string" then
			break
		end
		cursor = data.nextPageCursor
	end

	for _, id in ipairs(CONFIG.ExtraBadgeIds) do
		if not badgeById[id] then
			local ok, info = pcall(function()
				return BadgeService:GetBadgeInfoAsync(id)
			end)
			if ok and type(info) == "table" then
				addBadge(id, info.Name, info.Description)
				loadedAny = true
			end
		end
	end

	if not loadedAny then
		badgeStatus.Text = "Badge list unavailable. Add IDs to CONFIG.ExtraBadgeIds."
	end
	applyBadgeFilter()
end

local function checkBadges()
	local checked = 0
	for _, b in ipairs(badges) do
		if not State.running then
			return
		end
		if b.owned ~= true then
			local ok, has = pcall(function()
				return BadgeService:UserHasBadgeAsync(LocalPlayer.UserId, b.id)
			end)
			if ok then
				local was = b.owned
				b.owned = has and true or false
				if has and was == false then
					toast("Badge earned!", b.name, C.good)
				end
				updateBadgeRow(b)
				checked += 1
			end
			task.wait(0.08)
		end
	end
	if #badges > 0 then
		badgeStatus.Text = "Last check: " .. os.date("%H:%M:%S")
	end
	applyBadgeFilter()
end

function refreshBadges()
	if badgeBusy or not State.running then
		return
	end
	badgeBusy = true
	task.spawn(function()
		local ok, err = pcall(function()
			if #badges == 0 then
				loadBadgeList()
			end
			checkBadges()
		end)
		if not ok then
			warn("[SlapCompanion] badges: " .. tostring(err))
			badgeStatus.Text = "Badge check failed (see console)"
		end
		badgeBusy = false
	end)
end

----------------------------------------------------------------------
-- PLAYERS PAGE
----------------------------------------------------------------------
local pPlayers = pages.Players
local cp = card(pPlayers, 40, 1)
local playerCount = text(cp, {
	Text = "Nearby players",
	Font = Enum.Font.GothamBold,
	TextSize = 13,
	Size = UDim2.new(1, 0, 1, 0),
})
buttonRow(pPlayers, 2, {
	{ "Refresh targets", function()
		updatePlayers()
	end, C.accent },
})

local playerRows, highlights = {}, {}

local function clearHighlight(p)
	local h = highlights[p]
	if h then
		h:Destroy()
		highlights[p] = nil
	end
end

function clearAllHighlights()
	for p in pairs(highlights) do
		clearHighlight(p)
	end
end

local function createPlayerRow(p)
	local row = card(pPlayers, 36, 10)
	local name = text(row, {
		Text = p.Name,
		TextSize = 13,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Size = UDim2.new(1, -72, 1, 0),
	})
	local dist = text(row, {
		Text = "",
		TextSize = 13,
		TextColor3 = C.accent,
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Right,
		Position = UDim2.new(1, -70, 0, 0),
		Size = UDim2.fromOffset(70, 24),
	})
	local r = { frame = row, name = name, dist = dist }
	playerRows[p] = r
	return r
end

function updatePlayers()
	local char = LocalPlayer.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local list = {}
	if root then
		for _, p in ipairs(Players:GetPlayers()) do
			if p ~= LocalPlayer then
				local c = p.Character
				local r = c and c:FindFirstChild("HumanoidRootPart")
				if r then
					local d = (r.Position - root.Position).Magnitude
					if d <= State.radius then
						list[#list + 1] = { player = p, dist = d, character = c }
					end
				end
			end
		end
		table.sort(list, function(a, b)
			return a.dist < b.dist
		end)
	end

	-- Highlights (also work while the window is minimized or on another tab)
	local wanted = {}
	if State.highlight then
		for i = 1, math.min(#list, CONFIG.MaxHighlights) do
			local e = list[i]
			wanted[e.player] = true
			local h = highlights[e.player]
			if not h or h.Parent ~= e.character then
				if h then
					h:Destroy()
				end
				highlights[e.player] = new("Highlight", {
					Name = "SBC_Highlight",
					Adornee = e.character,
					FillColor = C.accent,
					FillTransparency = 0.75,
					OutlineColor = Color3.new(1, 1, 1),
					DepthMode = Enum.HighlightDepthMode.AlwaysOnTop,
					Parent = e.character,
				})
			end
		end
	end
	for p in pairs(highlights) do
		if not wanted[p] then
			clearHighlight(p)
		end
	end

	-- List rows only while visible
	if currentTab == "Players" and not minimized then
		playerCount.Text = root and string.format("Nearby: %d within %d studs", #list, State.radius)
			or "Waiting for your character..."
		local seen = {}
		for i, e in ipairs(list) do
			if i > CONFIG.MaxRows then
				break
			end
			seen[e.player] = true
			local r = playerRows[e.player] or createPlayerRow(e.player)
			local p = e.player
			r.name.Text = (p.DisplayName ~= p.Name) and (p.DisplayName .. " (@" .. p.Name .. ")") or p.Name
			r.dist.Text = string.format("%d studs", math.floor(e.dist))
			r.frame.LayoutOrder = 10 + i
		end
		for p, r in pairs(playerRows) do
			if not seen[p] then
				r.frame:Destroy()
				playerRows[p] = nil
			end
		end
	end
end

track(Players.PlayerRemoving:Connect(function(p)
	clearHighlight(p)
	if playerRows[p] then
		playerRows[p].frame:Destroy()
		playerRows[p] = nil
	end
end))

----------------------------------------------------------------------
-- SETTINGS PAGE
----------------------------------------------------------------------
local pSettings = pages.Settings

local function toggle(parent, label, order, default, onChange)
	local row = card(parent, 38, order)
	text(row, { Text = label, TextSize = 13, Size = UDim2.new(1, -56, 1, 0) })
	local sw = new("TextButton", {
		Text = "",
		AutoButtonColor = false,
		Size = UDim2.fromOffset(44, 22),
		Position = UDim2.new(1, -44, 0.5, -11),
		BackgroundColor3 = C.panel2,
		Parent = row,
	}, { corner(11) })
	local knob = new("Frame", {
		Size = UDim2.fromOffset(18, 18),
		BackgroundColor3 = Color3.new(1, 1, 1),
		Position = UDim2.fromOffset(2, 2),
		Parent = sw,
	}, { corner(9) })
	local state = default
	local function render(animate)
		local props1 = { BackgroundColor3 = state and C.accent or C.panel2 }
		local props2 = { Position = state and UDim2.fromOffset(24, 2) or UDim2.fromOffset(2, 2) }
		if animate then
			tween(sw, 0.18, props1)
			tween(knob, 0.18, props2)
		else
			sw.BackgroundColor3 = props1.BackgroundColor3
			knob.Position = props2.Position
		end
	end
	track(sw.Activated:Connect(function()
		state = not state
		render(true)
		safe(onChange, state)
	end))
	render(false)
end

local function stepper(parent, order, title, options, startIndex, fmtFn, onChange)
	local row = card(parent, 38, order)
	text(row, { Text = title, TextSize = 13, Size = UDim2.new(1, -120, 1, 0) })
	local holder = new("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(112, 26),
		Position = UDim2.new(1, -112, 0.5, -13),
		Parent = row,
	})
	local idx = startIndex
	local val = text(holder, {
		Text = fmtFn(options[idx]),
		TextXAlignment = Enum.TextXAlignment.Center,
		TextSize = 13,
		Position = UDim2.fromOffset(28, 0),
		Size = UDim2.fromOffset(56, 26),
	})
	local function step(d)
		idx = math.clamp(idx + d, 1, #options)
		val.Text = fmtFn(options[idx])
		safe(onChange, options[idx])
	end
	button(holder, "-", UDim2.fromOffset(26, 26), C.panel2, function()
		step(-1)
	end)
	local plus = button(holder, "+", UDim2.fromOffset(26, 26), C.panel2, function()
		step(1)
	end)
	plus.Position = UDim2.fromOffset(86, 0)
end

toggle(pSettings, "Auto monitoring", 1, true, function(v)
	State.autoMonitor = v
	if not v then
		clearAllHighlights()
	end
	updateStats(true)
end)
toggle(pSettings, "Notifications", 2, true, function(v)
	State.notify = v
end)
toggle(pSettings, "Highlight nearby players", 3, true, function(v)
	State.highlight = v
	if not v then
		clearAllHighlights()
	else
		updatePlayers()
	end
end)
stepper(pSettings, 4, "Player refresh", { 0.5, 1, 2, 3, 5 }, 2, function(v)
	return v .. "s"
end, function(v)
	State.playerInterval = v
end)
stepper(pSettings, 5, "Player radius", { 25, 50, 100, 150, 250, 500 }, 3, function(v)
	return v .. " st"
end, function(v)
	State.radius = v
	updatePlayers()
end)

local about = card(pSettings, 0, 6)
about.AutomaticSize = Enum.AutomaticSize.Y
about.Size = UDim2.new(1, 0, 0, 0)
text(about, {
	Text = "Companion that mostly reads values your client already receives. Optional Auto/FPS features are toggled on the Auto and FPS tabs. It never changes stats, unlocks badges, attacks, or moves your character. Tip: drag the title bar to move; tap '–' to shrink to a bubble.",
	TextSize = 12,
	TextColor3 = C.sub,
	TextWrapped = true,
	TextYAlignment = Enum.TextYAlignment.Top,
	AutomaticSize = Enum.AutomaticSize.Y,
	Size = UDim2.new(1, 0, 0, 0),
})
buttonRow(pSettings, 7, {
	{ "Unload script", function()
		unload()
	end, C.bad },
})

local function setupExtraFeatures()
	----------------------------------------------------------------------
	-- EXTRA FEATURES: 20 toggles + master switch (saved between sessions)
	-- All automation is OFF by default. Nothing here edits stats, remotes,
	-- badges or your character position.
	----------------------------------------------------------------------
	local RunService = game:GetService("RunService")
	local Lighting = game:GetService("Lighting")
	local SoundService = game:GetService("SoundService")
	local StatsService = game:GetService("Stats")
	local GuiService = game:GetService("GuiService")
	local TeleportService = game:GetService("TeleportService")

	local FX = {
		-- Words that mark a prompt / button as "an event". Edit to match the game.
		EventKeywords = { "event", "tournament", "minigame", "mini-game" },
		-- Words that mark a UI button as "join"
		JoinKeywords = { "join", "participate", "enter", "ikut" },
		-- Anything containing these is NEVER pressed automatically
		BlockKeywords = { "buy", "purchase", "shop", "robux", "gamepass", "trade", "gift", "donate", "premium" },
		PromptCooldown = 12,
		GuiCooldown = 15,
	}

	local FEATURE_DEFAULTS = {
		autoPrompt = false,
		autoGui = false,
		eventAlert = true,
		gfxLow = false,
		noParticles = false,
		plastic = false,
		hideAcc = false,
		mute = false,
		fpsCap = false,
		fpsOverlay = true,
		antiAfk = true,
		noRender = false,
		adaptive = false,
		nearWarn = false,
		milestones = true,
		eta = true,
		autosave = true,
		serverInfo = false,
		memClean = false,
		autoRejoin = false,
	}
	local VALUE_DEFAULTS = { fpsCap = 60, warnRadius = 20, lowFps = 30 }

	----------------------------------------------------------------------
	-- Saved settings (needs readfile/writefile; silently skipped otherwise)
	----------------------------------------------------------------------
	local SETTINGS_FILE = "SlapCompanion_Settings.json"
	local canFile = type(readfile) == "function" and type(writefile) == "function" and type(isfile) == "function"
	local Saved = {}
	if canFile then
		pcall(function()
			if isfile(SETTINGS_FILE) then
				Saved = HttpService:JSONDecode(readfile(SETTINGS_FILE))
			end
		end)
	end
	if type(Saved) ~= "table" then
		Saved = {}
	end
	local savedFlags = type(Saved.flags) == "table" and Saved.flags or {}
	local savedValues = type(Saved.values) == "table" and Saved.values or {}

	local F, V = {}, {}
	for k, d in pairs(FEATURE_DEFAULTS) do
		if type(savedFlags[k]) == "boolean" then
			F[k] = savedFlags[k]
		else
			F[k] = d
		end
	end
	for k, d in pairs(VALUE_DEFAULTS) do
		if type(savedValues[k]) == "number" then
			V[k] = savedValues[k]
		else
			V[k] = d
		end
	end
	State.master = Saved.master ~= false

	local function saveSettings(force)
		if not canFile or not (F.autosave or force) then
			return
		end
		pcall(function()
			writefile(SETTINGS_FILE, HttpService:JSONEncode({ master = State.master, flags = F, values = V }))
		end)
	end

	----------------------------------------------------------------------
	-- Feature registry
	----------------------------------------------------------------------
	local handlers, setters, lastEff, masterSetters = {}, {}, {}, {}

	local function isOn(id)
		return State.master and F[id] == true
	end

	local function applyFeature(id)
		local eff = isOn(id)
		if lastEff[id] ~= eff then
			lastEff[id] = eff
			local h = handlers[id]
			if h then
				safe(h, eff)
			end
		end
	end

	local function makeSwitch(row, initial, onClick)
		local sw = new("TextButton", {
			Text = "",
			AutoButtonColor = false,
			Size = UDim2.fromOffset(44, 22),
			Position = UDim2.new(1, -44, 0.5, -11),
			BackgroundColor3 = C.panel2,
			Parent = row,
		}, { corner(11) })
		local knob = new("Frame", {
			Size = UDim2.fromOffset(18, 18),
			BackgroundColor3 = Color3.new(1, 1, 1),
			Position = UDim2.fromOffset(2, 2),
			Parent = sw,
		}, { corner(9) })
		local state = initial
		local function render(animate)
			local p1 = { BackgroundColor3 = state and C.accent or C.panel2 }
			local p2 = { Position = state and UDim2.fromOffset(24, 2) or UDim2.fromOffset(2, 2) }
			if animate then
				tween(sw, 0.18, p1)
				tween(knob, 0.18, p2)
			else
				sw.BackgroundColor3 = p1.BackgroundColor3
				knob.Position = p2.Position
			end
		end
		track(sw.Activated:Connect(function()
			state = not state
			render(true)
			onClick(state)
		end))
		render(false)
		return function(v, animate)
			state = v
			render(animate)
		end
	end

	local function featToggle(page, id, label, order, handler)
		handlers[id] = handler
		lastEff[id] = false
		local row = card(page, 38, order)
		text(row, { Text = label, TextSize = 12, TextTruncate = Enum.TextTruncate.AtEnd, Size = UDim2.new(1, -56, 1, 0) })
		local setSw = makeSwitch(row, F[id], function(v)
			F[id] = v
			applyFeature(id)
			saveSettings(id == "autosave")
		end)
		setters[id] = function(v)
			F[id] = v
			setSw(v, true)
			applyFeature(id)
			saveSettings(id == "autosave")
		end
	end

	local function setMaster(v)
		State.master = v
		for _, s in ipairs(masterSetters) do
			s(v, true)
		end
		for id in pairs(handlers) do
			applyFeature(id)
		end
		saveSettings()
		toast("Master " .. (v and "ON" or "OFF"), v and "Semua fitur aktif sesuai pengaturan." or "Semua fitur dijeda.", v and C.good or C.bad)
	end

	local function masterToggle(page)
		local row = card(page, 38, 0)
		text(row, {
			Text = "MASTER (semua fitur)",
			Font = Enum.Font.GothamBold,
			TextSize = 13,
			Size = UDim2.new(1, -56, 1, 0),
		})
		masterSetters[#masterSetters + 1] = makeSwitch(row, State.master, setMaster)
	end

	local function idxOf(list, val, fallback)
		for i, v in ipairs(list) do
			if v == val then
				return i
			end
		end
		return fallback or 1
	end

	local function lowerHas(s, list)
		s = string.lower(tostring(s))
		for _, k in ipairs(list) do
			if string.find(s, k, 1, true) then
				return true
			end
		end
		return false
	end

	local function chainNames(o, depth)
		local parts, cur = {}, o
		for _ = 1, depth do
			if not cur or cur == game then
				break
			end
			parts[#parts + 1] = cur.Name
			cur = cur.Parent
		end
		return table.concat(parts, " ")
	end

	local function fmtDur(secs)
		if secs ~= secs or secs > 8640000 then
			return ">100d"
		end
		secs = math.floor(secs)
		local d, h, m = math.floor(secs / 86400), math.floor(secs % 86400 / 3600), math.floor(secs % 3600 / 60)
		if d > 0 then
			return string.format("%dd %dh", d, h)
		elseif h > 0 then
			return string.format("%dh %dm", h, m)
		end
		return string.format("%dm %ds", m, secs % 60)
	end

	local function myRoot()
		local char = LocalPlayer.Character
		return char and char:FindFirstChild("HumanoidRootPart")
	end

	----------------------------------------------------------------------
	-- Pages
	----------------------------------------------------------------------
	local pAuto, pFPS = pages.Auto, pages.FPS
	masterToggle(pAuto)
	masterToggle(pFPS)

	----------------------------------------------------------------------
	-- 1) AUTO JOIN EVENT via ProximityPrompt (only when you are in range)
	----------------------------------------------------------------------
	local prompts, promptIndexed, lastFire = {}, false, setmetatable({}, { __mode = "k" })
	local warnedUnsupported = {}

	local function ensurePromptIndex()
		if promptIndexed then
			return
		end
		promptIndexed = true
		track(Workspace.DescendantAdded:Connect(function(o)
			if o:IsA("ProximityPrompt") then
				prompts[o] = true
			end
		end))
		task.spawn(function()
			local n = 0
			for _, o in ipairs(Workspace:GetDescendants()) do
				if not State.running then
					return
				end
				if o:IsA("ProximityPrompt") then
					prompts[o] = true
				end
				n += 1
				if n % 400 == 0 then
					task.wait()
				end
			end
		end)
	end

	local function promptPos(p)
		local par = p.Parent
		if not par then
			return nil
		end
		if par:IsA("BasePart") then
			return par.Position
		elseif par:IsA("Attachment") then
			return par.WorldPosition
		elseif par:IsA("Model") then
			local ok, cf = pcall(par.GetPivot, par)
			if ok then
				return cf.Position
			end
		end
		return nil
	end

	local function isEventPrompt(p)
		local t = p.ObjectText .. " " .. p.ActionText .. " " .. chainNames(p, 3)
		return lowerHas(t, FX.EventKeywords) and not lowerHas(t, FX.BlockKeywords)
	end

	local function warnOnce(key, title, msg)
		if not warnedUnsupported[key] then
			warnedUnsupported[key] = true
			toast(title, msg, C.bad)
		end
	end

	local function runAutoPrompt()
		local root = myRoot()
		if not root then
			return
		end
		local now = os.clock()
		for p in pairs(prompts) do
			if not p.Parent then
				prompts[p] = nil
			elseif p.Enabled then
				local pos = promptPos(p)
				if pos and (pos - root.Position).Magnitude <= (p.MaxActivationDistance or 10) + 1 then
					if now - (lastFire[p] or 0) > FX.PromptCooldown and isEventPrompt(p) then
						lastFire[p] = now
						if type(fireproximityprompt) == "function" then
							pcall(fireproximityprompt, p)
							local nm = p.ObjectText ~= "" and p.ObjectText or p.Parent.Name
							toast("Auto join event", nm, C.good)
						else
							warnOnce("fpp", "Tidak didukung", "Executor tidak punya fireproximityprompt.")
						end
					end
				end
			end
		end
	end

	featToggle(pAuto, "autoPrompt", "Auto join event (prompt)", 1, function(on)
		if on then
			ensurePromptIndex()
		end
	end)

	----------------------------------------------------------------------
	-- 2) AUTO JOIN EVENT via on-screen "Join" buttons
	----------------------------------------------------------------------
	local lastClick = setmetatable({}, { __mode = "k" })

	local function btnText(o)
		local t = ""
		if o:IsA("TextButton") then
			t = o.Text
		else
			local lbl = o:FindFirstChildWhichIsA("TextLabel", true)
			t = lbl and lbl.Text or ""
		end
		return t .. " " .. o.Name
	end

	local function reallyVisible(o)
		local cur = o
		while cur and not cur:IsA("PlayerGui") do
			if cur:IsA("GuiObject") and not cur.Visible then
				return false
			end
			if cur:IsA("ScreenGui") and not cur.Enabled then
				return false
			end
			cur = cur.Parent
		end
		return true
	end

	local function clickButton(b)
		local did = false
		if type(firesignal) == "function" then
			did = pcall(firesignal, b.MouseButton1Click) or did
			did = pcall(firesignal, b.Activated) or did
		end
		if not did and type(getconnections) == "function" then
			for _, sig in ipairs({ b.MouseButton1Click, b.Activated }) do
				local ok, conns = pcall(getconnections, sig)
				if ok and conns then
					for _, c in ipairs(conns) do
						if pcall(function()
							c:Fire()
						end) then
							did = true
						end
					end
				end
			end
		end
		if not did then
			pcall(function()
				local vim = game:GetService("VirtualInputManager")
				local pos = b.AbsolutePosition + b.AbsoluteSize / 2
				local sg = b:FindFirstAncestorOfClass("ScreenGui")
				if sg and not sg.IgnoreGuiInset then
					pos += GuiService:GetGuiInset()
				end
				vim:SendMouseButtonEvent(pos.X, pos.Y, 0, true, game, 1)
				vim:SendMouseButtonEvent(pos.X, pos.Y, 0, false, game, 1)
				did = true
			end)
		end
		return did
	end

	local function runAutoGui()
		local pg = LocalPlayer:FindFirstChild("PlayerGui")
		if not pg then
			return
		end
		local now = os.clock()
		local n = 0
		for _, o in ipairs(pg:GetDescendants()) do
			n += 1
			if n % 600 == 0 then
				task.wait()
			end
			if (o:IsA("TextButton") or o:IsA("ImageButton")) and o.Visible and not o:IsDescendantOf(gui) then
				if now - (lastClick[o] or 0) > FX.GuiCooldown then
					local t = btnText(o)
					if lowerHas(t, FX.JoinKeywords) and not lowerHas(t, FX.BlockKeywords) then
						local ctx = t .. " " .. chainNames(o, 5)
						if lowerHas(ctx, FX.EventKeywords) and not lowerHas(ctx, FX.BlockKeywords) and reallyVisible(o) then
							lastClick[o] = now
							if clickButton(o) then
								toast("Auto join event", "Menekan tombol: " .. o.Name, C.good)
							end
						end
					end
				end
			end
		end
	end

	featToggle(pAuto, "autoGui", "Auto join event (tombol UI)", 2, function() end)

	----------------------------------------------------------------------
	-- 3) EVENT ALERT (notification when something event-like appears)
	----------------------------------------------------------------------
	local alertConns, lastAlert = {}, 0
	local function eventAlert(title, msg)
		local now = os.clock()
		if now - lastAlert < 8 then
			return
		end
		lastAlert = now
		toast(title, msg, Color3.fromRGB(240, 190, 70))
	end

	featToggle(pAuto, "eventAlert", "Notifikasi event baru", 3, function(on)
		for _, c in ipairs(alertConns) do
			c:Disconnect()
		end
		table.clear(alertConns)
		if not on then
			return
		end
		alertConns[1] = Workspace.DescendantAdded:Connect(function(o)
			if o:IsA("ProximityPrompt") then
				if isEventPrompt(o) then
					eventAlert("Event terdeteksi", o.ObjectText ~= "" and o.ObjectText or chainNames(o, 2))
				end
			elseif (o:IsA("Model") or o:IsA("Folder")) and lowerHas(o.Name, FX.EventKeywords) and not o:IsDescendantOf(gui) then
				eventAlert("Event terdeteksi", o.Name)
			end
		end)
		local pg = LocalPlayer:FindFirstChild("PlayerGui")
		if pg then
			alertConns[2] = pg.DescendantAdded:Connect(function(o)
				if o:IsA("TextLabel") and not o:IsDescendantOf(gui) then
					task.defer(function()
						local t = o.Text
						if o.Parent and #t < 70 and lowerHas(t, FX.EventKeywords) and reallyVisible(o) then
							eventAlert("Event (UI)", t)
						end
					end)
				end
			end)
		end
	end)

	----------------------------------------------------------------------
	-- 4) NEARBY PLAYER WARNING
	----------------------------------------------------------------------
	local warned = {}
	featToggle(pAuto, "nearWarn", "Peringatan pemain dekat", 4, function() end)
	stepper(pAuto, 5, "Jarak peringatan", { 10, 15, 20, 30, 50 }, idxOf({ 10, 15, 20, 30, 50 }, V.warnRadius, 3), function(v)
		return v .. " st"
	end, function(v)
		V.warnRadius = v
		saveSettings()
	end)

	local function runNearWarn()
		local root = myRoot()
		if not root then
			return
		end
		local now = os.clock()
		for _, p in ipairs(Players:GetPlayers()) do
			if p ~= LocalPlayer then
				local r = p.Character and p.Character:FindFirstChild("HumanoidRootPart")
				if r then
					local d = (r.Position - root.Position).Magnitude
					if d <= V.warnRadius and now - (warned[p] or 0) > 8 then
						warned[p] = now
						toast("Pemain dekat", string.format("%s (%d studs)", p.DisplayName, math.floor(d)), C.bad)
					end
				end
			end
		end
	end

	----------------------------------------------------------------------
	-- 5) MILESTONES + 6) ETA (hooked into updateStats)
	----------------------------------------------------------------------
	local lastBucket, lastTarget = nil, nil
	featToggle(pAuto, "milestones", "Notif milestone target", 6, function() end)
	featToggle(pAuto, "eta", "Estimasi waktu target (ETA)", 7, function()
		updateStats(true)
	end)

	featOnStats = function(cur)
		if isOn("milestones") then
			local bucket = math.floor(math.clamp(cur / State.target, 0, 1) * 10)
			if lastTarget ~= State.target or lastBucket == nil then
				lastTarget, lastBucket = State.target, bucket
			elseif bucket > lastBucket and bucket < 10 then
				lastBucket = bucket
				toast("Milestone " .. (bucket * 10) .. "%", fmt(cur) .. " / " .. fmt(State.target), C.good)
			elseif bucket < lastBucket then
				lastBucket = bucket
			end
		end
		if isOn("eta") and startSlaps then
			local gained = cur - startSlaps
			local elapsed = os.clock() - startTime
			if elapsed > 10 and gained > 0 and cur < State.target then
				local secs = (State.target - cur) / (gained / elapsed)
				sessionLabel.Text = sessionLabel.Text .. "\nETA target: " .. fmtDur(secs)
			end
		end
	end

	----------------------------------------------------------------------
	-- 7) ANTI-AFK
	----------------------------------------------------------------------
	local afkConn
	featToggle(pAuto, "antiAfk", "Anti-AFK (cegah kick idle)", 8, function(on)
		if afkConn then
			afkConn:Disconnect()
			afkConn = nil
		end
		if on then
			afkConn = LocalPlayer.Idled:Connect(function()
				pcall(function()
					local vu = game:GetService("VirtualUser")
					vu:CaptureController()
					vu:ClickButton2(Vector2.new())
				end)
			end)
		end
	end)

	----------------------------------------------------------------------
	-- 8) AUTO REJOIN when disconnected (needs your executor's auto-execute)
	----------------------------------------------------------------------
	local rejoinConn
	featToggle(pAuto, "autoRejoin", "Auto rejoin saat disconnect", 9, function(on)
		if rejoinConn then
			rejoinConn:Disconnect()
			rejoinConn = nil
		end
		if on then
			rejoinConn = GuiService.ErrorMessageChanged:Connect(function()
				if GuiService:GetErrorMessage() ~= "" then
					task.wait(4)
					pcall(function()
						TeleportService:Teleport(game.PlaceId, LocalPlayer)
					end)
				end
			end)
		end
	end)

	local autoNote = card(pAuto, 0, 10)
	autoNote.AutomaticSize = Enum.AutomaticSize.Y
	autoNote.Size = UDim2.new(1, 0, 0, 0)
	text(autoNote, {
		Text = "Auto join hanya menekan prompt/tombol event yang memang bisa kamu tekan (dalam jarak jangkauan). Tidak ada teleport & tidak menyentuh remote. Kata kunci bisa diubah di tabel FX. Tombol beli/robux diblokir.",
		TextSize = 11,
		TextColor3 = C.sub,
		TextWrapped = true,
		TextYAlignment = Enum.TextYAlignment.Top,
		AutomaticSize = Enum.AutomaticSize.Y,
		Size = UDim2.new(1, 0, 0, 0),
	})

	----------------------------------------------------------------------
	-- 9) GRAPHICS LOW (quality level, shadows, post effects, water)
	----------------------------------------------------------------------
	local gfxBackup
	featToggle(pFPS, "gfxLow", "Grafik rendah", 1, function(on)
		if on then
			gfxBackup = { effects = {} }
			pcall(function()
				gfxBackup.quality = settings().Rendering.QualityLevel
				settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
			end)
			gfxBackup.shadows = Lighting.GlobalShadows
			Lighting.GlobalShadows = false
			for _, e in ipairs(Lighting:GetChildren()) do
				if e:IsA("PostEffect") then
					gfxBackup.effects[e] = e.Enabled
					e.Enabled = false
				end
			end
			pcall(function()
				local t = Workspace.Terrain
				gfxBackup.water = { t.WaterWaveSize, t.WaterReflectance }
				t.WaterWaveSize = 0
				t.WaterReflectance = 0
			end)
		elseif gfxBackup then
			pcall(function()
				if gfxBackup.quality then
					settings().Rendering.QualityLevel = gfxBackup.quality
				end
			end)
			Lighting.GlobalShadows = gfxBackup.shadows
			for e, was in pairs(gfxBackup.effects) do
				if e.Parent then
					e.Enabled = was
				end
			end
			pcall(function()
				if gfxBackup.water then
					Workspace.Terrain.WaterWaveSize = gfxBackup.water[1]
					Workspace.Terrain.WaterReflectance = gfxBackup.water[2]
				end
			end)
			gfxBackup = nil
		end
	end)

	----------------------------------------------------------------------
	-- 10) DISABLE PARTICLES / TRAILS / BEAMS / FIRE / SMOKE
	----------------------------------------------------------------------
	local fxStore = setmetatable({}, { __mode = "k" })
	local fxConn, fxToken = nil, 0
	local FX_CLASSES = { ParticleEmitter = true, Trail = true, Beam = true, Smoke = true, Fire = true, Sparkles = true }

	local function killFx(o)
		if FX_CLASSES[o.ClassName] then
			if fxStore[o] == nil then
				fxStore[o] = o.Enabled
			end
			o.Enabled = false
		end
	end

	featToggle(pFPS, "noParticles", "Matikan partikel & efek", 2, function(on)
		fxToken += 1
		if fxConn then
			fxConn:Disconnect()
			fxConn = nil
		end
		if on then
			local token = fxToken
			fxConn = Workspace.DescendantAdded:Connect(killFx)
			task.spawn(function()
				local n = 0
				for _, o in ipairs(Workspace:GetDescendants()) do
					if token ~= fxToken or not State.running then
						return
					end
					killFx(o)
					n += 1
					if n % 300 == 0 then
						task.wait()
					end
				end
			end)
		else
			for o, was in pairs(fxStore) do
				if o.Parent then
					o.Enabled = was
				end
			end
			table.clear(fxStore)
		end
	end)

	----------------------------------------------------------------------
	-- 11) SIMPLE MATERIALS (smooth plastic, no reflections / shadows / decals)
	----------------------------------------------------------------------
	local matStore = setmetatable({}, { __mode = "k" })
	local matConn, matToken = nil, 0

	local function inCharacter(o)
		local m = o:FindFirstAncestorOfClass("Model")
		while m do
			if m:FindFirstChildOfClass("Humanoid") then
				return true
			end
			m = m:FindFirstAncestorOfClass("Model")
		end
		return false
	end

	local function simplify(o)
		if o:IsA("BasePart") and not o:IsA("Terrain") then
			if matStore[o] == nil and not inCharacter(o) then
				matStore[o] = { o.Material, o.Reflectance, o.CastShadow }
				o.Material = Enum.Material.SmoothPlastic
				o.Reflectance = 0
				o.CastShadow = false
			end
		elseif o:IsA("Decal") or o:IsA("Texture") then
			if matStore[o] == nil then
				matStore[o] = { o.Transparency }
				o.Transparency = 1
			end
		end
	end

	featToggle(pFPS, "plastic", "Tekstur/material sederhana", 3, function(on)
		matToken += 1
		if matConn then
			matConn:Disconnect()
			matConn = nil
		end
		if on then
			local token = matToken
			matConn = Workspace.DescendantAdded:Connect(function(o)
				task.defer(simplify, o)
			end)
			task.spawn(function()
				local n = 0
				for _, o in ipairs(Workspace:GetDescendants()) do
					if token ~= matToken or not State.running then
						return
					end
					simplify(o)
					n += 1
					if n % 200 == 0 then
						task.wait()
					end
				end
			end)
		else
			for o, old in pairs(matStore) do
				if o.Parent then
					if o:IsA("BasePart") then
						o.Material, o.Reflectance, o.CastShadow = old[1], old[2], old[3]
					else
						o.Transparency = old[1]
					end
				end
			end
			table.clear(matStore)
		end
	end)

	----------------------------------------------------------------------
	-- 12) HIDE OTHER PLAYERS' ACCESSORIES (hats/wings; tools & gloves stay)
	----------------------------------------------------------------------
	local hideConns, hideStore, hideOn = {}, setmetatable({}, { __mode = "k" }), false

	local function hideAccessories(char)
		for _, acc in ipairs(char:GetChildren()) do
			if acc:IsA("Accessory") then
				for _, d in ipairs(acc:GetDescendants()) do
					if d:IsA("BasePart") then
						if hideStore[d] == nil then
							hideStore[d] = d.Transparency
						end
						d.Transparency = 1
					end
				end
			end
		end
	end

	local function watchChar(char)
		hideAccessories(char)
		hideConns[#hideConns + 1] = char.ChildAdded:Connect(function(ch)
			if hideOn and ch:IsA("Accessory") then
				task.wait(0.3)
				hideAccessories(char)
			end
		end)
	end

	local function watchPlayer(p)
		if p == LocalPlayer then
			return
		end
		hideConns[#hideConns + 1] = p.CharacterAdded:Connect(function(char)
			task.wait(1)
			if hideOn then
				watchChar(char)
			end
		end)
		if p.Character then
			watchChar(p.Character)
		end
	end

	featToggle(pFPS, "hideAcc", "Sembunyikan aksesori pemain lain", 4, function(on)
		hideOn = on
		for _, c in ipairs(hideConns) do
			c:Disconnect()
		end
		table.clear(hideConns)
		if on then
			for _, p in ipairs(Players:GetPlayers()) do
				watchPlayer(p)
			end
			hideConns[#hideConns + 1] = Players.PlayerAdded:Connect(watchPlayer)
		else
			for d, t in pairs(hideStore) do
				if d.Parent then
					d.Transparency = t
				end
			end
			table.clear(hideStore)
		end
	end)

	----------------------------------------------------------------------
	-- 13) MUTE GAME SOUNDS
	----------------------------------------------------------------------
	local soundStore = setmetatable({}, { __mode = "k" })
	local soundConns, soundToken, masterVolBackup = {}, 0, nil

	local function muteSound(o)
		if o:IsA("Sound") then
			if soundStore[o] == nil then
				soundStore[o] = o.Volume
			end
			o.Volume = 0
		end
	end

	featToggle(pFPS, "mute", "Mute suara game", 5, function(on)
		soundToken += 1
		for _, c in ipairs(soundConns) do
			c:Disconnect()
		end
		table.clear(soundConns)
		if on then
			local token = soundToken
			pcall(function()
				local ugs = UserSettings():GetService("UserGameSettings")
				masterVolBackup = ugs.MasterVolume
				ugs.MasterVolume = 0
			end)
			for _, root in ipairs({ Workspace, SoundService }) do
				soundConns[#soundConns + 1] = root.DescendantAdded:Connect(muteSound)
				task.spawn(function()
					local n = 0
					for _, o in ipairs(root:GetDescendants()) do
						if token ~= soundToken then
							return
						end
						muteSound(o)
						n += 1
						if n % 300 == 0 then
							task.wait()
						end
					end
				end)
			end
		else
			pcall(function()
				if masterVolBackup then
					UserSettings():GetService("UserGameSettings").MasterVolume = masterVolBackup
				end
			end)
			masterVolBackup = nil
			for o, v in pairs(soundStore) do
				if o.Parent then
					o.Volume = v
				end
			end
			table.clear(soundStore)
		end
	end)

	----------------------------------------------------------------------
	-- 14) FPS CAP
	----------------------------------------------------------------------
	local fpsCapBackup
	local function applyFpsCap()
		if type(setfpscap) ~= "function" then
			warnOnce("cap", "Tidak didukung", "Executor tidak punya setfpscap.")
			if setters.fpsCap then
				setters.fpsCap(false)
			end
			return
		end
		if fpsCapBackup == nil then
			fpsCapBackup = (type(getfpscap) == "function" and tonumber(getfpscap())) or 60
		end
		pcall(setfpscap, V.fpsCap)
	end

	featToggle(pFPS, "fpsCap", "Batas FPS", 6, function(on)
		if on then
			applyFpsCap()
		elseif fpsCapBackup and type(setfpscap) == "function" then
			pcall(setfpscap, fpsCapBackup)
			fpsCapBackup = nil
		end
	end)
	stepper(pFPS, 7, "Nilai FPS cap", { 30, 45, 60, 90, 120, 144, 240 }, idxOf({ 30, 45, 60, 90, 120, 144, 240 }, V.fpsCap, 3), function(v)
		return tostring(v)
	end, function(v)
		V.fpsCap = v
		if isOn("fpsCap") then
			applyFpsCap()
		end
		saveSettings()
	end)

	----------------------------------------------------------------------
	-- 15) POWER SAVER: stop 3D rendering (screen goes black, UI still works)
	----------------------------------------------------------------------
	featToggle(pFPS, "noRender", "Mode hemat (layar 3D off)", 8, function(on)
		pcall(function()
			RunService:Set3dRenderingEnabled(not on)
		end)
		if on then
			toast("Mode hemat", "Layar hitam itu normal. Matikan tombol ini untuk kembali.", C.accent)
		end
	end)

	----------------------------------------------------------------------
	-- 16) ADAPTIVE BOOST (turns on boosts automatically when FPS drops)
	----------------------------------------------------------------------
	local adaptiveEnabled, adaptiveActive, lowCount = {}, false, 0
	featToggle(pFPS, "adaptive", "Auto boost saat FPS drop", 9, function(on)
		lowCount = 0
		if not on and adaptiveActive then
			for _, id in ipairs(adaptiveEnabled) do
				if setters[id] then
					setters[id](false)
				end
			end
			adaptiveEnabled, adaptiveActive = {}, false
		end
	end)
	stepper(pFPS, 10, "Batas FPS rendah", { 20, 30, 40, 50 }, idxOf({ 20, 30, 40, 50 }, V.lowFps, 2), function(v)
		return v .. " fps"
	end, function(v)
		V.lowFps = v
		saveSettings()
	end)

	----------------------------------------------------------------------
	-- 17) FPS / PING / MEMORY OVERLAY  +  18) SERVER INFO
	----------------------------------------------------------------------
	local overlay = new("TextLabel", {
		Name = "SBC_Overlay",
		BackgroundColor3 = C.bg,
		BackgroundTransparency = 0.35,
		TextColor3 = C.good,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		Text = "-- FPS",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -8, 0, 4),
		Size = UDim2.fromOffset(180, 20),
		Visible = false,
		Parent = gui,
	}, { corner(6) })

	featToggle(pFPS, "fpsOverlay", "Overlay FPS / ping / memori", 11, function(on)
		overlay.Visible = on
	end)

	local serverRow = card(pFPS, 40, 13)
	serverRow.Visible = false
	local serverLabel = text(serverRow, { Text = "Server...", TextSize = 12, TextColor3 = C.sub, TextWrapped = true, Size = UDim2.new(1, 0, 1, 0) })
	featToggle(pFPS, "serverInfo", "Info server", 12, function(on)
		serverRow.Visible = on
	end)

	local function getPing()
		local ok, v = pcall(function()
			return StatsService.Network.ServerStatsItem["Data Ping"]:GetValue()
		end)
		return ok and v or nil
	end

	local function getMem()
		local ok, v = pcall(function()
			return StatsService:GetTotalMemoryUsageMb()
		end)
		return ok and v or 0
	end

	----------------------------------------------------------------------
	-- 19) MEMORY CLEANER
	----------------------------------------------------------------------
	featToggle(pFPS, "memClean", "Pembersih memori (berkala)", 14, function() end)

	buttonRow(pFPS, 15, {
		{ "Rejoin server", function()
			local ok = pcall(function()
				TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, LocalPlayer)
			end)
			if not ok then
				pcall(function()
					TeleportService:Teleport(game.PlaceId, LocalPlayer)
				end)
			end
		end, C.accent },
		{ "Salin JobId", function()
			if type(setclipboard) == "function" then
				setclipboard(game.JobId)
				toast("Disalin", "JobId server disalin.", C.good)
			else
				toast("Tidak didukung", "Executor tidak punya setclipboard.", C.bad)
			end
		end },
	})

	----------------------------------------------------------------------
	-- 20) SAVE SETTINGS (Settings page)
	----------------------------------------------------------------------
	featToggle(pSettings, "autosave", "Simpan pengaturan otomatis", 0, function() end)
	buttonRow(pSettings, 8, {
		{ "Hapus pengaturan tersimpan", function()
			if canFile and type(delfile) == "function" then
				pcall(function()
					if isfile(SETTINGS_FILE) then
						delfile(SETTINGS_FILE)
					end
				end)
				toast("Dihapus", "Pengaturan tersimpan dihapus.", C.good)
			else
				toast("Tidak didukung", "Executor tidak punya delfile.", C.bad)
			end
		end },
	})

	----------------------------------------------------------------------
	-- Frame-time meter + background loop (one Heartbeat, one task loop)
	----------------------------------------------------------------------
	local fps, frames, acc = 60, 0, 0
	track(RunService.Heartbeat:Connect(function(dt)
		frames += 1
		acc += dt
		if acc < 0.5 then
			return
		end
		fps = frames / acc
		frames, acc = 0, 0

		if overlay.Visible then
			local ping = getPing()
			overlay.Text = string.format("%d FPS | %s ms | %d MB", math.floor(fps + 0.5), ping and tostring(math.floor(ping)) or "--", math.floor(getMem()))
			overlay.TextColor3 = fps >= 45 and C.good or (fps >= 25 and Color3.fromRGB(240, 190, 70) or C.bad)
		end

		if serverRow.Visible then
			serverLabel.Text = string.format(
				"Pemain: %d/%d  |  Umur server: %s  |  Ping: %s ms",
				#Players:GetPlayers(),
				Players.MaxPlayers,
				fmtDur(Workspace.DistributedGameTime),
				tostring(math.floor(getPing() or 0))
			)
		end

		if isOn("adaptive") and not adaptiveActive then
			if fps < V.lowFps then
				lowCount += 1
			else
				lowCount = 0
			end
			if lowCount >= 4 then
				adaptiveActive = true
				adaptiveEnabled = {}
				for _, id in ipairs({ "gfxLow", "noParticles", "plastic" }) do
					if not F[id] and setters[id] then
						setters[id](true)
						adaptiveEnabled[#adaptiveEnabled + 1] = id
					end
				end
				toast("FPS rendah", "Boost grafik diaktifkan otomatis.", C.accent)
			end
		end
	end))

	task.spawn(function()
		local t, lastMem = 0, os.clock()
		while State.running do
			task.wait(0.5)
			t += 1
			local ok, err = pcall(function()
				if isOn("nearWarn") then
					runNearWarn()
				end
				if t % 2 == 0 and isOn("autoPrompt") then
					runAutoPrompt()
				end
				if t % 4 == 0 and isOn("autoGui") then
					runAutoGui()
				end
				if isOn("memClean") and os.clock() - lastMem >= 60 then
					lastMem = os.clock()
					pcall(collectgarbage, "collect")
					if getMem() > 2000 then
						toast("Memori tinggi", "Pertimbangkan rejoin atau nyalakan boost grafik.", C.bad)
					end
				end
			end)
			if not ok then
				warn("[SlapCompanion] features: " .. tostring(err))
			end
		end
	end)

	featureCleanup = function()
		for id, h in pairs(handlers) do
			if lastEff[id] then
				lastEff[id] = false
				pcall(h, false)
			end
		end
		pcall(function()
			RunService:Set3dRenderingEnabled(true)
		end)
	end

	-- Apply saved ON features
	for id in pairs(handlers) do
		applyFeature(id)
	end
end
setupExtraFeatures()

----------------------------------------------------------------------
-- UNLOAD
----------------------------------------------------------------------
function unload()
	State.running = false
	if featureCleanup then
		pcall(featureCleanup)
	end
	for _, c in ipairs(connections) do
		pcall(function()
			c:Disconnect()
		end)
	end
	if statConn then
		pcall(function()
			statConn:Disconnect()
		end)
	end
	pcall(clearAllHighlights)
	pcall(function()
		gui:Destroy()
	end)
	env.SlapCompanionUnload = nil
end
env.SlapCompanionUnload = unload

----------------------------------------------------------------------
-- START
----------------------------------------------------------------------
showTab("Stats")
bindStat()
updateStats(true)
refreshBadges()

task.spawn(function()
	local lastPlayers, lastBadges = 0, os.clock()
	while State.running do
		task.wait(0.25)
		if not State.running then
			break
		end
		local now = os.clock()
		local ok, err = pcall(function()
			if not slapStat or not slapStat.Parent then
				bindStat()
			end
			if State.autoMonitor then
				updateStats(true)
				if now - lastPlayers >= State.playerInterval then
					lastPlayers = now
					updatePlayers()
				end
				if now - lastBadges >= CONFIG.BadgeInterval then
					lastBadges = now
					refreshBadges()
				end
			end
		end)
		if not ok then
			warn("[SlapCompanion] loop: " .. tostring(err))
		end
	end
end)

tween(main, 0.35, { Size = UDim2.fromOffset(W, H) }, Enum.EasingStyle.Back)
toast("Slap Companion loaded", "Drag the title bar to move the window.", C.accent)
