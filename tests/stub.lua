-- A small stand-in for the Playdate SDK, so the real playdate.update() can run
-- under plain Lua. Every number handed to a drawing call is checked.
-- H = dofile("tests/stub.lua"); H.load("main", extra); H.frame(just, held, crank)
local H = { store = {}, ms = 0, crank = 0, change = 0, just = {}, held = {}, texts = {}, notes = 0, inverted = false }

local function check(name, ...)
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		assert(v ~= nil, name .. ": nil argument " .. i)
		assert(type(v) ~= "number" or (v == v and math.abs(v) < 1e9), name .. ": bad number")
	end
end
local font = { getTextWidth = function(_, t) return #t * 8 end, getHeight = function() return 18 end }
local image = {}
image.__index = function(_, k)
	if k == "getSize" then return function() return 40, 18 end end
	return function(self, ...) check(k, ...) end
end
local g = {
	font = { new = function() return font end, kVariantBold = 1 },
	image = { new = function() return setmetatable({}, image) end, kDitherTypeBayer4x4 = 1, kDitherTypeBayer8x8 = 2 },
	sprite = { update = function() end },
	getFont = function() return font end, getSystemFont = function() return font end,
	getTextSize = function(t) return #tostring(t) * 8, 18 end,
	drawText = function(t, x, y) check("drawText", t, x, y); H.texts[#H.texts + 1] = tostring(t) end,
}
setmetatable(g, { __index = function(_, k)
	if k:match("^k%u") then return k end
	return function(...) check(k, ...) end
end })
local quiet = setmetatable({}, { __index = function() return function() end end })
local synth = setmetatable({ playNote = function() H.notes = H.notes + 1 end }, { __index = function() return function() end end })
playdate = {
	graphics = g,
	display = setmetatable({ setInverted = function(v) H.inverted = v end }, { __index = function() return function() end end }),
	timer = quiet,
	sound = setmetatable({ synth = { new = function() return synth end } }, { __index = function(_, k) return k end }),
	kButtonA = "A", kButtonB = "B", kButtonUp = "U", kButtonDown = "D", kButtonLeft = "L", kButtonRight = "R",
	buttonJustPressed = function(b) return H.just[b] or false end,
	buttonIsPressed = function(b) return H.held[b] or H.just[b] or false end,
	getCrankPosition = function() return H.crank % 360 end,
	getCrankChange = function() local c = H.change; H.change = 0; return c end,
	isCrankDocked = function() return false end,
	getCurrentTimeMilliseconds = function() return H.ms end,
	getSecondsSinceEpoch = function() return 1, 0 end,
	getSystemMenu = function() return quiet end,
	datastore = {
		read = function(k) return H.store[k or 1] end,
		write = function(t, k) H.store[k or 1] = t end,
		delete = function(k) H.store[k or 1] = nil end,
	},
}
local Object = { init = function() end }
Object.__index = Object
function class(name)
	return { extends = function(parent)
		local c = { super = parent or Object }
		c.__index = c
		_G[name] = setmetatable(c, { __index = c.super, __call = function(k, ...)
			local o = setmetatable({}, k)
			o:init(...)
			return o
		end })
		return c
	end }
end
local loaded = {}
--- pdc's "+=" family is not plain Lua: rewrite it before loading.
function H.load(m, extra)
	local f = assert(io.open("source/" .. m .. ".lua"))
	local src = "\n" .. f:read("a")
	f:close()
	local out = {}
	for raw in src:gmatch("([^\n]*)\n?") do
		local line = raw
		if line:find(" [-+*/%%]= ") then
			line = line:gsub("%s*%-%-.*$", "")
			local tail = line:match(" end$") and " end" or ""
			if tail ~= "" then line = line:sub(1, -5) end
			-- two on one line: "x += a y += b"
			line = line:gsub("([%w_%.%[%]]+) ([-+*/%%])= (.+) ([%w_%.%[%]]+) ([-+*/%%])= (.+)$",
				"%1 = %1 %2 (%3) %4 = %4 %5 (%6)")
			line = line:gsub("([%w_%.%[%]]+) ([-+*/%%])= (.+)$", "%1 = %1 %2 (%3)")
			line = line .. tail
		end
		out[#out + 1] = line
	end
	assert(load(table.concat(out, "\n") .. (extra or ""), "@" .. m))()
end
function import(m)
	if m:find("CoreLibs") or loaded[m] then return end
	loaded[m] = true
	H.load(m)
end
local function set(s)
	local t = {}
	for c in (s or ""):gmatch(".") do t[c] = true end
	return t
end
function H.frame(just, held, crank)
	H.ms = H.ms + 20
	H.just, H.held, H.texts = set(just), set(held), {}
	H.crank, H.change = H.crank + (crank or 0), H.change + (crank or 0)
	playdate.update()
end
function H.shows(s)
	for _, t in ipairs(H.texts) do if t:find(s, 1, true) then return true end end
	return false
end
function H.fuzz(n)
	local keys = { "A", "B", "L", "R", "U", "D" }
	for _ = 1, n do
		local p = ""
		for _, k in ipairs(keys) do if math.random() < 0.1 then p = p .. k end end
		H.frame(p, p, math.random(-40, 40))
	end
end
local fails, passed = 0, 0
function H.ok(v, name)
	if v then passed = passed + 1 else fails = fails + 1; print("FAIL " .. name) end
end
function H.done()
	print(passed .. " passed, " .. fails .. " failed")
	os.exit(fails == 0 and 0 or 1)
end
return H
