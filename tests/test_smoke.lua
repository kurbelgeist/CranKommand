-- lua tests/test_smoke.lua (from the project root)
local H = dofile("tests/stub.lua")
math.randomseed(3)
H.load("main", [[

X = { state = function() return gameState end, set = function(s) score = s end, setup = function() setupWave() end,
	kill = function(n) for i = 1, n do cities[i].alive = false end end, living = countLivingCities, over = enterGameOver,
	rebuilt = function() return cityRebuilt end }]])
local ok = H.ok
H.frame("A")
ok(X.state() == "waveIntro", "A starts")
X.set(10000); X.setup()
ok(X.living() == 6 and not X.rebuilt(), "a bonus city waits while all six stand")
X.kill(1); X.setup()
ok(X.living() == 6 and X.rebuilt(), "and is spent on the first one lost")
H.frame()
ok(H.shows("City rebuilt"), "the banner says so")
X.kill(2); X.setup()
ok(X.living() == 4, "once only")
X.over()
for _ = 1, 30 do H.frame("A") end
ok(X.state() == "gameOver", "tapping fire does not skip the result")
for _ = 1, 12 do H.frame() end
H.frame("A")
ok(X.state() == "start", "A leads on after a moment")
H.fuzz(60000)
ok(true, "random input")
H.done()
