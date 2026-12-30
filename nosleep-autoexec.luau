-- nosleep.gg autoexec: starts the latest script only in Tower Defense Simulator.
task.spawn(function()
    if not game:IsLoaded() then game.Loaded:Wait() end
    if game.GameId ~= 1176784616 and game.PlaceId ~= 3260590327 and game.PlaceId ~= 5591597781 then return end
    local env
    if type(getgenv) == "function" then
        local ok, value = pcall(getgenv)
        if ok and type(value) == "table" then env = value end
    end
    local id = game.JobId
    if env and (env.cindral_running == id or env.cindral_loading_job == id) then return end
    if type(loadstring) ~= "function" then
        warn("nosleep.gg autoexec: loadstring is unavailable")
        return
    end
    if type(readfile) == "function" then
        local settings_ok, settings = pcall(readfile, "auto_strategy_settings.json")
        if settings_ok and type(settings) == "string"
            and settings:find('"auto_load":false', 1, true) then return end
    end
    local url = "https://raw.githubusercontent.com/pxrnxkxtxnxk/123/main/cindral-solara-no-key-ui.luau"
    local ok, source = pcall(function() return game:HttpGet(url) end)
    if not ok or type(source) ~= "string" then
        warn("nosleep.gg autoexec: could not download script: " .. tostring(source))
        return
    end
    local chunk, err = loadstring(source, "nosleep.gg")
    if not chunk then warn("nosleep.gg autoexec: " .. tostring(err)); return end
    if env then
        if env.cindral_running == id or env.cindral_loading_job == id then return end
        env.cindral_loading_job = id
    end
    local ran, failure = pcall(chunk)
    if env and env.cindral_loading_job == id then env.cindral_loading_job = nil end
    if not ran and env and env.cindral_running == id then env.cindral_running = nil end
    if not ran then warn("nosleep.gg autoexec: " .. tostring(failure)) end
end)
