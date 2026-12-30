-- Luau | cindral.luau | Roblox client (executor) | lobby 3260590327 / match 5591597781
-- Cindral: pick a strategy file, run it, restart it, import new ones; record new ones.
--
-- Strategy files are the line format of the strategy the user shared from another
-- tool (TDS:Loadout / Mode / Place / Upgrade / Sell / VoteSkip / Ready, with
-- "-- [ Wave N ] --" markers), stored as "<folder>/<name>.txt".
--
-- Each action only runs once its real remote call has been captured (ACTIONS
-- below). Captured so far, by the user with Cobalt:
--   ReplicatedStorage.RemoteFunction:InvokeServer("Voting", "Skip")              -> VoteSkip
--   ReplicatedStorage.RemoteEvent:FireServer("Inventory", "Equip", "Tower", name) -> Loadout
--   ReplicatedStorage.RemoteFunction:InvokeServer("Troops", "Place",
--       { Rotation = CFrame.new(0,0,0, 1,-0,0, 0,1,-0, 0,0,1), Position = Vector3 }, name) -> Place
--   ReplicatedStorage.RemoteFunction:InvokeServer("Troops", "Upgrade", "Set",
--       { Troop = workspace.Towers.Default })                                    -> Upgrade
-- Upgrade path: NOT captured by the user. An open-source TDS script
-- (github.com/Swordikk/Tower-Defense-Simulator, TDS.lua) sends
--   ("Troops", "Upgrade", "Set", { Troop = tower, Path = 1 })
-- with Path hardcoded to 1, and the auto-strat docs describe TDS:Upgrade(idx, path)
-- as path 1 or 2. Path = 2 selecting the second path is therefore documented by a
-- third party, not observed here.
-- Tower ownership: public TDS scripts check tower.Owner.Value against the player.
--   ReplicatedStorage.RemoteFunction:InvokeServer("Troops", "Target", "Set",
--       { Troop = <tower>, Target = "Last" })                                    -> Priority
--   ReplicatedStorage.RemoteFunction:InvokeServer("Troops", "Option", "Set",
--       { Name = "Track", Troop = <DJ Booth>, Value = "Green" | "Red" })  -> true | false
--       (user capture 2026-12-17; Red answered false twice, then true ~1 s later)  -> SetOption
--   ReplicatedStorage.RemoteFunction:InvokeServer("Troops", "Sell", { Troop = <tower> }) -> Sell
--       (the captured tower was already removed from the game: selling deletes it)
--   ReplicatedStorage.RemoteEvent:FireServer("LobbyVoting", "Ready")              -> Ready
--   ReplicatedStorage.RemoteEvent:FireServer("LobbyVoting", "Vote", map, Vector3) -> Map / VoteMap
-- Map vote layout, from the user's dump during the vote (match place):
--   Workspace.IntermissionLobby.Boards.Board1..Board4: four maps offered per round
--     .Hitboxes.Bottom.MapDisplay (SurfaceGui) -> TextLabel with the map name
--     .Hitboxes.VotePlatform (Part)            -> the pad; the captured vote Vector3
--       was ~3 studs above Board1's pad, i.e. where the player stood
--   ReplicatedStorage.RemoteEvent:FireServer("LobbyVoting", "Veto")  -> re-roll the four maps
--   (the "Veto (0/1)" button).
--   ReplicatedStorage.RemoteFunction:InvokeServer("LobbyVoting", "Override", map) -> true | false
--   (the VIP map menu): true put the map on a board, which the user then voted for;
--   false was answered for another map, reason not shown.
--   ReplicatedStorage.Network.Elevators["RF:Enter"]:InvokeServer(
--       workspace.Lobby.Survival.ElevatorAreas.ElevatorArea:GetChildren()[3])     -> joining a match
--   ReplicatedStorage.RemoteFunction:InvokeServer("Multiplayer", "single_create")
--       -> { id = "", state = { group_leader = <userid>, group_type = "single" } }
--   ReplicatedStorage.RemoteFunction:InvokeServer("Multiplayer", "v2:start",
--       { count = 1, difficulty = "Easy", mode = "survival" })  -> true      -> joining (PLAY menu)
--   More v2:start captures from the user (PLAY menu, 2026-12-17), all -> true:
--     { count = 1, difficulty = "Frost", mode = "survival" }
--     { count = 1, difficulty = "Easy",  mode = "hardcore" }   -> Hardcore (inferred, see GAMEMODES)
--     { count = 1, difficulty = "Hard",  mode = "hardcore" }   -> Voidcore (inferred, see GAMEMODES)
--     { count = 1, mode = "Trials" }                           -> Trials
--     { count = 1, mode = "halloween" }                        -> Pizza Party
--     { count = 1, mode = "badlands" }                         -> Badlands II
--     { count = 1, mode = "polluted" }                         -> Polluted Wasteland II
--   Casual, Intermediate, Molten and Fallen were not captured; they are sent like
--   Easy and Frost (mode "survival", difficulty = the menu name).
-- Elevator attributes, from the user's lobby dump (each NormalElevatorPlatform):
--   Difficulty = Casual | Easy | Intermediate | Molten | Frost | Fallen   -> TDS:Mode
--   Map = shown on the elevator, but NOT the map that is played: the user
--         confirmed maps are chosen by the vote in the match (TDS:VoteMap)
--   Level (required player level), Players, Capacity, Type = Survival
-- A strategy using any action that is not captured yet is refused, with the list.
-- UI: PlunderUI, embedded above. Nothing has to be saved to the executor workspace.

-- after a teleport this runs very early: wait until the game and the local player
-- exist, so the Profile tab gets the real name / picture and fonts are loaded
-- Local stability addition: do not create a second UI and background loops.
do
    local ok, shared = pcall(function() return getgenv() end)
    local running = ok and type(shared) == "table" and shared.cindral
    if type(running) == "table" and type(running.start) == "function"
        and shared.cindral_running == game.JobId then
        pcall(function()
            game:GetService("StarterGui"):SetCore("SendNotification", {
                Title = "Cindral", Text = "Already running in this server.", Duration = 5,
            })
        end)
        return
    end
end

pcall(function() if not game:IsLoaded() then game.Loaded:Wait() end end)
-- Nothing is written to the console.
-- For debugging: getgenv().cindral_debug = true before running.
local print, warn = print, warn
do
    local ok, g = pcall(function() return getgenv() end)
    if not (ok and type(g) == "table" and g.cindral_debug == true) then
        print = function() end
        warn = function() end
    end
end

-- ===== embedded PlunderUI (plunder_ui.lua, unmodified apart from its trailing
-- ===== 'return create_plunder_ui()', which this file calls itself) =====
-- Luau / plunder_ui.lua / Roblox client via executor / standalone UI library
-- PlunderUI: draggable tabbed window, notifications, and the element set used by
-- the MM2 menu. Byte-identical to the copy embedded in mm2_esp.lua.
--
-- Returns a ready UI object, so:
--   local UI = loadstring(readfile("plunder_ui.lua"))()
--   local Window = UI:MakeWindow({ Name = "Menu", GuiName = "PlunderUI" })
--   local Tab    = Window:MakeTab({ Name = "MAIN" })
--   local Group  = Tab:AddSection({ Name = "Group" })
--   Group:AddToggle({ Name = "Thing", Default = false, Callback = function(v) end })
--   UI:Destroy()   -- disconnects every tracked connection and removes the ScreenGui
--
-- Elements: AddSection, AddLabel, AddButton, AddToggle, AddSlider, AddBind,
--   AddColorpicker, AddTextbox, AddDropdown, AddLog, AddProfileHeader, AddStat,
--   AddActionRow, AddMultiSelect, AddBanner, AddLinkCard. Toggle/Slider/Bind/
--   Colorpicker/Textbox/Dropdown return objects with :Set and :Get;
--   :Set(value, true) applies silently without firing the callback.
--   Button:Set(text) relabels it. Dropdown:Refresh(options) swaps its list.
--   Log:Append(line) / :Clear().
-- Window: :MakeTab, :MakeNotification, :SetOpen, :Toggle, :IsOpen, :Minimize,
--   :IsMinimized, :SetMaximized, :IsMaximized, :Destroy.
-- Parent: uses gethui() when the executor has it, else CoreGui.

-- scale: every size and text of the menu times this (1 = as designed). Done on the numbers
-- and not with a UIScale, because lists that size themselves come out wrong under one.
-- Visible text is translated at the UI boundary. Values passed to game logic stay
-- in English, so changing the display language cannot change saved strategy data.
local UI_LANGUAGE = "ru"
local UI_RU = {
    ["Search tabs..."] = "Поиск вкладок...", ["Profile"] = "Профиль",
    ["Auto Progression"] = "Автопрогресс", ["Auto"] = "Авто",
    ["Events"] = "События", ["Auto coin/gem"] = "Фарм валюты",
    ["Tower XP"] = "Опыт башен", ["Auto Strategy"] = "Автостратегия",
    ["Strategy Recorder"] = "Запись стратегии", ["Misc"] = "Разное",
    ["GUI Settings"] = "Настройки GUI", ["Interface"] = "Интерфейс",
    ["Language"] = "Язык", ["Choose the interface language."] = "Выбери язык интерфейса.",
    ["Russian"] = "Русский", ["English"] = "English",
    ["PROFILE"] = "ПРОФИЛЬ", ["SOCIALS"] = "ССЫЛКИ", ["FEATURES"] = "ВОЗМОЖНОСТИ",
    ["WINS"] = "ПОБЕДЫ", ["LOSSES"] = "ПОРАЖЕНИЯ", ["WIN RATIO"] = "ПРОЦЕНТ ПОБЕД",
    ["LEVEL"] = "УРОВЕНЬ", ["COINS"] = "МОНЕТЫ", ["GEMS"] = "КРИСТАЛЛЫ",
    ["Progress"] = "Прогресс", ["Requirements (Tower)"] = "Нужные башни",
    ["Currency"] = "Валюта", ["Premium Coins"] = "Премиум-монеты",
    ["Coins"] = "Монеты", ["Gems"] = "Кристаллы",
    ["Select what to farm."] = "Выбери валюту для фарма.",
    ["Amount to Farm"] = "Сколько нафармить", ["No limit"] = "Без лимита",
    ["Stops after earning this amount; leave blank for no limit."] = "Остановится после этой суммы; пусто — без лимита.",
    ["Start Currency Farm"] = "Начать фарм валюты",
    ["Farms the picked currency, match after match."] = "Фармит выбранную валюту матч за матчем.",
    ["Strategy name"] = "Название стратегии", ["Recorder"] = "Запись",
    ["Records actions in the match and saves them as a strategy."] = "Записывает действия в матче и сохраняет стратегию.",
    ["Open Inventory"] = "Открыть инвентарь", ["Pops up the tower inventory mid-recording."] = "Открывает инвентарь башен во время записи.",
    ["Recorder log"] = "Журнал записи", ["Press Record to start recording"] = "Нажми «Запись», чтобы начать",
    ["Record"] = "Запись", ["Open"] = "Открыть", ["Idle"] = "Ожидание",
    ["Start"] = "Запустить", ["Stop"] = "Остановить", ["Run"] = "Выполнить",
    ["Select"] = "Выбрать", ["Search..."] = "Поиск...", ["Search towers..."] = "Поиск башен...",
    ["Select towers"] = "Выбери башни", ["SELECT ALL"] = "ВЫБРАТЬ ВСЁ", ["CLEAR"] = "ОЧИСТИТЬ",
    ["Nothing to pick"] = "Нет элементов", ["All"] = "Все", ["Normal"] = "Обычные",
    ["Evolved"] = "Улучшенные", ["None"] = "Нет", ["Delete"] = "Удалить",
    ["Rename"] = "Переименовать", ["Export"] = "Экспорт", ["Import"] = "Импорт",
    ["Confirm"] = "Подтвердить", ["Copy Link"] = "Скопировать ссылку",
    ["File Action"] = "Действие с файлом", ["Select Strategy"] = "Выбрать стратегию",
    ["Strategy"] = "Стратегия", ["Auto Load"] = "Автозагрузка",
    ["Anti-Lag"] = "Уменьшить лаги", ["Black Screen"] = "Чёрный экран",
    ["Auto Skip"] = "Автопропуск", ["Auto Ready"] = "Автоготовность",
    ["Auto Sell Towers"] = "Автопродажа башен", ["Wave to Sell"] = "Волна для продажи",
    ["Towers to Sell"] = "Какие башни продать", ["Farms"] = "Фермы",
    ["All Towers"] = "Все башни", ["Enable TimeScale"] = "Ускорение времени",
    ["Select Towers to Farm XP"] = "Башни для прокачки",
    ["Arcade"] = "Аркада", ["Auto Arcade"] = "Автоаркада",
    ["Selected Tower Actions"] = "Действия с башнями",
    ["Auto Modifiers"] = "Автомодификаторы", ["Webhook"] = "Вебхук",
    ["Settings"] = "Настройки", ["Utilities"] = "Утилиты",
    ["Save"] = "Сохранить", ["Cancel"] = "Отмена",
    ["MENU"] = "МЕНЮ", ["Solara edition"] = "Версия для Solara",
    ["Server: unknown"] = "Сервер: неизвестно", ["Server: public"] = "Сервер: публичный",
    ["Server: reserved server"] = "Сервер: зарезервированный",
    ["Server: your private server"] = "Сервер: твой приватный",
    ["Server: another player's private server"] = "Сервер: чужой приватный",
    ["Recorder needs hookmetamethod/getnamecallmethod. Solara does not support recording here. Potassium is an example of an executor to try."] =
        "Для записи нужны hookmetamethod/getnamecallmethod. В Solara запись не поддерживается. Пример подходящего экзекутора: Potassium.",
    ["PREMIUM VERSION"] = "ПРЕМИУМ", ["TOWER ORDER"] = "ПОРЯДОК БАШЕН",
    ["NEXT TOWERS"] = "СЛЕДУЮЩИЕ БАШНИ", ["AUTO"] = "АВТО",
    ["AUTO SELL TOWERS"] = "АВТОПРОДАЖА БАШЕН", ["ARCADE"] = "АРКАДА",
    ["CURRENCY"] = "ВАЛЮТА", ["TOWER XP FARM"] = "ФАРМ ОПЫТА БАШЕН",
    ["AUTO STRATEGY"] = "АВТОСТРАТЕГИЯ", ["IMPORT STRATEGY"] = "ИМПОРТ СТРАТЕГИИ",
    ["STRATEGY RECORDER"] = "ЗАПИСЬ СТРАТЕГИИ", ["TOWER CONTROLS"] = "УПРАВЛЕНИЕ БАШНЯМИ",
    ["PERFORMANCE"] = "ПРОИЗВОДИТЕЛЬНОСТЬ", ["MODIFIERS"] = "МОДИФИКАТОРЫ",
    ["UTILITIES"] = "УТИЛИТЫ", ["PROGRESSION WEBHOOK"] = "ВЕБХУК ПРОГРЕССА",
    ["SCRIPT"] = "СКРИПТ", ["INTERFACE"] = "ИНТЕРФЕЙС",
    ["Wins"] = "Победы", ["Losses"] = "Поражения", ["Win Ratio"] = "Процент побед",
    ["Level"] = "Уровень", ["Socials"] = "Ссылки", ["Features"] = "Возможности",
    ["Premium Version"] = "Премиум", ["Auto Max Options"] = "Цель Auto Max",
    ["Choose what Auto Max should complete."] = "Выбери цель автоматической прокачки.",
    ["Start Auto Max Account"] = "Начать Auto Max",
    ["Automatically progresses and maxes your account."] = "Автоматически развивает аккаунт.",
    ["Tower Order"] = "Порядок башен", ["Towers to Buy"] = "Башни для покупки",
    ["Tap towers in the order to buy them. Not picked = skipped."] = "Выбирай башни в порядке покупки. Не выбранные пропускаются.",
    ["All (default order)"] = "Все (порядок по умолчанию)",
    ["Loading towers..."] = "Загрузка башен...", ["Next Towers"] = "Следующие башни",
    ["Auto Gatling"] = "Авто Gatling", ["Auto DJ"] = "Авто DJ",
    ["Auto Mercenary"] = "Авто Mercenary", ["Auto Chain Commander"] = "Автоцепочка Commander",
    ["Auto Support Caravan"] = "Авто Support Caravan", ["Auto Necromancer"] = "Авто Necromancer",
    ["Auto Skip Dialogue"] = "Пропуск диалогов", ["Auto Unfreeze"] = "Авторазморозка",
    ["Auto Relight Campfire"] = "Розжиг костра", ["Auto Bliss of Finality"] = "Авто Bliss of Finality",
    ["Auto Emergency Order"] = "Авто Emergency Order",
    ["Bliss of Finality Start Wave"] = "Волна для Bliss of Finality",
    ["Blank = any wave"] = "Пусто = любая волна", ["Enter a wave number"] = "Номер волны",
    ["Presses Ready when a match starts, before wave 1."] = "Нажимает Ready перед первой волной.",
    ["Votes to skip every wave, even while farming."] = "Голосует за пропуск каждой волны.",
    ["Needs a Gatling Gun. Starts by itself; rejoin to stop it."] = "Нужен Gatling Gun. Для остановки перезайди.",
    ["Uses a Timescale Ticket each match for 2x speed."] = "Тратит Timescale Ticket для ускорения матча вдвое.",
    ["Uses Drop The Beat on your DJ Booths when it's ready."] = "Использует Drop The Beat у DJ Booth.",
    ["Air-Drops near the enemy spawn each time it's ready."] = "Вызывает десант у появления врагов.",
    ["Takes turns with Call Of Arms so the buff never drops."] = "Чередует Call Of Arms для постоянного усиления.",
    ["Sends Support Caravan from level 4 Commanders."] = "Отправляет Support Caravan у Commander 4 уровня.",
    ["Uses Raise The Dead once the graves are full."] = "Использует Raise The Dead, когда могилы заполнены.",
    ["Skips story dialogue as soon as the skip button shows."] = "Пропускает сюжетные диалоги.",
    ["Taps you free when the Christmas Incident boss freezes you."] = "Освобождает после заморозки босса.",
    ["Refills your Campfires when the fuel runs out."] = "Пополняет топливо костров.",
    ["Uses Bliss of Finality on your Mecha Bases when ready."] = "Использует Bliss of Finality у Mecha Base.",
    ["Waits for this wave before using it."] = "Ждёт указанную волну.",
    ["Fires Emergency Order near the end of the path."] = "Применяет Emergency Order в конце пути.",
    ["Sells the picked towers one time, when the set wave begins."] = "Один раз продаёт башни на указанной волне.",
    ["Which Arcade mode to play."] = "Выбери режим аркады.",
    ["Plays one match of the picked mode, then back to lobby."] = "Проходит матч и возвращается в лобби.",
    ["Tower XP Farm"] = "Фарм опыта башен", ["Start Auto Farm Tower XP"] = "Начать фарм опыта",
    ["Plays Hardcore with your picked towers, over and over."] = "Повторяет Hardcore с выбранными башнями.",
    ["Strategy File"] = "Файл стратегии", ["File Action"] = "Действие с файлом",
    ["New Strategy Name"] = "Новое имя стратегии", ["New name - press Enter"] = "Новое имя — Enter",
    ["Delete Selected Strategy"] = "Удалить стратегию",
    ["Removes this file for good. Press again to confirm."] = "Удаляет файл. Нажми ещё раз для подтверждения.",
    ["Export Strategy"] = "Экспорт стратегии", ["Copy Strategy"] = "Скопировать стратегию",
    ["Repeat your strategy."] = "Повторять стратегию.",
    ["Start Auto Strategy"] = "Запустить стратегию", ["Run your strategy."] = "Запускает выбранную стратегию.",
    ["Import Strategy"] = "Импорт стратегии", ["Strategy Code"] = "Код стратегии",
    ["Paste strategy here..."] = "Вставь стратегию сюда...", ["Strategy Name"] = "Название стратегии",
    ["My Strategy"] = "Моя стратегия", ["File name without the .txt extension."] = "Имя файла без .txt.",
    ["Save Strategy"] = "Сохранить стратегию", ["Adds it to your strategy list right away."] = "Добавляет её в список стратегий.",
    ["Tower Controls"] = "Управление башнями", ["Select Towers"] = "Выбрать башни",
    ["No matching towers"] = "Башни не найдены", ["Upgrade"] = "Улучшить", ["Sell"] = "Продать",
    ["Pick towers above, then upgrade or sell them together."] = "Выбери башни для улучшения или продажи.",
    ["Performance"] = "Производительность", ["Modifiers"] = "Модификаторы",
    ["Select Modifiers"] = "Выбрать модификаторы", ["Select modifiers"] = "Выбери модификаторы",
    ["Search modifiers..."] = "Поиск модификаторов...", ["No matching modifiers"] = "Модификаторы не найдены",
    ["Auto Vote Modifiers"] = "Автовыбор модификаторов",
    ["Votes your picked modifiers the moment the map vote opens."] = "Голосует за выбранные модификаторы.",
    ["Hides enemies, particles, blur and shadows in matches."] = "Скрывает врагов, частицы, размытие и тени.",
    ["Pauses rendering behind a black screen to save your GPU."] = "Отключает отрисовку ради видеокарты.",
    ["Auto Claim Quest"] = "Забирать задания", ["Claim Rewards"] = "Забирать награды",
    ["Auto Open Consumable Crates"] = "Открывать ящики", ["Auto Claim Achievements"] = "Забирать достижения",
    ["Pickup Method"] = "Способ сбора", ["Pathfinding"] = "По пути", ["Instant"] = "Мгновенно",
    ["Choose how pickups are collected."] = "Выбери способ сбора предметов.",
    ["Auto Collect Pickups"] = "Автосбор предметов", ["Collects Logbooks and event currency."] = "Собирает записи и валюту событий.",
    ["Username Spoof"] = "Подмена имени", ["Custom Username"] = "Своё имя",
    ["Hides your name on your own screen, nametag included."] = "Скрывает твоё имя на твоём экране.",
    ["Name shown when Username Spoof is on."] = "Имя при включённой подмене.",
    ["Progression Webhook"] = "Вебхук прогресса", ["Webhook URL"] = "Адрес вебхука",
    ["Paste Discord webhook..."] = "Вставь вебхук Discord...",
    ["Posts Auto Max updates to your Discord channel."] = "Отправляет обновления Auto Max в Discord.",
    ["Send Webhook"] = "Отправить вебхук", ["Send Now"] = "Отправить",
    ["Script"] = "Скрипт", ["Starts nosleep.gg again by itself after every teleport."] = "Автоматически запускает nosleep.gg после телепорта.",
    ["Farms coins, then gems, and buys towers for you."] = "Фармит монеты и кристаллы, покупает башни.",
    ["Skips waves, readies up and uses tower abilities for you."] = "Пропускает волны и использует способности башен.",
    ["Plays Pizza Party and Badlands for you."] = "Проходит Pizza Party и Badlands.",
    ["Farms coins on Easy or Molten, or gems on Hardcore, match after match."] = "Фармит монеты или кристаллы матч за матчем.",
    ["Levels up the towers you pick."] = "Прокачивает выбранные башни.",
    ["Plays any saved strategy from start to finish."] = "Проходит сохранённую стратегию от начала до конца.",
    ["Records your match so Cindral can play it again."] = "Записывает матч для повторного прохождения.",
}

local function create_plunder_ui(scale)
    local UI = {}
    scale = type(scale) == "number" and math.clamp(scale, 0.4, 1) or 1

    -- RAW: for values that are measured or dragged on the screen, so already real pixels
    local RAW, UDim = UDim2, UDim
    local UDim2 = UDim2
    local function px(n)
        if scale == 1 or n == 0 then return n end
        local v = math.floor(math.abs(n) * scale + 0.5)
        return (n < 0 and -1 or 1) * math.max(v, 1)
    end
    local function text_px(n) return scale == 1 and n or math.max(px(n), 8) end
    if scale ~= 1 then
        local real = UDim
        UDim = { new = function(s, o) return real.new(s or 0, px(o or 0)) end }
        UDim2 = {
            new = function(xs, xo, ys, yo) return RAW.new(xs or 0, px(xo or 0), ys or 0, px(yo or 0)) end,
            fromOffset = function(x, y) return RAW.fromOffset(px(x), px(y)) end,
            fromScale = RAW.fromScale,
        }
    end

    local THEME = {
        bg        = Color3.fromRGB(10, 11, 18),
        panel     = Color3.fromRGB(16, 17, 26),
        raised    = Color3.fromRGB(28, 29, 42),
        stroke    = Color3.fromRGB(41, 43, 61),
        text      = Color3.fromRGB(234, 237, 247),
        dim       = Color3.fromRGB(139, 145, 166),
        accent    = Color3.fromRGB(88, 125, 255),
        accentDim = Color3.fromRGB(104, 113, 140),
        porcelain = Color3.fromRGB(242, 244, 255),
        ink       = Color3.fromRGB(250, 251, 255),
        hairline  = Color3.fromRGB(115, 145, 255),
    }

    local FONT      = Enum.Font.GothamMedium
    local FONT_BOLD = Enum.Font.GothamBold
    local ROW_H = 34
    local WINDOW_W, WINDOW_H = 860, 600
    local SIDEBAR_W = 190

    local state = { gui = nil, root = nil, tabs = {}, open = true, conns = {},
                    notifyHolder = nil, notifyCount = 0,
                    rawTexts = setmetatable({}, { __mode = "k" }),
                    rawPlaceholders = setmetatable({}, { __mode = "k" }) }

    local function track(conn)
        table.insert(state.conns, conn)
        return conn
    end

    local translating = false
    local function localized(raw)
        if UI_LANGUAGE ~= "ru" then return raw end
        if UI_RU[raw] then return UI_RU[raw] end
        local bullet = "\u{25CF} "
        if raw:sub(1, #bullet) == bullet then
            local status = raw:sub(#bullet + 1)
            if status == "Idle" then return bullet .. "Ожидание" end
            if status == "Recording" then return bullet .. "Запись" end
            if status:sub(1, 8) == "Running " then return bullet .. "Запущено: " .. status:sub(9) end
        end
        return raw
    end
    local function bind_text(inst)
        if inst:IsA("TextLabel") or inst:IsA("TextButton") then
            state.rawTexts[inst] = inst.Text
            track(inst:GetPropertyChangedSignal("Text"):Connect(function()
                if translating then return end
                if inst.Text == localized(state.rawTexts[inst]) then return end
                state.rawTexts[inst] = inst.Text
                local shown = localized(inst.Text)
                if shown ~= inst.Text then
                    translating = true
                    inst.Text = shown
                    translating = false
                end
            end))
            local shown = localized(inst.Text)
            if shown ~= inst.Text then
                translating = true
                inst.Text = shown
                translating = false
            end
        elseif inst:IsA("TextBox") then
            state.rawPlaceholders[inst] = inst.PlaceholderText
            track(inst:GetPropertyChangedSignal("PlaceholderText"):Connect(function()
                if translating then return end
                if inst.PlaceholderText == localized(state.rawPlaceholders[inst]) then return end
                state.rawPlaceholders[inst] = inst.PlaceholderText
                local shown = localized(inst.PlaceholderText)
                if shown ~= inst.PlaceholderText then
                    translating = true
                    inst.PlaceholderText = shown
                    translating = false
                end
            end))
            local shown = localized(inst.PlaceholderText)
            if shown ~= inst.PlaceholderText then
                translating = true
                inst.PlaceholderText = shown
                translating = false
            end
        end
    end
    function UI:SetLanguage(lang)
        UI_LANGUAGE = lang == "ru" and "ru" or "en"
        translating = true
        for inst, raw in pairs(state.rawTexts) do
            if inst.Parent then inst.Text = localized(raw) end
        end
        for inst, raw in pairs(state.rawPlaceholders) do
            if inst.Parent then inst.PlaceholderText = localized(raw) end
        end
        translating = false
    end

    local function corner(parent, radius)
        local c = Instance.new("UICorner")
        c.CornerRadius = UDim.new(0, radius or 6)
        c.Parent = parent
        return c
    end

    local function stroke(parent, color, thickness, transparency)
        local s = Instance.new("UIStroke")
        s.Color = color or THEME.stroke
        s.Thickness = thickness or 1
        s.Transparency = transparency or 0
        s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
        s.Parent = parent
        return s
    end

    local function padding(parent, px)
        local p = Instance.new("UIPadding")
        p.PaddingLeft = UDim.new(0, px)
        p.PaddingRight = UDim.new(0, px)
        p.PaddingTop = UDim.new(0, px)
        p.PaddingBottom = UDim.new(0, px)
        p.Parent = parent
        return p
    end

    local function label(parent, text, size, color, bold)
        local l = Instance.new("TextLabel")
        l.BackgroundTransparency = 1
        l.Font = bold and FONT_BOLD or FONT
        l.Text = text or ""
        l.TextSize = text_px(size or 13)
        l.TextColor3 = color or THEME.text
        l.TextXAlignment = Enum.TextXAlignment.Left
        l.TextYAlignment = Enum.TextYAlignment.Center
        l.Parent = parent
        return l
    end

    local function makeRow(parent, title, height)
        local row = Instance.new("Frame")
        row.BackgroundColor3 = THEME.panel
        row.BackgroundTransparency = 0
        row.BorderSizePixel = 0
        row.Size = UDim2.new(1, 0, 0, height or ROW_H)
        row.Parent = parent
        corner(row, 4)
        -- row names are always bold, with or without a description line
        local name = label(row, title, 13, THEME.text, false)
        name.Position = UDim2.new(0, 10, 0, 0)
        name.Size = UDim2.new(0.55, -10, 1, 0)
        return row, name
    end

    local function drawMask(holder, backdrop)
        local face = Instance.new("Frame")
        face.AnchorPoint = Vector2.new(0.5, 0.5)
        face.Position = UDim2.fromScale(0.5, 0.52)
        face.Size = UDim2.fromOffset(21, 25)
        face.BackgroundColor3 = THEME.porcelain
        face.BorderSizePixel = 0
        face.ClipsDescendants = true
        face.Parent = holder
        local fc = Instance.new("UICorner")
        fc.CornerRadius = UDim.new(0.48, 0)
        fc.Parent = face

        local notch = Instance.new("Frame")
        notch.AnchorPoint = Vector2.new(0.5, 0)
        notch.Position = UDim2.new(0.5, 0, 0, -3)
        notch.Size = UDim2.fromOffset(7, 7)
        notch.Rotation = 45
        notch.BackgroundColor3 = backdrop or THEME.panel
        notch.BorderSizePixel = 0
        notch.Parent = face

        for _, side in ipairs({ -1, 1 }) do
            local eye = Instance.new("Frame")
            eye.AnchorPoint = Vector2.new(0.5, 0.5)
            eye.Position = UDim2.new(0.5, side * 5, 0.42, 0)
            eye.Size = UDim2.fromOffset(6, 2)
            eye.Rotation = side * -12
            eye.BackgroundColor3 = THEME.ink
            eye.BorderSizePixel = 0
            eye.Parent = face
            local ec = Instance.new("UICorner")
            ec.CornerRadius = UDim.new(1, 0)
            ec.Parent = eye
        end

        local tear = Instance.new("Frame")
        tear.AnchorPoint = Vector2.new(0.5, 0)
        tear.Position = UDim2.new(0.5, -5, 0.48, 0)
        tear.Size = UDim2.fromOffset(2, 9)
        tear.BackgroundColor3 = THEME.ink
        tear.BorderSizePixel = 0
        tear.Parent = face
        local tc = Instance.new("UICorner")
        tc.CornerRadius = UDim.new(1, 0)
        tc.Parent = tear

        local mouth = Instance.new("Frame")
        mouth.AnchorPoint = Vector2.new(0.5, 0.5)
        mouth.Position = UDim2.new(0.5, 0, 0.76, 0)
        mouth.Size = UDim2.fromOffset(9, 2)
        mouth.BackgroundColor3 = THEME.ink
        mouth.BorderSizePixel = 0
        mouth.Parent = face
        local mc = Instance.new("UICorner")
        mc.CornerRadius = UDim.new(1, 0)
        mc.Parent = mouth

        local crack = Instance.new("Frame")
        crack.AnchorPoint = Vector2.new(0.5, 0)
        crack.Position = UDim2.new(0.5, 6, 0.1, 0)
        crack.Size = UDim2.fromOffset(1, 11)
        crack.Rotation = 10
        crack.BackgroundColor3 = THEME.hairline
        crack.BorderSizePixel = 0
        crack.Parent = face
        return face
    end

    local function makeDragger(handle, target)
        local dragging, dragStart, startPos = false, nil, nil
        track(handle.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1
                or input.UserInputType == Enum.UserInputType.Touch then
                dragging, dragStart, startPos = true, input.Position, target.Position
            end
        end))
        track(handle.InputEnded:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1
                or input.UserInputType == Enum.UserInputType.Touch then
                dragging = false
            end
        end))
        track(game:GetService("UserInputService").InputChanged:Connect(function(input)
            if not dragging then return end
            if input.UserInputType == Enum.UserInputType.MouseMovement
                or input.UserInputType == Enum.UserInputType.Touch then
                local delta = input.Position - dragStart
                target.Position = RAW.new(
                    startPos.X.Scale, startPos.X.Offset + delta.X,
                    startPos.Y.Scale, startPos.Y.Offset + delta.Y)
            end
        end))
    end

    UI.Theme = THEME

    function UI:MakeWindow(cfg)
        cfg = cfg or {}
        local parent = cfg.Parent
        if not parent then
            if type(gethui) == "function" then
                local ok, hidden = pcall(gethui)
                parent = ok and hidden or nil
            end
            parent = parent or game:GetService("CoreGui")
        end

        local gui = Instance.new("ScreenGui")
        gui.Name = cfg.GuiName or "PlunderUI"
        gui.IgnoreGuiInset = true
        gui.ResetOnSpawn = false
        gui.DisplayOrder = 9999
        gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        gui.Parent = parent
        state.gui = gui
        track(gui.DescendantAdded:Connect(bind_text))

        local root = Instance.new("Frame")
        root.Name = "Window"
        root.AnchorPoint = Vector2.new(0.5, 0.5)
        root.Position = UDim2.fromScale(0.5, 0.5)
        root.Size = UDim2.fromOffset(WINDOW_W, WINDOW_H)
        root.BackgroundColor3 = THEME.bg
        root.BorderSizePixel = 0
        root.Active = true
        root.Parent = gui
        corner(root, 14)
        local rootStroke = stroke(root, THEME.stroke, 1, 0.1)
        state.root = root

        local header = Instance.new("Frame")
        header.BackgroundColor3 = THEME.panel
        header.BorderSizePixel = 0
        header.Size = UDim2.new(1, 0, 0, 58)
        header.Active = true
        header.Parent = root
        corner(header, 14)

        local headerFill = Instance.new("Frame")
        headerFill.BackgroundColor3 = THEME.panel
        headerFill.BorderSizePixel = 0
        headerFill.Position = UDim2.new(0, 0, 1, -10)
        headerFill.Size = UDim2.new(1, 0, 0, 10)
        headerFill.Parent = header

        makeDragger(header, root)

        local iconHolder = Instance.new("Frame")
        iconHolder.BackgroundTransparency = 1
        -- IconWidth: a wide logo keeps the 28 px height and gets this width
        local icon_w = (type(cfg.IconWidth) == "number" and cfg.IconWidth > 0) and cfg.IconWidth or 28
        iconHolder.Position = UDim2.new(0, 17, 0.5, -14)
        iconHolder.Size = UDim2.fromOffset(icon_w, 28)
        iconHolder.Parent = header

        if type(cfg.Icon) == "string" and cfg.Icon ~= "" then
            local img = Instance.new("ImageLabel")
            img.BackgroundTransparency = 1
            img.Size = UDim2.fromScale(1, 1)
            img.Image = cfg.Icon
            img.ScaleType = Enum.ScaleType.Fit
            img.Parent = iconHolder
        else
            -- The same no-sleep symbol as the floating button, without its frame.
            local ring = Instance.new("Frame")
            ring.AnchorPoint = Vector2.new(0.5, 0.5)
            ring.Position = UDim2.fromScale(0.5, 0.5)
            ring.Size = UDim2.fromScale(0.85, 0.85)
            ring.BackgroundTransparency = 1
            ring.Parent = iconHolder
            corner(ring, 100)
            stroke(ring, THEME.accent, 2, 0)
            local function bed_part(x, y, w, h, rounded)
                local part = Instance.new("Frame")
                part.Position = UDim2.fromScale(x, y)
                part.Size = UDim2.fromScale(w, h)
                part.BackgroundColor3 = THEME.text
                part.BorderSizePixel = 0
                part.Parent = iconHolder
                if rounded then corner(part, 100) end
            end
            bed_part(0.27, 0.48, 0.16, 0.16, true)
            bed_part(0.45, 0.50, 0.30, 0.13, true)
            bed_part(0.23, 0.64, 0.57, 0.09, false)
            bed_part(0.21, 0.46, 0.07, 0.31, true)
            bed_part(0.76, 0.57, 0.07, 0.20, true)
            local z = label(iconHolder, "z", 8, THEME.text, true)
            z.Position = UDim2.fromScale(0.51, 0.22)
            z.Size = UDim2.fromScale(0.20, 0.18)
            local z2 = label(iconHolder, "z", 9, THEME.text, true)
            z2.Position = UDim2.fromScale(0.66, 0.12)
            z2.Size = UDim2.fromScale(0.20, 0.18)
            local slash = Instance.new("Frame")
            slash.AnchorPoint = Vector2.new(0.5, 0.5)
            slash.Position = UDim2.fromScale(0.5, 0.5)
            slash.Size = UDim2.new(1, 0, 0, 3)
            slash.Rotation = -45
            slash.BackgroundColor3 = THEME.accent
            slash.BorderSizePixel = 0
            slash.Parent = iconHolder
            corner(slash, 100)
        end

        local title = label(header, cfg.Name or "Menu", 16, THEME.text, true)
        title.Position = UDim2.new(0, 27 + icon_w, 0, 0)
        title.Size = UDim2.new(1, -(122 + icon_w), 1, 0)

        local timerPill
        -- cfg.Badge: a small outlined pill right after the name ("Standard");
        -- cfg.BadgeColors = { text, fill, outline } recolours it
        if type(cfg.Badge) == "string" and cfg.Badge ~= "" then
            local line = Instance.new("Frame")
            line.BackgroundTransparency = 1
            line.Position = title.Position
            line.Size = title.Size
            line.Parent = header
            local flow = Instance.new("UIListLayout")
            flow.FillDirection = Enum.FillDirection.Horizontal
            flow.VerticalAlignment = Enum.VerticalAlignment.Center
            flow.SortOrder = Enum.SortOrder.LayoutOrder
            flow.Padding = UDim.new(0, 10)
            flow.Parent = line
            title.LayoutOrder = 1
            title.Size = UDim2.new(0, 0, 1, 0)
            title.AutomaticSize = Enum.AutomaticSize.X
            title.Parent = line
            local colors = cfg.BadgeColors or {}
            local badge = label(line, cfg.Badge, 11, colors.text or THEME.text, true)
            badge.Name = "Badge"
            badge.LayoutOrder = 2
            badge.BackgroundColor3 = colors.fill or THEME.raised
            badge.BackgroundTransparency = 0
            badge.TextXAlignment = Enum.TextXAlignment.Center
            badge.Size = UDim2.fromOffset(#cfg.Badge * 7 + 26, 22)
            corner(badge, 11)
            stroke(badge, colors.outline or THEME.accentDim, 1, 0)
            -- a second pill right after it, hidden until SetTimer gives it a text
            timerPill = label(line, "", 11, THEME.dim, true)
            timerPill.Name = "Timer"
            timerPill.LayoutOrder = 3
            timerPill.BackgroundColor3 = THEME.raised
            timerPill.BackgroundTransparency = 0
            timerPill.TextXAlignment = Enum.TextXAlignment.Center
            timerPill.Visible = false
            corner(timerPill, 11)
            stroke(timerPill, THEME.accentDim, 1, 0)
        end

        -- header buttons drawn from frames: the UI font has no reliable glyphs for them
        local function headerButton(x_offset)
            local b = Instance.new("TextButton")
            b.AnchorPoint = Vector2.new(1, 0.5)
            b.Position = UDim2.new(1, x_offset, 0.5, 0)
            b.Size = UDim2.fromOffset(24, 24)
            b.BackgroundColor3 = THEME.raised
            b.AutoButtonColor = false
            b.Text = ""
            b.Parent = header
            corner(b, 5)
            return b
        end
        local minBtn = headerButton(-72)
        local minBar = Instance.new("Frame")
        minBar.AnchorPoint = Vector2.new(0.5, 0.5)
        minBar.Position = UDim2.fromScale(0.5, 0.5)
        minBar.Size = UDim2.fromOffset(10, 2)
        minBar.BackgroundColor3 = THEME.dim
        minBar.BorderSizePixel = 0
        minBar.Parent = minBtn

        local maxBtn = headerButton(-42)
        local maxBox = Instance.new("Frame")
        maxBox.AnchorPoint = Vector2.new(0.5, 0.5)
        maxBox.Position = UDim2.fromScale(0.5, 0.5)
        maxBox.Size = UDim2.fromOffset(10, 10)
        maxBox.BackgroundTransparency = 1
        maxBox.Parent = maxBtn
        corner(maxBox, 2)
        local maxStroke = Instance.new("UIStroke")
        maxStroke.Thickness = 1.5
        maxStroke.Color = THEME.dim
        maxStroke.Parent = maxBox

        -- minimised: the window is hidden and this draggable icon stands in for it
        local mini = Instance.new("TextButton")
        mini.Name = "Minimized"
        mini.AnchorPoint = Vector2.new(0.5, 0.5)
        mini.Position = UDim2.new(0, 60, 0.5, 0)
        local finger = math.max(scale, 0.8) / scale
        mini.Size = UDim2.fromOffset(52 * finger, 52 * finger)
        mini.BackgroundColor3 = THEME.panel
        mini.BackgroundTransparency = 0.87
        mini.AutoButtonColor = false
        mini.Text = ""
        mini.Visible = false
        mini.Parent = gui
        corner(mini, 12)
        local miniStroke = stroke(mini, THEME.text, 1.5, 0.08)
        local miniIcon = Instance.new("Frame")
        miniIcon.BackgroundTransparency = 1
        miniIcon.AnchorPoint = Vector2.new(0.5, 0.5)
        miniIcon.Position = UDim2.fromScale(0.5, 0.5)
        local mini_w = 40 * finger
        miniIcon.Size = UDim2.fromOffset(mini_w, mini_w)
        miniIcon.Parent = mini
        local ring = Instance.new("Frame")
        ring.AnchorPoint = Vector2.new(0.5, 0.5)
        ring.Position = UDim2.fromScale(0.5, 0.5)
        ring.Size = UDim2.fromScale(0.87, 0.87)
        ring.BackgroundTransparency = 1
        ring.Parent = miniIcon
        corner(ring, 100)
        stroke(ring, THEME.accent, 3 * finger, 0)
        local function bed_part(x, y, w, h, round)
            local part = Instance.new("Frame")
            part.Position = UDim2.fromScale(x, y)
            part.Size = UDim2.fromScale(w, h)
            part.BackgroundColor3 = THEME.text
            part.BorderSizePixel = 0
            part.Parent = miniIcon
            if round then corner(part, 100) end
            return part
        end
        bed_part(0.27, 0.48, 0.16, 0.16, true)  -- head
        bed_part(0.45, 0.50, 0.30, 0.13, true)  -- sleeper
        bed_part(0.23, 0.64, 0.57, 0.09, false) -- bed
        bed_part(0.21, 0.46, 0.07, 0.31, true)  -- left post
        bed_part(0.76, 0.57, 0.07, 0.20, true)  -- right post
        local z = label(miniIcon, "z", 10, THEME.text, true)
        z.Position = UDim2.fromScale(0.50, 0.23)
        z.Size = UDim2.fromScale(0.20, 0.18)
        local z2 = label(miniIcon, "z", 11, THEME.text, true)
        z2.Position = UDim2.fromScale(0.65, 0.13)
        z2.Size = UDim2.fromScale(0.20, 0.18)
        local slash = Instance.new("Frame")
        slash.AnchorPoint = Vector2.new(0.5, 0.5)
        slash.Position = UDim2.fromScale(0.5, 0.5)
        slash.Size = UDim2.new(1, 0, 0, 5 * finger)
        slash.Rotation = -45
        slash.BackgroundColor3 = THEME.accent
        slash.BorderSizePixel = 0
        slash.Parent = miniIcon
        corner(slash, 100)

        local closeBtn = Instance.new("TextButton")
        closeBtn.AnchorPoint = Vector2.new(1, 0.5)
        closeBtn.Position = UDim2.new(1, -12, 0.5, 0)
        closeBtn.Size = UDim2.fromOffset(24, 24)
        closeBtn.BackgroundColor3 = THEME.raised
        closeBtn.AutoButtonColor = false
        closeBtn.Text = ""
        closeBtn.Parent = header
        corner(closeBtn, 5)
        -- drawn X: two 2 px bars crossed at 45 degrees, spanning the same 10 px
        -- square as the minimise bar and the maximise box
        for _, angle in ipairs({ 45, -45 }) do
            local bar = Instance.new("Frame")
            bar.AnchorPoint = Vector2.new(0.5, 0.5)
            bar.Position = UDim2.fromScale(0.5, 0.5)
            bar.Size = UDim2.fromOffset(13, 2)
            bar.Rotation = angle
            bar.BackgroundColor3 = THEME.dim
            bar.BorderSizePixel = 0
            bar.Parent = closeBtn
        end

        local sidebar = Instance.new("Frame")
        sidebar.BackgroundColor3 = THEME.panel
        sidebar.BackgroundTransparency = 0
        sidebar.BorderSizePixel = 0
        sidebar.Position = UDim2.new(0, 8, 0, 66)
        sidebar.Size = UDim2.new(0, SIDEBAR_W, 1, -74)
        sidebar.Parent = root
        corner(sidebar, 8)

        local sideTitle = label(sidebar, "MENU", 10, THEME.dim, true)
        sideTitle.Position = UDim2.fromOffset(13, 9)
        sideTitle.Size = UDim2.new(1, -26, 0, 14)

        local search = Instance.new("TextBox")
        search.Name = "TabSearch"
        search.Position = UDim2.new(0, 8, 0, 29)
        search.Size = UDim2.new(1, -16, 0, 28)
        search.BackgroundColor3 = THEME.raised
        search.BorderSizePixel = 0
        search.TextColor3 = THEME.text
        search.PlaceholderColor3 = THEME.dim
        search.PlaceholderText = "Search tabs..."
        search.Text = ""
        search.TextSize = text_px(12)
        search.TextXAlignment = Enum.TextXAlignment.Left
        search.ClearTextOnFocus = false
        search.Parent = sidebar
        corner(search, 5)
        local searchPadding = Instance.new("UIPadding")
        searchPadding.PaddingLeft = UDim.new(0, 8)
        searchPadding.Parent = search
        track(search:GetPropertyChangedSignal("Text"):Connect(function()
            local query = string.lower(search.Text)
            for _, tab in ipairs(state.tabs) do
                tab.button.Visible = query == "" or string.find(string.lower(tab.label.Text), query, 1, true) ~= nil
            end
        end))

        local sidebarList = Instance.new("ScrollingFrame")
        sidebarList.BackgroundTransparency = 1
        sidebarList.BorderSizePixel = 0
        sidebarList.Position = UDim2.new(0, 0, 0, 67)
        sidebarList.Size = UDim2.new(1, 0, 1, -116)
        sidebarList.CanvasSize = UDim2.new()
        sidebarList.AutomaticCanvasSize = Enum.AutomaticSize.Y
        sidebarList.ScrollBarThickness = 2
        sidebarList.ScrollBarImageColor3 = THEME.stroke
        sidebarList.Parent = sidebar
        padding(sidebarList, 8)

        local sidebarLayout = Instance.new("UIListLayout")
        sidebarLayout.Padding = UDim.new(0, 3)
        sidebarLayout.SortOrder = Enum.SortOrder.LayoutOrder
        sidebarLayout.Parent = sidebarList

        local footerLine = Instance.new("Frame")
        footerLine.BackgroundColor3 = THEME.stroke
        footerLine.BorderSizePixel = 0
        footerLine.Position = UDim2.new(0, 10, 1, -46)
        footerLine.Size = UDim2.new(1, -20, 0, 1)
        footerLine.Parent = sidebar
        local footer = label(sidebar, "nosleep.gg", 12, THEME.text, true)
        footer.Position = UDim2.new(0, 12, 1, -40)
        footer.Size = UDim2.new(1, -24, 0, 18)
        local edition = label(sidebar, "Solara edition", 10, THEME.dim)
        edition.Position = UDim2.new(0, 12, 1, -23)
        edition.Size = UDim2.new(1, -24, 0, 15)

        local content = Instance.new("Frame")
        content.BackgroundTransparency = 1
        content.Position = UDim2.new(0, SIDEBAR_W + 19, 0, 66)
        content.Size = UDim2.new(1, -(SIDEBAR_W + 27), 1, -74)
        content.Parent = root

        local notifyHolder = Instance.new("Frame")
        notifyHolder.BackgroundTransparency = 1
        notifyHolder.AnchorPoint = Vector2.new(1, 1)
        notifyHolder.Position = UDim2.new(1, -14, 1, -14)
        notifyHolder.Size = UDim2.fromOffset(280, 400)
        notifyHolder.Parent = gui
        state.notifyHolder = notifyHolder

        local notifyLayout = Instance.new("UIListLayout")
        notifyLayout.Padding = UDim.new(0, 6)
        notifyLayout.VerticalAlignment = Enum.VerticalAlignment.Bottom
        notifyLayout.HorizontalAlignment = Enum.HorizontalAlignment.Right
        notifyLayout.SortOrder = Enum.SortOrder.LayoutOrder
        notifyLayout.Parent = notifyHolder

        local window = {}
        local maximized, normal_pos, normal_size = false, nil, nil
        function window:SetOpen(open)
            state.open = open and true or false
            root.Visible = state.open
            mini.Visible = false
            if not state.open and cfg.CloseCallback then pcall(cfg.CloseCallback) end
        end
        function window:Minimize()
            state.open = false
            root.Visible = false
            mini.Visible = true
        end
        function window:IsMinimized() return mini.Visible end
        function window:SetMaximized(on)
            on = on and true or false
            if on == maximized then return end
            if on then
                normal_pos, normal_size = root.Position, root.Size
                root.Position = UDim2.fromScale(0.5, 0.5)
                root.Size = UDim2.new(1, -40, 1, -40)
            else
                root.Position = normal_pos or UDim2.fromScale(0.5, 0.5)
                root.Size = normal_size or UDim2.fromOffset(WINDOW_W, WINDOW_H)
            end
            maximized = on
            maxBox.Size = on and UDim2.fromOffset(8, 8) or UDim2.fromOffset(10, 10)
        end
        function window:IsMaximized() return maximized end
        function window:Toggle() window:SetOpen(not state.open) end
        function window:Root() return state.gui end
        -- the pill beside the badge; nil hides it, color nil = the dim text colour
        function window:SetTimer(text, color)
            if not timerPill then return end
            timerPill.Visible = text ~= nil
            if not text then return end
            timerPill.Text = text
            timerPill.TextColor3 = color or THEME.dim
            timerPill.Size = UDim2.fromOffset(#text * 7 + 22, 22)
        end
        -- The floating button keeps its white border even when a farm is active.
        function window:SetOutline(color)
            rootStroke.Color = color or THEME.stroke
            rootStroke.Thickness = color and 2 or 1
            rootStroke.Transparency = color and 0 or 0.1
        end
        function window:IsOpen() return state.open end
        function window:MakeTab(tabCfg) return UI:MakeTab(tabCfg) end
        function window:MakeNotification(noteCfg) return UI:MakeNotification(noteCfg) end
        function window:Destroy() return UI:Destroy() end

        track(closeBtn.MouseButton1Click:Connect(function() window:SetOpen(false) end))
        track(minBtn.MouseButton1Click:Connect(function() window:Minimize() end))
        track(maxBtn.MouseButton1Click:Connect(function() window:SetMaximized(not maximized) end))

        -- the icon drags; a press that does not move it (under 5 px) opens the window
        do
            local uis = game:GetService("UserInputService")
            local pressing, moved, press_at, start_pos = false, false, nil, nil
            track(mini.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1
                    or input.UserInputType == Enum.UserInputType.Touch then
                    pressing, moved, press_at, start_pos = true, false, input.Position, mini.Position
                end
            end))
            track(uis.InputChanged:Connect(function(input)
                if not pressing then return end
                if input.UserInputType == Enum.UserInputType.MouseMovement
                    or input.UserInputType == Enum.UserInputType.Touch then
                    local delta = input.Position - press_at
                    if math.abs(delta.X) + math.abs(delta.Y) >= 5 then moved = true end
                    if moved then
                        mini.Position = RAW.new(start_pos.X.Scale, start_pos.X.Offset + delta.X,
                            start_pos.Y.Scale, start_pos.Y.Offset + delta.Y)
                    end
                end
            end))
            track(uis.InputEnded:Connect(function(input)
                if not pressing then return end
                if input.UserInputType == Enum.UserInputType.MouseButton1
                    or input.UserInputType == Enum.UserInputType.Touch then
                    pressing = false
                    if not moved then window:SetOpen(true) end
                end
            end))
        end

        state.sidebarList = sidebarList
        state.content = content
        state.window = window
        return window
    end

    local Elements = {}
    Elements.__index = Elements

    local function newHost(container)
        return setmetatable({ _host = container }, Elements)
    end

    function Elements:AddSection(cfg)
        cfg = cfg or {}
        local holder = Instance.new("Frame")
        holder.BackgroundTransparency = 1
        holder.AutomaticSize = Enum.AutomaticSize.Y
        holder.Size = UDim2.new(1, 0, 0, 0)
        holder.Parent = self._host

        local head = label(holder, string.upper(cfg.Name or "Section"), 11, THEME.dim, true)
        head.Size = UDim2.new(1, 0, 0, 20)

        local body = Instance.new("Frame")
        body.BackgroundColor3 = THEME.panel
        body.BorderSizePixel = 0
        body.Position = UDim2.new(0, 0, 0, 22)
        body.AutomaticSize = Enum.AutomaticSize.Y
        body.Size = UDim2.new(1, 0, 0, 0)
        body.Parent = holder
        corner(body, 9)
        stroke(body, THEME.stroke, 1, 0.1)

        local layout = Instance.new("UIListLayout")
        layout.Padding = UDim.new(0, 3)
        layout.SortOrder = Enum.SortOrder.LayoutOrder
        layout.Parent = body

        local pad = Instance.new("UIPadding")
        pad.PaddingLeft = UDim.new(0, 9)
        pad.PaddingRight = UDim.new(0, 9)
        pad.PaddingTop = UDim.new(0, 8)
        pad.PaddingBottom = UDim.new(0, 9)
        pad.Parent = body

        return newHost(body)
    end

    -- avatar, display name and @username in one row. cfg: UserId, Name, Handle
    function Elements:AddProfileHeader(cfg)
        cfg = cfg or {}
        local row = makeRow(self._host, "", 62)
        row.BackgroundColor3 = THEME.raised
        corner(row, 8)
        stroke(row, THEME.stroke, 1, 0.1)
        local avatar = Instance.new("ImageLabel")
        avatar.BackgroundColor3 = THEME.bg
        avatar.Position = UDim2.fromOffset(9, 9)
        avatar.Size = UDim2.fromOffset(44, 44)
        avatar.ScaleType = Enum.ScaleType.Crop
        if cfg.UserId then
            avatar.Image = ("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150"):format(cfg.UserId)
        end
        avatar.Parent = row
        corner(avatar, 9)
        stroke(avatar, THEME.accent, 1.5, 0.15)
        local name = label(row, tostring(cfg.Name or ""), 14, THEME.text, true)
        name.Position = UDim2.fromOffset(64, 12)
        name.Size = UDim2.new(1, -74, 0, 19)
        name.TextTruncate = Enum.TextTruncate.AtEnd
        local handle = label(row, cfg.Handle and ("@" .. tostring(cfg.Handle)) or "", 11, THEME.dim)
        handle.Position = UDim2.fromOffset(64, 33)
        handle.Size = UDim2.new(1, -74, 0, 16)
        handle.TextTruncate = Enum.TextTruncate.AtEnd
        local obj = {}
        function obj:SetName(text) name.Text = tostring(text or "") end
        -- fill in (or change) the player shown: name, @handle and picture
        function obj:SetPlayer(user_id, display, user_name)
            name.Text = tostring(display or "")
            handle.Text = user_name and ("@" .. tostring(user_name)) or ""
            if user_id then
                avatar.Image = ("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150"):format(user_id)
            end
        end
        return obj
    end

    -- a plain row: name on the left, value on the right. obj:Set(text)
    -- cfg.Icon: an image asset shown right after the name
    function Elements:AddStat(cfg)
        cfg = cfg or {}
        local row, name = makeRow(self._host, cfg.Name or "Stat", 39)
        row.BackgroundColor3 = THEME.raised
        name.Position = UDim2.new(0, 42, 0, 0)
        name.Size = UDim2.new(1, -120, 1, 0)
        name.Font = FONT
        if type(cfg.Icon) == "string" and cfg.Icon ~= "" then
            local iconBack = Instance.new("Frame")
            iconBack.Position = UDim2.fromOffset(7, 6)
            iconBack.Size = UDim2.fromOffset(27, 27)
            iconBack.BackgroundColor3 = Color3.fromRGB(34, 48, 86)
            iconBack.BorderSizePixel = 0
            iconBack.Parent = row
            corner(iconBack, 6)
            stroke(iconBack, Color3.fromRGB(65, 87, 141), 1, 0.35)
            local icon = Instance.new("ImageLabel")
            icon.BackgroundTransparency = 1
            icon.Position = UDim2.fromOffset(4, 4)
            icon.Size = UDim2.fromOffset(19, 19)
            icon.Image = cfg.Icon
            icon.ImageColor3 = Color3.fromRGB(93, 125, 196)
            icon.ScaleType = Enum.ScaleType.Fit
            icon.Parent = iconBack
        end
        local value = label(row, tostring(cfg.Default or "-"), 12, Color3.fromRGB(170, 190, 255), true)
        value.AnchorPoint = Vector2.new(1, 0.5)
        value.Position = UDim2.new(1, -8, 0.5, 0)
        value.Size = UDim2.fromOffset(72, 26)
        value.BackgroundColor3 = Color3.fromRGB(27, 37, 69)
        value.BackgroundTransparency = 0
        value.TextXAlignment = Enum.TextXAlignment.Center
        corner(value, 6)
        local obj = {}
        function obj:Set(text) value.Text = tostring(text) end
        return obj
    end

    -- title (and an optional dim description under it) with a button on the right.
    -- cfg: Name, Description, Button, Callback. obj:SetButton(text), :SetVisible(v)
    function Elements:AddActionRow(cfg)
        cfg = cfg or {}
        local has_desc = cfg.Description and cfg.Description ~= ""
        local row = makeRow(self._host, "", has_desc and 48 or ROW_H + 6)
        local title = label(row, tostring(cfg.Name or ""), 13, THEME.text, true)
        title.Position = UDim2.fromOffset(10, has_desc and 7 or 0)
        title.Size = UDim2.new(1, -150, 0, has_desc and 18 or ROW_H + 6)
        title.TextTruncate = Enum.TextTruncate.AtEnd
        local desc
        if has_desc then
            desc = label(row, tostring(cfg.Description), 11, THEME.dim)
            desc.Position = UDim2.fromOffset(10, 26)
            desc.TextTruncate = Enum.TextTruncate.AtEnd
        end
        -- cfg.Buttons = { { Text, Callback }, ... } for several; cfg.Button/Callback for one
        local specs = cfg.Buttons or { { Text = cfg.Button or "Run", Callback = cfg.Callback } }
        local BTN_W = #specs > 1 and 86 or 124
        local buttons = {}
        for i = #specs, 1, -1 do
            local spec = specs[i]
            local btn = Instance.new("TextButton")
            btn.AnchorPoint = Vector2.new(1, 0.5)
            btn.Position = UDim2.new(1, -8 - (#specs - i) * (BTN_W + 6), 0.5, 0)
            btn.Size = UDim2.fromOffset(BTN_W, 26)
            btn.BackgroundColor3 = THEME.accent
            btn.AutoButtonColor = true
            btn.Font = FONT_BOLD
            btn.TextSize = text_px(12)
            btn.TextColor3 = THEME.ink
            btn.Text = tostring(spec.Text or "Run")
            btn.Parent = row
            corner(btn, 5)
            buttons[i] = btn
            track(btn.MouseButton1Click:Connect(function()
                if spec.Callback then
                    local ok, err = pcall(spec.Callback)
                    if not ok then warn("[PlunderUI] " .. tostring(cfg.Name) .. ": " .. tostring(err)) end
                end
            end))
        end
        local text_room = 16 + #specs * (BTN_W + 6)
        title.Size = UDim2.new(1, -text_room, 0, has_desc and 18 or ROW_H + 6)
        if desc then desc.Size = UDim2.new(1, -text_room, 0, 16) end
        local obj = {}
        function obj:SetDescription(text) if desc then desc.Text = tostring(text or "") end end
        function obj:SetButton(text, i)
            local b = buttons[i or 1]
            if b then b.Text = tostring(text or "") end
        end
        function obj:SetVisible(v) row.Visible = v and true or false end
        return obj
    end

    -- a highlighted line of text; with a Callback it is clickable
    function Elements:AddBanner(cfg)
        cfg = cfg or {}
        local accent = cfg.Color or THEME.accent
        local b = Instance.new("TextButton")
        b.BackgroundColor3 = THEME.raised
        b.BackgroundTransparency = 0.2
        b.AutoButtonColor = false
        b.BorderSizePixel = 0
        b.Size = UDim2.new(1, 0, 0, cfg.Height or 52)
        b.Font = FONT_BOLD
        b.TextSize = text_px(12)
        b.TextColor3 = accent
        b.TextWrapped = true
        b.Text = string.upper(tostring(cfg.Text or ""))
        b.Parent = self._host
        corner(b, 8)
        stroke(b, accent, 1, 0.3)
        track(b.MouseButton1Click:Connect(function()
            if cfg.Callback then pcall(cfg.Callback) end
        end))
        local obj = {}
        function obj:Set(text) b.Text = string.upper(tostring(text or "")) end
        return obj
    end

    -- title, a dim second line and a button on the right
    function Elements:AddLinkCard(cfg)
        cfg = cfg or {}
        local accent = cfg.Color or THEME.accent
        local card = Instance.new("Frame")
        card.BackgroundColor3 = THEME.raised
        card.BackgroundTransparency = 0.2
        card.BorderSizePixel = 0
        card.Size = UDim2.new(1, 0, 0, 64)
        card.Parent = self._host
        corner(card, 8)
        stroke(card, THEME.stroke, 1, 0)

        -- optional icon (image id or getcustomasset path) left of the title
        local left = 14
        if cfg.Icon then
            local img = Instance.new("ImageLabel")
            img.BackgroundTransparency = 1
            img.AnchorPoint = Vector2.new(0, 0.5)
            img.Position = UDim2.new(0, 14, 0.5, 0)
            img.Size = UDim2.fromOffset(36, 36)
            img.Image = tostring(cfg.Icon)
            img.ScaleType = Enum.ScaleType.Fit
            img.Parent = card
            left = 14 + 36 + 12
        end
        local title = label(card, tostring(cfg.Title or ""), 13, THEME.text, true)
        title.Position = UDim2.fromOffset(left, 10)
        title.Size = UDim2.new(1, -(146 + left), 0, 22)
        title.TextTruncate = Enum.TextTruncate.AtEnd
        local sub = label(card, tostring(cfg.Subtitle or ""), 11, THEME.dim)
        sub.Font = Enum.Font.Code  -- the log's font: links and paths read as data
        sub.Position = UDim2.fromOffset(left, 34)
        sub.Size = UDim2.new(1, -(146 + left), 0, 18)
        sub.TextTruncate = Enum.TextTruncate.AtEnd

        local btn = Instance.new("TextButton")
        btn.AnchorPoint = Vector2.new(1, 0.5)
        btn.Position = UDim2.new(1, -14, 0.5, 0)
        btn.Size = UDim2.fromOffset(120, 34)
        btn.BackgroundColor3 = accent
        btn.AutoButtonColor = true
        btn.Font = FONT_BOLD
        btn.TextSize = text_px(11)
        btn.TextColor3 = cfg.TextColor or Color3.new(1, 1, 1)
        btn.Text = string.upper(tostring(cfg.Button or "Open"))
        btn.Parent = card
        corner(btn, 7)
        track(btn.MouseButton1Click:Connect(function()
            if cfg.Callback then pcall(cfg.Callback) end
        end))
        local obj = {}
        function obj:SetButton(text) btn.Text = string.upper(tostring(text or "")) end
        return obj
    end

    -- an outlined card with a title and one line of text, the link card's look
    function Elements:AddInfoCard(cfg)
        cfg = cfg or {}
        local card = Instance.new("Frame")
        card.BackgroundColor3 = THEME.raised
        card.BackgroundTransparency = 0.2
        card.BorderSizePixel = 0
        card.Size = UDim2.new(1, 0, 0, 56)
        card.Parent = self._host
        corner(card, 8)
        stroke(card, THEME.stroke, 1, 0)
        local title = label(card, tostring(cfg.Title or ""), 13, THEME.text, true)
        title.Position = UDim2.fromOffset(14, 9)
        title.Size = UDim2.new(1, -28, 0, 18)
        title.TextTruncate = Enum.TextTruncate.AtEnd
        local text = label(card, tostring(cfg.Text or ""), 11, THEME.dim)
        text.Position = UDim2.fromOffset(14, 29)
        text.TextTruncate = Enum.TextTruncate.AtEnd
        -- one line of height per line of text
        local _, breaks = tostring(cfg.Text or ""):gsub("\n", "")
        text.Size = UDim2.new(1, -28, 0, 16 + breaks * 15)
        card.Size = UDim2.new(1, 0, 0, 56 + breaks * 15)
    end

    -- a vertical route: one dot per stop joined by a line, the first stop is the next one
    -- and has a progress bar. Set(rows, note): rows = { { title, text, fill } }
    function Elements:AddRoadmap(cfg)
        cfg = cfg or {}
        local obj = { max = cfg.Max or 5 }
        local FIRST_H, STOP_H = 52, 38
        local box = Instance.new("Frame")
        box.BackgroundColor3 = THEME.raised
        box.BackgroundTransparency = 0.2
        box.BorderSizePixel = 0
        box.Size = UDim2.new(1, 0, 0, 36)
        box.Parent = self._host
        corner(box, 8)
        stroke(box, THEME.stroke, 1, 0)
        local stops = {}
        for i = 1, obj.max do
            local y = i == 1 and 10 or 10 + FIRST_H + (i - 2) * STOP_H
            local h = i == 1 and FIRST_H or STOP_H
            local first = i == 1
            local row = Instance.new("Frame")
            row.BackgroundTransparency = 1
            row.Position = UDim2.fromOffset(0, y)
            row.Size = UDim2.new(1, 0, 0, h)
            row.Visible = false
            row.Parent = box
            local line = Instance.new("Frame")
            line.BackgroundColor3 = THEME.accentDim
            line.BorderSizePixel = 0
            line.Position = UDim2.fromOffset(19, 15)
            line.Size = UDim2.fromOffset(2, h - 10)
            line.Parent = row
            local dot = Instance.new("Frame")
            dot.BackgroundColor3 = first and THEME.accent or THEME.accentDim
            dot.BorderSizePixel = 0
            dot.Position = UDim2.fromOffset(first and 14 or 16, first and 3 or 5)
            dot.Size = UDim2.fromOffset(first and 12 or 8, first and 12 or 8)
            dot.Parent = row
            corner(dot, 6)
            local title = label(row, "", 13, first and THEME.text or THEME.dim, true)
            title.Position = UDim2.fromOffset(38, 0)
            title.Size = UDim2.new(1, first and -96 or -52, 0, 18)
            title.TextTruncate = Enum.TextTruncate.AtEnd
            local text = label(row, "", 11, THEME.dim)
            text.Position = UDim2.fromOffset(38, 17)
            text.Size = UDim2.new(1, -52, 0, 14)
            text.TextTruncate = Enum.TextTruncate.AtEnd
            local stop = { row = row, line = line, title = title, text = text }
            if first then
                local tag = label(row, "NEXT", 11, THEME.text, true)
                tag.AnchorPoint = Vector2.new(1, 0)
                tag.Position = UDim2.new(1, -14, 0, 0)
                tag.Size = UDim2.fromOffset(40, 18)
                tag.TextXAlignment = Enum.TextXAlignment.Right
                local bar = Instance.new("Frame")
                bar.BackgroundColor3 = THEME.stroke
                bar.BorderSizePixel = 0
                bar.Position = UDim2.fromOffset(38, 35)
                bar.Size = UDim2.new(1, -52, 0, 4)
                bar.Parent = row
                corner(bar, 2)
                stop.fill = Instance.new("Frame")
                stop.fill.BackgroundColor3 = THEME.accent
                stop.fill.BorderSizePixel = 0
                stop.fill.Size = UDim2.fromScale(0, 1)
                stop.fill.Parent = bar
                corner(stop.fill, 2)
            end
            stops[i] = stop
        end
        local note = label(box, "", 11, THEME.dim)
        note.TextTruncate = Enum.TextTruncate.AtEnd
        function obj:Set(rows, text)
            rows = rows or {}
            local n = math.min(#rows, obj.max)
            for i, stop in ipairs(stops) do
                local r = rows[i]
                stop.row.Visible = r ~= nil
                if r then
                    stop.title.Text = tostring(r.title or "")
                    stop.text.Text = tostring(r.text or "")
                    stop.line.Visible = i < n
                    if stop.fill then stop.fill.Size = UDim2.fromScale(math.clamp(tonumber(r.fill) or 0, 0, 1), 1) end
                end
            end
            local y = n == 0 and 10 or 10 + FIRST_H + (n - 1) * STOP_H
            note.Text = tostring(text or "")
            note.Position = UDim2.fromOffset(n == 0 and 14 or 38, y)
            note.Size = UDim2.new(1, n == 0 and -28 or -52, 0, 16)
            box.Size = UDim2.new(1, 0, 0, y + 26)
        end
        return obj
    end

    -- wrap = true: long text wraps onto more lines and the row grows to fit
    function Elements:AddLabel(text, wrap)
        local row = Instance.new("Frame")
        row.BackgroundTransparency = 1
        row.Size = UDim2.new(1, 0, 0, 20)
        row.Parent = self._host
        local l = label(row, tostring(text or ""), 12, THEME.dim)
        if wrap then
            row.Size = UDim2.new(1, 0, 0, 0)
            row.AutomaticSize = Enum.AutomaticSize.Y
            l.Size = UDim2.new(1, 0, 0, 0)
            l.AutomaticSize = Enum.AutomaticSize.Y
            l.TextWrapped = true
            l.TextYAlignment = Enum.TextYAlignment.Top
        else
            l.Size = UDim2.fromScale(1, 1)
            l.TextTruncate = Enum.TextTruncate.AtEnd
        end
        local obj = {}
        function obj:Set(v) l.Text = tostring(v or "") end
        function obj:SetVisible(v) row.Visible = v and true or false end
        -- nil puts the default dim colour back
        function obj:SetColor(c) l.TextColor3 = c or THEME.dim end
        return obj
    end

    function Elements:AddButton(cfg)
        cfg = cfg or {}
        local row = makeRow(self._host, "")
        local btn = Instance.new("TextButton")
        btn.BackgroundTransparency = 1
        btn.Size = UDim2.fromScale(1, 1)
        btn.Font = FONT_BOLD
        btn.Text = cfg.Name or "Button"
        btn.TextSize = text_px(13)
        btn.TextColor3 = THEME.text
        btn.AutoButtonColor = false
        btn.Parent = row
        track(btn.MouseButton1Click:Connect(function()
            if cfg.Callback then
                local ok, err = pcall(cfg.Callback)
                if not ok then warn("[PlunderUI] button " .. tostring(cfg.Name) .. ": " .. tostring(err)) end
            end
        end))
        local obj = {}
        function obj:Set(text) if text ~= nil then btn.Text = tostring(text) end end
        return obj
    end

    -- cfg.Description: a dim line under the name, inside the same row
    function Elements:AddToggle(cfg)
        cfg = cfg or {}
        local row
        if cfg.Description and cfg.Description ~= "" then
            row = makeRow(self._host, "", 48)
            local title = label(row, tostring(cfg.Name or "Toggle"), 13, THEME.text, true)
            title.Position = UDim2.fromOffset(10, 7)
            title.Size = UDim2.new(1, -66, 0, 18)
            title.TextTruncate = Enum.TextTruncate.AtEnd
            local d = label(row, tostring(cfg.Description), 11, THEME.dim)
            d.Position = UDim2.fromOffset(10, 26)
            d.Size = UDim2.new(1, -66, 0, 16)
            d.TextTruncate = Enum.TextTruncate.AtEnd
        else
            row = makeRow(self._host, cfg.Name or "Toggle")
        end
        local value = cfg.Default and true or false

        local box = Instance.new("TextButton")
        box.AnchorPoint = Vector2.new(1, 0.5)
        box.Position = UDim2.new(1, -10, 0.5, 0)
        box.Size = UDim2.fromOffset(36, 18)
        box.BackgroundColor3 = THEME.bg
        box.AutoButtonColor = false
        box.Text = ""
        box.Parent = row
        corner(box, 9)
        local boxStroke = stroke(box, THEME.stroke, 1, 0)

        local knob = Instance.new("Frame")
        knob.AnchorPoint = Vector2.new(0, 0.5)
        knob.Position = UDim2.new(0, 2, 0.5, 0)
        knob.Size = UDim2.fromOffset(14, 14)
        knob.BackgroundColor3 = THEME.accentDim
        knob.BorderSizePixel = 0
        knob.Parent = box
        corner(knob, 7)

        local obj = {}
        local function paint()
            knob.Position = value and UDim2.new(1, -16, 0.5, 0) or UDim2.new(0, 2, 0.5, 0)
            box.BackgroundColor3 = value and THEME.accent or THEME.raised
            knob.BackgroundColor3 = value and THEME.ink or THEME.accentDim
            boxStroke.Color = value and THEME.accent or THEME.stroke
            boxStroke.Transparency = value and 1 or 0.5
        end
        function obj:Set(v, silent)
            value = v and true or false
            paint()
            if not silent and cfg.Callback then pcall(cfg.Callback, value) end
        end
        function obj:Get() return value end
        paint()
        track(box.MouseButton1Click:Connect(function() obj:Set(not value) end))
        return obj
    end

    function Elements:AddSlider(cfg)
        cfg = cfg or {}
        local minV, maxV = cfg.Min or 0, cfg.Max or 100
        local step = cfg.Increment or 1
        local value = math.clamp(cfg.Default or minV, minV, maxV)

        local row = makeRow(self._host, cfg.Name or "Slider", 42)

        local readout = label(row, "", 12, THEME.dim)
        readout.AnchorPoint = Vector2.new(1, 0)
        readout.Position = UDim2.new(1, -10, 0, 0)
        readout.Size = UDim2.new(0, 90, 0, 20)
        readout.TextXAlignment = Enum.TextXAlignment.Right

        local bar = Instance.new("TextButton")
        bar.AnchorPoint = Vector2.new(0, 1)
        bar.Position = UDim2.new(0, 10, 1, -9)
        bar.Size = UDim2.new(1, -20, 0, 6)
        bar.BackgroundColor3 = THEME.bg
        bar.AutoButtonColor = false
        bar.Text = ""
        bar.Parent = row
        corner(bar, 3)
        stroke(bar, THEME.stroke, 1, 0.3)

        local fill = Instance.new("Frame")
        fill.BackgroundColor3 = THEME.accent
        fill.BorderSizePixel = 0
        fill.Size = UDim2.fromScale(0, 1)
        fill.Parent = bar
        corner(fill, 3)

        local function quantize(raw)
            local snapped = minV + math.floor(((raw - minV) / step) + 0.5) * step
            snapped = math.clamp(snapped, minV, maxV)
            return tonumber(string.format("%.4f", snapped))
        end

        local obj = {}
        local function paint()
            local span = (maxV - minV)
            fill.Size = UDim2.fromScale(span > 0 and ((value - minV) / span) or 0, 1)
            local shown = (step < 1) and string.format("%.2f", value) or tostring(math.floor(value))
            readout.Text = shown .. ((cfg.ValueName and cfg.ValueName ~= "") and (" " .. cfg.ValueName) or "")
        end
        function obj:Set(v, silent)
            if type(v) ~= "number" or v ~= v then return end
            value = quantize(v)
            paint()
            if not silent and cfg.Callback then pcall(cfg.Callback, value) end
        end
        function obj:Get() return value end
        paint()

        local dragging = false
        local function applyFromX(px)
            local rel = math.clamp((px - bar.AbsolutePosition.X) / math.max(bar.AbsoluteSize.X, 1), 0, 1)
            obj:Set(minV + rel * (maxV - minV))
        end
        track(bar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1
                or input.UserInputType == Enum.UserInputType.Touch then
                dragging = true
                applyFromX(input.Position.X)
            end
        end))
        track(game:GetService("UserInputService").InputEnded:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1
                or input.UserInputType == Enum.UserInputType.Touch then
                dragging = false
            end
        end))
        track(game:GetService("UserInputService").InputChanged:Connect(function(input)
            if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
                or input.UserInputType == Enum.UserInputType.Touch) then
                applyFromX(input.Position.X)
            end
        end))
        return obj
    end

    function Elements:AddBind(cfg)
        cfg = cfg or {}
        local key = cfg.Default or Enum.KeyCode.Unknown
        local listening = false

        local row = makeRow(self._host, cfg.Name or "Bind")

        local button = Instance.new("TextButton")
        button.AnchorPoint = Vector2.new(1, 0.5)
        button.Position = UDim2.new(1, -10, 0.5, 0)
        button.Size = UDim2.new(0, 96, 0, 22)
        button.BackgroundColor3 = THEME.bg
        button.AutoButtonColor = false
        button.Font = FONT
        button.Text = key.Name
        button.TextSize = text_px(12)
        button.TextColor3 = THEME.text
        button.Parent = row
        corner(button, 4)
        stroke(button, THEME.stroke, 1, 0.2)

        local obj = {}
        function obj:Set(k)
            if typeof(k) == "EnumItem" then key = k
            elseif type(k) == "string" and Enum.KeyCode[k] then key = Enum.KeyCode[k] end
            button.Text = key.Name
        end
        function obj:Get() return key end

        track(button.MouseButton1Click:Connect(function()
            listening = true
            button.Text = "..."
        end))
        track(game:GetService("UserInputService").InputBegan:Connect(function(input, processed)
            if listening then
                if input.UserInputType == Enum.UserInputType.Keyboard then
                    listening = false
                    obj:Set(input.KeyCode)
                    if cfg.Changed then pcall(cfg.Changed, key) end
                end
                return
            end
            if processed then return end
            if input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode == key then
                if cfg.Callback then pcall(cfg.Callback, key) end
            end
        end))
        return obj
    end

    function Elements:AddColorpicker(cfg)
        cfg = cfg or {}
        local colour = cfg.Default or Color3.new(1, 1, 1)
        local h, sat, val = colour:ToHSV()
        local openPanel = false

        local row = makeRow(self._host, cfg.Name or "Colour")
        row.ClipsDescendants = false

        local swatch = Instance.new("TextButton")
        swatch.AnchorPoint = Vector2.new(1, 0.5)
        swatch.Position = UDim2.new(1, -10, 0.5, 0)
        swatch.Size = UDim2.fromOffset(40, 20)
        swatch.BackgroundColor3 = colour
        swatch.AutoButtonColor = false
        swatch.Text = ""
        swatch.Parent = row
        corner(swatch, 4)
        stroke(swatch, THEME.stroke, 1, 0.2)

        local panel = Instance.new("Frame")
        panel.AnchorPoint = Vector2.new(1, 0)
        panel.Position = UDim2.new(1, 0, 1, 6)
        panel.Size = UDim2.fromOffset(170, 120)
        panel.BackgroundColor3 = THEME.panel
        panel.BorderSizePixel = 0
        panel.Visible = false
        panel.ZIndex = 30
        panel.Parent = swatch
        corner(panel, 6)
        stroke(panel, THEME.stroke, 1, 0)

        local sv = Instance.new("TextButton")
        sv.Position = UDim2.fromOffset(10, 10)
        sv.Size = UDim2.fromOffset(120, 100)
        sv.AutoButtonColor = false
        sv.Text = ""
        sv.BorderSizePixel = 0
        sv.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
        sv.ZIndex = 31
        sv.Parent = panel

        local whiteGrad = Instance.new("UIGradient")
        whiteGrad.Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromHSV(h, 1, 1))
        whiteGrad.Parent = sv

        local blackCover = Instance.new("Frame")
        blackCover.Size = UDim2.fromScale(1, 1)
        blackCover.BackgroundColor3 = Color3.new(0, 0, 0)
        blackCover.BorderSizePixel = 0
        blackCover.ZIndex = 32
        blackCover.Parent = sv
        local blackGrad = Instance.new("UIGradient")
        blackGrad.Rotation = 90
        blackGrad.Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 1),
            NumberSequenceKeypoint.new(1, 0),
        })
        blackGrad.Parent = blackCover

        local hueBar = Instance.new("TextButton")
        hueBar.Position = UDim2.fromOffset(138, 10)
        hueBar.Size = UDim2.fromOffset(20, 100)
        hueBar.AutoButtonColor = false
        hueBar.Text = ""
        hueBar.BorderSizePixel = 0
        hueBar.ZIndex = 31
        hueBar.Parent = panel

        local hueGrad = Instance.new("UIGradient")
        hueGrad.Rotation = 90
        local keys = {}
        for i = 0, 6 do
            table.insert(keys, ColorSequenceKeypoint.new(i / 6, Color3.fromHSV(i / 6, 1, 1)))
        end
        hueGrad.Color = ColorSequence.new(keys)
        hueGrad.Parent = hueBar

        local obj = {}
        local function paint(silent)
            colour = Color3.fromHSV(h, sat, val)
            swatch.BackgroundColor3 = colour
            sv.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
            whiteGrad.Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromHSV(h, 1, 1))
            if not silent and cfg.Callback then pcall(cfg.Callback, colour) end
        end
        function obj:Set(c, silent)
            if typeof(c) ~= "Color3" then return end
            h, sat, val = c:ToHSV()
            paint(silent)
        end
        function obj:Get() return colour end

        track(swatch.MouseButton1Click:Connect(function()
            openPanel = not openPanel
            panel.Visible = openPanel
        end))

        local function svFrom(px, py)
            sat = math.clamp((px - sv.AbsolutePosition.X) / math.max(sv.AbsoluteSize.X, 1), 0, 1)
            val = 1 - math.clamp((py - sv.AbsolutePosition.Y) / math.max(sv.AbsoluteSize.Y, 1), 0, 1)
            paint(false)
        end
        local function hueFrom(py)
            h = math.clamp((py - hueBar.AbsolutePosition.Y) / math.max(hueBar.AbsoluteSize.Y, 1), 0, 1)
            paint(false)
        end
        track(sv.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 then
                svFrom(input.Position.X, input.Position.Y)
            end
        end))
        track(hueBar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 then
                hueFrom(input.Position.Y)
            end
        end))
        paint(true)
        return obj
    end

    -- cfg.Description (single-line only): a dim line under the name, in the same row
    function Elements:AddTextbox(cfg)
        cfg = cfg or {}
        local multi = cfg.MultiLine and true or false
        local box_h = multi and (cfg.Height or 120) or 22
        local has_desc = not multi and cfg.Description and cfg.Description ~= ""

        local row = Instance.new("Frame")
        row.BackgroundColor3 = THEME.raised
        row.BackgroundTransparency = 0.35
        row.BorderSizePixel = 0
        row.ClipsDescendants = true
        row.Size = UDim2.new(1, 0, 0, multi and (box_h + 36) or (has_desc and 48 or ROW_H))
        row.Parent = self._host
        corner(row, 5)

        local name
        if has_desc then
            name = label(row, cfg.Name or "Text", 13, THEME.text, true)
            name.Position = UDim2.new(0, 10, 0, 7)
            name.Size = UDim2.new(0.5, -14, 0, 18)
            name.TextTruncate = Enum.TextTruncate.AtEnd
            local d = label(row, tostring(cfg.Description), 11, THEME.dim)
            d.Position = UDim2.new(0, 10, 0, 29)
            d.Size = UDim2.new(1, -20, 0, 16)
            d.TextTruncate = Enum.TextTruncate.AtEnd
        else
            name = label(row, cfg.Name or "Text", 13, THEME.text, true)
            name.Position = UDim2.new(0, 10, 0, 0)
            name.Size = multi and UDim2.new(1, -20, 0, 28) or UDim2.new(0.45, -10, 1, 0)
        end

        local box = Instance.new("TextBox")
        box.BackgroundColor3 = THEME.bg
        box.BorderSizePixel = 0
        box.ClearTextOnFocus = false
        box.Font = multi and Enum.Font.Code or FONT
        box.TextSize = text_px(12)
        box.TextColor3 = THEME.text
        box.PlaceholderText = cfg.Placeholder or ""
        box.PlaceholderColor3 = THEME.dim
        box.Text = tostring(cfg.Default or "")
        box.TextXAlignment = Enum.TextXAlignment.Left
        box.TextYAlignment = multi and Enum.TextYAlignment.Top or Enum.TextYAlignment.Center
        box.MultiLine = multi
        box.TextWrapped = multi
        box.ClipsDescendants = true
        if multi then
            -- multi-line: the box grows with its text inside a scrolling frame, so a
            -- long strategy can be scrolled instead of being cut off
            local scroller = Instance.new("ScrollingFrame")
            scroller.Position = UDim2.new(0, 10, 0, 28)
            scroller.Size = UDim2.new(1, -20, 0, box_h)
            scroller.BackgroundColor3 = THEME.bg
            scroller.BorderSizePixel = 0
            scroller.CanvasSize = UDim2.new(0, 0, 0, box_h)
            scroller.ScrollingDirection = Enum.ScrollingDirection.Y
            scroller.ScrollBarThickness = 8
            scroller.ScrollingEnabled = true
            scroller.ScrollBarImageColor3 = THEME.dim
            scroller.Parent = row
            corner(scroller, 4)
            stroke(scroller, THEME.stroke, 1, 0.2)
            box.BackgroundTransparency = 1
            box.ClipsDescendants = false
            box.Size = UDim2.new(1, -10, 0, box_h)
            box.Parent = scroller
            -- size the box to its text by hand; automatic sizing does not grow a TextBox
            local text_service = game:GetService("TextService")
            local function fit()
                local width = math.max(scroller.AbsoluteSize.X - px(10) - px(12), 50)
                local measured = 0
                pcall(function()
                    measured = text_service:GetTextSize(box.Text, box.TextSize, box.Font,
                        Vector2.new(width, 1e6)).Y
                end)
                local h = math.max(px(box_h), measured + 12, box.TextBounds.Y + 12)
                box.Size = RAW.new(1, -px(10), 0, h)
                scroller.CanvasSize = RAW.new(0, 0, 0, h)
            end
            track(box:GetPropertyChangedSignal("Text"):Connect(fit))
            track(box:GetPropertyChangedSignal("TextBounds"):Connect(fit))
            track(scroller:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit))
            task.defer(fit)
            -- wheel: read globally while the mouse is over the box, since the TextBox
            -- keeps the wheel from reaching the scrolling frame
            local hovering = false
            track(scroller.MouseEnter:Connect(function() hovering = true end))
            track(scroller.MouseLeave:Connect(function() hovering = false end))
            track(box.MouseEnter:Connect(function() hovering = true end))
            track(game:GetService("UserInputService").InputChanged:Connect(function(input)
                if not hovering or input.UserInputType ~= Enum.UserInputType.MouseWheel then return end
                if not row.Visible or not scroller.Visible then return end
                local max_y = math.max(scroller.CanvasSize.Y.Offset - scroller.AbsoluteSize.Y, 0)
                local y = scroller.CanvasPosition.Y - input.Position.Z * 40
                scroller.CanvasPosition = Vector2.new(0, math.clamp(y, 0, max_y))
            end))
            -- keep the line being typed in view
            track(box:GetPropertyChangedSignal("CursorPosition"):Connect(function()
                if not box:IsFocused() then return end
                local before = box.Text:sub(1, math.max(box.CursorPosition - 1, 0))
                local _, lines = before:gsub("\n", "")
                local line_y = (lines + 1) * (box.TextSize + 2) + 4
                local view = scroller.AbsoluteSize.Y
                if line_y > scroller.CanvasPosition.Y + view - 8 then
                    scroller.CanvasPosition = Vector2.new(0, line_y - view + 8)
                elseif line_y - box.TextSize < scroller.CanvasPosition.Y then
                    scroller.CanvasPosition = Vector2.new(0, math.max(line_y - box.TextSize - 4, 0))
                end
            end))
        else
            box.AnchorPoint = has_desc and Vector2.new(1, 0) or Vector2.new(1, 0.5)
            box.Position = has_desc and UDim2.new(1, -10, 0, 5) or UDim2.new(1, -10, 0.5, 0)
            box.Size = UDim2.new(0.5, -10, 0, box_h)
            box.Parent = row
            corner(box, 4)
            stroke(box, THEME.stroke, 1, 0.2)
        end
        local pad = Instance.new("UIPadding")
        pad.PaddingLeft = UDim.new(0, 6)
        pad.PaddingRight = UDim.new(0, 6)
        pad.PaddingTop = UDim.new(0, multi and 4 or 0)
        pad.Parent = box

        local obj = {}
        function obj:Set(v, silent)
            box.Text = tostring(v or "")
            if not silent and cfg.Callback then pcall(cfg.Callback, box.Text, false) end
        end
        function obj:Get() return box.Text end
        function obj:SetVisible(v) row.Visible = v and true or false end
        track(box.FocusLost:Connect(function(enter)
            if cfg.Callback then pcall(cfg.Callback, box.Text, enter) end
        end))
        return obj
    end

    -- Expands inline rather than floating: a floating list would be clipped by the
    -- page's ScrollingFrame.
    function Elements:AddDropdown(cfg)
        cfg = cfg or {}
        local options = {}
        local value = cfg.Default
        local item_h = 22

        local holder = Instance.new("Frame")
        holder.BackgroundColor3 = THEME.raised
        holder.BackgroundTransparency = 0.35
        holder.BorderSizePixel = 0
        holder.AutomaticSize = Enum.AutomaticSize.Y
        -- cfg.Description: a dim line under the name, inside the same row
        local has_desc = cfg.Description and cfg.Description ~= ""
        local head_h = has_desc and 48 or ROW_H
        holder.Size = UDim2.new(1, 0, 0, head_h)
        holder.Parent = self._host
        corner(holder, 5)

        local name = label(holder, cfg.Name or "Dropdown", 13, THEME.text, true)
        if has_desc then
            name.Position = UDim2.new(0, 10, 0, 7)
            name.Size = UDim2.new(0.5, -14, 0, 18)
            name.TextTruncate = Enum.TextTruncate.AtEnd
            -- the description gets the full row width; the picker sits up beside the name
            local d = label(holder, tostring(cfg.Description), 11, THEME.dim)
            d.Position = UDim2.new(0, 10, 0, 29)
            d.Size = UDim2.new(1, -20, 0, 16)
            d.TextTruncate = Enum.TextTruncate.AtEnd
        else
            name.Position = UDim2.new(0, 10, 0, 0)
            name.Size = UDim2.new(0.45, -10, 0, ROW_H)
        end

        local current = Instance.new("TextButton")
        current.AnchorPoint = Vector2.new(1, 0)
        current.Position = UDim2.new(1, -10, 0, has_desc and 5 or (head_h - 22) / 2)
        current.Size = UDim2.new(0.5, -10, 0, 22)
        current.BackgroundColor3 = THEME.bg
        current.AutoButtonColor = false
        current.Font = FONT
        current.TextSize = text_px(12)
        current.TextColor3 = THEME.text
        current.TextTruncate = Enum.TextTruncate.AtEnd
        current.Parent = holder
        corner(current, 4)
        stroke(current, THEME.stroke, 1, 0.2)
        local current_pad = Instance.new("UIPadding")
        current_pad.PaddingLeft = UDim.new(0, 18)
        current_pad.PaddingRight = UDim.new(0, 18)
        current_pad.Parent = current

        -- one "v" glyph turned 180 degrees while open, so both directions are the
        -- same size (the UI font has no triangle glyph and draws a box for one)
        local arrow = Instance.new("TextLabel")
        arrow.BackgroundTransparency = 1
        arrow.AnchorPoint = Vector2.new(0.5, 0.5)
        arrow.Position = UDim2.new(1, 9, 0.5, 0)
        arrow.Size = UDim2.new(0, 14, 0, 14)
        arrow.Font = FONT
        arrow.TextSize = text_px(13)
        arrow.TextColor3 = THEME.text
        arrow.Text = "v"
        arrow.Parent = current

        local list = Instance.new("ScrollingFrame")
        list.BackgroundTransparency = 1
        list.BorderSizePixel = 0
        list.Position = UDim2.new(0, 10, 0, head_h)
        list.Size = UDim2.new(1, -20, 0, 0)
        list.CanvasSize = UDim2.new()
        list.AutomaticCanvasSize = Enum.AutomaticSize.Y
        list.ScrollBarThickness = 2
        list.ScrollBarImageColor3 = THEME.stroke
        list.Visible = false
        list.Parent = holder
        local list_layout = Instance.new("UIListLayout")
        list_layout.Padding = UDim.new(0, 2)
        list_layout.SortOrder = Enum.SortOrder.LayoutOrder
        list_layout.Parent = list

        local obj = {}
        local function paint()
            current.Text = value ~= nil and tostring(value) or "-"
            arrow.Rotation = list.Visible and 180 or 0
        end
        local function rebuild()
            for _, c in ipairs(list:GetChildren()) do
                if c:IsA("TextButton") then c:Destroy() end
            end
            for i, opt in ipairs(options) do
                local b = Instance.new("TextButton")
                b.BackgroundColor3 = THEME.bg
                b.AutoButtonColor = false
                b.Size = UDim2.new(1, -4, 0, item_h)
                b.Font = FONT
                b.TextSize = text_px(12)
                b.TextColor3 = (opt == value) and THEME.text or THEME.dim
                b.TextXAlignment = Enum.TextXAlignment.Left
                b.TextTruncate = Enum.TextTruncate.AtEnd
                b.Text = "  " .. tostring(opt)
                b.LayoutOrder = i
                b.Parent = list
                corner(b, 3)
                track(b.MouseButton1Click:Connect(function()
                    obj:Close()
                    obj:Set(opt)
                end))
            end
            local shown = math.min(#options, cfg.MaxVisible or 6)
            list.Size = UDim2.new(1, -20, 0, shown * (item_h + 2) + 6)
        end
        function obj:Open()
            list.Visible = #options > 0
            paint()
        end
        function obj:Close()
            list.Visible = false
            paint()
        end
        function obj:Set(v, silent)
            value = v
            paint()
            rebuild()
            if not silent and cfg.Callback then pcall(cfg.Callback, value) end
        end
        function obj:Get() return value end
        function obj:Refresh(new_options, keep_value)
            options = {}
            for i, o in ipairs(new_options or {}) do options[i] = o end
            local present = false
            for _, o in ipairs(options) do if o == value then present = true end end
            if not present and not keep_value then value = options[1] end
            paint()
            rebuild()
        end
        track(current.MouseButton1Click:Connect(function()
            if list.Visible then obj:Close() else obj:Open() end
        end))
        obj:Refresh(cfg.Options or {}, true)
        return obj
    end

    -- Pick several items. Items are { id = <any>, label = <text> }.
    -- cfg: Name, Placeholder ("Select towers"), EmptyText, MaxVisible, Callback(selected_ids)
    -- obj:SetItems(items) keeps the selection of ids still present; :GetSelected() -> ids
    -- :Clear(), :SelectAll(), :Open(), :Close(), :SetSelected(ids)
    -- cfg.Ordered: each pick shows its number (1, 2, 3 ...) and GetSelected keeps that order
    -- cfg.CountTotal: show "Placeholder (n/CountTotal)" in the box
    function Elements:AddMultiSelect(cfg)
        cfg = cfg or {}
        local items, selected, filter = {}, {}, ""
        local item_h = 22
        local order = {}             -- cfg.Ordered: the picked ids, first pick first
        local function pick(id, on)
            if on == (selected[id] == true) then return end
            selected[id] = on or nil
            if on then order[#order + 1] = id return end
            for i, other in ipairs(order) do
                if other == id then table.remove(order, i) break end
            end
        end
        local function number_of(id)
            for i, other in ipairs(order) do if other == id then return i end end
        end

        local holder = Instance.new("Frame")
        holder.BackgroundColor3 = THEME.raised
        holder.BackgroundTransparency = 0.35
        holder.BorderSizePixel = 0
        holder.AutomaticSize = Enum.AutomaticSize.Y
        -- cfg.Description: a line under the name, over the whole width
        local head_h = cfg.Description and ROW_H + 16 or ROW_H
        holder.Size = UDim2.new(1, 0, 0, head_h)
        holder.Parent = self._host
        corner(holder, 5)

        local name = label(holder, cfg.Name or "Select", 13, THEME.text, true)
        name.Position = UDim2.new(0, 10, 0, 0)
        name.Size = UDim2.new(0.45, -10, 0, ROW_H)
        if cfg.Description then
            local desc = label(holder, cfg.Description, 11, THEME.dim)
            desc.Position = UDim2.new(0, 10, 0, ROW_H - 3)
            desc.Size = UDim2.new(1, -20, 0, 14)
            desc.TextTruncate = Enum.TextTruncate.AtEnd
        end

        local current = Instance.new("TextButton")
        current.AnchorPoint = Vector2.new(1, 0)
        current.Position = UDim2.new(1, -10, 0, 4)
        current.Size = UDim2.new(0.5, -10, 0, 22)
        current.BackgroundColor3 = THEME.bg
        current.AutoButtonColor = false
        current.Font = FONT
        current.TextSize = text_px(12)
        current.TextColor3 = THEME.text
        current.TextTruncate = Enum.TextTruncate.AtEnd
        current.Parent = holder
        corner(current, 4)
        stroke(current, THEME.stroke, 1, 0.2)
        local current_pad = Instance.new("UIPadding")
        current_pad.PaddingLeft = UDim.new(0, 18)
        current_pad.PaddingRight = UDim.new(0, 18)
        current_pad.Parent = current
        local arrow = Instance.new("TextLabel")
        arrow.BackgroundTransparency = 1
        arrow.AnchorPoint = Vector2.new(0.5, 0.5)
        arrow.Position = UDim2.new(1, 9, 0.5, 0)
        arrow.Size = UDim2.new(0, 14, 0, 14)
        arrow.Font = FONT
        arrow.TextSize = text_px(13)
        arrow.TextColor3 = THEME.text
        arrow.Text = "v"
        arrow.Parent = current

        local panel = Instance.new("Frame")
        panel.BackgroundTransparency = 1
        panel.Position = UDim2.new(0, 10, 0, head_h)
        panel.Size = UDim2.new(1, -20, 0, 0)
        panel.AutomaticSize = Enum.AutomaticSize.Y
        panel.Visible = false
        panel.Parent = holder
        local panel_layout = Instance.new("UIListLayout")
        panel_layout.Padding = UDim.new(0, 4)
        panel_layout.SortOrder = Enum.SortOrder.LayoutOrder
        panel_layout.Parent = panel
        local panel_pad = Instance.new("UIPadding")
        panel_pad.PaddingBottom = UDim.new(0, 8)
        panel_pad.Parent = panel

        local search = Instance.new("TextBox")
        search.LayoutOrder = 1
        search.Size = UDim2.new(1, 0, 0, 24)
        search.BackgroundColor3 = THEME.bg
        search.ClearTextOnFocus = false
        search.Font = FONT
        search.TextSize = text_px(12)
        search.TextColor3 = THEME.text
        search.PlaceholderColor3 = THEME.dim
        search.PlaceholderText = cfg.SearchText or "Search..."
        search.TextXAlignment = Enum.TextXAlignment.Left
        search.Text = ""
        search.Parent = panel
        corner(search, 4)
        stroke(search, THEME.stroke, 1, 0.2)
        local search_pad = Instance.new("UIPadding")
        search_pad.PaddingLeft = UDim.new(0, 8)
        search_pad.Parent = search

        local bar = Instance.new("Frame")
        bar.LayoutOrder = 2
        bar.BackgroundTransparency = 1
        bar.Size = UDim2.new(1, 0, 0, 22)
        bar.Parent = panel
        local function small_button(text, x_scale, x_off)
            local b = Instance.new("TextButton")
            b.Position = UDim2.new(x_scale, x_off, 0, 0)
            b.Size = UDim2.new(0.5, -2, 1, 0)
            b.BackgroundColor3 = THEME.bg
            b.AutoButtonColor = true
            b.Font = FONT_BOLD
            b.TextSize = text_px(11)
            b.TextColor3 = THEME.text
            b.Text = text
            b.Parent = bar
            corner(b, 4)
            stroke(b, THEME.stroke, 1, 0.2)
            return b
        end
        -- cfg.Tabs = { "All", "Normal", ... }: filter buttons on item.tag (the first
        -- shows everything) in place of Select All / Clear
        local all_btn, clear_btn
        local tab, tab_buttons = nil, {}
        if cfg.Tabs then
            tab = cfg.Tabs[1]
            local n = #cfg.Tabs
            for i, name in ipairs(cfg.Tabs) do
                local b = Instance.new("TextButton")
                b.Position = UDim2.new((i - 1) / n, i > 1 and 2 or 0, 0, 0)
                b.Size = UDim2.new(1 / n, -2, 1, 0)
                b.AutoButtonColor = true
                b.Font = FONT_BOLD
                b.TextSize = text_px(11)
                b.TextColor3 = THEME.text
                b.Text = name
                b.Parent = bar
                corner(b, 4)
                stroke(b, THEME.stroke, 1, 0.2)
                tab_buttons[name] = b
            end
        else
            all_btn = small_button("SELECT ALL", 0, 0)
            clear_btn = small_button("CLEAR", 0.5, 2)
        end

        local list = Instance.new("ScrollingFrame")
        list.LayoutOrder = 3
        list.BackgroundTransparency = 1
        list.BorderSizePixel = 0
        list.Size = UDim2.new(1, 0, 0, 0)
        list.CanvasSize = UDim2.new()
        list.AutomaticCanvasSize = Enum.AutomaticSize.Y
        list.ScrollBarThickness = 2
        list.ScrollBarImageColor3 = THEME.stroke
        list.Parent = panel
        local list_layout = Instance.new("UIListLayout")
        list_layout.Padding = UDim.new(0, 2)
        list_layout.SortOrder = Enum.SortOrder.LayoutOrder
        list_layout.Parent = list

        local empty = label(panel, cfg.EmptyText or "Nothing to pick", 12, THEME.dim)
        empty.LayoutOrder = 4
        empty.Size = UDim2.new(1, 0, 0, 18)

        local obj = {}
        local function count_selected()
            local n = 0
            for _, it in ipairs(items) do if selected[it.id] then n = n + 1 end end
            return n
        end
        local function paint()
            local n = count_selected()
            for name, b in pairs(tab_buttons) do
                b.BackgroundColor3 = (name == tab) and THEME.raised or THEME.bg
            end
            if cfg.MaxSelected then
                -- "(1/2) Mecha Base"
                local first
                for _, it in ipairs(items) do if selected[it.id] then first = it.label break end end
                current.Text = ("(%d/%d) %s"):format(n, cfg.MaxSelected, first and tostring(first) or (cfg.Placeholder or "Select"))
            elseif cfg.CountTotal then
                -- "Select modifiers (2/13)"
                current.Text = ("%s (%d/%d)"):format(cfg.Placeholder or "Select", n, cfg.CountTotal)
            else
                current.Text = n == 0 and (cfg.Placeholder or "Select") or (n .. " selected")
            end
            arrow.Rotation = panel.Visible and 180 or 0
        end
        local function changed()
            paint()
            if cfg.Callback then pcall(cfg.Callback, obj:GetSelected()) end
        end
        local function rebuild()
            for _, c in ipairs(list:GetChildren()) do
                if c:IsA("TextButton") then c:Destroy() end
            end
            local needle = filter:lower()
            local shown = 0
            for i, it in ipairs(items) do
                local in_tab = (not tab) or tab == cfg.Tabs[1] or it.tag == tab
                if in_tab and (needle == "" or tostring(it.label):lower():find(needle, 1, true)) then
                    shown = shown + 1
                    local on = selected[it.id] and true or false
                    local b = Instance.new("TextButton")
                    b.BackgroundColor3 = THEME.bg
                    b.AutoButtonColor = false
                    b.Size = UDim2.new(1, -4, 0, item_h)
                    b.Text = ""
                    b.LayoutOrder = i
                    b.Parent = list
                    corner(b, 3)
                    local box = Instance.new("Frame")
                    box.AnchorPoint = Vector2.new(0, 0.5)
                    box.Position = UDim2.new(0, 8, 0.5, 0)
                    box.Size = cfg.Ordered and UDim2.fromOffset(20, 14) or UDim2.fromOffset(10, 10)
                    box.BackgroundColor3 = THEME.text
                    box.BackgroundTransparency = on and 0 or 1
                    box.Parent = b
                    corner(box, 2)
                    stroke(box, on and THEME.text or THEME.dim, 1, 0)
                    if cfg.Ordered and on then
                        local num = label(box, tostring(number_of(it.id)), 11, THEME.bg, true)
                        num.Size = UDim2.fromScale(1, 1)
                        num.TextXAlignment = Enum.TextXAlignment.Center
                    end
                    local t = label(b, tostring(it.label), 12, on and THEME.text or THEME.dim)
                    t.Position = UDim2.new(0, cfg.Ordered and 36 or 26, 0, 0)
                    t.Size = UDim2.new(1, it.tag and -96 or -32, 1, 0)
                    t.TextTruncate = Enum.TextTruncate.AtEnd
                    if it.tag then
                        local tg = label(b, tostring(it.tag), 10, THEME.dim)
                        tg.AnchorPoint = Vector2.new(1, 0)
                        tg.Position = UDim2.new(1, -8, 0, 0)
                        tg.Size = UDim2.new(0, 64, 1, 0)
                        tg.TextXAlignment = Enum.TextXAlignment.Right
                    end
                    track(b.MouseButton1Click:Connect(function()
                        -- cfg.MaxSelected: no new pick past the limit (unpicking still works)
                        if not selected[it.id] and cfg.MaxSelected and count_selected() >= cfg.MaxSelected then
                            return
                        end
                        pick(it.id, not selected[it.id])
                        rebuild()
                        changed()
                    end))
                end
            end
            list.Size = UDim2.new(1, 0, 0, math.min(shown, cfg.MaxVisible or 6) * (item_h + 2))
            empty.Visible = shown == 0
        end

        function obj:SetItems(new_items)
            local sig_old, sig_new = {}, {}
            for _, it in ipairs(items) do sig_old[#sig_old + 1] = tostring(it.label) end
            local keep = {}
            items = {}
            for i, it in ipairs(new_items or {}) do
                items[i] = it
                sig_new[#sig_new + 1] = tostring(it.label)
                if selected[it.id] then keep[it.id] = true end
            end
            local lost = false
            for id in pairs(selected) do if not keep[id] then lost = true end end
            for id in pairs(selected) do if not keep[id] then pick(id, false) end end
            -- rebuild only when the list changed, so an open list does not flicker
            if table.concat(sig_old, "\n") ~= table.concat(sig_new, "\n") or lost then rebuild() end
            if lost then changed() else paint() end
        end
        function obj:GetSelected()
            local out = {}
            if cfg.Ordered then
                for i, id in ipairs(order) do out[i] = id end
                return out
            end
            for _, it in ipairs(items) do if selected[it.id] then out[#out + 1] = it.id end end
            return out
        end
        function obj:Clear() selected, order = {}, {} rebuild() changed() end
        function obj:SetSelected(ids, silent)
            selected, order = {}, {}
            for _, id in ipairs(ids or {}) do pick(id, true) end
            rebuild()
            if silent then paint() else changed() end
        end
        function obj:SelectAll()
            local needle = filter:lower()
            for _, it in ipairs(items) do
                if needle == "" or tostring(it.label):lower():find(needle, 1, true) then pick(it.id, true) end
            end
            rebuild()
            changed()
        end
        function obj:Open() panel.Visible = true paint() end
        function obj:Close() panel.Visible = false paint() end

        track(current.MouseButton1Click:Connect(function()
            if panel.Visible then obj:Close() else obj:Open() end
        end))
        track(search:GetPropertyChangedSignal("Text"):Connect(function()
            filter = search.Text
            rebuild()
        end))
        if all_btn then track(all_btn.MouseButton1Click:Connect(function() obj:SelectAll() end)) end
        if clear_btn then track(clear_btn.MouseButton1Click:Connect(function() obj:Clear() end)) end
        for name, b in pairs(tab_buttons) do
            track(b.MouseButton1Click:Connect(function()
                tab = name
                rebuild()
                paint()
            end))
        end
        rebuild()
        paint()
        return obj
    end

    function Elements:AddLog(cfg)
        cfg = cfg or {}
        local max_lines = cfg.MaxLines or 200
        local lines = {}

        local frame = Instance.new("Frame")
        frame.BackgroundColor3 = THEME.raised
        frame.BackgroundTransparency = 0.35
        frame.BorderSizePixel = 0
        frame.Size = UDim2.new(1, 0, 0, cfg.Height or 150)
        frame.Parent = self._host
        corner(frame, 5)

        local title = label(frame, cfg.Name or "Log", 13, THEME.text, true)
        title.Position = UDim2.new(0, 10, 0, 4)
        title.Size = UDim2.new(1, -20, 0, 20)

        local scroll = Instance.new("ScrollingFrame")
        scroll.BackgroundTransparency = 1
        scroll.BorderSizePixel = 0
        scroll.Position = UDim2.new(0, 10, 0, 26)
        scroll.Size = UDim2.new(1, -20, 1, -32)
        scroll.CanvasSize = UDim2.new()
        scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
        scroll.ScrollBarThickness = 3
        scroll.ScrollBarImageColor3 = THEME.stroke
        scroll.Parent = frame

        local text = Instance.new("TextLabel")
        text.BackgroundTransparency = 1
        text.Size = UDim2.new(1, -6, 0, 0)
        text.AutomaticSize = Enum.AutomaticSize.Y
        -- cfg.Mono = false: the UI font instead of monospace
        text.Font = cfg.Mono == false and FONT or Enum.Font.Code
        text.TextSize = text_px(cfg.Mono == false and 13 or 12)
        text.TextColor3 = THEME.dim
        text.TextWrapped = true
        text.TextXAlignment = Enum.TextXAlignment.Left
        text.TextYAlignment = Enum.TextYAlignment.Top
        text.Text = tostring(cfg.Default or "")
        text.Parent = scroll

        local obj = {}
        local function refresh()
            text.Text = (#lines > 0) and table.concat(lines, "\n") or tostring(cfg.Default or "")
            task.defer(function()
                if scroll.Parent then
                    local y = math.max(0, scroll.AbsoluteCanvasSize.Y - scroll.AbsoluteSize.Y)
                    scroll.CanvasPosition = Vector2.new(0, y)
                end
            end)
        end
        function obj:Append(line)
            lines[#lines + 1] = tostring(line)
            while #lines > max_lines do table.remove(lines, 1) end
            refresh()
        end
        function obj:Clear()
            lines = {}
            refresh()
        end
        function obj:Set(t)
            lines = { tostring(t or "") }
            refresh()
        end
        return obj
    end

    -- the tab boxes share the sidebar's height, so they reach the bottom
    -- (never smaller than 30 px, never taller than 56 px)
    local function fit_tabs()
        local list = state.sidebarList
        local n = #state.tabs
        if not list or n == 0 then return end
        local h = px(36)
        for _, t in ipairs(state.tabs) do t.button.Size = RAW.new(1, -2, 0, h) end
    end

    local function selectTab(entry)
        for _, t in ipairs(state.tabs) do
            local on = (t == entry)
            t.page.Visible = on
            t.button.BackgroundTransparency = on and 0 or 1
            t.label.TextColor3 = on and THEME.text or THEME.dim
            if t.outline then t.outline.Transparency = on and 0.45 or 1 end
        end
        state.activeTab = entry
    end

    function UI:MakeTab(cfg)
        cfg = cfg or {}
        if not state.sidebarList or not state.content then
            warn("[PlunderUI] MakeTab called before MakeWindow")
            return nil
        end

        -- Flat navigation rows, with one quiet blue highlight.
        local button = Instance.new("TextButton")
        button.BackgroundColor3 = THEME.raised
        button.BackgroundTransparency = 1
        button.AutoButtonColor = false
        button.Size = UDim2.new(1, -2, 0, 30)
        button.Text = ""
        button.LayoutOrder = #state.tabs + 1
        button.Parent = state.sidebarList
        corner(button, 5)
        local outline = stroke(button, THEME.accent, 1, 1)

        local name = label(button, cfg.Name or "Tab", 13, THEME.dim, false)
        name.Position = UDim2.new(0, 10, 0, 0)
        name.Size = UDim2.new(1, -10, 1, 0)

        local page = Instance.new("ScrollingFrame")
        page.BackgroundTransparency = 1
        page.BorderSizePixel = 0
        page.Size = UDim2.fromScale(1, 1)
        page.CanvasSize = UDim2.new()
        page.AutomaticCanvasSize = Enum.AutomaticSize.None
        page.ScrollBarThickness = 3
        page.ScrollBarImageColor3 = THEME.stroke
        page.Visible = false
        page.Parent = state.content

        local pad = Instance.new("UIPadding")
        pad.PaddingRight = UDim.new(0, 8)
        pad.PaddingBottom = UDim.new(0, 12)
        pad.Parent = page

        local columns = {}
        for i = 1, 2 do
            local column = Instance.new("Frame")
            column.Name = i == 1 and "Left" or "Right"
            column.BackgroundTransparency = 1
            column.AutomaticSize = Enum.AutomaticSize.Y
            column.Size = i == 1 and UDim2.new(1, -8, 0, 0) or UDim2.new(0.5, -9, 0, 0)
            column.Visible = i == 1
            column.LayoutOrder = i
            column.Parent = page
            local columnLayout = Instance.new("UIListLayout")
            columnLayout.Padding = UDim.new(0, 8)
            columnLayout.SortOrder = Enum.SortOrder.LayoutOrder
            columnLayout.Parent = column
            columns[i] = column
            track(column:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
                page.CanvasSize = UDim2.fromOffset(0, math.max(columns[1].AbsoluteSize.Y,
                    columns[2] and columns[2].AbsoluteSize.Y or 0) + px(22))
            end))
        end
        local layout = Instance.new("UIListLayout")
        layout.FillDirection = Enum.FillDirection.Horizontal
        layout.Padding = UDim.new(0, 10)
        layout.SortOrder = Enum.SortOrder.LayoutOrder
        layout.Parent = page

        local tab = newHost(columns[1])
        local sectionCount = 0
        function tab:AddSection(sectionCfg)
            sectionCount = sectionCount + 1
            if sectionCount == 2 then
                columns[1].Size = UDim2.new(0.5, -9, 0, 0)
                columns[2].Visible = true
            end
            return Elements.AddSection(newHost(columns[(sectionCount - 1) % 2 + 1]), sectionCfg)
        end
        local entry = { button = button, label = name, page = page, tab = tab, outline = outline }
        table.insert(state.tabs, entry)

        track(button.MouseButton1Click:Connect(function() selectTab(entry) end))
        if #state.tabs == 1 then
            selectTab(entry)
            track(state.sidebarList:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit_tabs))
        end
        fit_tabs()
        return tab
    end

    function UI:MakeNotification(cfg)
        cfg = cfg or {}
        if not state.notifyHolder then return end
        state.notifyCount = state.notifyCount + 1

        local card = Instance.new("Frame")
        card.BackgroundColor3 = THEME.panel
        card.BorderSizePixel = 0
        card.Size = UDim2.new(1, 0, 0, 54)
        card.LayoutOrder = state.notifyCount
        card.Parent = state.notifyHolder
        corner(card, 6)
        stroke(card, THEME.stroke, 1, 0)

        local accent = Instance.new("Frame")
        accent.BackgroundColor3 = THEME.accent
        accent.BorderSizePixel = 0
        accent.Size = UDim2.new(0, 2, 1, -16)
        accent.Position = UDim2.new(0, 8, 0, 8)
        accent.Parent = card

        local head = label(card, tostring(cfg.Name or "Notice"), 13, THEME.text, true)
        head.Position = UDim2.new(0, 18, 0, 8)
        head.Size = UDim2.new(1, -26, 0, 16)

        local body = label(card, tostring(cfg.Content or ""), 11, THEME.dim)
        body.Position = UDim2.new(0, 18, 0, 26)
        body.Size = UDim2.new(1, -26, 0, 22)
        body.TextWrapped = true
        body.TextYAlignment = Enum.TextYAlignment.Top

        task.delay(tonumber(cfg.Time) or 3, function()
            if card and card.Parent then card:Destroy() end
        end)
    end

    function UI:Init() return true end
    function UI:Toggle() if state.window then state.window:Toggle() end end
    function UI:SetOpen(open) if state.window then state.window:SetOpen(open) end end
    function UI:IsOpen() return state.open end

    function UI:Destroy()
        for i = #state.conns, 1, -1 do
            local c = state.conns[i]
            state.conns[i] = nil
            pcall(function() c:Disconnect() end)
        end
        if state.gui then
            pcall(function() state.gui:Destroy() end)
            state.gui = nil
        end
        state.tabs = {}
        state.window, state.root, state.content, state.sidebarList, state.notifyHolder = nil, nil, nil, nil, nil
    end

    return UI
end



-- ===== end embedded PlunderUI =====

local Players     = game:GetService("Players")
while not Players.LocalPlayer do task.wait() end
local HttpService = game:GetService("HttpService")

-- ---------------------------------------------------------------------------
-- config
-- ---------------------------------------------------------------------------
local config = {
    premium = true,        -- the Premium build turns this on (build/build.py)
    places = { lobby = 3260590327, match = 5591597781 },
    game_id = 1176784616,  -- any other place of this game counts as a match (event modes may use their own place)
    channels = {
        event = { path = "ReplicatedStorage.RemoteEvent",    class = "RemoteEvent" },
        func  = { path = "ReplicatedStorage.RemoteFunction", class = "RemoteFunction" },
    },
    folder        = "Auto Strategy",
    settings_file = "auto_strategy_settings.json",
    self_file     = "cindral-stable.luau",
    -- optional: a raw link to this script (GitHub raw, pastebin raw...). When no saved
    -- copy is found, the next server loads it from here instead. nil = not used.
    self_url      = "https://raw.githubusercontent.com/pxrnxkxtxnxk/123/main/cindral-solara-no-key-ui.luau",

    -- PlayerGui label holding the wave number. nil = find the first label whose text
    -- reads "Wave <n>"; set a full path here if that picks the wrong one.
    wave_label_path = nil,
    -- the match's wave counter, under PlayerGui: "4 / 20" (wave_probe, user,
    -- 2026-12-19; its heading "Wave:" is a separate label). Read first; the old
    -- "Wave N" text search stays as the fallback.
    wave_label_gui = "ReactGameTopGameDisplay.Frame.wave.container.value",
    -- Profile tab. Value names are IntValues directly under LocalPlayer in the
    -- user's lobby dump: Coins=472, Gems=4229, Level=517, Triumphs=360, Wins=0,
    -- Loses=1660. The game's own profile shows Triumphs as "Win" (360) and its
    -- win ratio 0.22 = 360 / 1663, so wins = Triumphs, losses = Loses. Seen in the
    -- lobby only; a value missing in a match shows "-".
    -- Utilities (Misc tab), lobby only. Calls from the user's path_logger capture
    -- (lobby, 2026-12-19), all answered true:
    --   Network.Quests.RF:RequestState()            -> { groups = { daily, weekly, missions }, ... }
    --   Network.Quests.RF:ClaimQuest("daily:EnemyBounty:fe7ae326...")
    --   Network.PlaytimeRewards.RF:ClaimReward(2)
    --   Network.DailySpin.URE:WheelPromptShow() then Network.DailySpin.RF:RedeemSpin()
    utilities = {
        every = 60,                -- seconds between rounds in the lobby
        playtime_max = 12,         -- reward numbers tried (UNVERIFIED: only 2 was seen)
        spin_max = 50,             -- spins per round at most
        spin_gap = 1.5,            -- seconds between spins (the wheel animates)
        quest_groups = { "daily", "weekly", "missions" },
        -- Network.Achievements.RF:Claim("Average Joe") -> true (user capture). The names
        -- come from the data scripts under this folder (achievements_dump: one
        -- ModuleScript per achievement in a category folder, with a `title` field;
        -- Claim was seen with the title). Checked every round.
        achievements_root = "ReplicatedStorage.Content.Achievement",
        -- RemoteFunction:InvokeServer("Inventory", "Open", "Crate", "Mid Grade")
        --   -> { resultType = "consumables", results = { { name = "Supply Drop" }, ... } }
        -- (user capture 2026-12-19). Only "Mid Grade" was seen; the other two follow the
        -- same naming ("Crate:High Grade" also appears in the daily spin rewards).
        -- A grade is opened until an answer without results (none left, assumed).
        crates = { "High Grade", "Mid Grade", "Low Grade" },
        crate_max = 50,            -- per grade per round
        crate_gap = 0.5,
        achievements_every = 0,    -- 0: every utilities round (every `every` seconds)
    },
    -- Modifiers (Misc tab, strategies, recorder). Voting is one call with every chosen
    -- modifier: Network.Modifiers.RF:BulkVoteModifiers({ Glass = true, HiddenEnemies = true })
    -- -> true (user capture, match intermission, 2026-12-19). The list is every entry in
    -- ReplicatedStorage.Content.GlobalModifiers with canToggle = true (modifiers_dump,
    -- 2026-12-19): 13, the same count the game's vote screen shows. key = the module
    -- name (what the vote sends), label = its displayName. The first six are in the
    -- order of the user's strategy example; the file writes them in this order.
    modifiers = {
        remote = "ReplicatedStorage.Network.Modifiers.RF:BulkVoteModifiers",
        list = {
            { key = "HiddenEnemies",    label = "Hidden Enemies" },
            { key = "Glass",            label = "Glass" },
            { key = "ExplodingEnemies", label = "Exploding Enemies" },
            { key = "Limitation",       label = "Limitation Makes Creativity" },
            { key = "Quarantine",       label = "Quarantine" },
            { key = "Fog",              label = "Fog" },
            { key = "Broke",            label = "Broke" },
            { key = "Committed",        label = "Committed" },
            { key = "FlyingEnemies",    label = "Flying Enemies" },
            { key = "HealthyEnemies",   label = "Healthy Enemies" },
            { key = "Inflation",        label = "Inflation" },
            { key = "JailedTowers",     label = "Jailed Towers" },
            { key = "SpeedyEnemies",    label = "Speedy Enemies" },
        },
        total = 13,
    },
    -- Auto Progression (its own tab). From the user's captures (2026-12-19):
    --   buy:      RemoteFunction:InvokeServer("Shop", "Purchase", "Tower", "Boomerang") -> true
    --   owned:    RemoteFunction:InvokeServer("Session", "Search", "Inventory.Troops") -> { [tower] = {...} }
    --   balance:  RemoteFunction:InvokeServer("Session", "Search", "Values") -> { Coins, Gems, Level, ... }
    --   prices:   ReplicatedStorage.Content.Tower.<tower>.Stats (require) .Properties:
    --             Price = { Value, Type }, Level / Price.PreviewText "REACH LEVEL N",
    --             Category "7" + EvolvesFrom = Evolved, Category "5" = event (no Price)
    --   Price.Type: "1" free (Scout 0), "2" coins (Boomerang 300, bought with coins),
    --             "3" taken to be gems (Accelerator) - never bought.
    -- Farming: join Easy through PLAY, ready up, skip every wave, lose, back to lobby.
    progress = {
        mode_names = { "None", "Auto Farm All Towers", "Auto Farm Until Gatling Gun" },
        -- Auto Max Account (Premium). First the towers its farms play with and Hacker and
        -- Gatling Gun ("Lose Mode"); then Win Mode, see misc.WIN_MAPS
        -- [2] = skills only, [3] = towers only, [4] = both
        max_names = { "None", "Max All Skill Tree", "Max All Towers", "Both" },
        -- skill tree (skill_probe, lobby, 2026-12-26): one level of skill "2" is bought with
        --   Network.Skills.RF:Purchase:InvokeServer("2") -> true; skill credits pay first
        -- Shared.Data.Skills = { level = 15, nodes = { [id] = { displayName, skillLevelCap,
        --   previousNode, previousNodeLevel, ... } } }
        skill_step = 5,         -- every skill to 5, then every skill to 10, 15, ... (user, 2026-12-26)
        skill_buy = "ReplicatedStorage.Network.Skills.RF:Purchase",
        skill_data = "ReplicatedStorage.Shared.Data.Skills",
        skill_tree = "ReplicatedStorage.Client.Controllers.Lobby.SkillTreeController.SkillTree",
        max_first = { "Soldier", "Farm", "Boomerang" },
        max_goal = "Hacker",
        farm_mode = "Easy",
        coin_type = "2",
        skip_categories = { ["5"] = "event", ["7"] = "evolved" },
        -- event towers the category does not mark (user, 2026-12-26; names from the towers dump)
        skip_towers = { Saboteur = true, Cowboy = true, Warden = true },
        gatling = "Gatling Gun",
        -- bought before anything else, in this order (names from the towers dump)
        buy_first = { "Soldier" },
        hardcore_level = 50,    -- Hardcore, where the gems are farmed, unlocks at this level (wiki)
        gem_tower = "Accelerator",      -- its Price.Type is the gem type; never coins or Robux
        stage2_level = 15,      -- Molten unlocks at this level (wiki and patch notes 1.45.0)
        tick = 2,
        -- the end-of-match call back to the lobby: Network.Teleport.RE:backToLobby exists
        -- (match dump) but what it is sent has not been captured. nil = not wired.
        back_to_lobby = nil,
        -- the end screen's Return To Lobby button (lobby_probe, 2026-12-19); pressing it
        -- makes the server teleport us, no remote call is sent from the client
        lobby_button = "ReactGameNewRewards.Frame.gameOver.RewardsScreen.ButtonFrame.ReturnToLobby.button",
        health = "ReactGameTopGameDisplay.Frame.healthbar.progress",
        -- "Restart Match (0/1)" on the end screen (restart_probe, 2026-12-26): a vote, sent as
        -- RemoteFunction("Voting", "Skip") -> true; same map, wave 0, no revive ticket used.
        -- (The "Restart Wave N" button next to it is another one and is never touched.)
        restart_button = "ReactGameNewRewards.Frame.gameOver.RewardsScreen.ButtonFrame.PlayAgain.button",
        -- after a win the same button says "Play Again" (win_probe, 2026-12-26): FireServer(),
        -- the end screen goes 0.3 s later. What comes next was not captured: rematch_wait
        -- seconds for a teleport or a new round, then back to the lobby
        rematch = "ReplicatedStorage.Network.GameManager.RE:Rematch",
        rematch_wait = 45,
    },
    profile = {
        values = { wins = "Triumphs", losses = "Loses", level = "Level", coins = "Coins", gems = "Gems" },
        -- links for the Socials list: { title, link, button text }
        groups = {
            { title = "Discord Server", link = "https://discord.gg/7fHfXrFNv6", button = "Copy Invite", icon = "discord" },
            { title = "Youtube", link = "https://www.youtube.com/@Cindral", button = "Copy Link", icon = "youtube" },
        },
    },
    -- recorder auto stop at the end of a round. Three signals, any one stops it:
    --  1. you press Rematch or Back to lobby: the remotes below (names from the
    --     user's match-place dump; their arguments are not needed, only the call)
    --  2. the teleport out of the match starts (LocalPlayer.OnTeleport)
    --  3. the game's end-of-round screen becomes visible: PlayerGui.<screen>. From
    --     the user's wave_probe (2026-12-19): ReactGameNewRewards.Frame.gameOver holds
    --     the "Restart Wave N" button and is hidden during the round. (The earlier
    --     check matched words like "Victory" anywhere on screen and stopped a
    --     recording at wave 2 of 20, so it was removed.)
    rec_end = {
        remotes = { "GameManager.RE:Rematch", "Teleport.RE:backToLobby" },
        screen = "ReactGameNewRewards.Frame.gameOver",
        scan_every = 1,
    },

    -- Joining a match after the lobby actions. Survival.ElevatorAreas holds one
    -- ElevatorArea per difficulty; inside each, the elevators are the children with
    -- a Difficulty attribute (each area also has a plain "Platform" that is not one).
    -- How the lobby run joins a match: "play" = the PLAY menu calls (captured,
    -- default), "elevator" = walk-in elevator RF:Enter (kept as a fallback).
    join_method = "play",
    play = { mode = "survival", count = 1 },

    elevators = {
        join        = true,
        remote      = "ReplicatedStorage.Network.Elevators.RF:Enter",
        root        = "Workspace.Lobby.Survival.ElevatorAreas",
        gap         = 1,    -- seconds between tries; UNCALIBRATED
        last_file   = "auto_strategy_last_elevator.json",
        last_max_age = 900, -- seconds a remembered elevator choice stays valid for a recording
    },

    -- Placed towers appear in this folder. The captured tower was named "Default",
    -- which looks like the skin, so towers are told apart by where they stand, not
    -- by name: after each Place, the NEW child of the folder closest to the spot
    -- (horizontal distance) becomes that tower number.
    towers_folder = "Workspace.Towers",
    -- where the enemies live during a wave, for Anti-Lag's hiding (enemies_probe,
    -- 2026-12-19: NormalEnemy models with an AnimationController). nil = not hidden.
    enemies_folder = "Workspace.NPCs",
    -- Auto Gatling: a third-party script (obfuscated; fetched fresh on every run),
    -- started once per match server when the toggle is on
    -- Data fields of an ability that name another tower (Hacker's Hologram Tower,
    -- captured 2026-12-20); a strategy stores them as the tower's number
    ability_tower_keys = { towerToClone = true },
    -- the only abilities the Recorder writes down (others, like Drop The Beat, are skipped)
    recorded_abilities = { ["Hologram Tower"] = true },
    gatling_url = "https://raw.githubusercontent.com/avtryxz/autogutlin/refs/heads/main/autogutlin.lua",
    bind_radius   = 3,   -- studs, horizontal; UNCALIBRATED
    bind_wait     = 3,   -- seconds to wait for a placed tower to show up

    -- The map vote may open a moment after the match loads, and a vote sent before
    -- that is probably ignored. FireServer gives no answer, so the vote is simply
    -- re-sent this many times, this many seconds apart, before moving on. UNCALIBRATED.
    vote_repeats = 6,
    vote_gap     = 2,
    vote = {
        boards   = "Workspace.IntermissionLobby.Boards",
        -- Hardcore has its own vote area (hardcore_maps_probe, 2026-12-20)
        boards_alt = { "Workspace.HardcoreIntermissionLobby.Boards" },
        wait     = 30,  -- seconds to wait for the boards to show their maps
        boards_settle = 5,   -- seconds without a new board before fewer than four are accepted
        y_offset = 3,   -- vote from just above the pad, like a standing player; UNCALIBRATED
        override = true,     -- try the VIP map override first (falls back to voting if refused)
        override_wait = 10,  -- seconds for an overridden map to appear on a board
    },
    -- When the strategy's map is not among the four offered: veto re-rolls them in
    -- the match (captured). "Veto (0/1)" suggests it may only work once per match;
    -- if a veto changes nothing the run stops and says so. leave (back to lobby) is
    -- not captured and stays nil.
    reroll = {
        veto      = true,
        leave     = nil,   -- function() ... end, once captured
        max       = 10,    -- re-rolls before giving up
        veto_wait = 5,     -- seconds for the boards to show new maps after a veto
        leave_retry = 4,   -- seconds before the next way back to the lobby is tried
        veto_settle = 1.5, -- seconds the new maps must stay the same
    },

    -- Tower actions wait until the map is loaded: the vote area
    -- (Workspace.IntermissionLobby, from the user's dump) is gone, or the wave
    -- counter shows a number. Only the vote and Ready run before that.
    intermission = "Workspace.IntermissionLobby",
    intermission_alt = { "Workspace.HardcoreIntermissionLobby" },
    map_load_wait = 180,  -- seconds; after that the run carries on and says so

    step_delay   = 0.5,  -- no longer used between strategy actions (they go back to back)
    retries      = 10,   -- attempts per action before the run stops
    -- Place and Upgrade usually fail for lack of money, which takes a while to
    -- fix itself, so they get more attempts. UNCALIBRATED.
    retries_by_op = { Place = 30, Upgrade = 30, SetOption = 30, Map = 1, VoteMap = 1 },
    -- a Place answered with a text like "You need $250 more to place!" (captured
    -- in Pizza Party) or an Upgrade answered false is retried until it goes
    -- through or this many seconds pass, without using up the retries above
    cash_wait = 600,
    retry_delay  = 1,    -- seconds between attempts; UNCALIBRATED
    -- the player's in-match cash, relative to PlayerGui. cash_probe 2026-12-22,
    -- LEGENDFTW20: text "$600" (the player list showed the same amount).
    cash_label   = "ReactUniversalHotbar.Frame.values.cash.amount",
    start_delay  = 6,    -- seconds after load before a saved "enabled" run starts in the lobby
                         -- (in the match it starts at once: the vote waits for the boards itself)
    menu_key     = Enum.KeyCode.Insert,
}

-- ---------------------------------------------------------------------------
-- environment (never rawget: it skips __index, which is where executor globals live)
-- ---------------------------------------------------------------------------
-- the executor's own global table, or nil. _G is never used: game scripts share it.
local function exec_genv()
    local gg_ok, gg = pcall(function() return getfenv(1)["getgenv"] end)
    if not gg_ok or type(gg) ~= "function" then return nil end
    local env_ok, genv = pcall(gg)
    if env_ok and type(genv) == "table" then return genv end
    return nil
end

local function lookup(name)
    local ok, v = pcall(function() return getfenv(1)[name] end)
    if ok and v ~= nil then return v end
    local genv = exec_genv()
    if genv then
        local hit_ok, hit = pcall(function() return genv[name] end)
        if hit_ok and hit ~= nil then return hit end
    end
    return nil
end

-- marks THIS server (game.JobId) as running Cindral, so the autoexec loader and
-- the teleport queue do not start a second copy here. Keyed by server because some
-- executors keep getgenv() across teleports. Running it by hand still works.
pcall(function()
    local genv = exec_genv()
    if genv then genv.cindral_running = game.JobId end
end)

local function api(name)
    local v = lookup(name)
    return (type(v) == "function") and v or nil
end

local env = {
    writefile    = api("writefile"),
    readfile     = api("readfile"),
    isfile       = api("isfile"),
    listfiles    = api("listfiles"),
    isfolder     = api("isfolder"),
    makefolder   = api("makefolder"),
    delfile      = api("delfile"),
    setclipboard = api("setclipboard"),
    queue_on_teleport = api("queue_on_teleport") or api("queueonteleport")
                        or (function()      -- some executors keep it in their own table
                            for _, t in ipairs({ "syn", "fluxus" }) do
                                local lib = lookup(t)
                                if type(lib) == "table" and type(lib.queue_on_teleport) == "function" then return lib.queue_on_teleport end
                            end
                        end)(),
    hookmetamethod    = api("hookmetamethod"),
    getnamecallmethod = api("getnamecallmethod"),
    checkcaller       = api("checkcaller"),
    newcclosure       = api("newcclosure"),
}

local ui = {}
-- helpers of the Misc/Auto tab features, kept in one table: Luau allows 200 locals
-- in the main chunk and this script is close to that
local misc = {}
-- log files are for finding problems and are off for everybody. On this machine they are
-- switched on by a file in the executor's workspace, which also survives teleports:
--   writefile("cindral_logs_on.txt", "on")
-- They only ever go into the workspace folder; nothing here sends them anywhere.
misc.LOG_SWITCH = "cindral_logs_on.txt"
function misc.logs_on()
    if misc.logs_known == nil then
        local ok, yes = pcall(function() return env.isfile(misc.LOG_SWITCH) end)
        misc.logs_known = ok and yes == true
    end
    return misc.logs_known
end
-- pure: a name to show: no markup, no line breaks, 30 characters at most; nil when empty
function misc.clean_spoof(text)
    if type(text) ~= "string" then return nil end
    local clean = text:gsub("[<>&%c]", ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 30)
    return clean ~= "" and clean or nil
end
function misc.log_file(name, text)
    if misc.logs_on() and env.writefile then pcall(env.writefile, name, text) end
end
local state = { status = "Idle", note = "", selected = nil, enabled = false, restart = false, restart_match = true, modifiers = {},
    progress_mode = "None", progress_on = false, ui_language = "ru",
                editing = nil, pending_delete = nil, pending_at = 0 }

-- ---------------------------------------------------------------------------
-- window icon: the Cindral logo (256x135 PNG, white on transparent) as base64.
-- Roblox shows a local file only through the executor's getcustomasset, so it is
-- written to icon_file and loaded from there; without getcustomasset the window
-- keeps the library's drawn icon.
-- ---------------------------------------------------------------------------
local ICON_FILE = "cindral_icon.png"
local ICON_SIZE = { w = 256, h = 135 }
local ICON_B64 =
    "iVBORw0KGgoAAAANSUhEUgAAAQAAAACHCAYAAAD5sIeyAAAsg0lEQVR42u19ebhcVZXvb59TlZkECIkhCQIBQVAEEUQFBYMtIGKY"..
    "IqgYUFGwn62+1rZ9r7Xbtlufrbbv2d1K+3y2CCQEjCDKJKMIgohMIihIGMIQxgCBhOTeqrPfH2vtr1ZW9t7n1HAr997a+/vqu2NV"..
    "ndpnr/m3fstYa5FWWmkN5srSFqSV1uCuWtqCtMbxMuqr/l7/rw38zv1ef00KIK20+ijMVv1sPEJu1WOkBDYTHrTvPcfGpqYcQFpj"..
    "QPAzJeBFRUGbDmAKgDp/3QbAVAATAUzmr/L1LYAmgGF+vAxgA4D1AJ4DsA7AC/xzbOX8mkUb15oUQFoDLeTamjvhCa3JAGYC2B7A"..
    "KwHMBrADgLkA5vDftgEwgwV9IoAJHV5fAWCIlcFzANYAWA3gMQAPAlgF4AEADwF4yiPwo1YhJAWQ1paKyzMlYL6DOA3ALADzAewC"..
    "YCcArwKwIwv5dizg7Qpz6D2N8ASMyhdUSZg/xUrgTwDuBHAHgPsAPOoJvQ2AxpZWBkkBpNUv654JF9u3ZrGQ7wHgtfxYwJZ9euT1"..
    "rbCsWmhtwLuw6u/WowCg4nv5t0L9PlNhilzPA/gDgBsA/BLArQCeUd6BLfF2kgJIa8zF7M7l9Qn8fAC7A9ibBf3VAHZlJeBbTU9C"..
    "L/cIuS8ZiIBisNi8UmAjz0dEgRilFKyy9HKtZmVwEYAr2WuQ+9ZMCiCtsZqk88Xtk1nY9+PH3izwWwfcc5/FlR5EoYSyUILrUwJG"..
    "ZezhUQwmUurzKRCfJ+JTKPIz5SqUeBLAzwGcCeDXqjLX7Ed4kBRAWr126aezkL8JwBv5+108MbT0DkzA8vri5l4uXVEwEY+izINA"..
    "BENglMJyn7su/v8aAGcAuID/J+tHWTEpgLSqCr1zuRvYPFH3WgAHAjgIwBtA2Xi9GuJgQ1nydoR7I6gMt0481rNQNYVwZXzNNbQq"..
    "AFNAZcCt+Ps88j7SAmcBD8BUUDA6t2A9Ckh+/l8B+EdWCE7xNZICSAtbACaeedz6HMCeAN4O4BAW+Fd6Dv4Qf5UJspjAbQDwLIBH"..
    "ADwB4HGOj1eDym5rQCW4tSzwrj4/1IaVnCgUwAxQFWEWgHmi0rArf55pns/UUArBBBCEMUVhA56FUzguBDgLwP8ElRrzkcoNJAWQ"..
    "ls+11/HnbHbn3wFgISuAXFn3hjjA9cB7rAPwNKgs9gCAPwNYyT8/yQL/fBelxTJLXGXV2YN5FYDXiLzFrgpH0FTlQVvBS7CRsKIQ"..
    "r+tyBY8B+ASAn45USJAUQBL6TB1ot3YDcCiAd7MQzFYCP8zPneARwCEW6pWgmvgfANwrrPv6iqCgTCXlfAk624GSCMX3IfBRzgrh"..
    "IACHAXgrgFeIvw97EIuxqkEs6Sg9AucNfInDAtNraHNSAIOdtZex5QS2dO8EcCSA1wOYpFz6mseNXw9Cwv0RwG0Afs/CvgoEpY3l"..
    "FIwQuNGApTceJeRLdM5iZbAYwBFoVTQaSgn4hDyENUDAY3A5gv8E8JciHLBJAaTVSUwvhX4SKFt/NAv+7ipbr93aJgjpdieA3wG4"..
    "HYR0Wx0Q9nHRMKM8Ep0I3QHACQA+xKGRLzwoa2wqSyoOs4L+HoDTe5kTSApg8IR+IoC3sNAfxkIfWi+wsN/Gjzs4bt+AcGfpWBb0"..
    "bkKnyewR/DV7Uk5w84hw25L8hVQMLiT4KwD/0SslkBTA+D2cGjSzPwv9ImGp9HqO4/WbAFzPQv94ICY2AyLsVZRsjUMkF0qdDMrg"..
    "78TK19fR2K4CcHu8kcOz+3qhBJICGD8r9yTzXgXgGADHgsp1mv/hJQB3A7gRwHXs1j/mUSg1D6otLb/ibYo8wb9waCCz+zYS85d5"..
    "CM4LuIjva9f5gKQA4jHaXFBteuMYcvG3BWXu3wdKVE1TB+g+tvDXgOCnD0Wse5GEvaOzU2P3HwCWsMu+lUgSVi1fhpCLOYCD2Uvr"..
    "ygtICiAuXMeCarCNEsDHlo4/ayBQzmIA7wKBWtx6hgX+aj4wdyuFZlRHWjoQvVcEewM4j/Mtw0LJoo28gBX3vA7gBwBO7VYBJEqw"..
    "sPWfB2paaQhE3GiA4zbEDX8lx/UnA9hX/O9KEKT0KlDn2arAfXd170a67T1floW9DkqkLgRwGYDX8X7X2uAZtB5I9kIQnHl9N8Yp"..
    "KQD/njTYxZohvIFiFLj5TlAPBXAaC79D3d0D4AoAFwO4meN77dYXCtKa1sivYT5TjwM4nBXyAtUX4WtHDpUN3d935BzPnUkBjIwH"..
    "cAILErZgUk+SXWzHLv5posx0H4Afc1LoDhF3yqRgkVz7Lb6cxV8N4ET2zursyWnwURUko0so7sQKoGMDleYCbL7Jw2z5DwXBVreE"..
    "m+/qvgWIIec7oOz8d0Gos68COADAXgC+AOAWYWlq4vnNlLUfVUqgzvfqb4WCDwl/qFogy7szO0wmJg8gYnUbICjsZFAHGkagDz1W"..
    "QnLx/eEAPgNqwFkPYDmAZQCuRavmDD5UKZYfG8bFlfH+nT2BN/M9y7ss/abJQD10/TMQ3FJjwM0Ixfe5eK/JAD7O8fylIFDJB0AE"..
    "mCcD+IWw9LmIMZvJymOsJAbd128oGSwqshDJKtBLqpMweQBdCmMBqp0fqDKuvXajdf1+FqjRw4FGzgUBPe4NxPTJ0o9d4Xdx/y9A"..
    "lOI7q1xAqItQKgVnNO5Hl92BSQFsHnN9WmjYiT1uv8w88f0nON+wEsAnQVn8wsMP10y3aNycszqHdT8D8CkRGpgKbc6uUrBaGIik"..
    "AHoQ+xegGu1RHGNPQAtF1637r2Gie7Crvx8IjbdIWftasvQDEXJezwrA1zWJAJW5qwD8DsSOlKUQoDdW2QL4O9bOrtttTsnwyKo5"..
    "FkcE+ToAHwVBjH8O4POCHCO5+IOzXLz/oKIBC1l7TT1uQDkiJAXQG+s/DILQLlYorQUdegDa4u8FqixsyzfuMo+1Ty7+4OUDngHx"..
    "KEyJ0JHr59VA9GkXinASSQF0bv0bLJhneDb8AAHYaLea0AS13R7M4cSlILYcmQRsJms/0ApgWNz/IsAVKP/mrP8PQPyJXTMGD2oz"..
    "kGHBdvX0n3Hs38Sm5Is5qLPuErXZZdxsO4Ow+QVoFNSq0TAGKq1RV3HaHcBdwshkkelGDjr8HIis9KleJKhrA8ySM8Su1w9Y+Bui"..
    "712ufwJh7F39vRlRKo4jfwoI8/1kpFc/LQz8gNRtBJArKzEsjhvwK3yuesIIlA0I1bUbEJGJJNt+IBKMEwXDrVUAnQLEvrIcBA9u"..
    "CAaYzMM0m4Haba8WN0mW/dJKSwJ5dvYYBp0LcGd2Ahuib4uziaQANidtzAU3fU3E466n/wCO93/NSkDWYG2gN+BYAL8B8F5+XYm+"..
    "ywQG/yVQaSZX2VmTkHppeTyANwWE3noIQNaAGsF6yso0lnIAxjNfvqigCWeDym8LQSSY+4rNbXrILH1jnKxw4+8GkYRcAerEeqGC"..
    "grWBmXFpDW4OoA7iXNwzwhTkzncd1Pp9Ua+nBI2XJOAkdtHngWiadweReezGj1keWqVQxhWBOmzh8ZoeBfHh3w0C8twPSvg9z97A"..
    "sJiYk1Za0nC9WUwEDpX/HB34ZwH8K38/hB6TX2AM1Om3YSHeEa25bduCCBF2ArA9C38WEOIhT5hQBW7pmwu/USRk5vPjL9Tz14AI"..
    "IB5iJfEIiFvwWf75Yc4RpLzA4CqAE8RwltwTJjZZ4L/Owl/rtfCPFQ8gEzF1nTfFxfluyOO2rCB2BoF3FvD3O3h6srOAax7iY5NJ"..
    "vLpH0FeCuPL/DEJ2Pc+C/hx7AUOsNGQicCNr9+QZDGbsvxWo43OeYgayyu3/DqhXJB8pUpfaGIFNSsGRa3XkeduA6qUHgWr5bxFl"..
    "vCJAwWQCY6JzfqwFEWz+CkTscA9b+iTIaVWVt2FQ5WmeKC3DE/N/A8Dn2OCNmLEYa0lAGxj0aBTu3qct9wM14HxYtWWaCOuKCxXu"..
    "BeEFVrCVDw3K6MUQy7TGd/lvKij5t0CAf4wCn/0DgC+DulGbI8n3MJ6RgHoai0PxLQLNXp8u3K/CMwyyBsJpfwVUe30pQOJhU0wb"..
    "rHbo3w0yN6FDkn4ONDCkoejdHRrwdAD/D0QOU0X4TTf7OihQYD0R9+0gbH7dQ8roEIF/BnASgN+qpp2UuOu8Q9IMqDfkQGZzQNDf"..
    "bcTeNdjNfxzAKQCu7CcL9SD2Ajggz1cB/A8xqCETHsFDoCaeVfz/qZQXtmgfAXVSNjwHvikEfwqAb3L+JB8wWLTbq7PZqDTFectB"..
    "sPElHF46urc9hXU3CtRWqMrBShAepW3A2SAqAOd2zQPV76cpENAGAG8DNfHUFdV2Wpvu4TQQDmIuqvHjLwCVQbMB8qSc8B/HOaRh"..
    "IdAAEYR+Fq3elPWsDH6kCENNYJT4elC7+QOd7Gs2wMSfj4CAGLLMl7FXcKua75bW5uFUAWIsnsuHdxgt4JODXg9zHqXBeZdHe4lj"..
    "x9hhmZ4LonRvivzSGhDR6yeFF+qIaN4f4KK0SqFaDhke6HRfswHl/XPrJmzK2X4zaJBjPXXuVepnP1ElRn0P15NxPvpDsT4aG9HO"..
    "AkHSLQi1ehkICXgWx/+ZcPf3AM15tKo1HYGq1dJu9jUb8AN8v3DTHCVYMUCHtBt++7loISBzcYhlSasQCdUbBsz1d2QzXwCRvoI9"..
    "pb/hnMl9gpNCGpv3oVX+yzxlQiuwAg8DuBxdtJoP+lyAJ0Ri8FJQG2/uAV4khbD5mVkEmlLUiHhZ7utSjlVrA6AAjACcfQDAl/j3"..
    "14Ho5r8pwqhhBTirAzhecVX69tYJ+3kAXlRThkYNEtBUmHc2EqsZKP/5SnjPirLfNz2Q4KxLD8NEfhermVeZGNvve2DU+LKTItds"..
    "BH/dy8JNbY7B0mUnCrIJ6hE5HdQxei6fryZb942eQR8FKPm8h4cdyAYSi+dhlNGCS6670dDyqqf76JhqraBYluUp43kutkD2uJNr"..
    "MH0AKu0L6mW3kfFULob9JYdamYJglwmmiSjTWAMXKihdE3ld2wEa1XcdT4OSpFY08eSiMc3Xh7IEm9J/Wc/ruhLgTaxcuiqp1nrs"..
    "FkorOxsEfNhGNNHEEEsm0jdvIgdE/q0AcKPY8PmsUV8EZf0fVc91JCFnCNYVKyjB9xI3DJEbNxQ53Lr/P1PXK/duA3slT6lDUxXp"..
    "lSvUYw5qiJqDTZlnjcdio8Rrccr9ZQCnihg3VwkrHQYsVTFxmddU9eey1zBCOGyXr4s2oN020LdSE+fNl1OZBWKOtp7BoT6F8yPF"..
    "Z7FFFICP/vpYTnrsCerU62fD0U0gAI+7pn8DESkUICjvJaDuquf5/2dwgmqFUghNEB77tC0QvrwEQoX9loXnyoD1sZFRYwtBFOdv"..
    "BbVQTxsh7yqP9D04+urLBMLyFN7/DWq+oa/ctYHdZQmXtR6lD8XZ4Dy4qaD6+tWgKbrLQF2jwyVDOEKz+QoPWYfmi5D/8yIbnBtA"..
    "Y8Ce8Higsj14MV/ncMmcgJxfa0VPwiprbaePXHz/ZmvtT621Q3bz1eBHU33fzaOhvh/m9zqBr8dYa3ex1q4Tfy/4f84S132gtfZf"..
    "+PuMnwdr7bbW2qfVNctrLyp+nkI83O/cagZ+p9cPrbWT1PUZ8X0mPs87rbVXeV5DXo/vs+hr9H3mpudz6Oe5n939+C9xVurW2t/b"..
    "/q0nrLWz+P0/brfsesZa+2XeB999zKy1v+H/HfLcF/dw8vVtjwx29Kh1AXBogvqavwoabJkJgIJRZSEdg8dmoJmAa2o97lAhtOIq"..
    "tjbu2o5ht7eh4qTjOTP7AP98karZDoPah7dTTMGxWe5l8aqt+HmlpXHveQpf08eUS5txyLKRPZlvYdNORxu4ByZg5Wzkc8ViXd9n"..
    "zkSW2nlUbwMxJg+XTL8ti9lR8juHrf8ux+ETeV+KwBBOBFrD20neoiQhOhPAF0Gl01OFHDhPdR9Qt6pVnaUhuVvW65JOu2GDu+gb"..
    "2aUzwv2sq4NnKrxnLFttIqOSpEL5Hif1HEHniSrmdl8ng1iEDAhDfasiYjAghJaNxO4xYIZpsxnGBMKqXJCSfhREZtoUbnPOwv8a"..
    "0Iy5DwvGY+OpzSMi+KEDH1MeIYXn8hr3cOnLGZmTxOvVVI3bRIBEeeDvmednw8K/HsA5/PP+AN4gzmbN83xJOqMfeeBvNXX9mXht"..
    "CYKqizzRRzhELsRrAlT7z1X231f6y0CtxL/rxVSgTnIALpGxEMCPOaYaUvEcAqSaNvA3UzHeNJ5YzGnRNQD+i383BEJS7espp7h5"..
    "AM/yc59Q9dYmJw0PwqaDPEzAits2kllGWRoT8RysxyIdAUIqyhryngCu4iSfG2jqs4xFZPSUrUCHhoASNAECl5yt/wZ+znbsVfm4"..
    "E6om3mwFT8vV0i8XHt5HhGdai5RdTRu5Dz2nDxU8J7dvpwG4QOScJoH6BFBSIXFruUj+NfqpAHLRSvtzdq+HFauuti4ND43WSKzz"..
    "WZgdaeIHVCeVFLyHuHwCDl3mAvh74f4v5tdpREpcOuveyWpU2H+5lzPVYXgFaKLRHOH2+qonEpGHHrAzlXk5rofiJ+I57+KqUNOT"..
    "4Q4lEW1FZeVz4b/P3+8hzsJEjBxjVRm2QyrVnflaXCj0DlCTVBHxjl1S9QVWAD3DVNTaBDfsxsI2RWhbGwCBuPFbz3OmfUNJqakb"..
    "UMf/FVZxGz5wUC2TboN/DUJkfY0t/RJxE+sg7n9EJrXI393Gn8t4yk2aYCQTruweIBRdO9bvJTXM9AwAu7DCq0fmEzr+xFUAHvMo"..
    "BuvxTOAZYbY9gF1LcjPOMt3IIYBzaz8YyPbr/ewFMvVmzvxbEFT5RS5doqSCEMov+LxXd68nC8bpoiTMMx5jWrD7j0BJT+5rxlWs"..
    "x3vZTl1rA002kctS26n6r/7ATRGf/jOo4WFVH7wAh7A6nA+rTuC5w/VOjvFdR+BPxYa+jWPqpgeIoV3cuwG8scMbsSMnct6iElMm"..
    "kmD7A3+/gePIY4QHFlI8bpbcZ9gir+1if78PYmFuloB/AKJPcwpkb95XG7FwTgHfB+CvAgKFiJKSQrpSnM+zQSi8RqDHw1ZESloP"..
    "uMyR1B4CYvDZqmI4+AjnKAx7n0cEcmO+5OyPeo2srbXh+n+BM5Xa4lh1I8EH7WgA16rsf68ZVqwCUxiRCbeBGzBPtGX+lC3EJP75"..
    "JI9bF7Ic5wkvqNHGdddATRzfZgVQeDK/8r3cVJhrRQ/+PweEQQvMMFc9rlEejakAyJIYj9msdHQeQB/UOnsZFwuleoIgtswD3pQL"..
    "UZaCBq6gR3DfNRh5WPEKPjeLPPMljaru5OyduP06lj3WhqdCZpVn8EdOqvYUUl2r6PrvDuBvS2JJGat8iQ/sJL7xveaCawbKP3uJ"..
    "Vsrck3ArVBx7LlqorW1BQ0IR4GmXAJeN4rlVP5sEqmQcRpWV29x+X86uH1ix7uE5NHqaTI0F8RohgKgA0fZ95iMEiKYWuScZJ7ie"..
    "4z2c6FEcvoSeC2su8IxVaxffL+9HTd33XsOinVczt0K50vVFLBfX9sGAcfElmlfwuav1cqR8reKH/BzHO6EDYMShe4zdxUw0PZgR"..
    "bsJwB+YYsUF5pJW1DuB2UDnFJQ6P5HhOs7BY5frVWbmtVCjIqvG8O4xHRcqAOsu+VHx/amCEmW+PzwnkJ9pNcC2pkJl3kOVzhUJY"..
    "yMajGRh9JcuGV3NYlXdIxCLDHue1NtT0qFwZBKtwF7Eyqa5CuWTnAaAyY6wi0BSK3FUn9la1/5ACdgZnuXr/EVcAzrosYDeu8EzU"..
    "8d3IczhhJTWV7UN/umylNAGabnnNy8ToJahEVVnt/odK8bRzrQXnAA7zVBKsp+njPlBDDUClzQMVyMdXNqyB+OWu7OLQOOW2NwhS"..
    "bAP5Bune3gaCMDv3/xR1NmJK5Mw2y3EIeGcu3p/KGfbDQbMhZ4qhMmVlagQShdaTm5ipPLEYMOpM8T/HCPh2rURxXMNJ1ayfCsAd"..
    "ws/xZjYCtX4oYMoP+8z86jblYBDSrOkpCxnlFm4AcCFaJA178fMLj+cgD7kjYbikQ8FyVuM4tacxPMGFnDQCCBBU8yT/NAmHVMT1"..
    "Ll3GJcqripXjlgprvwDAeyLnTCq5xwWxRaNL+q05AP4biFZrAdD3NmPjUeQZJ8KvRYsVaHEgP+ZTgGeOFC9FrUSoduMDYCMunKz3"..
    "XwUaotFP1le34R9Qh8oGNKphi7pS4QZkoirmwl8AYF2HsZhzqY+L1LFl8q/J72c4EXe86rwzAUs81GUPvturKcqrCoFi3NSkH4t7"..
    "sIgTlrFwzF3vClCNO++w/dl5K0eDGsB2EPvR8MyIQAngxlZoUy48cxF8YZzDaFzICWeAsDS7VdibGqih6PKRcP9jUGD3AT4rBhSE"..
    "4hvpbv9bnxl0JD3VUR4stQ1c75lCOCYFMtwajOJi3HM69HByAaHe3+NtGI+iuIHdasth2EwVT9tAOe1KoYg7SX651z8ENIxV96fL"..
    "++7OxuWgEpcTtsUVDZDcU3QBTf8CC9kOoj07U9DfzFM69AGQ4MFCWE/yL4+MezfKMzlH/O5DKmEZKjcDhLtZ6wm/RswDcNZ/Z3aj"..
    "ihKAhtNUt7EHkPXR+rv3eg8LRyPCpCLdzcvEc49Aq74dmi5cCOKQ27vEYS8RbnleQlx6toCLfjhisQphiQHqi0AP7sVJqhQVm6e4"..
    "VFzLfiCMRAzc4/AEt/Kjkz114dA/gCpPTZX91x5W0SV6E22Sh7h9ux6tnpOdRO2/jEylKZKqdqRYZ0Lux2c4Th32YOKNR7DOFMqg"..
    "gf5SO50Ywdvr67yINeokzgWcUsHtc89dqpJN7Xoq26gmJUT28xnRS38IJ+OKQEelFNKVoFq6Ee6v7eBad0CLoCKWwc85L3Kt2JeT"..
    "heXLA6hBmTfo5Ny413e8e8MePIWuwQPEUfB8pMvPRiy+LCfPBY2XiyUu3e/PEq93tAiNah5PxChE5e0jaVRrAeu/k+iIy0u68+qg"..
    "5poVvepQatP67wWiWC481t94cPvLRfJvvqBtMhHrWuNDs6LDWCwX3sackj4DqageF8k/RCyYUV5Dp/ViI6zq0XzAGxGlI2vUL/Jz"..
    "t+YMN0rapmsib9DOnkqmn/kcdjZLFKpjJv4ie6kvesBetkJ+wIVU09njnRFhkS5EbuQS8fvjAm3ZvpzO2UIZFP1QAE67nc5aqlnB"..
    "/c9AiLrVfbT+cpNOEgm8WmBT3Sb+nrWqO0BH8U0cLsn+53wTH+si+WfZ+ltP7V4riwIt2OeeoN6GMqy8E6iz2+ifj93T93u8Kp9S"..
    "df3pzuP4CxDashG5XpcYu5L3NGtTATjl/x3EAUrOgN0PgiM/0SOOyYWcG4mFje5vV7BsuHt5QIDzL1NhynMsVyNKplrzuH7T1c2v"..
    "EgOt7gPLsNxYd9i2Uu6/9YQB8jqXCdcrF+5/FsGJ58KNMx0m1ApQSWqheE0TaN6pca7hJv7dyQJRWeY1PAgCmkzscL6Bu9b9RaIy"..
    "lFNx13oLgDvE35dUQDhmCqhk2rzGIVb87ymB37p7+FUW/smCa7ETBuFMQcarGCh5bj4oZgHUSyojl6FFaNIcAYLczQTWfbj9Of6r"..
    "coDcB1sEoj1+oc/u/2EeTWwD5ZQNaJXUGqBOwFCiSnoOOcfV13k65NoRqiUBPAVUDR/sFjdYGR9bkWzEhW6vRatxqNN1okDk5R48"..
    "hbyOpeKs7M4hFUoSnDVQW/YVbe6puye6HwIBKK27r27C88voHoK+QyRs1KCke8VnnCEUR4wZy3lV3xI9K+iXBwCOq2QrqalQgtmL"..
    "N/kydl1qKvNaqAYT42ERRsAaNwWby0ugJpqNgknFBlhpdQx/HbuCTgMvLunLl+7YTzqMq52ymag8lRCtVh2EMXC99LuxUJdVYow4"..
    "ZFdw5ngNv2+uDlLu6YvIFJT2RA95h6/y8wKo9GZEqXJSRMlJb+VCMSyk0abiPw2EpmyWMOi6ffsKn5v14l4XkRZuH+rPofZORYtq"..
    "LgtURWTD2Eb+3ULRiBYDf2V8nSdyiJp7SEd9oYMOezJx36dyePhdQYhrY1WAdmJwyRWw2whb/ssBfIMvfi5rYhPB7htPJtZxGR4d"..
    "0cYSjNMQiUPbITrtEA8mXlsvd1ivY48DLNB5hVyMpEfbHsBfo7fkH9ZjhXO+H4+JA7c4QhdmlIVb3kHyz927T1WADcuk3SJ+oMeD"..
    "P2PMvQ205iE65ViF67LgUOWzPbzW9ex9rNXnuOa5YQ8roapSA82UhioiU2VsCadcjOf9a+K1jxNZ6lrAojprsxo0+sspqyM5dChr"..
    "GqqBBoZ0OoDBXceHVcecTzCMiIvdWhfo9tO5jUx5TDbARoNA85AG+GQR1J/8+zLxnody+NHwfEatOG4SvHZFm8r0UHbDG2rYSMyQ"..
    "NTxtzO1Qgek9NCVhQg1ETHIPWmQqh6uwJDabITTUpQqNnhEIyCkgMNkJoIrSZjmsmif7ezOAPwF4tciumojLYjwHI0acaSPYZxNA"..
    "ZuUcT90kDsOSEmIHCcO8mF0fV045OcK9B88Ahk4otZyymYcW8KMWuNlW4MUvFn+7lxNB23nouGIzAmLcgu1M2rEBBZSDUH/XiPc/"..
    "WZ0jE2HWObcLzMgbAoi9GNlHXmHcWczw+GjWYpYcAjPijNUM1cNhIgNwYjkUU/I7K8hRz2fjsy5kwDLPE9eziyVJQKvOqut2HJiN"..
    "HO7zRQZ3X37oEcrW425aYakaIBqtg0vGWskZ7hd3WIpxr/1edlubAUsss7MXinq6KwWdJzLfRYUpPmXzCUNKpIxw0yicx48FTdls"..
    "Tsha1XKr8yk1/nzdlLfWezwH08Z5DLE4x6DuVcPjQpybC0Re50MRqC/aqISUUak3BUT5y2z518W811qA1OEKUInsPzmpA0WrZALI"..
    "wJBLF/IATAkay73XRsWFfoKgWs4DB9lZqjtBUMw6a+BjBZ9+Hnh/5zlcCkLkdeL+N0U9vVGSGHPvea7H8/lHrlYcIP4vxCKcVWT+"..
    "rdIEE7uHw9gUb/BuEMpxKDADUCbUfsHeQ7t76l7rEk7qOQq4rOIQVhNou67SIFT2mlbsy0QQae6TaPX97yU4DhoV5xtUmUFgVR7L"..
    "JZFPYw8kF8nOtiYD1fjrPjyZ5qktPFnlGnFtc6y1L7Xx3C+KzzTFWvtQG889kie35B1OTTqsjff6LU+IkZNj3OtsZa39mrX2cTs6"..
    "1k18nTVr7YQ2J/68S52xqg8jpiC9fxScydg6VNzD7/fxfR/iKV3gSUym08lAjmDjDnZfZoHwAa/j5NkUoVkKzxBJ7Qno/8kDcaav"..
    "DDdBWZuZIOhpM8J3Lzu/JEpte7R6spsBTetcqBfU/3aypvG1D6kEne7fn8KlP40Qcz+/CODzAL4OIgTZl+9DXexD4bFsoc5GXTkI"..
    "/U2/jvO4LhDvN4fPyV3qnmj6rxp7U1d36P5LL2cZqKX7aBCJ69bKy8g8pWfraRYq68grC6Oseg/Xw3GD8OCe5opHIT534fFAsop5"..
    "DR8NnSsd/i/2rupVWZWMtbYskWVG0Vz3Truisi7yE6bPz6syhHU0rWykcOoVeitG88pGqoe/l/ejTAHommpoOk/oBuVsda26sAao"..
    "gaiIvJbxoOSM2tyyOA8e7vu8jec2eyS4VZRDFUSc8fSgjyTXYqz6U6hrshVmJdoeCm4WyXmEqlTD/Lup7M1UTW63u09Nz/j6fqy2"..
    "kapVFQA6GB82E0QP9nbhyg5zUvGD7PKOBU2e1pb1frq5Bl25mA0qbz8DKnXbUXCdW3aTeqAATKCf4CzebL1+iRaCrznoNyCtnikX"..
    "48lFOcHfjvMmdc5VrBolSmrMKwANWmiAADpncGJrSHGzW1A56zbRR5AUQFq9zBFJwZ/FHug00Ei4e3uQTxpXq9ajwQjOlfo6gL9R"..
    "lQTZ5voTFv68j7wBaY3/JZPVTVDe6RC0iDtuSYI/Mh5AJuiyl4KaQRoqQSNLFgeCugazFPun1SPBl4NE5oOAXq8ANSpdv4Uz8uNa"..
    "AWRiAMN5oAabhifL7pp1fg4icKgrNFtaaXVj8QHKNS0GQa6vRGsgimmz4SiFAG0K/zQQfv0dguXEB5AAiL4JKfOaVpclVVnq2gfA"..
    "R0BJvuUgHkUt+Oms9dgDcJZ9Klv1QyJ8fC5H8ACID21jyr6m1cF50zmjd4K63CaC2qd/klz9/ngAUgufw8K/0cNvpqGsV4jmmxT7"..
    "p9Wum+9CyxNADMkTQI1qZydXv78KwGni74AYVoaF8NsIvfGV6O/EoLTGj5u/HYCPgcrLa0A04Ms99f7kVY5wCOAQfh8DTZ5plEwL"..
    "dopgHbv/jyT3P6023PzXAPhLEJ/CgwD+FZRsHu29EePSA3CEiPuAyBUbJcNC5e9XoTXgIq20fH0STVEtWgTg06BhL79hy3+ZR/CT"..
    "8PdJARhBMfQ9tFhfqxA4ZiA+vqYgJ0grxfZaiOeD+kM+ASJ7vQTE/XddAOiTVh8VgHPNPgNipmmUMNTqUt/aisMU0xoca+/Ymg4G"..
    "JfUcDfkPQfMl7hmF7egDqQCcpt4JwN+JG2dKOOhsBzTjaY2/lQsyFifEO4JmB54OokpfC4KQnwEaFiK5HJPHOAo8AAuavT49MkQj"..
    "Rra4VdrmgbL0vjh9EogW+0OgYRcGhA35NIh1+Xkl+MnijwIF4NB+rwaNYC4q0hZphTAbLeqqVAUYHBcfoETeIhAt9q78u+sA/DsI"..
    "RDaUBH/0K4CPisRfFuH7DymAnUDdWatSODAuhV67+AvY2r8f1PwFEF7kHAA/APFB6NFySfBHmQJwN3UagOM9MwRMm6OcDkCLCjq1"..
    "AY8/oZ8F6gd5Lyh778K+RwGcCUruPaBeo0hnYfQqABfDvRHEPlt0aL2dt3AkaJBEcv/HvnvvhH4yCAp+PGgoyDzxnKtBjFAXg9B7"..
    "kjQmWfwx4gGAbzBYU9dL5qbF2HjfA6rvrk79AGNa6CcBeAuIjvsdAPYQz3kC1Bm6DESLLc9Yke752FIAVsxhQ4XJtLE1DJoa83kA"..
    "n0wQzjEn9FM4hDuSY/vXqOfdDmrKOZeVANRsiOTmj7FeAEmbdDOHAc0K4J8YIMjFjAeCpsJmqcaL0YTKK9T9mMHe37v5667qeWtA"..
    "aL2zQNOThzxuflpj3AOog5KA6CL2l9WECQD+A8BBfeCzT6s8iVcowZ/D9+YoEEJvR2w+LepmtIg3VqVs/vgHAnU6OMF4xjM32ZX8"..
    "BoD/nliB+95XrzP3ACHxFrJr/2ZQNl+vxwH8DATY+Q02n36c3PxxpgCsmKLyYhdwXuM5iMMg9NcjAL7FXkEjhQMjZuWbam+nAXg9"..
    "C/1CAPtxjK/Xy+zaL2NX/1kl+CmpNyBlwEfYahdtjDjShCBWUYg3QL3dWwP4+zE0620swG8Lj3DuCMrcH8qu/a6BGfVgC78ChNK7"..
    "Twm9TYI/eGXAX4PYVm1AoMu8AxsYmNgE8EUQffOn2eKkkKB9gbdiz5wwT2cr/3YW+teD+BshqjJ1cT/+xDH9zwDcpGbOmyT0g8kI"..
    "5KzJLgB+DwJ9+AZ2og2vQMOH3UG8BcDHAdyqEkpJEYQTd3JNBTEuHQTgbaCxbPPU3mscx6Mgko0VIO78lxUzT5HCskQJ5pTA+WLg"..
    "Rx6ZW246CAnc9KCNAP43gK8BeEHMkx+0+QFGPXyCOB3A6zg0ewuIpWmB+p8hft4k8bunAVwFQmRew/uswTpJ6JMC2GzE95s4FPBZ"..
    "cVPiDejnWE+JsCks3ErOD5yDVgIy90wYGo/CHuqGmwVC3O0P4K0gcNZ89T8N9qhyUGLVrUdAjMyX8D18KpDFT95WUgBRItD/A+BT"..
    "atin8ZQKTQWosE9ZFGLEGAD8GdQ5towPsSaYaI4hliGjYmoptHpNAPVe7McW/g2gduxZAYE3IG58+br3soW/lIX+OU/OJ4VYaVVS"..
    "AJk4ZNfxwXSkILbE9UeboCEjklnuoL4AykgvA5Wl1illkAkLtqUmDpmIVYenFAdRktsewKtAo6v3Y0v/SuW6Q9XvMxXPW87TXM6W"..
    "/maBzIO4V8nSp9URLbgTsgWgJo/tVT5Au/iI5AlQIX8gD6s86A+xEvoFgBsBPBzwWIxCGhYeT8G2iWHQrrr2fmJZ8okgbvv5bM33"..
    "BvBaUDluLv8dHtRdIUhU6gqK/SxoyOpVbO3vVJ8pufdp9XQugFMC+7BFno/WRCAT4AJst3Mw1EdgRXbarRdBPQU3gqoHfwQh1tZ2"..
    "Ybm7mVs4AYRr2J4t+E4AdgZVUXYFZeVnBJ5bKJfcCO9GrvvYC7qMFfFTHuWXLH1aI6IAXFZ+mD2B5ZyUaiIOEOo2RJBw4qagJcs9"..
    "LvIT7CWs5BzCKlC562lWDC/z9a8T46QRSYDWQSi5qeyuTwUwE4SZn81KcA5/nclx+rYln6Xp4VYwHgUHUOv0LSAGnV8B+AMrXZ0P"..
    "KZAGrqbVBwVgRWVgKigxeCpaZafMk+gqi/mrKg1dQdAxfz3yfk0WnHUANojHOuW6OyU3kR+TQPiHKfy11obXUpQoQJ/AP8mu/M0s"..
    "9Ldj0wRecu3TGhXTgWUr7yIA/wRgL7TAPZnKD7Qj/AjE2LEqgg3kD0wbSgltzDkoSngRfeGET3k8BuAuDmWu569rIu26ycqnNSoU"..
    "AISQD7Ol/Ciow29nVdbLVG7AVHT5bQXBaue1rCeksIHXMgGFk0fyBPK1ap5rW8cx/F0AbmNhv8uTs8jUcMwk8GmNSgUATxPP1gDe"..
    "x2HBvio+L5Q1jvUUhJCDIRiyCWT2Y4hFrRgyz/N9wCUpmFnAsjc4/3A3gDvYlb8TLVLMJPBpjRsFoBOETim8FcQFf6TwCnSJSza0"..
    "aPhrTLA7SSCG+hf0z4UKIWQY4VvrQECl+0GViDuEsL8cmZSTBD6tcaMAYiOep4EaVN7FSuHV2BSqKptVTACEZCuU7mKKQgu3z7Mo"..
    "S/C9DKoyPMjCfQ8/7gVVGhol1j2NuUpr3CsAX7ZaZtnroBLiPiCewX0A7Aaqneclr1dEXHR4lETWJpFJwfH40/x4gGP2R0ClxYdB"..
    "ZbkNJdx6SAm7tJIC2NwrcGxA1tPZtjMILLMLiLxiB7Rq7dNBScaJaJ+U1LLlHmJXfS0IWvwsKAO/mq33YwIvsEbBaEOCbpRlT8Ke"..
    "VlIAqM5Ciwrtp1NAE2ZmgOrwriZfZ5c99+QQGqLe/xIIMbieHxtLhFsrLeOx6DbggaSVVlIAXXLRG0+mfaTGVcNTCkRy3dNKCmD0"..
    "9cujQ2JSG+g2TAKeVlpjQAGklVZafYjJ00orrQFd/x/2cu939XLEJgAAAABJRU5ErkJggg=="

-- pure: standard base64 (with or without padding) -> bytes
local function base64_decode(data)
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local index = {}
    for i = 1, #alphabet do index[alphabet:sub(i, i)] = i - 1 end
    data = data:gsub("[^%w%+/=]", "")
    local out, bits, nbits = {}, 0, 0
    for i = 1, #data do
        local c = data:sub(i, i)
        if c == "=" then break end
        local v = index[c]
        if v then
            bits = bits * 64 + v
            nbits = nbits + 6
            if nbits >= 8 then
                nbits = nbits - 8
                local byte = math.floor(bits / 2 ^ nbits)
                out[#out + 1] = string.char(byte)
                bits = bits - byte * 2 ^ nbits
            end
        end
    end
    return table.concat(out)
end

-- asset string for the window icon, or nil (then the drawn icon is used)
-- an image embedded as base64: written to `file` and loaded through the executor's
-- getcustomasset. Returns the asset string, or nil (then no image is shown).
local function load_embedded(file, b64)
    local gca = lookup("getcustomasset") or lookup("getsynasset")
    local wf = lookup("writefile")
    if type(gca) ~= "function" or type(wf) ~= "function" then return nil end
    local ok = pcall(wf, file, base64_decode(b64))
    if not ok then return nil end
    local a_ok, asset = pcall(gca, file)
    if a_ok and type(asset) == "string" and asset ~= "" then return asset end
    return nil
end

local function load_icon() return load_embedded(ICON_FILE, ICON_B64) end

-- Profile tab stat icons, 64x64 PNGs, shown 18 px after each name.
local STAT_ICONS = {
    -- Socials icons, from the images the user sent (64x64, rounded corners)
    discord = { file = "cindral_discord.png", b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAKQ0lEQVR4Xu1aa4yUVxl+zvkuc93ZCzUEKd1FKBRYFqggIC0VlHIp"..
    "UlNaLVESif2h9VdN+qfGXyb6z/jHyw+j/iCpsbZaiYSYWlKqhFCI2FAuXS+0IFq2wLK3mfnmO+eY95z5Zmd3Z+Y7swtSdnmSySYz"..
    "5zvf+z7v5bzve5bteWYATUA1sfZ2gtm+3LVYeKcoXY1qmRuSwWMIuBOVH4+GOtTzgOmgeC2PmOANtTxguilfi4gKxhMwnZWPMEbH"..
    "uBww7VFNwEyw/gQviAiYScqPIeFuCEz7II8BETAT3b8SBnc9IM5FpjtuGQGMAQ4HOKcYY/btGVBey8A503vQXrcKNt2gNUhZklVI"..
    "hmIRCEIFzhQyaQkhGJjDwFR9hVQ5GwlF5AkMDTNIBfguh+/Td0onLCmtRYrFTSGAFJeSYSQPhKFAOg10dUo8sIhj0UIXCzsd7H8p"..
    "j6NvuWhJM5RCQClVUZgsTB/XBYZHGNavEfjyUz7+9Z7E+d4SzvZKXLrMMDTI4LocyYQhQ9wEIqZMAFl8cEghmRZY+oDE6pUuVnZ7"..
    "mDfPgcO8ikPv3iVw7ESAUHAkUwq+R8rQGaRQEgylElAo0HKJ3Z/3MHdOCnPnAA+tk5BK4P2LIU6dDnDiVAm9/2QYHnaQTTNN5FTA"..
    "9jwzMOkdGGMISgI7HpXY9HACXfeSwvQxiFzVWFjizLt5pJMMuZwH3+OGACgIIVEMJG7cAEaKAssW+VDKq3gIedgoQly4WMThPwc4"..
    "+EdH7zMVEibtAZScBoaAzZ9R2LenBYCrBaaY5WWXHis4x9JFmbrGyqSBjrbRn6OwqBzYlb1ddM1zsW9PEgMDN/D6ERe5LJt0OEzq"..
    "FCDhgpCjoyPE3i8mIKWrBYgyf72sTR5BBJEytT70W70EV703vUtKB1/5UhLtHSFKIZ/0STE5AjgwXBB4cidHR2tCG4k8Ig7kEZF3"..
    "RBau/ku/jfWa2ojeNasthd07OYYLUh+Zk4GF2GNBAhcLDAs7BbZsoljlIEL+39D1hWLYuimNBV0C+QKblBc0LToRTYnv8R0ufD+h"..
    "XXly3E8d9G7f9/H4dgelINSyNYumCCDrF4pMn/Eb1pL12W2xfgTyPCJhw9okurqElq3ZqrEpAojhYiDwuY0ufO/2Wp9ABtde4Hn4"..
    "7EZHH6XNeoE1AfSyUsjQ3qHw0Dpz1jfL9q1AJMPD6xLo6JBaxmbksieAk/sDq7oV2ts8fWTFvYiONDqy6NNMwUZro+fi6n6SgWRp"..
    "b0tgRTcVUtR/2FNtTYCBwNrVVDs5sWMUUoIyNdXsUUdnQ4JOquVOkp412T5GIf07w7rVjq4445ZXw6oSJIHCEOjoUFi62Jz7jaxv"..
    "lAhxtjfA6TMCngesXuXg3jkpkzjrWMg8J/Hv/xRw4pRAEAA9S10svp/yTf1iJ9pv2WIf97SP6D7BcUabrUawJqAYAMuXAa0tTsVK"..
    "tWCUKGH/r4fxmwOAkmb9i6/k8ew+gUc2ZGuSECl/+C9D+MkvBQrDZE3yogBP7Mpj71Mtuj+oRR59R8/nWjzM7+Q4eYpacAvPAexC"..
    "gAwWCoX7F1DEcB1ztUDxSsIcPZ7Hr14GsikPuRagLUedURI/+oXAxcv5isARIre/eKmAn/5cANJDa44h18KQTjt48WVH76njvU4L"..
    "bMKEaxmFULH5KYJVDqC9uac0uxRr9XKMsY7A60ckfN8B4zQIIfKAhC+RH3Fw5GhJd4DVJEYx/saxUK9JetQhQn84FJK+g9feJM1F"..
    "rGIL5jNwS/e39gCa8KSTCnNnm4ipF8P0vZASfdcZHJeNsRYpTHH5wRVD30QSzW+OY6ZAEfRzHLh2jTyvvmUjmebO9pFJM02eDWI9"..
    "QCslgNYs0NbWeLnO/IwhlVKVcIigixbJkMmabyZGkUImIyApSVZJHhU7ZACaP8SdCK2tDNmsnPD+eoglgCCFQksLkEqZ5Y2zuIM1"..
    "PTTdkXAc0/3pDk8LL7FmZb0w4vjUKkqYQq+NOkc9JisorFpBXkPDj9qqRDKlkkwb66Z6ACWebMpYppEFTDZm2LEliZU9Ifo+NMUT"..
    "zQqvXBfYtiXEqh5TQle3vdFZ/2BPBtu3hHrtUME8+8GHwIPLS3hsS/kIbWAyk0wZMmmuZ5RxhRrB6hikOEwmTeSSARolQRIilUri"..
    "hW8xHDhYwNvnaNjJ8enVHFs358CUV3MDQx7H17+awyc6h3H0uNDzw+4lEl/YnkUqRc1X487TEMCRSCsIy3LIigDNlEdqk5QNGCiH"..
    "BwmSSSXw9O4EngZlI+P2cTAW87B1cyu2bqasTy9zDPEWpXcEz6H12l/jXmlPQL3UVQtRYWKEJgVM6NhMe3TO0e47+lw0NbIFU0of"..
    "nzaw8gDdCZaotKRpp822RuFqwW3iMcJ4oqytX64IA8FtxbQjgHYLArIKgySPNsapA3JdmtEZbiuVW5m7OCJIWW27sgH1bRNdJ+lQ"..
    "MuFQD5GXlQIqmBoKOUp2nD1pU88FrvQpjOQDfbSRUuNPg6h4Od87iGefv47fHRzEwGAAzsWYYWgUDnpCXPWJ9tP1f/no5FzixkCA"..
    "3x4cxDef78e5dwcrz1eDnqW9qGDK54v47xVzyxRXMxCsLkZIKLq5mTsnxNf2euhekjY9Qbn2j6xKLwxKIU7+rYhX/hDg2lWF5Usd"..
    "dC9xML/Lwex7XGQyrNyvl5NqBaZ7GxoW6Lsq8I8LAqfPhHj7jMCsWcATjyXxyZ4EfN8d876oUiSvO312GD/bH+LSZQcJL75osiZA"..
    "L6RxWBFQXGLbZoUndyXQ3kpnoyl5JyYqgaNvjeD7P5DgDt3nKeSyCrlWoDWn9A0RXY8RSqHCyAhD/5BC/w2FwSGGYp5KX4kXngPW"..
    "r6HycdSldZhUJdX+GwW89PsRHDpM3ZKn36Us7w2tkmDktlQLSOXgwCGF4yfz2LmtiEcfSepzvzreqQrzPIbzf5f66iqboXkCx8Ag"..
    "cL3flMk6ZMrxTrmFSmjmKN0LuA6QygFDIxzneyXWr+H6QjW6D4jyAoXka28U8Oohgb4+F9kM19k/bopUDasQGA8SJCgx5IsS931c"..
    "YtMjHBvX+/jYLL/SYb9zbgjf+V6IVMIl5654UeRNNVEmpJIPQO8o4bvf9rBscbmJgETf1SLePBrgT0ckLl4m7+JI+Pbl75QJiJQg"..
    "q9GgpBBItLcLrFgGrFvt4r55DD/8cYgL77lIJpuzSDUoGeaLDPM7Qzz3DRfvXwSOnQjx13cY+vtJaYakT95kN/2phUl5wBgGy1mb"..
    "rrjzeZrhKaRTSpex5Mo2mbgR9DhOAK6jkM8DQjGkEnS1bpSe6v7WOaAeSAD9Hx1MoUV7KfXipPzkrVIN2p+IlJIjnTahRNfhzcR5"..
    "I0yZgAg6p5UzLxUuU7XMeBJoz5ul9Jgwa0jPDMBdAqz61OmL23Gz/9HC3RAo28Oyy59W0DpXe8BMIqGi690QGOfUM8ELxuhYywOm"..
    "MwkTdKtXCkcL7UarH33UNWpcDqj74B2EhjrYNEPVG9wpHmFtuP8B5+0NR7XLwKkAAAAASUVORK5CYII=" },
    youtube = { file = "cindral_youtube.png", b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAHYklEQVR4Xu1bTWwTVxD+3nptJ07sJOQfWoJUJJCoVA5IVaPyIxCi"..
    "qEBpb5UqBE0khNReUGkv7R31wKlV1QtXLqCC2gMItSr9Q1SiqUQPFRUHEITSkBic2PHP/lQz+9ZaO7b3re2Exu4nLWs7+zPzvZl5"..
    "M28e4v6LmxAAdoBrnyWE6st1hQtXi9JeeGWuSYbuo53Pn1cFSIeqJOi2XVHHVlC8kkUsIUKrMIatpnwlIoooJ6CVlXdRoqNfDGh5"..
    "eC2gHUZ/iRXoMga2k/JeEoRuVZ4F2ga6EMpJU0uC8oB2NP+iG1TKA9oKbhBsWzQ3D/DEk5LIUm+c8XhniZ820WtVqsHK0DTwQcLQ"..
    "YVnOYdugsMKhxT1IfNLAKzhdI5/MZHlJcj/T2XNwwHYPejdfJwBbvrsOVCuGqkMKYM2ngHwBCIUgwuHigXAYmvwOXXd+J2HpulDI"..
    "EVijoyz8MIHMEmzTBEwTtmXBLhQAw+Azf5bn4nfLBPQwtHjcQ7g6glmApjkvzuUQ274TXTt3ITy2AaE1fdC649BiMSASgRaNsuKk"..
    "NCvuElCudDWQ4pIAIoLJKBRg5XNALg9rMQNrfgFmcg6Fe/eQvvY9Mj9cgxaJ8AAwmYoQf23aqDYNCgHbMKB1dGDo9KeIv35A8RUr"..
    "g4Url/Ho1AewMmmHfMU4EcwCDAOjX3yJ2KvbnVFxVxoq+W8lqAbDWsJXiCMUCbr3vQYtnsCDd94OxLhSHkC+a6VS6D5wkJVnX3R9"..
    "mszcDYhuYCoLXsXvqqh2P/3ufZdHBpIpNj6O+KE3WFaWSwFKBLg+kjj8lmNaqr68kpAzUvzwm6Uzig/8CSDfz+ehj4wgunUrP1w5"..
    "mK0gWCYh0PHSVuijoxyoVVyOJiT2oaoHmV2hAH10LfT+fkclVV8uh5srLAekTKG+PpYVRoHzBj/99JxZexIQsGHmCoj09DpikxL1"..
    "uoC8j6Y4d8SaCimb3duHXM5AqINyitr66QYnH9VBxBoFE9rAIF9EGV7gAprihhBYvHULoUQCkbEx51lNJsKVLTQ4hELB4ATR9tFP"..
    "yQWEbUFfs6buweLMDkDq6lX8MT6O+2fOwJibczJDijH0d8V5WwV6Xx8EDZSCC/gHQYlQIu58akBQrasLIp3Go9On8fvuPbj/2eew"..
    "5udLiWgEUjYtkVB+ijIBItal/NBqoNyeRr1jcBCR5BzufvIxbuzeg+mzZ4FsVtYKjms0AhHrVL5dmQDOsZsBqgIppQ6H0Tc0hOjD"..
    "h/jz5Elc37sXj86d48LHKZrqgJwJtEjUmakUrFWZAK1eoaqAApZpGIh2dmB4eBj2nTuYOnECv+7fj7mvv3HmcQUFKiKArMoELBcs"..
    "y4JlGOjt7sba0bVI3byJnw8dxO0PP+IEzF1jWC4EK4aWAxSpQyEY2SzshVk8t3kz4pOTGDx0CILK23qTLkU8OwKk4lYuBzOZRGTD"..
    "GPpPncLAkSOcK6wUlAmwGozMXghdZ/M2kkmE163D8Pvvof/osWKq3XCCFEBWZQK4BG4UMhU2Zmc5Zx+emMDA5CTCIyP8ZFfxumcB"..
    "GTRNih0y+/SDOgGZtN+zfGGl0+zTA8ePY2BiAtH165ujeBnsTMZXFhfKBBhPUs49dQQlt3yO79iBnn370Llly7Io7sJ8+lSdAL/C"..
    "hnNqTeMFyLohTb9r27ZlVdwdHIotJDPJ7geFatCGAYH8zGNpAH6U1YBcra3bx33gNnoL/8ywzLTM7lcN+q8H2BZMaFgkAhpdDqt3"..
    "HUEV8vnZmcfI2xpMw/IlwLccJqVpvT0/Pc0lrGPD/qa14pAyGcknyE5PQ4s4S+N+K0L+qbBLwMO/sfDblNP6CtB4WCmwTLaN9NQU"..
    "8g+muTmjMlD+BLiwgcfnLziB5j9IAMskBGbOXwg0QEoEUIIS6klg9tIlpH78iTsv3Lqinh2dKfPyNEeLTdGSBmlAeO/1fpbv4b6h"..
    "fDfJQTKlfrmO2a8uQu/pUV5TUCKgCE3H7WMTmL14iSM5pbR89jZHVJsiSxQsI6jac2RjhKc5+W6SI3n5Cm4ffTdwniJuPL9BPaK5"..
    "zdFsDvFXXkbPrp3o3PgCIqOj0Ht7ocW6IKIRDpouOW73JugqMPu0Z4RplKlwohrCymRgzi9wUM7evYsn337HB3eiqYIM4KLBCHAz"..
    "QSFgLSzAyuchNAERjkBEo9CiEdkmjzijw21yaSW67jRVhObcQ9ZDv9GkQuZskUuRK9HeAkd5i76Tm5HS8ux0ifP8m20U+B6hhxGK"..
    "d9c1QwXfH+AuPHZ1FXvyvBmCFjZyeWAxW7o5gvdGyM0SrK38xz0XQZsfvKk2kSW/S3cg8njiJiI7O6GJWHHpq951ROVaoBxsouWm"..
    "5vqn92LWq4HssVLOIQlX993qaO4eoYrCFof9P4m23yUWbBpsQVAQJAdthjutRoj/9wq3/W5xGbjb0Q14bvYGwQYm61WHoq7NzQNW"..
    "IcqnwXawghIdK+UBrUzCEt2qFUPuha2SH9T4r7O1/bYVZoeqyhNUqkHvA1aLRdRU2ot/AcpbTHjentAVAAAAAElFTkSuQmCC" },
    -- trophy, drawn for Cindral
    wins = { file = "cindral_wins.png", b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAQnUlEQVR4Xu1be3Bc1Xn/fefce3dXkgUiyI6xsfGDWDY0iSEQk2TA"..
    "mSSEhwgwVEAoGadpA3QmtOnDxZNOx/iP8jKZUEinhT4IA9Mai6YFbGicZgCXFAjElIBfgLExGMWysaSVdvc+zjlf5zt3Vwhjg22t"..
    "2z+ib7he7e7d+/2+73zvcwAmaIImaIImaIJ+Y4mORPLVPdAbF4CP5LdHi07ZBLq8F/ZoPb9BxDgypf1fUB3bYS1qcCjAli+HwpNQ"..
    "K56CJYBvPr/w+8WArshcrhD6f1IKAyx4QgWODT9Ijyf/AICWn4MAi+FWrID7KPk+VFvLASX/NB7Ey6F++D+Fsw3TE1oB7KUnf2HU"..
    "IxqPPNoeQmBmfwl764CA+Ivf+XSynuqC+4VbAfnvoIo4qALEzxs+dcelpTOc46uTlL/kHE6OAgocg4WxySysaTx/f0UcXSXoQCEI"..
    "tV8IRaDUsFEKrxUi+pmy9MB319SeFwsYK8v+dEAFNH6w8qLCrAC4KTZ0RUGDJrUqtLUQdu2xcAw469AxuR3HdE4CWwfyMajhVQaA"..
    "/igLPCJiMEhrDO0ZxkB/GUorUQCmTdYYqTgMVxiJARdDftAA31v6aLL9YEr4gALEf1Y8BXPrRVF3wOqfwOjs/Jji0z4R2ulTtPCh"..
    "+x+vUTUF4kqCs7s/hXOWnAWUK0B0HNB+di5UeT1gB+tKaLIliPbbinjq/mew/tGXUGwtoKUAfOO8khgDv73bug2vZnrPu45A2GPI"..
    "feuGR9M1DdnGav19QbCnB3pFL8z3Lyz1gHkVEdTnPxWZT84NAiIKjGUEGt4KhmsMpQn7+ofAwzFctQLSC0CmPX++mwIeeRtQJXlz"..
    "RCt9MGLHUHDYt3vIY7AWaCsRCiHIWNDc6YGaM03jV68b8/Sv0s6A1cO3XVi68s/X1npFxt4x6VI1mDS+WNldOoPBD5ACdX+h4E7v"..
    "CoPU64wl0PCuPdZkGTvxf0WEkaEakGZ5EJQP2Yy5HMAW8K/Nu4ic5ym8BYOwFUyCTTAKWsEs2Lu/UHSkiBT4AZFNhBdZG3I3LIAW"..
    "9IK/34OSrfKPFCE698yCnTU10CM1RikibHrTuF9uztRwxUkAhDgDK4XqcIysFiMMnA9Go9nAGQkSgI8LzXUByTpZLfW8SSlIRipX"..
    "WD2yPlESp06fH7gFM0Ml2GdP1ercMyP7k2eTyDH/6N4lOH3HfUglXQowbwHLz4H2qSKJvq2BBfNnB2bezEBXYhazwhMbErfu2US9"..
    "O+RqxuFvHPODoQaUIlerpohHEpCkJBHYe6FESJcrYPRV/h7/xdaC4BCPxBDegkGwWOYHBZtgXPdMogSzYBcZRJb5swIjsg3sK3xb"..
    "ZBWZRXZRAEmBs7oHUZqp64sF4jO6QhUnjFKB8NzGzL241agwwIstkf7s0rXxd5hUr5ZoqMilsUGlXMv9XJyxrgD/IvbY9Cu3qMpQ"..
    "FUlsPAbBAqd6BZtgDEN6UTA/tylzIkOSMM6YHyqRLTF0vcgqMnsFrO7xSuB+W1xEjLkzp2pub1VKwv3uAec2bM0oDLDdcXDu9Q9X"..
    "XpZ0QuzelYBIRCrLXB4HvAKy3Nr9JZWSKKS5l7cyOIyUazBSihIpj0W5dwWbYBSsgnnDloz6B5yPVyLTjKmaiXHyLltcJAjlfrWx"..
    "P0+FcYZzogA8c6p2EmUDTdi4LYMxoEDTDX+2ZmTv8nNQlOKIHL+TORjJEs45Lg9UfZBzNgazRCG5dH31rTfbZl7Cq7yvCuEtGDwW"..
    "x+8INsEoWFWIZYL9lW2Zz1zOMU6aql0UACaFz9Ui+2gWsJa7opDo2DaS+h5Jxrx7n1OZ5b7Sx2trfaOx2AcP6CjtZ+YhMT0x9eHB"..
    "au7rJleE/5ui/eJA/fOmvFoMD1U97xwDDwkmH9kXIxWsrZPjNYJ994BTSZZHYZEtCkmUMb+RBdSmyfmXzlGnaKoY5rVRZtilmeR6"..
    "vH7tPajeuBy0YkV+7+CnUQbRbqV8IOTyYA0wFjCV99Ke5H8fDMcf+D7wDGNRHow9b8EgWDwm+L5FCkUIZsGepuxlke9ENm8NTMfL"..
    "e5F91AI+im68MfdsaTCkOSKgT1RFRDxSjuEyC2Qj9TggxXkJzApss6abv0szDA/FnrfHAPQJJt/8fEjObSTjseWvWlCPAUrxHlnE"..
    "OMtvCwNS3lws5t59DVrqvyIZPNSz/VsSKJUmrowkyBIDMsOAqfkVI9UCUAF5PdAoiMYfEBU7ZHGKaiX1vAUDA28Jpjo2KX8hmAV7"..
    "FJGXRb5PMvaGSsR75b3IPmoBQUCbxeQHR9hrtRASTTlOuVDT1EpfsVv43H0NgkbQJPBOuU/SRbWaIa5ZwFbgsqF6EogA3Q42Kdg1"..
    "Jx0633U6xFIEVTPPO7cA3tkIaoJRsFb6i92CfUqHknrAL5rI5t1a0ebRGHBKPQYoYL2Ujzv6rCJFkNRyypwQQeBb7lv+6ry2zmvv"..
    "QdY+GaE0FQzskopQQKSJRXUkhXIJOJZY5FUDijrrLtEoisYfD6QHqA4nnqfwFgwA3hZMgk0w3t7ddrwzuEWwnzon9Ksu9+54xyqR"..
    "UWs85S1GYsDlvb5ToWmF+FkmvL6zz1K54py48ZQOpU6bF3KaYVYpND+549LWU/+0FzXpFi3Ry9b5YYTKUud9UsC5yq56JrBAcWo+"..
    "s7H1snjcCjDeBYSX8BTeggFErwgmwfbDy1pPUWTWZRlmnd4V8uQOpUQWkenNX1sJGq9Nj+LnRGZJmz5oSFl4eS/SKHR3xQnT85sz"..
    "VygQaglj0amhWjgvcJnBwrhmn1t5YfHeH1xS/HpRY25qYaUQERB7+yu5MVberscBA4qmgHUb2KZNqQi9C7DD3j1V5MonlVmYQGOu"..
    "YFrZXbx3uGKfTw0vFMxnLoiUyCCyiExJwhQGfJfI2iiFGwGRlgPU3oOCrRZf0IQFX11UsPNm5P2ANEOb3zTuhS2ZGh5x3qQyX335"..
    "AINazaKr61hcduksJHGKYNZVoJbpUivD7VoLN/AioMffFkuBFhU0fvzj7diydQilkpYUx+yYQp2nuEltCqd35c1QLWW0Fglbdxpp"..
    "hrRlbOw8Pv6MNEMr6vVqoxvkTT1Qvb2oreymbzLz0+t+kYZhCDfnhECJErpmajX7BM27B6zdM8CUpExbdho1NMIIQ0JfXwXloQSl"..
    "KIUb2grVMiPPBu1d4H0vgpzxwWQ8JH48PBijr6/qeRrD6JhENO/E0BUi4s4O4ikdWkchKclmMiPY9o51636RihukgaZv/u59iH07"..
    "nLv+e/OARp+8dE3teQb9DlvmtU8n6pebMyPlo5i3UqDpnTpY+IlQLz4tUmedGsE4RhgoDJUzbN8+hDAIYAc25zWBy4CWE0HFaeCs"..
    "Nq7CyBmLUDO27yh7XsJTeC86JYJgEUyCTTAKWsEs2Nc8HSt2UqDT1X/ySO2Fgw5EhEQJEk2Xrq095Nh9DYz+p19Kg94nYn79bWMy"..
    "47WWV47sS0sOFFnH7PPxy68MwBgCarvBQ1sACnPFfezMej3QaI8PvywmdjCpwcsbB2UhIDyFt2CoZwJfnghGwSqYBTvYj8QulmmQ"..
    "yDZ2GpQv6wGoMUC8+eLCSSXGTbWUriwEIBmFdbQrTGoljjTxG302jwl1y05Sh0vOPwHz5xYQ02RE876VZwQVwe5YBTe4OY8FeWV6"..
    "aER5HVUqKmx6dQQPP96HQpSXL5LwxednT9UutUzDFaaBssNINR+KliJeNcz4i788nKFog8ZOUe/6Wukzhvnq1PCXMos5RChpIjBx"..
    "JVDU6xi/HWi0SpFxTHtAV182HZGOgWkXQ0/+LCBZIBuC2fr3gIsBEp86tHjgGx6pNTKHB/61T8yfpUI1FhVFeMg47iGmVuv3CFAL"..
    "NbZFAf0sIHrg+kdqL4g8hz0Wb9CBNkbu2VScXnU0NYArOYu3/ujfk20rLyj+oKVA361mbJLEBV1zW3HxV45DhhL0vGuhghZvBW7g"..
    "ZdjtqwEVfKj8oho/45AUr8SfCQ+v24vNr1dQLCjTElJQTfiOpY/Ff/zXlxTmQGGGI1VtUdx3zer4LVkbkWFcGyNjaczW2PtGyg3t"..
    "voGONl2rbQgUZhsLG6dOLzy1HecuKoCP/S3wSVdB2QoQtsHu+De4/mcAUcqHuIKYfRCQVG346X8NYsPGERQj5QINyf3bXUtp4WwM"..
    "jBxoQ7RpW2MHIF8vbOoB9QDo6YW7PE+f9rbu4lkB4SnH0GK2cepU15xWfPnMAMd2XQjT+RVpQ2HfWAXe8+wBFeDHaJKaCLLSGK5Y"..
    "/PTnZWx5o+aFzyfRsKnF4mWPxf8tEX11L1yvYJDmphfcyO+HFmCatKnZ8LGbLih+vSXAP2cyIGbpWlkf265x1ieLmH/G51CMCFn/"..
    "Br+PJ8po1AUy5RWhZbXF3+PE4dUdKZ55qYKBskUUkpVbQgWqGlz1vcfif/kwvz4cOuje4OFSY9fllvOKV0YB7iOFyDgYY6GtZZp8"..
    "jMHJMyPMmNaGjnYt3aYXWEjmnNKqDpYtdu42ePXNBP3vWhl3cxCQlS1AKWTSDEuW/Ue86kA7PEdKTVOADzr1bbXbvlo8S0f4x0JA"..
    "86UiY9lDNTK8hIoC9jtLrS3aBzehzDBGqtanL/lbK7gwJBm6BDLFSQxvySx+T8y+mcILNVUBY1PO0s9h0uTjCssU4Q8KWnVI1eZ7"..
    "GRE4YySSqOueKr5dKAS+vBVAgZJLBHeDDPytVcnNNzyC4WaZ/VhqugKExpabt19cPJEYS9jhCgBd1rIutUY05cQO39z4VVCE3W8N"..
    "oFZJWWuSufcWBTyUAvcuWxP7Ycf+JWyz6KgooE4kew6NNCU1xaTu0nqXZZ+f0fVxe8Ufnq1lFu+pGOLBO9fbnVt+rVUY/nx4Te3s"..
    "xqGG+qqPluDNpkM6InOExH5OLw1XD4IVvUhvYyQS8Z0x4IEhZPmuK8Ja4D/z3zESv3XVgwi9MEf74NPRUIBf+bFKG+jwQxdxa+WP"..
    "lciMMK7C1RXALqjvJfh0qOTeEzrAHT2g1WNOWdSnV4ec4w+FjoYC/Mrvx9y/X9nNmR9isoPiGiIp96Tw4cx/lh+w4UzGW/nU7uhT"..
    "MxXg44lMZSu7ioukWx2tm1U+LgS4U0J+rZrRjs17kdXPFklvL5/5dADuvPWCwhff+01+6IaITOu0+Nlr7xktx5tiCU0Lgo0ofev5"..
    "0d+1l/S1iczf91tAkVcCv1SAMs0ZS1L3NypCSYNjSe4saKBcs3ff8Hh6XTMzQlMUUN8t4pUXFU6Co62yfZhIg/5BHUii9zzzo3Xv"..
    "0ei4zNdN719d0Vkh8pvgFornLX002bE836o7jMHCgak5LvCkD3rGWXVda8ThSAJzwaULguM6Wxpb2IfjzPXdrtxSdKgwsKeKdY9u"..
    "Na0FhNVUXQfgBjzpDziMWwGHhexA1DgZdMuXcYwuFl8zmTt+zpxjuOcbXaqxazFuUoTe+7e4bduGKAjVXhvHJy/7Tww1eI/n+eO2"..
    "gBvlqIlE7ShaUtB0vDGUDQzGetW9r/gTS3WLP2ISjwi0QnnEiN8Y4VGNoiVAeuco73HQuBUwurVG6pJiCHKsoko5RXkg+YCfHyl5"..
    "V9CEUqR0MQRioy4BcGeD93ho3ArY2NsIWHxTNUGaWgQiOen8oEVziGTwyjAy+JM0yLfLc9/jPUFHTOMOgg2SVCj780f7f6Ro8GhG"..
    "CpygCZqgCZqgCfoNp/8FxZ+Xi6poLtEAAAAASUVORK5CYII=" },
    -- cracked shield, drawn for Cindral
    losses = { file = "cindral_losses.png", b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAS7UlEQVR4Xu1ba4xd11X+9j7n3Nc8/JqJPWPHr9hJnBSSJm0QTUuS"..
    "qpUiBBQEAX4QR5EQRWpaHn+okEoVCkLiB4UGflBC29iORDEiCKUkJITYOFCRR5PUicd2xp4Ze97vmfs+j73Rt84545vJzNw7fqVS"..
    "WdbV9Zx7zz5rfeu519oX+H/68OirgObrw+PgQ6Llgv/YAEFBHwKcFPdHCoU7+Ur/5mfX2yLUdTAC9RCgbwPs44Dh8x4pFO6GUl9W"..
    "wK/YmIFnlDF/9p1q9TX+QRBOAepo/P3kK9eGrhUA6quAOgbo40CYsv5oPv9TRqnfUUr9qquU41srwmWUUoG1Bkr9k6PUX36rWPx+"..
    "es99gHs/YB6PgbjqYFwtAERgam0SUI1CPwLk0N7+oLL28xZ40FNKEDHWRrjkDpFWynEBhDEmz1ulnpwplZ57Fqg0gnEDYBNruiqA"..
    "tARAapIpIxTyfgDHAJChowCFWSL6cns+/zGr9S9ba3/J1Xofbw6VgjEmqvq+zriucrUWKYy18MMQOc+LtNaOE4OA0JhzSql/jqLo"..
    "mVqt9upKz1nOS8pEo8utRa0AwO+saXq/BXh+JrM78ry7lLXE5j6t1AFqm8hESpkoimzN9x3PcXDPzfsxubCIwclJEIT2XA47u7tx"..
    "cmgoBiKTiRzHUY61mhEzsBbW2j4odSICXnaD4I2M7w9+EwjWlA7NeW8FAPxGW9tHMsDWwFoXWrcpYzYYoFsD261S+5W1+6DULk+p"..
    "DJO6SQQ3xoT1INRhFOpN7e346J49+Mydd2D75k348uGnMV8uox4E+OSBA/jSL34OfQMDePmdd/Dm+QHMlUpwHddkPdeIVQBKWytR"..
    "MbDWh7VDUOo9WNtvgBENTFmtF2BM2VMq9IGJI+XyO00AAt1uRaIZ0+QOFgq/6Sr1twA0NUrElNaXkKNZU+jYfyNq2o8iHRmjC5mM"..
    "e3NvDz6+7ybcs38ftm7cCGSzOPGDtzA+N4fOQkEAuGvvHiAMcWtvLw7ceCMm5mbx6nv9eK3/nB6cnNTFahWO1sZzHOPSMrQm0Pv5"..
    "QuIuaUCwOq6rMoA5WCh8/lCl8mQqy0qCrgoAfYg3WOBhDWjfWt8CrgKt0fK6pe9GkVGRMcrCKtdxnA35PG7t7sJtO3bgJ3buxK7u"..
    "bngZD1EQolytIm8MfjBwHkopBFGELR0dOLC9F2Hgi/kT4q72Dvz8PR/Hg3feiaGpKZy8cAGnLg7rizMzeqFS4X1WKWUdvrS2WhSi"..
    "uCT54luYUSpD3gE8mcqyLgAayFBYidjW6sha0I9dx0E+42FjWzu6OzuwffNm7Oruwo4tW9DV0QHHdWGiSDTsVwKxmIzrYnaxiNPD"..
    "I/Rz1Hwfd+/dg83t7ajW66Ag1KgfBjCBD60U9m69Aft6e/ALH7sbs6USLk7PEBQ1PDurphYXMV+uoOr7AmYYRXIPlHISnqXuWItW"..
    "tYAG0sTW933c3NuLh+/7lMBR8FwU2tuRVwqZTEY0SssIwkgEs3VfVMHrFJ7W4jka7w4PY6ZUQkcuhxqAj+7eLXbGz2Eu8UtD5noE"..
    "hh9xHVpX157d4jL8jBZD4Sv1Oiq+LywfPn4CZ0dHkclm+dim+4ymANCqUgEK2axoo16tQt+0H+rGGxEMDqLUfxZIfI/ipoKLC6U+"..
    "ag0iY/DmwIBcD4wR87+V6wnzjPSXYG9MO1yPUcYPDephENujgmg767piiV20sGwWhWxGwJRY1ULh1BQhZjFhiwUMTbpaRZ0Xt21D"..
    "5DjQO3ZA0QKSh8aC8GWWXsYYSXdTC4s4MzK6ZP639GwT86cmKX3jPR/8fxzmRDBaVgJuZCL4QShWV6/VhMcEsUu8r0GrWgCrOtGg"..
    "UrFtUWgTxaZKoiYij6FQtG9pvmplPI01Egj7RkbeZ/537t4lmuW9dpV710PkLWxwI6sUdbUky0rU1AVgbTU2gDhqR0SYwAjSkhOF"..
    "eQHAkRzxgefQIoyJ8NbAoLgImdzc0Y6be7ah7se1DDV+JcSnkrcwjIRX4Tnh/bIsYImUKorpKViaamCiOECFARSfqhWsQwCiOA4s"..
    "A4AJ06H5LxZxZmwcuYyHqh/gjl07saW9DZV6HO3XLDVbpCAMUWcq5XJx5Cw2u3VVC2CNnaC4wDCooVHzA4nyjK+WkZ5Zhmi7bmzG"..
    "1OIyAGiWec/D6ZFRzJXKaMtlReC7du+U2MB7TGsF6ZrENYMolLRLXhOzWuB7KstKtGoQZEEvpPVMHHiUoMsHiEkn6UlCUyYjET4O"..
    "fstehsVShLeHLsRh2VpkPRfdHR0C1tJ9ZoV7V1pvhWsEkmuRt9gCkgpf61mKsCTLCrQqANzpiW8CU/ROrQA/CFDx61DGIKpV42Ar"..
    "FU4mtoCVXswG4kJxFqE78P3vj53A+MICcp4rANGaVl1jtbUbrpPKtbrwSF4Tl5rk9VSWdQHAba4YADAau7pSRJd1OQU3lQoMtcY6"..
    "MZcTIVfSDpchU5+7+w7s7NqCUq3GbS9G5ubwjedflNiQdR0BpVWNL/8e3YxCl2pVsQDympQKY5QhlWVdAKQURdEYy18opRm9F8px"..
    "fyIql5f8XuVyYgqpTzfm8Li0DbGlrQ1f/OwD6Nm4AeW6L5Xg2PwivvHv/yEg5Fw3AcFI2ly7Jnj/5/w+nzNfqcRpUCkp2cn72pFj"..
    "jVIx3UAYa8cjoKYBZay1M8USlFYwlXJcC6QW4DpAUidQI40vegnL1U1tBTz22QewbWMnSrU62nNZjM8v4okX/hPTxUuWQGGWr7HW"..
    "32ngJW/kkbySZ2WtALDWZmjVGJD04ODVahMKmJRNBmCnisWYmWo1DoT072xW4gA3P8urQIny0u4DqnUfmwoFPPaZ+98PwsIinnjx"..
    "5QQEVwqudVmAMVJnTBdLwiN5Jc8ba7UJXkhlWa8LiBs9BdSstYMsdbn1nFwswo+MpMGoXIqzALt5hbZLACSxYfk7Iaz6dWwq5PGF"..
    "T98nIBRrNbRlM2IJf/PScQHBUTp2p1XWWX5d4kwYgryRR/JKnp+AVO1rdrTW3AvclzYtlerjKlx8plRGqc5MECFaWFiqzXVnhxRD"..
    "zTQXg+BjU1sev/3AJ7Fj8yYJXARheHYO//rmD+HSxZIaodl6Yl1gAKyBvAkAVLVSfXxbkmEVamUzxBT2NjXNDc1itSq+RjML5+eW"..
    "TF5v2Mjau6VITgbL9Tq2dXbg537ydoS0KAE4npnEQbC1uoBAOUqJ8OQtbbSS52YBMMlyq1OaPpRSb7JdrZRyamEoKcxxHATzc9K4"..
    "IBOKhY3nwUZhrLVVcneqWVarLFxeHRhaKpBcR+Onb9oNQ0DWWCNdO/Z9IylwZHYO5I08kler1FvNUmBTAJLJDLLFYl9k7RQbk3S4"..
    "wekZaRJEpSJMqRT3oXJ56M5OmDCUxLBa1KZmo8gg4zjon5zGDy+OSqnM/cHtvduwr7tLXIRrNssEqZUQhMFpKfoseSSvtWLxFC+k"..
    "MlyuC1jOBL4JsKZ+i/7iam0uzMyhEgRQgY9gZibZoCs4W7qSQNg8jzN1HT/TL6UwyXE0fmb/3nXXAOSJ3aALs3PCG/9WwFtHgYVk"..
    "zrjmPqtpDOB4S2IKcIzq9xzHThXLYOpitPYnxxNzjaC7uilJUiCt7MMUmNp/b3IKp0bHpZtD7d/WsxV7uzfH2k+aHc3igPi/BiYW"..
    "FkGeyFuyC5DqN+V9LWoKQBoHjLUvcUDBEVYtDNA/MQXHcxFMT8FUKyK009kJ1dkBk2yYVo3gsDhx9rwEPxJ9/1P798TprQXrSb/D"..
    "YMkA+N7kNMgTeQusZbf6pVb8v2kMaPSherX6ZmTtOVZZWmlzenwSPoNQpYxgairuBbguvG09MAyEK+wNqP2s4+Dc5DROjU3E2g8C"..
    "HNh2A/Zu2YRq4C81UJtqn+U5d4BhiDPjkyBPSQU4QF5b8f+WAKA1ckJ7FKBtPsdElXEdc3F2XtzAVQq14YvxFjkM4fZsh/I8iQVp"..
    "lE7faSVk/ET/wFLrirvDe2/aFft+EtXT9+X3v+/vKO4zkgfyQp4kiSr1b+SVPDcb6bUKwKV0aMxRNsS0UppB8J2RcbgZD/74GKIi"..
    "G0cWTucGON1bYaRhEu//45ZY7Pvnp2bQNzYZR37Rfjf2dG2SZkurvi/rJeZPHsgLeSJvKgyPtmr+LQOQTGVVrlb7fmhMnwNoVzvm"..
    "5Mg4SjIDqKI+fGEpAGb37JE0mXaJlvwaFq+cG1zSPjV4796diWU0zxyN8UGqv3oNJ0cnQF7Ik29MH3kkDssnyZebBpeIJSWnsRY4"..
    "lLrB+GIJZ8ankKU2B87FmyO6QfdWuEyJAWeYnHdQ+xrnpmZwenxKtE+t3bK1C7s3bxRLkAKjxdo/riO0PJs8pOavgEPksVn520hN"..
    "s0BKx5PjLcraw761JZX0gF8dHJYDDyyLaQWW/UEOLPbdsqRZNk7oD68NjshAhMQmyL17bmzY9DS3gLRPwMXYAH11aCQd3Dh1Y0rk"..
    "jWunvLZCLQPAEp1T1kPV6ogBvusBKus60cDMHM5MTkufr3z2tHSLbegj09sLlxnB54Ys9llmAdlDGIMNuRxu6CjEQ5FkNNas8kt7"..
    "iNT+2clp8NnkgbxYpb5L3pJDWC332NcDQNpYUK5Sf+FbG7DzQt2+cu6CnP4IZqZQGxwAXE8CVf62jwDakZ4fa/8bN3WKNdD3F6o1"..
    "TBUrcNa184sDKucTr5y/GJd4SnFyHZAn/rVW82MlWhcAPOXFE1/fLpVORdbSCnTWdQ018fbIhPT8i++ehKnVJBZ4Xd3I7b9ZrCA0"..
    "Fj2dbfDYOQJQjyKMLCwKA/EGqfnuj0DmXAcnRyYS7bvUPqP/P5An8paeRGuV1gUAKUFYIYoeD62tcXjmaMce7x9CMYhgi/MonToZ"..
    "d4jqNRQO3C5A+PUatrTlsSHHFjpnfArD84ux8PzXpPOb7voWazUcO3eBkZ/Gp4QHx/njy9F+y2mwkVIrOFKv90fAX2WgtOfoaLpc"..
    "wfH+QWRyOZROn4I/MQblZaDyBWR6ehHU68h7Lm5oL8h0iaPy8cWybGToHvT/FXv+DXUE7znefwHTpQrL54jPJg9HFhf7L0f7lwUA"..
    "iVtM7rS8XO5P69YOaWudnOua1y+O4/TEDHIamP/f/5F+gT81idrFIfC4E8/49HKvYKW7hLlqDbOVqhwdjavED74Y+EITm/7piWm8"..
    "PjzOWYLhM/ls8kBemm17r7gOWEaW0+NvzcwUlbVfkBMUcjZK4bnT5zHvh0BxEVPPP4vZF76HYG5W9gphFKKnowBPx4cm6mGEsUV2"..
    "l4BolS4QG6Qst+cqVTx3eiA9cGGk92/tY+QhmWRf1nhx3TEgJVZarLefqlS+V7f27zJKua7W4UKtjmdPnWNrVtrkMvWRoamJzwQV"..
    "smhPDjGQRhaKSZ2wQh2QjLzoGs/2ncdCtc4MwvM/Lp95uFJ5NtmnrHgAqhW6bACSgiOSvNve/nu+Me86Fm7WdaP+mQW8cGZI8rX4"..
    "dRLluf3l0ZquthwCbmYcjbFiBbUgPvWxvBJMK8gXzg6Ba2Y9N+Iz+Cw+k88+vuyQ5nrpigCg6zIrHJmYKFulfs3AlmCtynuueWNk"..
    "EsfPjyDnaCmAxL+T0XpvRxs4uXGVxny1LrFADCaxgrRoot8fHxgB1+KaXJvPiJT6dT4zyUiXZfopXSkAkhVohofK5XcDYw5yU8Jd"..
    "S85z7StDo/jvoTHk3aTPL9PgCNva81IMMXCwkTlRLC/VA1INGoOcq+XeE4NjBEI6JVzbKHWQByD5zPXm/JXoigFIXCEkQ09Xq8/4"..
    "wBc9pVxYG2Ucxx47P4L/GhxFlr0rmRNG2JLPos1zk9QHjC5W4glSUguwaULBjw3IfXL4g2sGwJcOlUrP8FmNB7KvhK4KAI0gHCmX"..
    "/7pmzFcYqBjcM65jTwyO48X+YTlBQxDyriPBkBsjxoHxEuNAKGUxXeHF/osCQMaRIUckQc+YPzpcLj9xNYW/7DpgNWJAIoNHKpU/"..
    "qRvzFWqNrp3zHPvG6DSe6RtCOQhQcDW623JiAZwCzVbrqAahWMe/9A3h9dFp8B7eyzVqFL5S+Voi/GVH/JUoaaJeXUrP5j7c1va7"..
    "HvB16dQoFdXC0NmYy+Jn92+XjHD01BD38hIk7+7ZgsH5MsZKFWaKyFrLA9Lsw/3+kXL562ud970SuiYAkFJTfbi9/SHX2m8roC1S"..
    "KgyiyGUVeKBrA87NFUXrcr6H0yWlaBEhU50BKgZ49FC5/I9X2+wb6ZoB0AgCfyOkgMOe1gd8a9kM52EL5SWnSxOS305k2do25nRk"..
    "7cOHq9XXr6XwVz0GLCdG6qRafMN63id8Y454SsnZf09LD1PIAhFb2plY+Kd9z/vE9RCedE0tIKVG/z1YKBzUwJ97Wm+tJweJ+aOp"..
    "0JhJC/zBU5XKd3jftfL55XRdAEhIfj4nP8LI57drrb8G4NHks0PGmD9MW1rX4+dyHxo1++Hkh8bY9SRO0xt/Icr/89r15OFHgn5s"..
    "fjP8o0z/B/ZWWEbqY2xLAAAAAElFTkSuQmCC" },
    -- pie chart, drawn for Cindral
    ratio = { file = "cindral_ratio.png", b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAATTUlEQVR4Xu1bCYwk1Xn+/vequqen59id2WV2emZ29j4GWI5dFjZg"..
    "sCGJDAbHRBATIMGKIpko2EmIIxPZlnGwDAHZSiwsEhJ8JMIOAew4jg8uO2vA5low114cXpjemT3n7u7qqndE/6vq2Tm659rdKIr4"..
    "pac5qrrq/d/7/+8/3mvgPXlP3pP/AyJwNSTghgBAyfh/KxUF+ScrXEskLoI3AZQTLjyBky2xshclim6HAdwYl/ae9uUCYg0MioLE"..
    "aFmWjxx67dDhqfc5MKp8/njkZAIgnNLboapMULSub802R82i7JW7yaefgtCa3GettWMAesnSbgPztCe97e+++u6vAOjkHnYVOw2g"..
    "BciJB4B9+UG3wjxB8N+513OnE+hcAGda2A1k6RSQXQRQylrrk6BmWGijjTCRJulLCB5SOjYwSjMqOwE8ZLW9v293397Ksye9awFy"..
    "IgHgVRlXvGNjx7mW7DUE+qAg2iBl7OrWWijD2FgQCJZxsrBWG6pryaJ+SZMtHhlBMFCwYaHsbvQzKc/LpEBE0EqVrLUPCSnuyr+a"..
    "f3WCRVSsY15yIgAgXA2BB+MJdJ7WeSUMPkGED7DSxliUlEKglTa83EJQg+eTJKLIMggASUHloSLW/95WXHLXdRg7OojigREc3dOP"..
    "/mffdmNk32FjQSbdWOcJTzIQgYW9pzBW+Jvhd4aHEsubNwjHCwAvqyO0ro1d7zNkbhNSXCRBKCtlR6NIp4QQKxuaxFmLW3H24qVY"..
    "09iE7qYWfPvtXfjy7pfRmqqDFgADsO6qLbjkK38ApcuQ0odIXL04PIr9v3gDex96Afkn91pTVibVnJGCCEabN7TWf9q/u/+xJIwe"..
    "c785CIeYhQqbvO7s7MygCXdYsp/0hWTF9UAUYlmmXv5u50rvys5VOKdlKZrSdYAQgFZAqg7NXgrGxjRREf7TQEOFERRp9hd3STb4"..
    "WH3pWVh56Sb0P/82vXzPz2TvE7usTHvar0+tBfBoR0/HLft37v/bCWF18sNryMIAiMORal/XvsH69n4p5dnQxg4EgWlJp+WnVp2B"..
    "j61ajxWNzY4KtVYIwsDNSFuDehJQppq1Whge7Bpk43SIPxNqKDMGEGHZOSvRds4KvPW9l+j5O3/kFfqGTbo5w3xyR25jbmXfrr4b"..
    "5wPCTElIdUmUz23M/ab05VOeEGdHkVJDYUi/09EtH7nwMty6aSu6M1kUgwClMIDSGqyP4AGCqKy8UzBeKKKYIB0ExsIa/pkMaxIw"..
    "LIKxEsKxAGuu3IzLHvwTdFy4TgSDBbLWRtKXH8/15P7VuSXz0jiEtWV+AFSUPzV3OQn6L0nUWggjLYm8vz/zPPzL1vdjbbYBY0ER"..
    "gYogmOlZKWvGhzEGMC6sTZkfI8AWwvGw9mBhKykOjSJzSiMu+ecbsP6686g8VPKtsZH05PUdPR33OFK+yLnpjDJ3ADi+b4fqWNdx"..
    "MYEe9kikR6LQtGfq5cPbLsHHVm1AISyjGEXxW53i1Ufs23EEmMQBHA8nrnyV37UxLrJAEKJi2fHFti9diZ4/vgDl4RgEIcWNuZ7c"..
    "X7okLE6la8pcAXBhLrc+t956eMgjkRoNQ7M62yi+e+4HsHXxEgyXCm61XWTniU9Y9am/w12bzlH8v1jB2qMCCt/nOEVpBMNFbP7M"..
    "ZVh7zTkoD5U8CyhB4s72U9vPdyDEhVZVmQsAHOepu7u7DhIP+FIsLkSR7sjUi+9suRCr6xsxVA7gcUiyycQrP2soAnaDahzNUcDo"..
    "GQGoPJOBcCBYy6EQ4WiAzZ/9EJadv5rCkUCQFIIsfaN9c3s9HnRvqxryZwcgSXKibHSHJ+UZodKqTkp571nbsCbbiKGoDKk1jFI1"..
    "TX6qKzj3qIIA/69i4mzmsw0mS+YLZwmhcp/fcuvlyCxtECqIlPS8tVSiz0wgxWkyMwBxXq9zG3LbBIlPwlhd0Ereun4Tzlu8BEfL"..
    "ASSHs0WLgEwGtgLCcbgAK80gzHWwRThLILjo0LCiFafe9H7oIJLWhQ/8RdumtpVJzTBN35kBSEyHiL7MaddQGOKKtk66oWsVBsIy"..
    "pIpAncvhb/sNeJu3wNalYXW8EnEoqz7AJFaVAwCrJ4S/WQhx4nUXXQQhGCxg+RWbcMp5KykaDYznexkZyU871r16uhvUBiBmT9O+"..
    "sf3DwhPbQqU1JzmfXr0RIYexMAS1tMDbsMH9jnQKVkrnj850mQdqDEeKU1yA8wCeo/PxGT476zXNQABr//BcrjGk0cYS0bVd67ty"..
    "Sb0ySefaAMSNByKIv5IgO6oUrs11o6ehCWOsvJTwNvbEqy0Eojf2Qg8OwgqCdXF+pkjA1136k/hkzIguFXaktvDBTyqPBmg9pxut"..
    "Z3VRNFbW0peNWuhr3UsqjZlEagHgStuu07o2C0Hnl5XCKem0vC63HAUdgTjWdy0HNTW7x+jDhxDt3QtImYTAmV2AXWO6C7hU8Pgt"..
    "gK2HM0+f0HFpD7/L5WIg+qhDfPvkirE6ABfFS6ONvt6TAmNa6d9a0oZVnN7y6qdTkMu73YuY/cNdO2PTdHn8zCbsLMPF8GO5fsUb"..
    "XItnljxg1uvMIRYICyFat3Qh09YodTliDzsztz63Lsm9x/WuDsB2qM2bN/sALuMX+iTEZUvaXSFjowhiWTtQX+8cROXzUANHnf9b"..
    "Hae4Mw02cRe6kl7ApEywYgHHA0KyACqIkFragOaedo4ISvrSI6ILp7pBNQDc//pL/adKEmsCrW13pl6c0dDk0lwSFAPAiqoI0Tv7"..
    "XAiKQ9/sqWwlRFaLAq4WmEP8ny0/iHnEwAqg+bT22OXYBgjbpiYC0/PkuJFpuIcnpaAgitTpDc1ei+djJAzgNTRCNDXFScvgANTQ"..
    "AEiw78+xGVMpjibRXyyuFmS3Msa1yxYscZcNOtJoWN0KkfLIhVeiHvfMCTxQs1Cw1p7N9zKap2UbXI6vlYLf3Az4nltBdegQTKRA"..
    "aVF9RauIW53ETabKRBcgNqvjwIBzDV1WSC3NwmtIc7OVIe7i1Lh/R38xCUF2OgBx+GNZyxPlHt7Kunool78bt/psTtypVYNHYzJz"..
    "1+bUgBl3k1r3x8SqQZ44tnuwECDYCiIFmU3Bb0ihfLjAz1xEIbUAYACcTAWAX8UACAK1MQD1UtJS33cdHFdRZOqdr9oohB6LuzTs"..
    "13OVmCAridAxzYi7ZaEC+RLwJUyo4llUZsQyHyBcTkGAR5CZFKwZ465ynTaqMZkrP41pYrq0bWrLcN+eyaaOu7hCuq6Om03Kj301"..
    "DGHCchz65pG9sfIubZ1gMExSPMmhF/LYedujCA4MQzSmxv3YESNHDz1zs2RSI4WBZr9n3Nia2EIJQkKmJmpclQOyY1kvrCun2Wu4"..
    "zPXJ5QTxnEmwJ7gIwKZaaW7MrQUZcwp/JjJ6Ws+KrePgI3sw+Fwv2j9yGpZdvhFeUx3UWDk2AJdlxtOPU+eZxd3qvDOJAhaWNHdb"..
    "j8msTVHXu0lWwJGUtRC87okpxzOaw2wS4c+x8p2pNAJrEDLP8IZHwiF+U5rjNt75+rM48t9vIffRM9DyvhXxpkgxcnk+/85G5N5a"..
    "49VOZ0EwoYYOVKXWiEiK0kQAqrpAoaGgLGzAF9msAq1ALsVUrtpzT+fQV4n/s5S/E+sCjiYjKsKli5fgi91r0CQlhlTk5iSZT7QF"..
    "SYLfnEFp/xDevPNn2HPrYxjZdRAi6zte4PA27nZcfLkCbPJw5s+RqhhCF8pcGPG0i9bawcpa8M+qABx85WAJloYFl5fW2BHO/9ma"..
    "lIIpB7FJcSj0vPjlFR6YQwZ3rKWlccPSdnx73Wm4filnmRajWjkQuHvMCoiUBy+bwvCOPPZ89hHsu/tplI8WIBpScfss0rHfV+UH"..
    "A8MbLgMF6EJomQcIOJhfmh+ZyQIYFbfbY2EP8kdKRtvDYegmpbWGHhuNQ5/ngzLZ2CpmSX9rXR+MQrRID5/vXIH7Vm/EBY2LMMJ7"..
    "CNY4IFwVY6wDgc350A93Y88tP8aBh1+F1gZU74+HTWdlvOrJcJkgAUF+GLqkrLMA2LeS3erK7nIVCzhWLu5lC1DW2reDIsj5vYEa"..
    "HGS/cCYlFy+KGyAzlr41ymJjXNs81Bq8k3R6ph53r1iLO5evxop0HQaVcmWbcwu3mQp4TWmo0RD5+57Hm597FEO/fAeU5rApJrtF"..
    "Eml4XoU3jjjmdXuQlna4ByXFXk0XiFmWXooLFsLOYgGKGw1EiI4egS6X45VZ2uZ6AazMrPn51BzfFT5xUcTWNaYVilrhQ80t+ObK"..
    "DfjzZR3ICIEhpZJjJAk/eOSAKO0bxL67fo59d/4cxV8POH5gLR0/JKsfjZVR2H0YlBIiadI85ZTbfixmTeeAJBO0sM8aY21aCLmz"..
    "VMRRboFJiWhkGGpwwE1cLm6BXLQIOgzjxshCLCGp3tjcmaXYLSQsbly6DN9asQ5XLm51kaJgdOIWzA8Wos6DyPgYfq4Xv/7CE+j7"..
    "5g6EIwEoy25hYCVQfHsAQe+QlWlfGG0OlVX5mcT/xzO3aiToLrZn2l/X1rxZJwXlw7J5tVRAmstfFSHo3RcToZRIrVidlMHHtrEW"..
    "CkTFLbjJORBFWOb7uC23HF9bvgpbsg0Y1sqB4fiB3SLhB17PI9/fhX2ffxwDP9kb7y1mfQz/8l2YQGnyHK0+MvDmwEiyRzCehtVq"..
    "iHg7duzg2PRD5oHIWvP48JDL+bnuD3rficlQK6Q6uyBbW2HCaDxnmKkhOuO1SifJuUUcfjlEbs5kcXfnSnyhvQvtvo8hrdwqTeOH"..
    "oQD9//QC8nc9icHH3sLYi31sKcJqy9H3W9XSploZjIsEXeu7tljPPq+ttXVE9PXlq9GeSqMclJDdeCoat25zZju0/QmU330HlErN"..
    "uSiaj1TK+SYhcURH+M7gUTw4OIBho9z/koTPJUUuSQriyCRSniZJQhv7q/6d+8+ZeIKlItUtICmIevf07jDGPpWSAkeV0t8bGkCa"..
    "ycvzUHxzL8ZeegGjLz6Pct/+yf3ABYbFqp/jcyFxZYNBFaEOhJta23Bv1wp8sHERisZlN8l+ZJy1EvNDnc9NBcU9fbKWzw3oZMd4"..
    "ktTOYSs7wT25D0shv6+05tMe8t6Obiz34zSWm6MuYnBSNI90+HgkPhpmkSHh6pSni2O4b+AIXmGrFC7ZqUQxCE9ARerZvlP7zk/2"..
    "OKaVrbMl8WwhtmNjx9OeJ7YNR5G+ONskb2/LYcwlK4kB1djqOllSqZCZhxukRNkY/GB0GP8wcJizQiOkYL9/gST9m7Hm3/te7+ut"..
    "JHhT5zRzMcQ7KXzkzeJmbewvGoXETwuj9rsjQ3R1UzMGtHKrUHvr8eRIhcIZfnaLJVKiUQgE1to0Ec+XMbop/1r+2QkzmKb8jImQ"..
    "Ez5kcDXk/t37nzHWfJV3WjJE+msDh7GjWEQjJ0aVQmge21gn6t7QGDQTYUepiNuPHGQe0EIKj+e6f9f+Z7EG6dl8czYXcC7O5NH9"..
    "XLcfZaNnPCHPKCmtl3hSfuWUdnR5vnMHL6aqOT3weKTyDt6BbCCBvIpw86F+HFZaZzwpldGviBFxXn5bPpzLIcq5AFCxFJPbkFsH"..
    "Qc94RIsLWptO3xe3L2lDN3eMjYmZeK5PXKjw6QcATUKgV0W45chB5KPIZKUU2tpBa+x5yUlSF8pne02tMDhV+NCR5AeTwlUatswv"..
    "5Bd/6vABvByU0Mx5uE22qk+SO7gtc2uwmOBY/+bDB44pDxsCuMopH58ImVX5+a/XxENSoIckKB1oo1OC5MebFuGK+iy4cRa4rhEb"..
    "w4kxh/jsGFBH5FztP4sF/OPIEMrG6owUUpMNbWSv6tvT94PKHGdb+YrMf4bHjsldIoR4QAhqjZRWJVjvwnQ9/qixEas934FQTtpc"..
    "42Y217clNF9ZQq5BWPm3VIRvjI1ge1BCBqR8T3rG2KPGmGv6dvU9Pl/l528BFZlwUFL44n4pxNlWGztmjGkUQl6WqQePLunF29Xc"..
    "mprQNa2Fw8SdBV5pVpzBe1cr/LhUxI9KRQwboxuF4DNApLV5UZO+/sDrB3YtRPmFAxDLxKOyXwLhz/gUSaiMLlqDFinluak0Lkyn"..
    "sd7zsUiIcVbiRofbHUoexIDwud/Kd2b4+pAx2K0iPFUu45mwjKNa6ywJpDwh+dQ1LL6KEfx1Pp/nJqeby1zNfqLM1ShryTjTdvV0"..
    "XWBgvigEXcTKhNqgZIzyiES7lGKN52Gt56NLSrSQQFYQUsnruZtQMBYD1iCvNd5UEfYohX6tDWd2GSFkSgpKmijbhRWf693V+2Qy"..
    "qTmxfS05XgBiK5p8XP4jsPgEgIsl9/GZC7RhN9Bcq/AeNVeWrLyXsCS3oBkEzuS4BcdFXZqIlXaWkWynbydLf5fflf8P99apX8xY"..
    "oJwIACoy6QsTnT2dWw3M7xPRbxPQI/mkeOUYTHIgeqoLcClT2fCIzwBit4X9CRl6gLPRiR6zUJOfKicSgFimr4zM9bivzGwFYZM1"..
    "tof3HUG2mUB1DhTYgNvwluwhEPZy89LCPte3tO+1Cd85mmRpJ0pOPADHZMYvTfH+I2/B8e28EeP2IqolLyfhm2InkgTnIq4jPdPX"..
    "5qaBxhI3Z+NT1SdRTqYFzCRzSQXek/fkf0H+Bww87RNzpMXZAAAAAElFTkSuQmCC" },
    -- star badge, drawn for Cindral
    level = { file = "cindral_level.png", b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAR/ElEQVR4Xu1be3BexXX/nd37+F56yw/5gcHGCOT3C2IeliElAZpA"..
    "JkEwbUM8GGxcXmk6aad0kirqdFpC0wmdTKfYxh5ImqaJDANDCA2Y1OIVjANINhZgg11jjB/Ysix973t3t3P2fpLlF5YEFn/UR3Pn"..
    "+757956z5+zZs+f8dgWcpbP0OVKzgL3+X5Kho2oP/D6y5IysuH4igExi9h2z+E62nToAvgcz0v0ZefdrapKsaGLmsqVEsp0v/m6V"..
    "j56NKA1wwxGhSF7jEj/Z7W0DORPtbxPuzlQWL0Dbo4VSL0bME0bWAxqb7egnD/s3kPQnQquQL/6ePOx9zXpB1GbEaGQN0AYdaWbu"..
    "McYYUPRnvwN320f9bUaGRs4Adn636LI5yxcKx70MOmANJQgSuggSzmWxOcsXcpuRjAUjZ4AShcrcky9qwBjFA2+UAQwpCAdCmXtG"..
    "ZtyPWY5GgjjZaTF+/ZJJfjLRObGuJvbejt2onzePhCC89eprJp5MQmuTD4GGQsfKXUAzWW84wzQyHtAIQYApBOr2666aH//en39V"..
    "XbtoJs2+cjEu+dLV7A0cBxRJL+4YvSwKhhtGpG8jIYTQ1qJMzfVltbWVt866YJzpOdIr6qdfhHGTp2D8FL4mIygUBExoALq1pn5p"..
    "GdraVCk5OqN05g3Q2Cx59JFM3TTlvAnjqsvjOpPNCVN7DqTrQ3oOZl5+OcIwFASjyfHrcr5700gtiWfeAG0/ULq5WVDMvWva+XVG"..
    "CkA5MTijz4HRCvlcgPr5C1A5ahTCgFcGbYj0XWhuFvzuGR1+4AwbwC59ZJxf7b6yprpyztRzakwhl5NUVQftJmCUQrEQoKy6Ehct"..
    "uBjFQkGSUYaEOyf5+N4r+d0zvSSeWQ9oaLBlngqCe6dMGovqipQ2JBFUjEMYKmi7GhIKeYWGhZfCrgRKaZAEhL7Xjn5DwxlNi8+g"..
    "AZokWlrM2IV3Xygd75ppU8YYowLHKa9BRqRgwhCaUwAAhXwBteMn4rzpM1DI5x2YwADOtd705ReihZfCM1ckfdYG4AHnmEeYV8W8"..
    "TVdvbkVVdYU3ddJoZbSGqRqHdIGHHlDKQGnD67+9GhZeDuk4HAYUSdd1JFZEXgBpeUYl82dawA0WDygJ5eSkk9AE4EDD0Y6M7jRo"..
    "ZVftS1wIeB1B/fV/Vbb93Y9vmTK+ypQnfeklkjjkVCJIhyBJMGyFUqqTz+Ywfmo96s6bjL073pNuTLBz3IL6pd9H59reY/U2hKab"..
    "BA4cIGBxFCe5D0xRP/qmzWmnz8kN0FeXt1qO3MUSoxJje/+kRDX1S1OZlFMlFFXt3d3zZyS96mnnj9OSSPi143AwZ6sfqONWea00"..
    "Yn4cF15yGfZs38YrohbCrU7G9N+ZGct/oUgfTsbih7om7cuglRRaUVoh2j5poSCgSdgBs6q0nrCqDM6dGpq8ClmbzGtVLRyqIaNG"..
    "C0KdhhgD0GhA1wEYA0PVINQSkCKipDKEVNwx937rS1Q3qgri3LnYuFfDFcdBPyXzCiFQLOTx+I/vR7q7C1I6xlhXURwtc8YgDcIh"..
    "GHQRcMAQ9sJgryC9Txvs1YK6XKUOIRY/2HsgncGuR/OnW0aP9wALSyVn3P4ncLwvQoVjWSEANQFUtSOQApFHwgdIQFCf/biyZeKo"..
    "xpcGPyrkC3r0hBpRk/JRNXo0tuUdqDAPx2H3P5GCYoB4WQXOn7MAr/76cSQrKolMqMEVA4k4iOIAjWLZ/D7X0pFYAwEN0hqaEJpC"..
    "kE5WeN2YtewgDO2HdPYhLD6f2fLwL46H3o56ALt9a6tKzFh2rXBjvylxtsyNiWYBsVZGcxGn7T2t+Rd7K/FvY/jTkC3yuc8k4Hou"..
    "brn5Gsy66sto36f5xU90OyElculePPfIQ+j66ENorZg/XxY0IIIhEnyxDGMHoSSLCII7aRta2NH+7I+bOshfl92y+pk+XbnVUQ8o"..
    "BTVJqDNs4SCXBeBbQ/C01ZrYPVkxIR3puC6cWAxuLA4/noCfSCKWKkM8VXbMp+vH0VNZi9c+MhDWM04++n2kgxB+sgzXLPs2jhzY"..
    "h0Iui3yml41C+fTRz0I2Y58F+RzCYtFmkQwwsaFcP2aNA60iWwAFcuMJ1s3+GhDAB8YAsiXozPfjSUq0khO71gS5EEI4OgxRVl2L"..
    "aYuuhheLgaM5K8yKu74P6Xpgg5RGpeSV7DnRdOD3NWc9xxGXiEycDwwkCxYJAcdx7ScPbTSSzM56mlVYBUUuoqwh2CBFvvJ5bH3h"..
    "OfR2HYSwS6oOyY07Jsw/kzHZJmyekiutEn1+cgxF0HRjs5Ps3vcwSX+JUVyiQ3LKdtHlV2HBV5qgwtAKZw5Gl6aIVbgUB/qJOx75"..
    "7dFoYX+yXZDhfAdA0uUpE4WPge1Oy9NOgwhXk64L6bjY9PQ6vP3iehbCzBXJmGNU8aeZyjG3oa2FdTkGfj/ZKmCLN87Dk7OW/yNJ"..
    "7z6jLIRD+UyGzp05H5fe+C0rTIUBSFicc9D5CY96qA08SVg8JZphG94voKAMXEEneMOpKZLJBZXtiwrx+3U/xc6OTYglk2xKQ9IT"..
    "Jgx+mNm88m+iRMqqe4y/nWoZJDQ1CQ6KyZnL74V0/pWXIiLSxWxGjD7vAlx2822Ip8oRFHIlI5yeWBhPBA5n911Zhhl1rn1py94A"..
    "9/9Pr3Vzmz6enlVpOig4fhz5dA9e+dUa7N+xjacnR2lh64kw/E5my6oHS0FvQD4z0EdPTWQh6raWMDX79hsN3J8BiBEZVcxlZcXo"..
    "Olx68+2oGD0OxVzWruGnI3b9TNHgO4tSWDTZR1gKC44AXthRwIMvpJHwqDSVPpk4pnjxBHo+3otX/uthdB/4iH8rThwYfIIOlmQ2"..
    "r/klT2cGZE5l19MnQhGDMDVj6SLteOsIYhQZrcJiXvrJcnzhxlvBHsFBiAPW8ftbfb8ZFTmSN1iyIIGmWQkwFtpnMrYDP1/XkcUj"..
    "m7KoiJF9fipeHAj9RAoH/ncbNq5baz3A8WJcR0tjzEEKik2ZrWs29PX9k0x5egMw9Rlhzm0XGe09SUJOhQlCFYYOr9vzr/8mJkyb"..
    "j0I23R+U+ojdmUe4O6dx3UVx3H1Fys5z9oaBAY8DIMeHf3spjac7c6iMC+shAzvItQMHXVb+w87X8fqT/wGlAo4BIchxjFHvw4Q3"..
    "ZDoe3joY5ZkGZwBrhEYHbW1hYt7yOgrFYyTdhVDFUBvlaKUw8+pvYPLFixGlD6VQzyMrgN68wbyJHpqvqehf+ljZnrxdR1AeE/3B"..
    "jw3R8tsj2PRBEeXsCX2rZ2lFd+MJ7NjUhs3PrrNJkyAZMq5mdLBRU/HruTfXftTX19NNyaEZwBLX5a0KM7+ZTFLq5yS9G6DyjGQ6"..
    "YSGPCy77Mi5s/ApCXiK1scrnAoNzqhw8cH0lyo5T9L6nDlsPuf+rVdFyyRAVAb0Fjb9+shsfHA4RdyMj8HLnuB7eeeFpbHvpv+Fw"..
    "sgMKIX1e5p7KBIf+FJ2t6f4+DpIG7wH9ZDF+HhdKzF7x70K4dxhVVBzAi7kMTZpzORq++A1eoBCEGmUxiX/+WiUmVDr9o8mGeXBD"..
    "D57emrNc/7ghjr+4sjxSlDNbAvZ0K3z3icPozSu4PIdA2Pq7x7HrjZc42Nl0nKQnjS6szrSvYtxAR4cthraXcPrQfQKxAHuyg7Lt"..
    "D60wKt9C0pWcvHmJlNn5ehve3vAkSLoIQoN7G8tOUP4//5DBEx1ZpDyy1xObs/YeG4Y9nQ0xvlLi241llgfzYp47/7CBlzmbKFqZ"..
    "Kt+SaV+1HGjGcJS3HjdITzmO2AgtFrDMdKz+AVRhBUhmOUa5ftx079mJXK6IirjA3ImeTXw48LGC69/NYfXLvSjzySrHF3/ne+vf"..
    "ydk23JYD4JyJnuXBvA7v2cl1hY2DVpYqrLCyoz3HAWDM0GiYBrBk0MrJRbNId6xeCV08CCGFDgOTrKmD63k4lA7x2q4CHEFwJfDG"..
    "7iIeeO4IfIdHOYLD+i6+98D6I7YNt2Wv53eZB/NinsybZbAsK5M90fZh0LnTCTRYSOwUFO3fJWbdORtQE6OdTojUqPGM7lt//uGz"..
    "3djckLDv/2Zr1mJ/UpSie18E0tG852fff6oL102L2j/TmbU8mBfztB7LMkhOZJnZjpb2kusPNnn8jA3QCBHt54dzSPpkVCGUruck"..
    "asYhCEIb0HJFjZ9t7LWCk76wCU/AOpQKIib+zvOejZAPzID2UTHFvJgnV51Ga0U28hfmAGg/2ofh0aeZAv1EBpdYpEIpuIky+GW1"..
    "UX1eck6e43zxaIYqKpN5tG0lWUKE+R4/4zZH27NX2H0Fy5N5swxbXbLMz4A+3RSIcmx25Pm27tehiFeMgvSTtlKMhtn0oZdHZ6rN"..
    "cUubAtYF+mrkSCN13OLMeALzZN6F3sOCgRUrk9+M+jBs+jQeYAu3xII7x4BMPVeLjBqxq/JhB8b8tYpG0H7yZUfUQHGIFy7IjdmL"..
    "v/M9uz/Abfral95lXswzXjPOyrAgKZl6K3sotfhJaPgGaGqy40SBmkHCTdmeCUHx6vHg3a1IGYtKRZ9WcQWGL4WXQO+BPdj+/M/t"..
    "1XvgQ3uPn3EbrvROeFdpJKrHW0gukuWmWLbViUv3YdLwp0AJVzNGX0zShw4C7fhxEascgzCItr24pLOzoJTiSS+OYrYH+1//LQ6+"..
    "8ypUMUKtu3d1orb+YoyZ3gg3WRHdZ/xBCIscMTFPv2KMrf95/1C4PoMdFwN47phNmiHS8A1QOs1FwCUWulIheeW1kPEKC5kxWeSY"..
    "IWt2c63w8bsbsX/z71DoOQjpxthgUTutsf+tNnH4g60YO2MxqibPg2CUhw1RwgM5pjiJCnjJKuQO7yM4Fl2OAuGnOFk2XANE53cm"..
    "LYnB0CxOw41W5FeOAaSP0I4s5ywuhOuhd//72N+xHul97/E94/gJZUg6dmuMSUo4QoRhtkd+8PJj1PV+O8bM+iOkxp7PyQ9UWLTx"..
    "TnoxsIzsoT2cNTDKNQuNS2Joa2GBx8MHg6Jhzh1OgIBkuT8VhAk2agEiVjU+CnragNyEdffdv38MO9evQWb/DjhunDc9CcJzoM12"..
    "UuGNpIOvw5h3+R4/c/y4yhzYiZ3Pr8XuV9ahkOm2vKINVIBl2ISIZRImJLv8qZGmUZ+GSsPzgFICZIC5QvqCEyDhOI5XPhpGsG6E"..
    "w50v4tA7LyDIHIH0fE3S4WgvocOMMcG/ZPLFH+Fd3vTk3d+m51Je9V8C9F0It0y41qXQtX2j6N3zNmouvAIVUxYwQg+WwXC3MZpP"..
    "mDpaF+YyrDjchGh4BigRiVICxOBkvAJe5QT07O7EwS3PIndwN7u/kX5CUwQd8y5Pq6CgOf3mmrcti/5N2NZ0Gvj7shlLf6mAFkHy"..
    "ZgY1HV8qFeTFvjd+TUd2daB2xtWIVU+0ssJcD8hhON18AcCjQx35fh2G+aKdb8mZy18j6S7QQVZ7lXXCr6xDz8437GwUjsc+Kkm4"..
    "MDpoN0Z/L9ux6mkrL0KXBgKV/QAsP07MXnYtQf4DCXeusSdKjdJhkfcmUH7uHBSO7Eexe68WbkIYFWzKbF7Fq8GwYsBwDBApP/22"..
    "MUbI7SSozOaxxpBWRQjHZ/xckPBI66ALMP+UTXs/wXs/KURozcBzBMcT4wydZFGnhiYv6VbfZUB/K6Rba3TR7sDosCCF9KKND94H"..
    "1KaXtJqaeWvN/uEYYehBsC/pIDldSKfMrmF295CMcGKKeJ5DkNHFtZqKc7PtK39klbfuzvvzn4TY8LNWZdt2thYzHSt/rMP8XKOC"..
    "Nawx82YZpV2f6AwB94Hk9NKUGrI+Q36hPwHiuUdC23O+xoQM2lmIyqiXCeHiTPvK2/Jvrt1l3Z0NdJLDCaekqC3xu/mtj+zOdDx0"..
    "O6lwkTHqJZZhAUKWybJJaNsXpoGnVgZJQzcANljWRDQJ5AiQkeTEWMk9UIU7Mu0PXZFuX90WjbghRpKHCViY6F0+DtMk01sefjHT"..
    "/tAiqOJylmVlkpHcBwKdG+kb9W0oNHQDLF5sk1MNs9qE+V0g2aN18UGSena6Y9WqSHh01sCe8/vURIw8qb6TYumOlatZFstk2dwH"..
    "TSaSW+rbyFH90rLEgjvH9gscif/5GSDDyuZzxZ8PDfh/vz53HzGKpsVRcZ/f/x5GZwI/N+o/O3iWztJZOkvDov8DJjzgoojAnwIA"..
    "AAAASUVORK5CYII=" },
    -- from the user
    coins = { file = "cindral_coins.png", b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAglklEQVR4XrV7CZBdx3Xdud3vvb/ODsxgABArSZAEV1FiFNsyKNqU"..
    "EseKspiUHVZiMVUm45Ri05JLirMUiCRWeWFZlcRRyXFsi7YSy6QiVeKkLFNOKMoSSVAgBZIAuAPEYBkMgJn5f/7ytl5S9/b7EERS"..
    "FkUxDfxZ/vJe9+17zz333B7C2zQ8QNi7R9O+R8zxf3PNja0I/8GWdp3X8WNRLfpLAu1f3Lr9xatvf7C4+JZ+LxSwR2H3rL/38IN+"..
    "3z64t2lKb2rQm3rX9xiyiHvhieBP/dvr7khQ/rYy+WSp60hMCu8cMke5iuKjiOKDiJPHMo8DE2rmyPQ//4vuay//8N49ET93Mx5x"..
    "2AdPYPv+/xk/sAH8A7dpuv1B+/CePdHVP756Xw3FL3YHKWq3/H03du1uKk+fdNmpRXKnTyi9sog470K7EkOjUahoSUXqUBQnjxLp"..
    "x7Na/ektH3v81GuX6m+DxlV7CHjE0dvsIT+QAfzePRG7/CufuGpLa0zd3ywHN69Qw07+3X+iJq6aIj98FBRPwEfr4Uzb2z75/HzH"..
    "lydP+Pzkqxorpyjp9xEZg9J5pI76Ko6eJ5084WI8Zmz85LY59TLd/WQ5Mgp729tphLdkAO9BD94OdfuDsKf2XX1rjfxnkXY29ucu"..
    "N7MfuidqzHTh1r4OUgQ4C7iCEQIUNYB4CtAzcGjBDgpfrg5cfuY8G0S5pZMq7nYRlwWcBwalsjqOXkGMp2pJ8thyTv9r175nj468"..
    "7u0Iiu/bAA/cBs0L55sv7Nv98dgWv1YOexTd+Dft+g/epZU/DKRPA7oOggc5By9vtyA2hC/gfQmQBpQB6QxINgI0D1PUfNkpfHF2"..
    "yWWnTpA5tah1Zw1ROkRMCnkUr6al/sltv3r4UcaJ9+57xPygRvi+DDC66Suf2DHRqDd/p+GyDy1nxk184C7M/PAHlB18AzAnoFQC"..
    "8CLh4L0DwQDy3YM8G4SBvgTBwtslwBwBfCyegWQWFG8C1Do4G3vTS32xuuZ7h5539qnn4rheX+kW8S27fv3w02+HJ7wpA3CK++re"..
    "PZotfuxfXHZ9EsWfS/Le7rXWjFn/M5/Q7Z3Xku08DEIXUAm8NwAZKG9BvFjv4MQg/Bzfkj0iPE/Q8P6cGIH4c2w05+FRB6lxUDwD"..
    "RLNAbSMW//Qxa/cf0qrdPG1LtWfLrx15mQGSKo98K+N7GkBSXJWKXv2XV/7D2NtPu0G/ba+80Wz46Y9HSXMMpv8YSBUguZyVHead"..
    "Jh9cH7ww1QApBdgB4DLAZ4BjT2AjxACW4dkIkvF09TkrHsQGgd4CNf4OnPzi1y196xWt2vWXe0N3865PvXTq4rD8fsdfaYCH9yB6"..
    "7yMwD9x2m77p0sP3NXx5T3c4xNiPv8/O/sTHtS+G8NkBkNIAeYAnzLEuu8sLh8Q8xZNweQd+eArU2AgVNwMGUAFlh/COjVIC5jRg"..
    "D4shPRuBFAQ9+dI+B6k5oH0dTvzxN2z0woK2zeYz/S5uueo/Pb/8VrPDdzXAyLUOfWLHlkmV3B8X6c0dVbezH7pdTdzwI+LyUBtB"..
    "ehPg+sF1ZcVh9wPoGbh4HH6wAHPsD0H5Krwek0xAtQ1iDGrOgurToLgGpTTIngDKA4DpAzbnlQMUB4PZEj6aBhq7cfxzj5naq4tR"..
    "WUseO9aL3/feTx8Z+L2g7zdFvqEBRot/8aOX3lqPo8+qQW/jcPNGs/mOD0f1+c1wy18EuUfh1Sag8bMApsIu8tUq1yfwZNvwg+dB"..
    "S/8TsAyIBFcUcEUOXxbwhl1cg3QTSGZAjQ1Q7XlQowEdp6AoB1QKFKdBhq+fwDv2KOYWl+Ho/Y+b1uL5KE/qX9nWHftb984/ae+t"..
    "GOmbDYXXGWC0+Jfu2XZ7XcefHw6GVHv3DXbzT92hlfawa5+Hdq8AGAOQwtEU0LgTjiZBLq3u66G0huvsh1r+KpSK4TlMeDfZRiFa"..
    "ggFMCZcX8EUJWxTwlj2nBsRNUH0cVJtAvGUTtHoZMFnwBE6n8TgMtuDY7+83Y6u9KI2SL+6478WfevA2qNsehHuz9Pk7DDACvIO/"..
    "uHXrOEUHy6Icn/jALW7D+/62toOzoPTPoHBGSEpA7BjwOZxit7wTHlMh5rWBP/fnUJ2nQAJ+jGscFkr+B2wYTdFLQnCM/NbDFfyw"..
    "YhQ7zAFrgMZ61K++Fto/J0aDiiUcVK2OvNyMV//LN8vxwTDuq+Szl3/qxTuFOr9JI/B0RoNwBMQWaXj6fWUxoae7bu7Gy7QbLIDS"..
    "/w6FDjxNgagdwIkRnuogtwIM/gCQNOiAU1+AWn0Kilqy+LxLWP0W0H3GofccYXgMyM4Qio6GGUZwToMiDd2MEU82UJtro7FtEsn6"..
    "CXiMgwZ9pIeeh8OlIIpA1kKpCD7NUYtOYes/ui5e0Ylp2vLDz//C5f+e0yKn7WqSf+W44AEP70X03n0wB39++69MxeqTfTU0M9sX"..
    "o4mf+BUkcwXUcD+8GhOgIwYlmwG2JxvJO8gpzqsr4JZXoIcn4KMmFBxsobH8zQL16Rx6XQLXNbC5lwdKCplQkdBmNoCEhfWIJmK0"..
    "dzTgekPkS5w2S/jxWTSv2ghtXoX3igNNPEQ1mhh0Wnjldw+aaSDqevrVq3/76L/yexHRPmZh332IAUZ59NBHtt9Uc/hGZi1Nbj+n"..
    "4lpK4+//ZdQviUH9x+BVC8FH+BGFfF6uAHEL3k4BZ5dAZQbomuR4ihSyFYXlx0tMXGPQvmkSKHjFBBgHlBYmt/C5hVmzSE+WiNa1"..
    "hTlmJ/rIBzFmf3gSNEyRL5UgNsLUejSvmgbKMyCoYAjroJt1rJ3ROPp7h810pKK+p4/v/vTR3/xeRlAiZAA4ddd8E6X9bGl8VJvo"..
    "UFzL2dNgiwFIwIuzswI5BXgGNK5u2kBtK3w2AX9qEVQwA6wBllGO5LuueVjlUS4b+EEBNzTwwxK+5PcCuhEjnq6jsa2BiVsuQXL1"..
    "LGq7pjDxQzNoTKZY+voK1EQb8XQM72Oo88sYHlkDovUyL+UVtIrg+hnG5y22/oNdeiUtTd3733jm7h13swccuEuY1hsO9dU9obhZ"..
    "cvGn6hRdaaK+aY73lTO8WPa8QUVGIrG2Y6sLlHOIaXjXhF9aguY0xwHP4eAopDxHUBFXgV52mHdfMUfgCpHfz4BWGPisgE9LqF4H"..
    "ur+CopuiHDg0L22jHvdx4itnoSYaiCYSOF7L0nmkz/fg4slwLS5PtYZfyzC1XdH8T1+qVwaFrXn3mafv3voz7/zPKDnE38gCipne"..
    "Ux/e9sE20V1reWZaE2sRx6CXXMWgnnLUS7xJzAkzG2EnL7iqSmXx7B2jEGFsIGhNwmPyNRd2n/Of8dWD06CD5ftZAhUlYpMjgoUz"..
    "JcrCorYjRl2t4syjHdTn21AtZogafnEV6YspfNKWEJD6QSm4boa5K+q06e9tV2u9zMXO/dGBO7f/JONbkN++c6gjd22Z9858Ji2t"..
    "rze7SlMJzzs4oqBZHnK3fDY8BAShQYwHnJIY7jg38n9JaVWul3An6LoHO5Id8LUdnEyYiZGXpMHeA2PhOA0ah5rP0aobtCY0kok6"..
    "6hst7PIK+osFmlvboEbwPrfQwfDlDKg1K9GMJJu4To75G8Zpw9/Zht5aoRpkHzjw4e3voX3wrzWC6qT4kUjpDQZDn8Spcja4r7hy"..
    "5QGheuOb8uJ1ZYwoeAL7OLslG220cAYWG67B7hk3FPKMw8BAWQ9lDGAMfFrADDOYYQ7FVuOQEHbooLQS76k1IjiloPQAqy8x5fao"..
    "b66B6loqSbvQRXasANXqYnkxug6esPndM2r2b1xibWEa2hW/Jcxj33fqi8oIHjkvdbr3coEAehwGDIJpVYww8HHMK5CkIC5jNchr"..
    "OIoldYnnXHgEgsPXi5oKtjQo14wAo6S60mP5mZdw/sDTOPPYIQxXeoIPfO/03BqWDy2g8/JZFN0M45tnsO6GKQwXV5B1nKRMMUJN"..
    "Q/kI5mgP6fESFDdCKHgS5mk7Bba9Z06bmbrPU3fF4/906wY2AkPGKBBUTHbIGcta1nTlZThB8MDUbJEJGDLaksT3RVmAf+cSl71C"..
    "dpvjnhceDCl44QhRncS989US4NRiGEr5oxGQW6jcoPsKCyPhs+lSF+mxM+gcPo7VFxcR6QjN9XXoqMRgiatCBac0km1cQ9QAVUd5"..
    "NEO+xHUTp+DAx6qNpMZs3SuHthno3TwrlvMuGECpMncl33jksqNFhMqc8lxcMvBZ4bTi+pwS5WdSoYqrQoZvGh4Mil52Oq4rOE3I"..
    "Vg1QMvqzQsSEqoYyJXhDQMbW5p0wSFptcCjGSiNfGQZK7BWaExq9YydA6ctQvVeg81fQmFsEzCJUuori1bMCymF1ERyHKWm05lsM"..
    "htC5uZFfWX/22x4QocDQ8I5w1hPLVYaoqLsvh6LwsMsLD6iwQHZ9RCJ4J0XbCEAoXxhASME7jTjxiBKNbCWF4x23HmQdyhzIOh5a"..
    "A3HMm2DhC4vGVAsrLgGKEnmRI1sZorWhifa6CCee7cIxZjCRKgLZSiYsUgbDnJnm+pB60QKhDmTjaM4nWCKCsfadPLubZ7+NA8o4"..
    "lxnrrZXYqdCbY0jkKsDlGXy2CqIkyF2cDisglPTIC464KBpxAwbFJHgL1/PpWajiKHQywLDnYdMCxPfKckxtnsTUrnmoZhOmrEAw"..
    "N4gjIJoYx2DZweSEtJOL5zQmuSAkZN04iDBI4G2EqFGDSmIgtTB+FkQlKD8DVZ6A7x1Cc2xR2bqCzcy13L+oJDTBgUiXUV44b71V"..
    "OuAgY4EDOXZ11i5L+OwoyJ0DWleLZQN5JNlkKebY51wpRQpJjcCPNcCw2lMCDSBpjKPTi1D2rCjjyB1qEaG2YxIzW8dRpiV8zmmS"..
    "q+wM09sm0WzFaK6rIUk0XL+UUIpjoHvao3mFgzHEZQQUEVRCMEMLn9aALe+GO/a1wFqtRaNRkJpUMMvldrfp2BYAR/fuBe3bBx8N"..
    "lM1hdekdEtnNUT4f1e5sgLILZV6BN12gfVXwBrEW26EGZc7Brz0HRMzLg7ApHIHYGzg8HOpNg3KoUXQtmhOhFhDMLYzEbBIxFoS2"..
    "INcGzUSheUkrgCZzB34pIoxNK6ye9JjfxRvAWMPR6KFqAZXs+UXQ9bvh594Jd+aAhBppQ825mi1epsTm/ho2wG6WH9lPo6EpvPUl"..
    "h0DI27w2xoEqDVa5WTh+2QV6R4IgAQPyGcinzGRApgQZFjMoeI9VF9geSo96w6IsLdKVIiyeawF+v6RELogYIA2o5OccfGbghgVc"..
    "7uD4udKK14zPaPTPedjMQzv2OM44ntOZJCTXHcBng6Aszb9T9pPBpr1Jy37ZwggOjIBQkapl1vpSxFsX+HsQIYOjK74xT1asE4PK"..
    "LnzvcJB0RJ3x8DoKIDlKhVVoCNIzt7AOSdOJajhYYS7AEw8xLzvI3iLJudpVI3kZihfmnHwXj8tKjE2wrAb0z/O7mUazMT10TMHZ"..
    "+mtwGXOXEqo1D7XpJkm14+sdcSYyRRmA8ObQhY4SFPnARYWzjNg8gYpXV4uwhneA2QzvLKcJDRQduLUjUO1dwSjBDrLQ1w6Ryg1Q"..
    "ix0i7TFYZf7PRrEgUkh7GYa9FHlmENciNJoJkloi1YfjrOC8LLKeRFDkJdYbdWD5BGFivQblVaXC9CSOpLCy3S50swWfD0GtOfj1"..
    "N6BhXyVqeNgVt/vR2zY3aN/JlG0fRdGK8fm6gvk5nPfOe5LmhQv9GxYc2EXRqCQs3ngkoLwHZ18ATVwB0nHYPY5h0Qskuiqv4cUC"..
    "sbaI6gb9ZcZIC116oRadM33kawMo1g66Hl3voZUWfJD6goPNODRbTWy5hNOAx+S0wrmFEjuuq9oHXFNwac04wvjb6QIbN4XCzAyB"..
    "+gRqWy5T0fTz3p2xm3pD7ARwCHt5CosovXU5W1qARtyf2WAoa5m6Wo5PdgnZ5pCvmZiofA1YfYGJPzwLn2Wl60mp68Qj+GcucNjX"..
    "ay2PfsehHHI5zMSHFxvBGQZAIGJDMckqrYRe7DwS59HShLXlFCvnU/nM5DpCb8XB9Cl0n5hBei69A5m1q53QmvMF53H4rA9qNtDa"..
    "uc4l1ilrzfVs2K+yXvvOJ7kzTRnvUoj/CgylpmcLs0gZVCXm+8zWZPKyOxEo68L3j4cCShpBClSFk9Bpx5khXLfRchj0HPKuCRjA"..
    "ckDmUfa9CL4sJtk05H6bkzwnz6fBMKcX+jBrDu12BBjC6hLXBYDj6QUyF4hqpwPkA5DJQCYHcSou+pjcVuetBWXmplGoikjgLEd5"..
    "0OdCJRjYoHgCV1hsAEH3ChmZKFVFMicfVfTgGoBf4QlxMI5QsGKF/KsBWmMOeaow7DhMjmm4zGJsZhxrSynKTilRIwEkX0KbhQGS"..
    "FMe5QxRpySi6AbRbhLMLCus3BZCVoKsyrxsO4NKeVJSSltkAaYGJTXWyiUZZuHeIBzwSKAxvfVbV8/6CEMI3Z3dkQ6T8JZS7EIJU"..
    "5V8xFMu+BfTmCG59E2ZoxEmYuQkl4E64eKNHs2UkJNY4E8h1S0zoEtuuWIfJDeNYNzeG2flxbNw4hk0bJ7Buuo1GPYFyEdI+MNFM"..
    "ELFxM4d10xpnT7KuyNUl40TYEl40shK21w09yTID2QJIU2aSSk3GKDN35R98cOvkPsCJBxirmD/BclHC4RlxXz9UcFIiS1iwy7pK"..
    "DJIWUGhkVrhB6RDRtiZK40FnMlCNQ0E05ECxc0Kzwcox0D3PipCDMl4YHuvHzblQz4c3V4A7Fmi1LT3PH7WEQc5KOTwzTTj0nEfa"..
    "1UgiJmsE4pyqAqGynTXEY4nQcYHzskQyUVJ9vu6Hx9PpqW6PU9h+8QDrXC5gJROuwLtCYFcorL5kWb0Mxb3E/wjEQriMNABKU8Q7"..
    "anDranCpCbxAsksAwnrsENeBzrKFzxwg0jjjlIVbK+EGLJt5uNSGx5DJkBFDtWuMOEyanLy/3YAUVcuLon8EZY6zdJWF3GAohI07"..
    "T1x9OuYyLsXk1qbVTLxKL0AoBlAOKQMcs84RE+TrFH2F/nmFlW92cPTLDtQeE4LC4CahUbHF0WekGz5MEe2swc/Uw24xdkgbzCNW"..
    "Do020F1h1YdADYLSDirm/M601EMpF/K9cPwwQanrhTWyCsyKUnhtelzh1IIwKfF2BkbNzLWdoLZpCkhzAVtWfRSHQTbE1FbWD4iN"..
    "KKWxhID3dhgUHvKyOFZxM410WXIhahNA5/FlHMM6bP+xMWCtLxWhyIYX40GlIyq+8c46Cu5inc1BMZOsUCS2Wg5LC4RnnswRJaGY"..
    "0YrTIS+er8Ayt4fmAocVN36ei3CqmCIDHXnEOWFygvDCAu8mQTHnD2dR0Ni1AZoVuzSH552SxqwDDTKMr28r11QwmRMPCBjgKLe+"..
    "8gCGgYKQ98T0oNjDloR4jLDy+HkAs9h2Sxvo9KXYGdGeYAihQ+IZHA7JpXUUxkOfy0WsROGxYQ54+gnCww8bUYNFN5WsehHqj8p1"..
    "WXToSMhzbBB+TnlEilguwF//0UTqEGUJBXPkHetQm2oC/SxggqhT7IkOPs8wNmapNpug91J22ZfeM3WJGICsH4qOL65KgrikuP/G"..
    "UhfHv4c1HrVxYPWJsyDagG0/OgHXWQWpYARevCS/ShuTWmKYIrmsgcIoqPMDGK9x+c4SU3dwKgoplz3WWgVjq5+lVGDjCDijLFkp"..
    "Du8p+T2GJLvkBbB+DrjpXQYu5TrDoZhpoL11El7inzeEFz4CcG7ENGBMhKwvFdTYcFi2QrPA+5QVEU6F2YBzf3A/lq4rwJc9YOms"..
    "1ias7j8jp7q2vWcGfnk5tL4lMYwUoZAlhDtkKeJdrZCmzg+hYoWN6xmtKo4wOg4zEhcuEIHXdO4FUaueg2iT4fMm80Jb0hahdtkc"..
    "tC0CdZdyvcoqDMKFhZ6fwcEHVlx2dKiTcf2nR57svygGKKxfrcFTdzny402u5YOo6blxxm4t8lh1/sMCyRih88QijtNmbPmhDXDL"..
    "pytPqOS0QGHCV64d7BD6qnHYZwF/bogy4S5TUJzYaIFzVGsSLZ4pbfXEt7mX4NEFMUZqS7ajQlGzUNs3oF5T8Ck3UsPmsdvzZWyZ"..
    "Q49N4+xR8i988QzFjWhoVPQx5gHSG7SwX0itPzvsqPjUqdjyRYMsVqm7ku4qyYy/M6KzJzxxEice81AzW8TqI94gKbTi+uKB7H2D"..
    "HqLdk3DTLVBWCpqPhFSWw8OjIlhib0Z8Vo9Hr5HolVwaa1kcp0FOSAZ2roXGdCMwQBsOXUjfQSpZrgciuPp67L//lEsKr0pF/+6O"..
    "Z7tH9+5BpO4F6M4X8lfz0rwfyp3tnNf65InIaiYUlUJ0wRAVVZaaqARqLUJ3/wJO7DdQ63eGxoYYig1YhQN7QNUoxXAV+ppJ2Km2"..
    "sDnZafZWq0SKl4/IQQl+jl8bGT4UWRcOnUkIhwyUz0SoT7WA00tBJOXJcfHFadPyQQsDPb0BL3x1YJcPdHRRxzNpq3/fA4De9wis"..
    "YjfgX+48Xh4sTO39mvzZ1WXSJ45rG4nwGG4kNUK1sCCeMjACuq3Qffw4Tj6RQW24MkjcIm+zHld5bdUGkwkOOoium4WdaMKnAaRC"..
    "mFTnDJhqy4HKkFW8rzpQkgyrHiVnH0MoWx7x3CSiMhe67s8PQTn3HtgDKchtyRj6a2088bkFRDXNgfPP7n6S6VdYmkDR7YDdC0R3"..
    "Hu8e7JbmVkV+afWs0seOsScE+TtUw9WuXmiBMUJ7xC0GxmM4ub8HNb8bIq5IESJ1RsUIQx7n3EWDc4iun4ebbMM4BcPZgOedc/Vn"..
    "YYdWBE47MHC9Eq5nhTLbnoHrG7huiYIDd+s4Ep7fIBUGyO15v5KHMwh89qjwUFPz2P8nixZnc53H+vc+/FL2Nd5wXrNkwMoSMtgI"..
    "+wDzu5viaxNSD5XGz03Okt1+qdHOc8OBRIDkEpQfgagwXfMiRpSpx9Rf246N79oAd+IIFB+KZIpXgV2logZ6nDTg65Pw3FdcPx9a"..
    "6qwPSo+QcYNdvtIZ2Z1FQ2SdgUvbEmbCIJ5rQa8sA8t9qRpZ0Bbs5B5AAsTrNmDh+Lj7s3sPoVaPzimb7D56urfK02HPf50BLjbC"..
    "f9zcumbMmYeM8Rsm5mB3XG61EAripmWVxhSzOKazVSUWE2zqMXHTDmx81yXwC4dA5RqgQ9+A8Z5bVqHeYGITqk3XbkFtm5X7C20O"..
    "FPMCjkhiuNB5DQjPjRGfsfRugYEFunm1nRx6Dj6uwW25DA/865eteXWoi4b62btOZH948e6/oQEuNsLvzMbXxBoPmUJtmJp3ducV"..
    "bAROk5BujtTvbARpk/MhBX6eYMQIWzH/rsvgFg5D5ecAnQRNUXBkpJ5WnI8pXbsB2jxzoeqUU6eVIMp8Xo7LilIVLMgAxwcypNbg"..
    "YGaVqVeKF7CKHG/bif1fye3B+xe0Htf/9+dOFz/22sXzeN2Bgco9DIfD3WfLZ9ccbqXILS6fIv3yc5Hl838BrSvUHnWThAITWF7n"..
    "bnDvwHEsHXgJtOVauPpGuDIP1a4sZFRB8kJYt+czSAX8wrKU0AKAXEcICHLGD+cVpIASjaL6XrXYuJ3mubXWiOTnaHwa5881/be+"..
    "cBqqQTkcPsLrYi374pD/rga42Aj3LJWHSuB9UeQXz5+0+oXDykZsBP53cUN1dOlqkVGDsHbgOM49+Txo0xXwrW0CTKPuscjhApKh"..
    "WhRX6udwJ1dFMeZw495ByOnVuQHJ8SG9MdITN1pFh+QmbqgkuWWOqTl87Y9PON0vtI3oN37uTPFchW+vk61fwzdfP0bA+FtT8e6m"..
    "9g/Z3G2c2aztlddazRqCACEzYa7SqrAI4BjCoSw8pm7YgnU3XAl3ZgFq9WXBkdGJSeYMI6lN8IvBrx4Bs/Ug+XKPIEjEVft9pEkE"..
    "wBPeUB3EEGVqfjMOP1Vz/+c3X6BoLHopO2euXwPyfVX38k17wGhwVmAjfHS1PJxn5lYd0+nzC04/93RkRaMLx4OrVMmTYqU2FDpc"..
    "W0Q1QufgAlYOPgc1uxluZlfQHIui6gTl8MLfSzkjJGeI+hlwek1yOqvDnN5IXufPjM4YVYesqu4S5UYOSAzySXz9jxZ8LVbkoH/h"..
    "Y0C6+0JF8/rxPT1gNEae8Kl2cmUtNg+ZnDav2xLZa24wmunnKC2yXCU1vGaX4O/sIaGQmrh2M2au2gXLqStdCbygUp6kNpCmLG+V"..
    "Cy2zGoHGuOvC5aD0Laq/QeJdd6IBCPPkzJEbRDu248//68C++KVTWk3q//aR8/aONwK+i8cbHh17ozHyhF/qF8/d105ubcb2K+eO"..
    "lZuf9ZG97kY+58RxW1U1oS4eibviHTohdJ85KWExecUOeDcTaEj1NwHiNZWgUknSISUy76iHEGAMqGpjMQgfu2HBk/kdNRWOHy7d"..
    "kf99BnFLrRawv8wwc+8bAN/F4017wGiMLHpfO7mirsxDZeYvmdsW2+vfZcUITEg0T7qqkMUzOD0moaQedj1cYyJ4iBy7DdlY+oMV"..
    "LIuQEfTNUFZHQTkKbxXklDScMMcihd4KuYXjcM9/M6XaWqkHMf38PWvuM99r98Od38IYhcOvjyW7GjBfMZm7ZMO2xF7/bqutHGQO"..
    "Wj4DYRwH/p4OgEEn1O/c3hrhoLBKphEcKpVDiPGqn6UcqfRBXnRUC7wqz5Q/e5rciaOg1dNOOc4CNXgX6fvvGdh/fBugHrygWX/3"..
    "8ZYMwONiI7Rc+VCR+S1zOxP7jndbzUDGrs5AmA0gu87HYfg51uoYI4IB2FBOVF3RA+X3kTE4bkKEcLOFF88n1FaXyZ18ldzSSReV"..
    "a+GvVHxCr1Dsv+ARff6XuuXBamNfh/hvNN6yAS42wieT5PJWVP6FSf0lc5cl9oabvM76DoNVbkcz0eFF8MHKUE3J4isHrKh7ENSY"..
    "AY8EEQkPlqUCNPT7hJPHvR6eZxoMlBH6cey/7JX6nJm0D33sJOSvNfYCUuG+Wcf+gQzAYxRnn6zVLm1S8WVn/M64xSIi57pR4Fap"..
    "suL4UtZWQFkdRLkAVSOVuXo5jKrTZhRcFNF+ROpPlI2+dE+WLYwWyh7J4PD9LP4tY8BrxygcPpng8ibRF0qL3dUpO96/UOmTtFCY"..
    "wEvDjKQlAkPyx0VgiZT/krKQJjufiwcVipDL+zwMaSx47f/HR/v4y9H92fj88+1vIta/2/h/E5AaWRgjMyUAAAAASUVORK5CYII=" },
    -- from the user, white background removed
    gems = { file = "cindral_gems.png", b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAcVUlEQVR4Xt17C7BeVZXmt/be55z/ce/NvXk/SEJIIEAQBBNgQGzB"..
    "VkDwMbZg60zZPU452D3TNrYzbZU11Um6upvqVqun1eq2unV6pqa1FWwG0VIB5SEPBYIBQgjkfd/vx/86/3ntvabW/m8IakhyI6M1"..
    "s2923Zv/efbaa33rW9/aB3idBzMrAAQCmLOtzLxp/jE/eDsrZqbX+Wt//YN5qufIES75K6kCEz9qfGLXLf0vP371oZf2/2X/3ZOc"..
    "bTNdYpvO2P9djpi5h+9k/es0yOu2EyP1kWWre1ZPMvPSA18e/+Mjf9n4ZPtgXenFDsVMF0rn51Mrbqo+dtaHln992WVdTwCYOPC9"..
    "A1Hftqhr6dJSnWhFUwxBRPzr384FDLno7djutzbl9OI9tw0/cH/1IH9r2fN84Ov9duaFWffcnx20967fxXdjD39n6fPFs7+7f9fI"..
    "92ufZOYu6M6XyWcw/h8Lje3bfbwDBpg8MPbup248MPZVPMH3vfVZO/nsjMuGU27tSTgfzDg+lLqXvzhU3H/Zbr4TT/M91ef5qfce"..
    "2n3wzsnbmHkFgo4hxh8a7/pV4sQZhYDs+g7aQTux0zHzooH/MfGJPXcMfLy9H30bP9Xlzv/YWhUkAdJZBXIE22AgdOi+jNFu5Dz1"..
    "YIv7/9cQTf7QEJsm1lyzYv+yf9v1yIqPVO6poufHRDQ7D5nEDPzfDIszMsCxwcxveObTh744+YX4LXHQwpa/Xsnn3biO8iGHvO3A"..
    "TkGlCmZSoTaSw5UKqKsIPV0A5cDU83Ou/2sNNXLfHJRTWHR51Fz+zvK3Nv7R6i+Vy+UXlFZz7NhnDuyAAMTrjg8LMoBcyPdmvhfc"..
    "+Pkb7cSR2nV7Pnb4S/H9dgOugdv6F+to1cY+SoYcKA9gU4U8LsAzBvlEgXyOgGfbUDcX6PmgAQ8xgkYZic44Phrz4J2TPPb9hraN"..
    "CKUN1Fx8U/V7mz+99K8WrVp0gIhqr3jEdhDtJLcAmDrpOC0D+DS1o/PFzHxW/71jf77n9oF3No7ESzf8wRJ36R+dqwIbIZtkIGG0"..
    "MwWedbA1B0w65MM5Egf03myw6LoUhasiUgbFXIFk2oHbAUyjQDLQ4v6HJnn4hzVVH4lRXRbN9r0nPLDut5f+/fq3rf02GZqA9esh"..
    "3s6viyFOywCvcvkrXvzPQzte+srgDW2d4IrPnu82Xr9cJcMZbBpAJxquSchbQD7jQONAcjiB2mLR80GF0tkhMMsoNCN0ASQDOCrg"..
    "YodsiFAMAjQdoJnUOP5pjP5HZ2j6wBzMcsLKt/ftX/7+ru+c+971X6aA9qEAJGsQfrmwOKkBZOcPfP5AeO7Hz3X1fTN/sO/TY586"..
    "es/s8tJW57b+9bm0+uwV1B7JQImBSxRcg5HVLFQNaB91aMUJ+t6r0PX2EGQtTBzBGQfFCtoRXOHgmEGGoI1GnqZIBxyKPRp2yCCp"..
    "p9wcbPHIT6Zoun+WSosjlC7D6PIboq9d/MmLvkJE+37ZUHhNAxyzLnP+1qF/mfjAszsHP1rf09Zn//5iu/X2zdpkAdrTDlTIwoE8"..
    "cXCzGumouHwCs6GN8gciLNpQhW3mCFzor5VlwfbV+0Zg4+T75Fk4zShSRvpSDrdbIz6UIZouYWas4YYOjmF6cFJVoyqia9TopTs3"..
    "3b7k6t472Z05gfoFAxxjY8yjVWDlpt3/Zf/n+r8097aELL/hMytw7g3LKZuxMNNlpIkBGoSiYVFMA7ksvshRvdmicn0JlRzI6wSj"..
    "CFp5f/cGkB9llVQMftHQ8riDyx10oZCXcihFcFYhO2zR3Jsgf9hATUcYj6d4eM9EQbNFsPT26Dtv/sol75Lv9591BjniODmfH5Jq"..
    "Rnm0ms8u2frgLbv+ae9nj7zNXdJwN/zgImx591mkx0ooNbpgNYE0Q4cEFTLCZRnokgaW/SGw/J3diGIFxAZBEICgwFZ233Wmm79S"..
    "v+kEzhnIZQ0KhQFUEoJjA7QUSueEWPHhRcB5KcaOTiFrEtFKY1qmxlN75s7P68VZnkn+SYeNLnSYE7yBVmJltv++wfe278FFy6/q"..
    "sW/8801aNwiTjzSRCezIzhQWsY0hqFywQ1zLsOEdvShvVuBJQqA1WDlAFif/2AEOYOeglOw+d4wBwFkNYoJyDO0fkNcDVirKloMl"..
    "h9IFBtGSAnmWIzIhGmVN8b50bfIkzgUwtAM7sBM7F7r+XzSAj32ivP+hof1zi6d4VbFeZd8ymB2qoW7KQDNFkubIE4sis8hk5oTm"..
    "cB3xSIG3fLavswC5lGI+1r0BZGGqs+NMniFCmLQ8IVldvMKJXTphIu9RUHCZA8eMyqISqCuGGQuQc0rlUq/TM7PRi9998R3M/LBA"..
    "yYJXD/mOnx/bOw+se+uaH1TWRaONlycpNCU2KyvoLgNht0apO0C4yED3aUSLDWgpobSO0NjfRj6XdUI7h/cO2Ua2ynuNE+QXHJCt"..
    "LcRAx6cAo3+tpLdcfhNs7IAWoGYC6LKCWUwwuYEihyJg5EmBkWdm3wwgFFOfSVn9iwbY8Yolj3RtLL1kWwVqM3WGUlBWwIuhZHfE"..
    "Xa0sCNC5gokqaBzqxvjBJlCWmHZ+gS5ncMEeA8g6/z4SemudNwQXqmMsmfJ6C7gCsG0G1wsUdYeiTuBMoWttAMc5tAsQBUwFWTQP"..
    "tDalSM/xu7ZjYbzmhB4gIDhf3treSytPtFQTs0enUQ5KIEUgJbZgKNlm8WKC3xEXMFyWYHJ3ExwVSGyGQlxd0t78orU4tbxBFnrM"..
    "OPOe4nLApg5FXgAZw9UtuKaBOsANC9NQ6FoeAqpA2YUgaOIwZDdTrDz89eG3LXzpnXFC5NyxXXgv8fqbV92H7jye7Z9VZJm1ACAp"..
    "KBIQ62RQ9uqXhB/BaIvBh2somgaBC6Bl4fa4AWSxLgOsxHXecXVviKzjAVIQBbGkO0IwFYDmNFADuFmgaDuYdQS9FEBsQaQRlLud"..
    "njUY+dHYVlVSoJ0LZ4UnTh3zYbB8y/KDS9cvHpwZaSFNW0xadxYuhtAKrMUTBM0BkzNMCWi+nGFuvAYVAEViYeV5p8C59hnB77jU"..
    "CjmDMgeVMih1UBkDTUYxxh5Ms7kCHOcwqYbT2sc8LQ/QuyrqhJ9ceheRhFFx0G2zsV3R4VkLE1VOaID5slO2eLz3jT3PqrjNyXSL"..
    "lc6gvVt3XMdPqdd9dWKhQ0Z7KsXE7hpUWVIbPJiJe3fiXBYtpTCBcgVOCNzupAhuExKpGqccTEwwbQ0XA5kroCKFyCgEGcGsBpQq"..
    "EFiHAEwWCo2R+uapF0f+1ZngwGuSh+3YTqSJl/3GsqeKapNGjsyoiqmAnPMqlqR4P+eNAbJwlKPMZYz+pAmLAja1cFln1wUIKTs+"..
    "ORYNjaByBcwpZEMOPKS8yweJhmoAJtNQVcmWDk70hYZBZUMFWhUogVDRhrr6lCsGCj35WHw9SS5YYBi8pgEEByQvb/rwugf0qnCi"..
    "PjBLlBunVACSYoY1AhtAs6g+DOOztgKVGJM/ydBqtKFIgzINZPC77XIFlzKc7HoqIQJwneGGGJgQfUCDGwrJjEU9zmHLDoExkBQi"..
    "9UERA5W+CspLK9CZQsUohJUAtpFj6smZi13qqgsNg9emj8fT4UDPZUumZicm0Wo1YQQA51FdOWFvnVAwgstMMJFBbWgOky/UO2yw"..
    "Ce/enADOz47bm4wRxACPWahBBs8R8gwwLYZqF6iWAyhtUIic1tRATFBzDpQAlTXGe1QWFygSRRkY04cnLwCwcaFk6DUN8CociJdd"..
    "tXiX5QwTI6MIJf8VUtIexwD/N5E3gtBckwNHH5uCMwxuye53puw6EurMukI+yigGCa6mYVoiolgkrQJBKQRCgBoWQY1gphRQJ+hp"..
    "BjeAcIVUDQSXaRhbIZiQWy/VeobvG3sTM+u9d+2dl1hPPU5aQHjVhShfd/Xaf8IKFOOHJ1SEgEMbIBACxIIHDpEWPMjAlqElpVUN"..
    "ZnfHSLM2dOqAdg5KnHdhYXc2tkjGLYoBRjFj4dIC3LJAq0BYVXCG/GtdE8iEDwgbbDJsSuA5xuKeLuhSh1kKL+gKyoxprfvv278e"..
    "QBSuW9lp0JzGOK0KasXWJYe6NkbD06MTSJsxjGSCwsIo5z3CyHXIxeRS8iVY3FdBY6SJiQOzvugxLQPIgmYZmAJ4VEDPgqYddKpQ"..
    "1A3ipvPxHGkDJwtuELil4GKhxFIUEVxbwdXFOUoo92o40RWgYLRCmuc4+szI1RKN5125tH666fDkBjiOA0fXv3H1i0WaYm5qlgNl"..
    "AOsAK0lIKG0HpCRDmDCH5gy27TD5cgNOW7hp9pSW5gg0rqCHNcxUAFM3UC3ls0WpHMBpQtZwQMNB1Z0HSK7Daw4yPZ7I7zbQtSyA"..
    "4o7GYELjGVA26q6dGhp700LS4UkNcIwWK61c9bLq46orw+T4GEXM0IZhQgvNOSiWuiBAQCEMRQitQXdhMLJ3FHmbUbQyuClATTAw"..
    "A+STOTAngGiRJhblkvKhlDc7fMCnyDZ1gK+tfEFEMYFaBBUzbNOiu29xhw/kCpSHpKKAeTDRw18duVRWtWPnjtMIgNegwq8ekg5F"..
    "wNj0zvMe4JV5Y3yqn3JdZ3F/ZQnaAroghLITrGB85Wd9WNT3tdBsJKBGADtBcFPkvYHrnR0txO2NER9C3ragtoL1oCnu/irAlP/H"..
    "YpxORrENQqgjRBUhpSKwiP5QdjaxOPzU4W2mYkQbOK3y+NQYMB8GlZWVw72blwzUak3UXYsDVYLKAJWTN4CxgHFA4Ot+SUwW7qjB"..
    "8OCUT3F2ynV2fRbQDY08twi7NFzZwbKFTQq4JvuFWpmtYwuWRcM/3plSGyigUOjurcByClHbFEJVoEB8qLU1b+SiEvH27adWiU5p"..
    "gGPpUJX1VO/GRQ8n1qI2NQ3FDCMstkWeEAk/0IUFJRmsNAFkZBZjh0dAQmen2aN6MScCioXuAYqyhUvYAyQ48lhCcQHyRInAQpoS"..
    "5/FE/n5lShqNCdVyCVr0RGWRsIGF4WI6P2fgRy8LGGLLi1tOKfuf0gC+4tvOxInD2Zed9bBb1MLc0JQKioJdViCQCtVIiVd4Voic"..
    "oETiEtFTO0ztm0ZMLaDl4GYIeaPwhZIIHKIlqKTDFKVe8KJICnBKcCmBMplq/rewSgVKO69xLYeuoMvXZjYXRUQTmR5uTsRq8JGx"..
    "603Z4Na7bj1lB+m0DHAsDM75nS0vVtYGYxPTNbQaTS6pAOVuQtRTwJCFzaSoF2osLkoIjEZytMBIMgaTCavLUO0LQYsLpEg7OqEv"..
    "h0UoIa8HuFzDZoQ8QYc3tIQ7yBQwlfCQcOiQqbKqwASiUQaoiPhkKrAZMP10/Q15nC86HVp8egY4Pg6v2bL2YKM9hnoWI5C6IHAI"..
    "A6DkKVIVhsiHh1BkLRp/02J6toE8BdQKC6zL4JQCC2GSvJ46WEmhAqiZeI8sSHiGPN9hj0J//ZSwEFaZcue5psYi0wtNFiytNspF"..
    "msFM/9j5tTwWsfSUKtFpGeBVKlG68k1rH87CBM25OaiKgTIaAUWeCkvJawoD7aRYUr5pIlRldHgMWbcFlSS0C9h2AZqPY3F35Npj"..
    "AzINzh1cZn2P4LhUJvS78/kd4QRwUkw1FapY5GPAieEdEVOV22PNypGv7b/Mr/8U6fC0DOA/aF4lWnPjqgfV8mo6ODOquCwZUpRd"..
    "jXK3RXclh85l97VXd1ShEOoAk+PTmCtPQ8ca+bSBqqsOyElhlCpAdl60PwG6eWFUsERw4fjkeX1RpDNCFkvqdCijC2UjAFggUiFi"..
    "XeZkKlb1Z6dvYubAp8OTQOFpG+DYWHnRWQf6zlsyPNEaReyaMKzB2vmWlg4dorAjhMjea2UQlLRvj0/lo1DSRBEQFHWoKZRXSmMH"..
    "EtXHaV8qs+gDTs8fM5Mcb+GchcCFTFtYZFI7WO1l9RARdCBleYaAlQ8F5wwGn+u/EMASjwPutVWi0zbAfE+egko4tGxL70NtV8PM"..
    "zCSHJuzohCaEEslMkQ8H0Q8D0igVQOAiDNUnkc4wgmbg2Z9rSlHU0QbIl8zw6U92XOQyryR7tVH6BPCFj7WdKevpdBJzaK3RZSSn"..
    "Wt9TkD5bCoPa4bH1wz8dvvxUOHDaBpBx5y13qqKdY+U1K38c9YaYGB+hzgUaaJHNRSecV4ykNBbJuHDw6Wp8fAJN20LeDDz/R0vO"..
    "EhBIDlJIFpVegBUMEC+Yn9JDED1RvEPi3nGnryCP+d5JDucKLAr6oGTn5TFlKCfjeCILJh449Jty9uhkKtGCDHDLhbd4ennJLVfs"..
    "DtaUZkfGBigrYuas8A1OjQpCVGBcCC1G8Z4Qeb1AZO5ZM4dAdlJa6Wwg0mYhdb2XBck3iHyfQHZZYl16BH7hnmb46k+MQtJwYWnJ"..
    "RchyhZKrolt1+Sq1zA6ZjtBKgJeePPQGzvikKtGCDPCq6vBQ30W9/bOtccT1Oa6qEoqmsDcNzSEMQgQUIIBGSf7WBsoajE5OwRHP"..
    "L6TTGHW+YdrpEzrrUCBHZgvkzvlFdxbe6aAdm9KfsEXnc6jQ6MuqKJW09G5QshE4qlCOEFMHRi8CsNaD+I4dJ4TCBRngFVocqtqq"..
    "LWc9lIWM8fosSBvYWgyXxhCBykhV6JcfQJNBSBHKQQUTzTE0MYOS1xPF5a0voQXkrLXeEJVFGhxYf/aj4/IdD+gYqSPBJ/IeOJSt"..
    "AodNPKi/iQcbX0fDDKCsNSiNwKrE+UCt78mvPrftZGXhggzwCi3OGWuuOuc+12PSkeawsnnOlGjkRQMWbYSwiKQ8kdIYgZfJhKnF"..
    "2SieHn8AL9mfoGnG0V2Ium88uksTpSBGu5lBO+M7SHJ6xB+okFYErAe+gnJ/0VWlMUiHcHftb3H/7Dcwlh/BQPpTZKqOMofkdMBo"..
    "iFo8cGPYHWLnzp0n7BmcqD1+8iHV4U5g07Xn7+pdXTk4eXhsy1ypxZxKs4Z8z4tUCiUyOCtJUkidiJkZQltg1oxgtHYIP1UOZ5Xf"..
    "gAvyK7AoXAaTi6kKxKnz2C8hIWrPsVMPnm8gQZkjKUHxKO7FrsYP0XYpIldCqAyyIsYUPY1SdAUaWQ9S1ph+6eUL03q6hIimO828"..
    "nx0LN0BnyAfNLbtg5d79z+/bUm/UsVT3QOQ/uebC57QSlDEI3RyipIGam4Mc8yMX+cI1tRbPtR/DXvc41pRXYUNlGza5rSirKtpZ"..
    "JsW0HJjptM6V81qDNmXM4CU8mt6JA+0BhCr0AFioGJa0l+caxSAYZbBaTxlVUBsaPW9837jQ4un55unP6AQLDoF5WixiqV26dd13"..
    "i1JqJ5N+ImleyNEXaVsREAYBVB7DJbOIqECkNbQOoCgASWYwEXrdEmgdYl9xCN+e/Uf8z/af4nF7NxpqDj0ceuFVeFHoSmBj8Tzu"..
    "xT3NL+DlfBBlrqBa9CBQISKqoOyEkouyVEVSHEWOAWqrLi5GXeng9/ZeI965Y+cv4uCCDeDH/BmCbR+56hmzMqoP1Y5QomLWFEJa"..
    "JNp1oR030ZobRJh39IKSKyNCCYHI6tJPyBmFsyBrsMgtQgldGGmP4p7mP+Mf0/+If6YvYCg46Jsfs+YgvlPsxO7mgwBWo5d7QBz4"..
    "XVdkEHCAiAMYZ1BCCREioJiBozq345zG+4c/6ArXvVM6Gj/XOzylYHCicfwgFVe/cO3O77pH2m+5dt1NbnG2WqXOomi3MdecAwfS"..
    "SCG0bYIapbCKkHIbsWshcW0kaCNXOSwVaBUN5EqK5BYaro0GNxBoYEPpIgTFNIp8Mdaos5FRA4krkFupKjsooVjEWaHLyitRghup"..
    "aaClW647XYqlVy3r/73H/+RyIpr6+SP5Z+QBx87sBpWwtenai0dnTIPr+RxLXs7SOtI8gQk0wlIPiiBCrgyMjsQ3IE4qqVG6PgKS"..
    "oiQppFBUzJ8lkOTp0I1eFLqMvdn9MMVyrKb1KIoayIviJWgYGCFbUN71Sxx5Wiw4Y6iQ41ZcTkucmkKtuPiswfni+hfGGRnAR8H2"..
    "7comOTZsO+/xSq+ivVPPYtztZhaiE0in0CGQCs7KgiOUpBYWGduXOQrEfgl+EcIhxTDyjPOHLwIoxFBZju58DXp8LgkAVfYibImr"..
    "CEnMUELIQrXk2EwTVZpFpNtIVMpFUaFKb7d+0+9f+ej7/u4jHyei1oluyDhjA3hOwMD5N275/vKrVw2P5iP64akf0N7Wk45twqVy"..
    "ydcI/ri7lka2JByp4EJgniqHOuyIKtLrlUaq3DIxX+b4GpadP3+gqeoxpEJVRNzBkhLKfpZFhHF9wjo8UyhgXWZzWrKxml/xV+/6"..
    "/L/+m9+5mYieE9p5otPmZ4QBPzPkOvvrv/GNP/36+/Y/ue/99sD4avGM88LL3JrShbSIV5EucsyYBtKihphraKEGVxiQKSHjFA1X"..
    "R+wayBAjcSli1JFyEzGlqFKEy/W1iFwfSMmZPAejIrRU7ENGjtWRLaEZDvNcPsYxYrX27RvHr/+zD99+9razvyGLllPur3XC/Jc3"..
    "wPwZTZJeXdte8Mgd93503w+f+tDIT4dXYNZiTbTRrSptxlLuprobo0YxgJjHQHw2jF7pQbFR1NHmptxyg5QbaPAM2tRAjBzL1TJc"..
    "rt8KWwQIVSdQZKelKxnIeUVlMVsZ5pnGQYqWGmz4wJUPvf+L/+4TnV33FPqk9yG9Hgbw9xFIjp1PM1J9XfrMVx581wv3/eTDRx89"..
    "urI9lqAv6Maa0hoXqBbZdJyIzwLTBlg00XIJYtv0QmmL66i7WSQkRnHYEJ2NK/k6tIvEZwVBkdxJR6qKTDcwTofcUHZE9Wwux5f/"..
    "8W994bqP3PA5IpqUg147eMcpb7J4XQxwbIghbt15K92FuyQvSbd4y4vffvrGJ//7D36r/7H9b3JTNqggQF+oXXewmsruYkrcFGrc"..
    "QMxtyE/iEs8aE47RUHVcaM7B1eZ6ryVIz1uJLqhKmNItHs6fdnU1oJdcs/nohz/zn25bcc3Z99t27q/jdG+qeF0N8IohOm4nn+11"..
    "eWbu2/foC9fv+upDH5v44cvbJgeaFTkgsT7a5ErBSmrnCaUuQ1vwANOo2UbnbzWLS9QmXBleh8TmnQJJGYyYMR5rPkR2cYhN77vy"..
    "gQ/9w23/lYie8pSg8+Wn1RaTcaa1wEnH/AXItai7br1VbDHLzN+54JqLvj/44ujFu//+/tv6n3j6Pf0vPF/Nm0exRC925ahPGiDk"..
    "pEUsvF+OwXEFJb3Et+JL6Ea7VEN/vtcNNp9Rlc1rkzd/8h1fvu6jN8nia3fecou+9ZvftB27n/5Y2KvPcPw8EJV6ypiZit/yyB3f"..
    "evfhB3/8u7O7BpfMtRi9egkyKrkmWWpwRm1bxzWVbbiUL8E0TWJv8bSbyg6oJdduHvztz/z7289584V35+1MmoCKdu48ZRfoRONX"..
    "YoBXh8axe4/kMRVpaYpeet/n/ve799/96K0jLwxs1o1QZxzClqquVZToiuqVtIwyfmTuPuiuBl3ygXc+8cEvf/RTRPSYP53n9YLT"..
    "d/mfH79SA7wyPMdhdSxUpJfOuVvy4N/ce92hB577vaPPHr7WDKdIoLEoWs6N9GVaduEmXPwfrv1vv/mH7/niARwY+iqdl+9YYLz/"..
    "2j3gRENwYj5ujwFmee/9T960618eum30iUNXJxON8pJLzx++4Y5/85lzLz33b+XMEjMbIt88+/9nyGbeglvm7yT2maM69Oz+m/fc"..
    "tesOZvbt7vmM8rp67f8Ba19cjYvkiScAAAAASUVORK5CYII=" },
}

-- map re-roll by leaving: there is no leave button in the map vote. Two ways out, taken
-- in turn until this server no longer has us; the next match offers new maps:
--   1. the game's own Network.Teleport.RE:backToLobby (in the user's match dump). The
--      server moves the player, so an executor cannot block it. Its arguments have not
--      been captured; it is sent without any.
--   2. TeleportService:Teleport to the lobby place, from the client. Some executors
--      (mobile ones above all) block it, or it fails without an error.
-- A refused teleport goes on to the next way at once; one under way is left alone.
-- What happened is written to cindral_leave_log.txt.
config.reroll.leave = function()
    if state.leaving then return end
    state.leaving = true
    state.note = "map not offered - going back to the lobby for a new set of maps"
    print("[cindral] " .. state.note)
    local t0, lines = os.clock(), {}
    local function log(text)
        lines[#lines + 1] = ("%6.1f  %s"):format(os.clock() - t0, tostring(text))
        misc.log_file("cindral_leave_log.txt", table.concat(lines, "\n"))
    end
    local moving, failed
    log("leaving place " .. tostring(game.PlaceId) .. "  " .. tostring(misc.progress and misc.progress.status or ""))
    log("re-run after teleport: " .. (state.self_queued and "set" or "NOT set")
        .. "  queue_on_teleport " .. (env.queue_on_teleport and "yes" or "NO"))
    pcall(function()
        Players.LocalPlayer.OnTeleport:Connect(function(st)
            local name = tostring(st):match("([%w_]+)$") or ""
            log("teleport state " .. name)
            if name == "Failed" then failed, moving = true, nil else moving = os.clock() end
        end)
    end)
    pcall(function()
        game:GetService("TeleportService").TeleportInitFailed:Connect(function(who, result, message)
            if who ~= Players.LocalPlayer then return end
            log(("teleport failed: %s %s"):format(tostring(result), tostring(message)))
            failed, moving = true, nil
        end)
    end)
    task.spawn(function()
        local try = 0
        while state.leaving do
            try = try + 1
            failed = false
            local ok, err, how
            if try % 2 == 1 then
                how = "backToLobby"
                local node = game:GetService("ReplicatedStorage")
                for _, seg in ipairs({ "Network", "Teleport", "RE:backToLobby" }) do node = node and node:FindFirstChild(seg) end
                if node then ok, err = pcall(function() node:FireServer() end) else ok, err = false, "remote not here" end
            else
                how = "TeleportService"
                ok, err = pcall(function()
                    local TS = game:GetService("TeleportService")
                    if try % 4 == 2 then
                        TS:Teleport(config.places.lobby, Players.LocalPlayer)
                    else
                        TS:Teleport(config.places.lobby)
                    end
                end)
            end
            log(("try %d by %s%s"):format(try, how, ok and "" or ": " .. tostring(err)))
            print(("[cindral] back to the lobby, try %d%s"):format(try, ok and "" or ": " .. tostring(err)))
            misc.leave_tries = try
            local asked = os.clock()
            local wait_for = ok and config.reroll.leave_retry or 0.5
            repeat
                task.wait(0.1)
                local under_way = moving and os.clock() - moving < 25
            until failed or not state.leaving or (not under_way and os.clock() - asked > wait_for)
            if failed then task.wait(0.5) end
        end
    end)
end

local function load_stat_icon(key)
    local spec = STAT_ICONS[key]
    return spec and load_embedded(spec.file, spec.b64) or nil
end

local function say(note)
    local text = tostring(note)
    print("[cindral] " .. text)
    -- the auto-reload confirmation and the startup line are for the console only,
    -- not the message line
    if text:sub(1, 10) == "teleports:" then return end
    if text:sub(1, 15) == "ready in place " then return end
    state.note = text
end

-- ---------------------------------------------------------------------------
-- strategy script format (parsed, never executed: a strategy from someone else
-- is text, and loadstring would hand it the executor's file and hook APIs)
-- ---------------------------------------------------------------------------
local DSL_OPS = {
    Loadout  = { min = 0, max = 10, kinds = {},                 rest = "s" },
    Mode     = { min = 1, max = 1,  kinds = { "s" } },
    Map      = { min = 1, max = 1,  kinds = { "s" } },
    -- GameInfo(map, {modifiers}): the map is voted like Map; the modifier table is
    -- kept in the file but not applied (no modifier call has been captured)
    GameInfo = { min = 1, max = 2,  kinds = { "s", "any" } },
    Place    = { min = 4, max = 4,  kinds = { "s", "n", "n", "n" } },
    Ready    = { min = 0, max = 0,  kinds = {} },
    VoteMap  = { min = 1, max = 4,  kinds = { "s", "n", "n", "n" } },
    VoteSkip = { min = 0, max = 1,  kinds = { "n" } },
    Upgrade  = { min = 1, max = 2,  kinds = { "n", "n" } },
    Sell     = { min = 1, max = 1,  kinds = { "n" } },
    Ability  = { min = 1, max = 8,  kinds = { "n" },             rest = "any" },
    Priority = { min = 1, max = 8,  kinds = { "n" },             rest = "any" },
    SetOption = { min = 3, max = 3, kinds = { "n", "s", "any" } },
    Golden   = { min = 2, max = 2,  kinds = { "s", "any" } },
    -- At(seconds): wait until that many game seconds into the current wave (written
    -- by the Recorder before each action, so a strategy plays at the recorded moment)
    At       = { min = 1, max = 1,  kinds = { "n" } },
}

-- actions that belong to the lobby; everything else runs in the match
-- TDS:Mode names -> PLAY menu v2:start arguments (captures listed in the header).
-- difficulty = nil means the call carries no difficulty field.
-- survival = true: also reachable through a lobby elevator with that Difficulty.
local GAMEMODES = {
    { name = "Easy",                  mode = "survival",  difficulty = "Easy",         survival = true },
    { name = "Casual",                mode = "survival",  difficulty = "Casual",       survival = true },
    { name = "Intermediate",          mode = "survival",  difficulty = "Intermediate", survival = true },
    { name = "Molten",                mode = "survival",  difficulty = "Molten",       survival = true },
    { name = "Fallen",                mode = "survival",  difficulty = "Fallen",       survival = true },
    { name = "Frost",                 mode = "survival",  difficulty = "Frost",        survival = true },
    -- Hardcore / Voidcore: both captures were mode "hardcore"; Easy -> Hardcore and
    -- Hard -> Voidcore is inferred from the order the user listed them. Swap if wrong.
    { name = "Hardcore",              mode = "hardcore",  difficulty = "Easy" },
    { name = "Voidcore",              mode = "hardcore",  difficulty = "Hard" },
    { name = "Trials",                mode = "Trials",    aliases = { "Trial" } },
    { name = "Pizza Party",           mode = "halloween", aliases = { "PizzaParty", "Halloween" } },
    { name = "Badlands II",           mode = "badlands",  aliases = { "Badlands", "Badlands 2", "Badlands ll" } },
    { name = "Polluted Wasteland II", mode = "polluted",  aliases = { "Polluted", "Polluted Wasteland", "Polluted Wasteland 2", "Polluted Wasteland ll" } },
    -- captured from the user's own PLAY start on Hard, 2026-12-25 (the 2026 rerun).
    -- rebuild: the map changes on these waves and the towers are refunded
    { name = "Krampus",               mode = "winter",    difficulty = "Xmas2023", aliases = { "Krampus' Revenge", "Krampus's Revenge", "Krampus Revenge", "Krampus Frosthold" },
      rebuild = { 10, 18 } },
    -- event 2026-12-25 to 2027-01-01, captured from the user's own PLAY start on Hard
    { name = "Christmas Incident",    mode = "christmas2026", difficulty = "Hard", extra = { night = 1 },
      aliases = { "The Christmas Incident", "Christmas Incident (Hard)" } },
}

local function squash(v) return (tostring(v):lower():gsub("[%s_%-]", "")) end

-- pure: TDS:Mode name (any case, aliases) -> GAMEMODES entry
local function gamemode_by_name(name)
    if type(name) ~= "string" then return nil end
    local want = squash(name)
    for _, g in ipairs(GAMEMODES) do
        if squash(g.name) == want then return g end
        for _, a in ipairs(g.aliases or {}) do
            if squash(a) == want then return g end
        end
    end
    return nil
end

-- pure: v2:start argument table -> GAMEMODES entry
local function gamemode_by_args(args)
    if type(args) ~= "table" or type(args.mode) ~= "string" then return nil end
    for _, g in ipairs(GAMEMODES) do
        if g.mode and g.mode:lower() == args.mode:lower() then
            local d = args.difficulty
            if g.difficulty == nil and d == nil then return g end
            if g.difficulty ~= nil and type(d) == "string" and g.difficulty:lower() == d:lower() then return g end
        end
    end
    return nil
end

local function gamemode_names()
    local t = {}
    for _, g in ipairs(GAMEMODES) do t[#t + 1] = g.name end
    return table.concat(t, ", ")
end

local LOBBY_OPS = { Loadout = true, Mode = true, Golden = true }

-- match actions that happen in the vote area, before the map loads
local INTERMISSION_OPS = { Map = true, GameInfo = true, VoteMap = true, Ready = true }

-- pure: splits an argument list into strings, numbers and booleans
-- argument values: strings, numbers, true/false/nil, tables { key = v, v, ... }
-- and Vector3.new(x, y, z) (as other strategy tools write Ability arguments).
-- A table is kept as { __table = { { key = k|nil, value = v }, ... } } so the
-- order survives a write back; a vector as { __vector3 = { x, y, z } }.
local parse_value

local function skip_space(text, i)
    local _, e = text:find("^[%s]*", i)
    return e + 1
end

local function parse_string(text, i)
    local q = text:sub(i, i)
    local j, buf, n = i + 1, {}, #text
    while j <= n do
        local d = text:sub(j, j)
        if d == "\\" then
            buf[#buf + 1] = text:sub(j + 1, j + 1)
            j = j + 2
        elseif d == q then
            return table.concat(buf), j + 1
        else
            buf[#buf + 1] = d
            j = j + 1
        end
    end
    return nil, nil, "unterminated string"
end

local function parse_table(text, i)
    local entries = {}
    i = i + 1
    while true do
        i = skip_space(text, i)
        local c = text:sub(i, i)
        if c == "" then return nil, nil, "unterminated table" end
        if c == "}" then return { __table = entries }, i + 1 end
        local key
        local ident, after = text:match("^([%a_][%w_]*)%s*=()", i)
        if ident and text:sub(after, after) ~= "=" then
            key, i = ident, after
        elseif c == "[" then
            local k, ni, kerr = parse_value(text, i + 1)
            if kerr then return nil, nil, kerr end
            ni = skip_space(text, ni)
            local close, eq = text:match("^(%])%s*()=", ni)
            if not close then return nil, nil, "bad table key" end
            key, i = k, eq + 1
        end
        local v, ni, verr = parse_value(text, i)
        if verr then return nil, nil, verr end
        entries[#entries + 1] = { key = key, value = v }
        i = skip_space(text, ni)
        local sep = text:sub(i, i)
        if sep == "," or sep == ";" then
            i = i + 1
        elseif sep ~= "}" then
            return nil, nil, ("unexpected '%s' in table"):format(text:sub(i, i + 10))
        end
    end
end

-- returns value, next index; or nil, nil, error
function parse_value(text, i)
    i = skip_space(text, i)
    local c = text:sub(i, i)
    if c == '"' or c == "'" then return parse_string(text, i) end
    if c == "{" then return parse_table(text, i) end
    local vec_inner, vec_end = text:match("^Vector3%.new%s*(%b())()", i)
    if vec_inner then
        local parts = {}
        local inner = vec_inner:sub(2, -2)
        local j = 1
        while true do
            j = skip_space(inner, j)
            if j > #inner then break end
            local v, nj, err = parse_value(inner, j)
            if err then return nil, nil, err end
            if type(v) ~= "number" then return nil, nil, "Vector3.new takes numbers" end
            parts[#parts + 1] = v
            j = skip_space(inner, nj)
            if inner:sub(j, j) == "," then j = j + 1 end
        end
        if #parts ~= 3 then return nil, nil, "Vector3.new takes 3 numbers" end
        return { __vector3 = parts }, vec_end
    end
    local word = text:match("^[^,%s%}%)%]]+", i)
    if not word then return nil, nil, ("unexpected '%s'"):format(text:sub(i, i + 10)) end
    local num = tonumber(word)
    if num ~= nil then return num, i + #word end
    if word == "true" or word == "false" then return word == "true", i + #word end
    if word == "nil" then return nil, i + #word end
    return nil, nil, ("unexpected '%s'"):format(word)
end

local function tokenize_args(text)
    local out, i, n, count = {}, 1, #text, 0
    while true do
        i = skip_space(text, i)
        if i > n then break end
        local v, ni, err = parse_value(text, i)
        if err then return nil, err end
        count = count + 1
        out[count] = v
        i = skip_space(text, ni)
        if text:sub(i, i) == "," then
            i = i + 1
        elseif i <= n then
            return nil, ("unexpected '%s'"):format(text:sub(i, i + 10))
        end
    end
    out.n = count
    return out
end

local function kind_ok(spec, index, value)
    local k = spec.kinds[index] or spec.rest
    if k == "s" then return type(value) == "string" end
    if k == "n" then return type(value) == "number" end
    return true
end

-- pure: text -> { ops, errors, warnings }; each op carries its line, wave and,
-- for Place, the tower number it creates (towers keep their number after a sell)
local function parse_dsl(text)
    local ops, errors, warnings = {}, {}, {}
    local wave, placed, sold, line_no = 0, 0, {}, 0
    for raw in (tostring(text) .. "\n"):gmatch("(.-)\r?\n") do
        line_no = line_no + 1
        local line = raw:gsub("^%s+", ""):gsub("%s+$", "")
        local marker = line:match("^%-%-%s*%[%s*[Ww]ave%s+(%d+)%s*%]")
        if line == "" then
            -- blank
        elseif marker then
            wave = tonumber(marker)
        elseif line:sub(1, 2) == "--" then
            -- comment
        else
            local name, inner = line:match("^TDS:(%a+)%s*%((.*)%)%s*;?$")
            if not name and not line:find("TDS:", 1, true) then
                -- loader boilerplate from other scripts (local TDS = loadstring(...),
                -- repeat wait() until game:IsLoaded() ...): not part of the strategy
                warnings[#warnings + 1] = ("line %d: ignored: %s"):format(line_no, line:sub(1, 60))
            elseif not name then
                errors[#errors + 1] = ("line %d: not a TDS call: %s"):format(line_no, line:sub(1, 60))
            elseif not DSL_OPS[name] then
                errors[#errors + 1] = ("line %d: unknown action TDS:%s"):format(line_no, name)
            else
                local args, terr = tokenize_args(inner)
                local spec = DSL_OPS[name]
                -- TDS:Loadout({"Scout", "Minigunner"}) -> TDS:Loadout("Scout", "Minigunner")
                if args and name == "Loadout" and #args == 1 and type(args[1]) == "table" and args[1].__table then
                    local flat = {}
                    for _, e in ipairs(args[1].__table) do
                        if e.key == nil and type(e.value) == "string" then flat[#flat + 1] = e.value end
                    end
                    if #flat == #args[1].__table then args = flat end
                end
                if not args then
                    errors[#errors + 1] = ("line %d: %s"):format(line_no, terr)
                elseif #args < spec.min or #args > spec.max then
                    errors[#errors + 1] = ("line %d: TDS:%s takes %d-%d arguments, got %d")
                        :format(line_no, name, spec.min, spec.max, #args)
                else
                    local bad
                    for i, v in ipairs(args) do
                        if not kind_ok(spec, i, v) then bad = i break end
                    end
                    if bad then
                        errors[#errors + 1] = ("line %d: TDS:%s argument %d has the wrong type")
                            :format(line_no, name, bad)
                    else
                        local op = { op = name, args = args, line = line_no, wave = wave }
                        if name == "Place" then
                            placed = placed + 1
                            op.tower = placed
                        elseif name == "Upgrade" or name == "Sell" or name == "Ability" or name == "Priority"
                            or name == "SetOption" then
                            local idx = args[1]
                            if idx < 1 or idx > placed or idx % 1 ~= 0 then
                                errors[#errors + 1] = ("line %d: TDS:%s(%s) - only %d towers placed so far")
                                    :format(line_no, name, tostring(idx), placed)
                                op.bad = true
                            elseif sold[idx] then
                                warnings[#warnings + 1] = ("line %d: TDS:%s(%d) - tower %d was sold on line %d")
                                    :format(line_no, name, idx, idx, sold[idx])
                            end
                            if name == "Sell" then sold[idx] = line_no end
                        end
                        ops[#ops + 1] = op
                    end
                end
            end
        end
    end
    return { ops = ops, errors = errors, warnings = warnings }
end

local dsl_value
function dsl_value(v)
    if type(v) == "string" then return ("%q"):format(v) end
    if type(v) == "table" and v.__vector3 then
        local p = v.__vector3
        return ("Vector3.new(%s, %s, %s)"):format(dsl_value(p[1]), dsl_value(p[2]), dsl_value(p[3]))
    end
    if type(v) == "table" and v.__table then
        local parts = {}
        for _, e in ipairs(v.__table) do
            local val = dsl_value(e.value)
            if e.key == nil then
                parts[#parts + 1] = val
            elseif type(e.key) == "string" and e.key:match("^[%a_][%w_]*$") then
                parts[#parts + 1] = e.key .. " = " .. val
            else
                parts[#parts + 1] = "[" .. dsl_value(e.key) .. "] = " .. val
            end
        end
        return "{" .. table.concat(parts, ", ") .. "}"
    end
    if v == nil then return "nil" end
    if type(v) == "number" then
        if v % 1 == 0 and math.abs(v) < 1e15 then return ("%d"):format(v) end
        -- shortest text that reads back as exactly the same number
        for digits = 14, 17 do
            local text = ("%." .. digits .. "g"):format(v)
            if tonumber(text) == v then return text end
        end
        return ("%.17g"):format(v)
    end
    return tostring(v)
end

-- pure: ops -> text, with a wave marker wherever the wave changes
local HEADER_OPS = { Loadout = true, Mode = true, GameInfo = true, Map = true, Golden = true }
local function write_dsl(ops)
    local out, wave_now, in_header = {}, 0, true
    for _, op in ipairs(ops) do
        -- a blank line between the Loadout / Mode / GameInfo header and the rest
        if in_header and not ((op.op and HEADER_OPS[op.op]) or op.header) then
            in_header = false
            if #out > 0 and (not op.wave or op.wave == 0) then out[#out + 1] = "" end
        end
        if op.wave and op.wave > 0 and op.wave ~= wave_now then
            wave_now = op.wave
            out[#out + 1] = ""
            out[#out + 1] = ("-- [ Wave %d ] --"):format(wave_now)
        end
        if op.comment then
            out[#out + 1] = "-- " .. op.comment
        else
            local parts = {}
            local args = op.args or {}
            for i = 1, (args.n or #args) do parts[i] = dsl_value(args[i]) end
            out[#out + 1] = ("TDS:%s(%s)"):format(op.op, table.concat(parts, ", "))
        end
    end
    return table.concat(out, "\n") .. "\n"
end

-- pure: a strategy in the current format. Map(...) becomes GameInfo(..., {}), the
-- map line moves into the header, comments (like "-- not wired yet: ...") are
-- dropped. Returns nil and the first error when the text does not parse.
local function tidy_strategy(text)
    local parsed = parse_dsl(text)
    if #parsed.errors > 0 then return nil, parsed.errors[1] end
    local header, map_op, rest = {}, nil, {}
    for _, op in ipairs(parsed.ops) do
        if op.op == "Map" then
            map_op = { op = "GameInfo", args = { op.args[1], { __table = {} }, n = 2 }, wave = 0 }
        elseif op.op == "GameInfo" then
            map_op = op
            map_op.wave = 0
        elseif (op.op == "Loadout" or op.op == "Mode") and #rest == 0 then
            header[#header + 1] = op
        else
            rest[#rest + 1] = op
        end
    end
    local ops = {}
    for _, op in ipairs(header) do ops[#ops + 1] = op end
    if map_op then ops[#ops + 1] = map_op end
    for _, op in ipairs(rest) do ops[#ops + 1] = op end
    return write_dsl(ops)
end

-- pure: one line describing what a parsed strategy does
local function summarize(parsed)
    local counts, mode = {}, nil
    local last_wave = 0
    for _, op in ipairs(parsed.ops) do
        counts[op.op] = (counts[op.op] or 0) + 1
        if op.op == "Mode" then mode = op.args[1] end
        if op.wave > last_wave then last_wave = op.wave end
    end
    return ("%s | %d placed, %d upgrades, %d sells, %d skips | waves to %d | %d errors")
        :format(mode or "no mode", counts.Place or 0, counts.Upgrade or 0, counts.Sell or 0,
                counts.VoteSkip or 0, last_wave, #parsed.errors)
end

-- ---------------------------------------------------------------------------
-- remotes and actions
-- ---------------------------------------------------------------------------
local function resolve(path)
    local parts = {}
    for seg in tostring(path):gmatch("[^%.]+") do parts[#parts + 1] = seg end
    if #parts == 0 then return nil, "empty path" end
    local ok, node = pcall(function() return game:GetService(parts[1]) end)
    if not ok or not node then return nil, ("no service '%s'"):format(parts[1]) end
    for i = 2, #parts do
        local c_ok, child = pcall(function() return node:FindFirstChild(parts[i]) end)
        if not c_ok or not child then return nil, ("path broken at '%s'"):format(parts[i]) end
        node = child
    end
    return node
end

-- resolved per call: the remote can be replaced at runtime
local function channel(key)
    local spec = config.channels[key]
    local remote, err = resolve(spec.path)
    if not remote then return nil, err end
    if remote.ClassName ~= spec.class then
        return nil, ("%s is a %s, expected %s"):format(spec.path, remote.ClassName, spec.class)
    end
    return remote
end

local function fire(key, ...)
    local remote, err = channel(key)
    if not remote then return false, err end
    local args = table.pack(...)
    local ok, e = pcall(function() remote:FireServer(table.unpack(args, 1, args.n)) end)
    return ok, ok and nil or tostring(e)
end

local function invoke(key, ...)
    local remote, err = channel(key)
    if not remote then return false, err end
    local args = table.pack(...)
    local ok, result = pcall(function() return remote:InvokeServer(table.unpack(args, 1, args.n)) end)
    if not ok then return false, tostring(result) end
    return true, nil, result
end

-- short text for whatever a server call returned
local function brief(v)
    local t = typeof(v)
    if t == "Instance" then return ("<%s %s>"):format(v.ClassName, v.Name) end
    if t == "table" then
        local parts, n = {}, 0
        for k, val in pairs(v) do
            n = n + 1
            if n > 6 then parts[#parts + 1] = "..." break end
            local shown = typeof(val) == "Instance" and ("<%s %s>"):format(val.ClassName, val.Name)
                or tostring(val)
            parts[#parts + 1] = tostring(k) .. "=" .. shown
        end
        return "{" .. table.concat(parts, ", ") .. "}"
    end
    return tostring(v)
end

-- ---------------------------------------------------------------------------
-- tower tracking
-- ---------------------------------------------------------------------------
local function tower_position(inst)
    local pos
    pcall(function()
        if inst:IsA("Model") then
            pos = inst:GetPivot().Position
        elseif inst:IsA("BasePart") then
            pos = inst.Position
        end
    end)
    return pos
end

-- pure: horizontal distance; a model's pivot height differs from the placement point
local function xz_distance(a, b)
    local dx, dz = a.X - b.X, a.Z - b.Z
    return math.sqrt(dx * dx + dz * dz)
end

-- towers carry an Owner value in public scripts; when present it must be us, so
-- another player's tower at the same spot can never be picked up
local function owned_by_me(inst)
    local lp = Players.LocalPlayer
    local owner
    pcall(function() owner = inst:FindFirstChild("Owner") end)
    if not owner then return true end
    local ok, v = pcall(function() return owner.Value end)
    if not ok then return true end
    return v == lp or v == (lp and lp.UserId)
end

-- tower model -> tower type ("Sniper", "DJ Booth"). Models are named by skin
-- ("Default", "Neon Rave"), so the type comes from the Place call that made them:
-- the script's own and, through the remote hook, the ones placed by hand.
local tower_types = setmetatable({}, { __mode = "k" })
local tower_seen = setmetatable({}, { __mode = "k" })  -- first-seen order for stable numbering
local tower_seen_n = 0

local function snapshot_towers()
    local set = {}
    local folder_inst = resolve(config.towers_folder)
    if folder_inst then
        for _, c in ipairs(folder_inst:GetChildren()) do set[c] = true end
    end
    return set
end

local function claimed(run, inst)
    for n, t in pairs(run.towers) do
        if t.inst == inst then return n end
    end
    return nil
end

-- nearest unclaimed tower to `position`; with `before`, only towers that were not
-- there before the placement (which keeps other players' towers out)
local function nearest_tower(position, run, before)
    local folder_inst = resolve(config.towers_folder)
    if not folder_inst then return nil end
    local best, best_d = nil, config.bind_radius
    for _, c in ipairs(folder_inst:GetChildren()) do
        if not (before and before[c]) and not claimed(run, c) and owned_by_me(c) then
            local p = tower_position(c)
            if p then
                local d = xz_distance(p, position)
                if d <= best_d then best, best_d = c, d end
            end
        end
    end
    return best
end

local function wait_for_new_tower(position, run, before)
    local deadline = os.clock() + config.bind_wait
    repeat
        local found = nearest_tower(position, run, before)
        if found then return found end
        task.wait()
    until os.clock() > deadline
    return nil
end

-- the live tower for strategy tower number n
local function tower_for(n, run)
    local t = run.towers[n]
    if not t then return nil, ("tower %d was not placed in this run"):format(n) end
    if t.sold then return nil, ("tower %d was already sold"):format(n) end
    if t.inst and t.inst.Parent then return t.inst end
    -- placed, but not found at the time (or replaced since): nearest unclaimed one
    t.inst = nearest_tower(t.position, run, nil)
    if t.inst then return t.inst end
    return nil, ("tower %d not found in %s near (%.1f, %.1f)")
        :format(n, config.towers_folder, t.position.X, t.position.Z)
end

-- the same console line again within 15 s is not printed (retries while waiting for cash)
local last_print = { text = nil, at = 0 }
local function print_once(text)
    if text == last_print.text and os.clock() - last_print.at < 15 then return end
    last_print.text, last_print.at = text, os.clock()
    print(text)
end

-- pure: how the server said no to a Place or Upgrade. false, or a text such as
-- "You need $250 more to place!" (captured: Place in Pizza Party). nil = not refused.
local function refusal_of(result)
    if result == false then return "server answered false" end
    if type(result) == "string" then return result end
    return nil
end

-- pure: a refusal that waiting for cash can fix
local function is_cash_refusal(reason)
    if type(reason) ~= "string" then return false end
    local r = reason:lower()
    return r:find("%$") ~= nil or r:find("need") ~= nil or r:find("cash") ~= nil or r:find("money") ~= nil
end

-- strict: Place and Upgrade, where a text answer is a refusal. Sell and Target
-- answers other than false have not all been captured, so they stay as before.
local function troop_call(label, n, strict, ...)
    local ok, err, result = invoke("func", "Troops", ...)
    print_once(("[cindral] %s tower %d -> %s"):format(label, n,
        ok and brief(result) or ("error: " .. tostring(err))))
    if not ok then return false, err end
    local why = strict and refusal_of(result) or (result == false and "server answered false" or nil)
    if why then return false, why, "refused" end
    return true
end

-- ---------------------------------------------------------------------------
-- map vote
-- ---------------------------------------------------------------------------
local function trim_lower(s) return (tostring(s):gsub("^%s+", ""):gsub("%s+$", "")):lower() end

-- the four boards: { board, map, position }
-- the first of a path and its alternatives that exists right now
function misc.resolve_any(path, alts)
    local found = resolve(path)
    if found then return found end
    for _, p in ipairs(alts or {}) do
        found = resolve(p)
        if found then return found end
    end
    return nil
end

local function offered_maps()
    local boards = misc.resolve_any(config.vote.boards, config.vote.boards_alt)
    if not boards then return nil, "no vote boards here (not in the map vote)" end
    local list, total = {}, 0
    for _, b in ipairs(boards:GetChildren()) do
        local hit = b:FindFirstChild("Hitboxes")
        local bottom = hit and hit:FindFirstChild("Bottom")
        local display = bottom and bottom:FindFirstChild("MapDisplay")
        local platform = hit and hit:FindFirstChild("VotePlatform")
        local name
        if display then
            for _, d in ipairs(display:GetDescendants()) do
                if d:IsA("TextLabel") and d.Text ~= "" then name = d.Text break end
            end
        end
        if hit or b.Name:find("^Board%d") then total = total + 1 end
        if name and platform and platform:IsA("BasePart") then
            list[#list + 1] = { board = b.Name, map = name, position = platform.Position }
        end
    end
    table.sort(list, function(a, b) return a.board < b.board end)
    -- on a slow device the boards fill one by one: complete = every board can be read,
    -- or some could for boards_settle seconds and no more came
    local now = os.clock()
    if #list == 0 then
        misc.boards_since, misc.boards_count = nil, nil
    elseif misc.boards_count ~= #list then
        misc.boards_since, misc.boards_count = now, #list
    end
    local complete = #list > 0 and (#list >= math.max(total, 4) or now - (misc.boards_since or now) > config.vote.boards_settle)
    return list, nil, complete
end

-- pure: map names compared without case, spaces or punctuation
function misc.same_map(a, b)
    local function key(t) return (tostring(t or ""):lower():gsub("<[^>]->", ""):gsub("[^%w]", "")) end
    return key(a) ~= "" and key(a) == key(b)
end

local function offered_text(list)
    local names = {}
    for _, e in ipairs(list) do names[#names + 1] = e.map end
    return table.concat(names, ", ")
end

-- the first vote goes out now and the strategy moves on; the repeats (in case one
-- is dropped) are sent in the background while the vote area is still there
local function send_votes(name, position)
    local ok, err = fire("event", "LobbyVoting", "Vote", name, position)
    print(("[cindral] vote %s (1/%d)%s"):format(name, config.vote_repeats, ok and "" or (" failed: " .. tostring(err))))
    if not ok then return false, err end
    task.spawn(function()
        for i = 2, config.vote_repeats do
            task.wait(config.vote_gap)
            if not misc.resolve_any(config.intermission, config.intermission_alt) then return end
            fire("event", "LobbyVoting", "Vote", name, position)
        end
    end)
    return true
end

-- VIP map override; true only when the server accepted it
local function try_override(name)
    if not config.vote.override then return false end
    local ok, err, result = invoke("func", "LobbyVoting", "Override", name)
    print(("[cindral] override %s -> %s"):format(name, ok and brief(result) or ("error: " .. tostring(err))))
    if not ok or result ~= true then
        say(("override %s refused (no VIP, or not allowed here) - voting instead"):format(name))
        return false
    end
    -- accepted: the overridden map takes a board. Its vote is sent as soon as it shows
    -- (up to override_wait), before returning: Ready must not go out ahead of it.
    local deadline = os.clock() + config.vote.override_wait
    repeat
        for _, e in ipairs(offered_maps() or {}) do
            if misc.same_map(e.map, name) then
                local voted = send_votes(e.map, e.position + Vector3.new(0, config.vote.y_offset, 0))
                return voted == true
            end
        end
        task.wait()
    until os.clock() > deadline or not misc.resolve_any(config.intermission, config.intermission_alt)
    return false
end

-- votes for `name` on whichever board shows it; re-rolls when it is not offered
local vote_for_map_inner
local function vote_for_map(name, fallback_position)
    local ok, err, kind = vote_for_map_inner(name, fallback_position)
    if ok then misc.expected_map = name end   -- for learning this map's fingerprint
    return ok, err, kind
end

-- The map-voting Ready, sent once per vote: a second Ready might un-ready (not
-- captured), so everything in Cindral goes through here. Cleared when a new vote
-- area opens (game clock loop).
function misc.ready_vote()
    if misc.voting_ready_sent then return true end
    misc.voting_ready_sent = true
    return fire("event", "LobbyVoting", "Ready")
end

-- a strategy's map vote: readies up the moment the vote has gone through
local function vote_then_ready(name, fallback_position)
    local ok, err, kind = vote_for_map(name, fallback_position)
    if ok and not state.leaving then misc.ready_vote() end   -- never while going back to the lobby
    return ok, err, kind
end
function vote_for_map_inner(name, fallback_position)
    local rerolls = 0
    local override_tried, saw_boards = false, false
    while true do
        local list, err, complete
        local deadline = os.clock() + config.vote.wait
        repeat
            list, err, complete = offered_maps()
            local here = false
            for _, e in ipairs(list or {}) do here = here or misc.same_map(e.map, name) end
            if here or complete then break end
            if list then saw_boards = true end
            -- the vote ended before this map could be voted: another map is played, and
            -- the strategy does not fit it
            if saw_boards and not misc.resolve_any(config.intermission, config.intermission_alt) and config.reroll.leave then
                say(("the vote ended without %s - leaving for new maps"):format(name))
                local l_ok, l_err = pcall(config.reroll.leave)
                if not l_ok then return false, "leaving failed: " .. tostring(l_err) end
                return true
            end
            task.wait()
        until os.clock() > deadline

        if not list or #list == 0 then
            if fallback_position then
                say(("vote boards not found (%s) - voting %s at the recorded spot"):format(tostring(err), name))
                return send_votes(name, fallback_position)
            end
            return false, "vote boards not found: " .. tostring(err)
        end

        for _, e in ipairs(list) do
            if misc.same_map(e.map, name) then
                say(("voting %s on %s (offered: %s)"):format(e.map, e.board, offered_text(list)))
                return send_votes(e.map, e.position + Vector3.new(0, config.vote.y_offset, 0))
            end
        end

        -- not on the boards: the VIP override first
        if not override_tried then
            override_tried = true
            if try_override(name) then
                say(("override %s accepted"):format(name))
                return true
            end
        end

        local offered = offered_text(list)
        local how = config.reroll.veto and "veto" or (config.reroll.leave and "leave") or nil
        if not how then
            return false, ("%s is not offered this round (offered: %s) and re-rolling is off")
                :format(name, offered)
        end
        if rerolls >= config.reroll.max then
            return false, ("%s not offered after %d re-rolls"):format(name, rerolls)
        end
        rerolls = rerolls + 1
        say(("%s not offered (%s) - re-roll %d by %s"):format(name, offered, rerolls, how))

        if how == "leave" then
            local ok, rerr = pcall(config.reroll.leave)
            if not ok then return false, "leaving failed: " .. tostring(rerr) end
            return true   -- teleporting; the re-run takes over in the lobby
        end

        local ok, verr = fire("event", "LobbyVoting", "Veto")
        if not ok then return false, "veto failed: " .. tostring(verr) end
        -- wait for the boards to change; if they do not, the veto was not accepted
        local changed = false
        local veto_deadline = os.clock() + config.reroll.veto_wait
        repeat
            task.wait(0.1)
            local now = offered_maps()
            if now and #now > 0 and offered_text(now) ~= offered then changed = true end
        until changed or os.clock() > veto_deadline
        if not changed then
            if config.reroll.leave then
                say("veto did not change the maps - leaving to re-roll from the lobby")
                local l_ok, l_err = pcall(config.reroll.leave)
                if not l_ok then return false, "leaving failed: " .. tostring(l_err) end
                return true
            end
            return false, ("%s not offered (%s) and the veto changed nothing - probably one veto per match")
                :format(name, offered)
        end
    end
end

-- One entry per strategy action. nil = its remote call has not been captured yet,
-- so a strategy using it is refused. To add one, capture the call with Cobalt
-- while doing that action by hand and fill the entry in.
--   op.args  the action's arguments from the strategy line
--   run      the current run (run.towers[n] = what Place returned for tower n)
-- pure: a DSL table { __table = { { key = "Glass", value = true }, ... } } -> { Glass = true }
local function modifiers_from_dsl(v)
    local out = {}
    if type(v) == "table" and type(v.__table) == "table" then
        for _, e in ipairs(v.__table) do
            if type(e.key) == "string" and e.value == true then out[e.key] = true end
        end
    end
    return out
end

-- pure: { Glass = true, ... } -> DSL table, in the order of config.modifiers.list, then the rest sorted
local function modifiers_to_dsl(set)
    local entries, seen = {}, {}
    for _, m in ipairs(config.modifiers.list) do
        if set[m.key] then entries[#entries + 1] = { key = m.key, value = true }; seen[m.key] = true end
    end
    local rest = {}
    for k, v in pairs(set) do if v and not seen[k] then rest[#rest + 1] = k end end
    table.sort(rest)
    for _, k in ipairs(rest) do entries[#entries + 1] = { key = k, value = true } end
    return { __table = entries }
end

-- one BulkVoteModifiers call with every chosen modifier; true when the server said yes
local function vote_modifiers(set)
    if not next(set) then return false, "no modifiers chosen" end
    local remote, err = resolve(config.modifiers.remote)
    if not remote then return false, err end
    local ok, res = pcall(function() return remote:InvokeServer(set) end)
    if not ok then return false, tostring(res) end
    local names = {}
    for k in pairs(set) do names[#names + 1] = k end
    table.sort(names)
    print(("[cindral] voted modifiers %s -> %s"):format(table.concat(names, ", "), tostring(res)))
    if res == false then return false, "the server refused (locked modifier?)" end
    return true
end

-- pure: what to take off and what to put on so that exactly `wanted` is equipped.
-- inv = { [tower] = { Equipped = bool, ... } }; without it: nothing off, all on
function misc.loadout_changes(inv, wanted)
    local want, off, on = {}, {}, {}
    for _, name in ipairs(wanted) do want[name] = true end
    if type(inv) ~= "table" then
        for _, name in ipairs(wanted) do on[#on + 1] = name end
        return off, on
    end
    for name, entry in pairs(inv) do
        if type(entry) == "table" and entry.Equipped == true and not want[name] then off[#off + 1] = name end
    end
    table.sort(off)
    for _, name in ipairs(wanted) do
        local entry = inv[name]
        if not (type(entry) == "table" and entry.Equipped == true) then on[#on + 1] = name end
    end
    return off, on
end

-- modes whose map changes: a wave that starts on a new map is played at its recorded
-- times at any speed, and nothing of it is bought before it (it would go on the old map)
function misc.is_rebuild_wave(rebuild, w)
    for _, r in ipairs(rebuild or {}) do if r == w then return true end end
    return false
end
function misc.rebuild_ahead(rebuild, now, w)
    for _, r in ipairs(rebuild or {}) do if now < r and w >= r then return true end end
    return false
end

local ACTIONS = {
    -- At(t): waits until t game seconds into the wave this line belongs to. Goes on
    -- at once when that wave is already over, or when its start was not seen (Cindral
    -- loaded mid-wave), since the time into it is then unknown.
    -- With the game sped up (1.5x / 2x) it only notes the time: towers and upgrades then
    -- go out as soon as the cash is there, which makes up for the server's answers
    -- costing more game time; the other actions wait for it in misc.wait_due.
    At = function(op, run)
        local target = tonumber(op.args[1]) or 0
        local my_id = run.id
        run.due = { wave = op.wave or 0, t = target }
        local exact = misc.is_rebuild_wave(run.rebuild, op.wave or 0)
        if not exact and misc.fast_game and misc.fast_game() then return true end
        while run.active and run.id == my_id do
            local w = misc.current_wave and misc.current_wave()
            if w and w > (op.wave or 0) then return true end
            local t = misc.wave_time and misc.wave_time(op.wave or 0)
            if not t or t >= target then return true end
            if not exact and misc.fast_game and misc.fast_game() then return true end      -- sped up meanwhile
            task.wait()
        end
        return false, "stopped"
    end,

    -- RemoteFunction:InvokeServer("Voting", "Skip") takes no wave number; the number
    -- in VoteSkip(n) only says when to vote. A skip whose wave has already gone by
    -- (the lines before it were still waiting for cash, more likely at 2x) is
    -- dropped: sent late it would skip a later wave the recording never skipped.
    -- VoteSkip() before wave 1 (the in-match Ready) is dropped once wave 1 runs.
    -- Skips go by the game's "Skip Wave?" box, in the background: the lines after a
    -- skip (towers, upgrades) never wait for the box to open. The vote is sent only
    -- while the box shows 0 votes: a count above that is someone else's vote, or the
    -- last wave's box still on screen. It goes on until the wave is over.
    -- Before wave 1 (the in-match Ready) it is sent until not answered false.
    VoteSkip = function(op, run)
        local target = tonumber(op.args[1]) or op.wave or 0
        local my_id = run.id
        if target <= 0 then
            while run.active and run.id == my_id do
                local now = misc.current_wave and misc.current_wave()
                if now and now > 0 then return true end
                local ok, err, result = invoke("func", "Voting", "Skip")
                if not ok then return false, err end
                if result ~= false then return true end
                task.wait()
            end
            return false, "stopped"
        end
        local due = run.due
        task.spawn(function()
            -- reached ahead of its wave (misc.BUY_AHEAD): waits for the wave first
            while run.id == my_id and ((misc.current_wave and misc.current_wave()) or target) < target do task.wait() end
            if run.id ~= my_id then return end
            if misc.wait_due then misc.wait_due(due, my_id, target) end
            local sent_at, said_wait, said_voted
            local waited = 0          -- game seconds spent waiting for the box to exist
            local deadline = os.clock() + 600
            while run.id == my_id and os.clock() < deadline do
                local now = misc.current_wave and misc.current_wave()
                if now and now ~= target then
                    if not sent_at then
                        print(("[cindral] skip for wave %d not sent - now on wave %d"):format(target, now))
                    end
                    return
                end
                local shown, votes = misc.skip_prompt()
                local box = misc.skip_box
                if shown then
                    if votes and votes > 0 then
                        if sent_at and not said_voted then
                            said_voted = true
                            print(("[cindral] skip for wave %d voted"):format(target))
                        end
                    elseif not sent_at or os.clock() - sent_at > 0.75 then
                        local ok, err = invoke("func", "Voting", "Skip")
                        if not ok then print("[cindral] skip: " .. tostring(err)) return end
                        sent_at = os.clock()
                    end
                elseif sent_at then
                    -- the box closed: usually skipped, but a vote sent as the wave began
                    -- can be too early, so the wave's real box is still watched for
                elseif box.title or box.seen or waited < 3 then
                    if not box.title then waited = waited + (misc.ts and misc.ts.speed or 1) / 60 end
                    if not said_wait then
                        said_wait = true
                        print(("[cindral] skip for wave %d waiting for the Skip Wave box"):format(target))
                    end
                else
                    -- no box anywhere on screen: sent until not answered false
                    local ok, err, result = invoke("func", "Voting", "Skip")
                    if not ok then print("[cindral] skip: " .. tostring(err)) return end
                    if result ~= false then return end
                end
                task.wait()
            end
        end)
        return true
    end,

    -- RemoteEvent:FireServer("Inventory", "Equip" | "Unequip", "Tower", name). The
    -- inventory marks each owned tower Equipped = true / false (capture), so only the
    -- difference is sent: first the towers the strategy does not use come off (frees
    -- the slots), then the missing ones go on. Read again afterwards, second try once.
    -- When the inventory cannot be read, the strategy's towers are just equipped.
    Loadout = function(op, run)
        for try = 1, 2 do
            local ok_inv, inv = pcall(misc.session_search, "Inventory.Troops")
            local off, on = misc.loadout_changes(ok_inv and inv or nil, op.args)
            if #off == 0 and #on == 0 then break end
            for _, name in ipairs(off) do
                local ok, err = fire("event", "Inventory", "Unequip", "Tower", name)
                if not ok then return false, ("unequip %s: %s"):format(name, tostring(err)) end
                print("[cindral] unequipped " .. name)
                task.wait(0.3)
            end
            for _, name in ipairs(on) do
                local ok, err = fire("event", "Inventory", "Equip", "Tower", name)
                if not ok then return false, ("equip %s: %s"):format(name, tostring(err)) end
                print("[cindral] equipped " .. name)
                task.wait(0.3)
            end
            if not (ok_inv and type(inv) == "table") then break end
            task.wait(0.5)
            if try == 2 then
                local ok_after, after = pcall(misc.session_search, "Inventory.Troops")
                off, on = misc.loadout_changes(ok_after and after or nil, op.args)
                if ok_after and type(after) == "table" and (#off > 0 or #on > 0) then
                    print(("[cindral] loadout not as wanted - still on: %s; not on: %s")
                        :format(#off > 0 and table.concat(off, ", ") or "-", #on > 0 and table.concat(on, ", ") or "-"))
                end
            end
        end
        return true
    end,

    -- Golden perks on or off for a tower, captured 2026-12-21:
    --   RemoteEvent:FireServer("Inventory", "Equip" | "Unequip", "Golden", name)
    -- TDS:Golden("Scout", true) / TDS:Golden("Scout", false); runs in the lobby.
    Golden = function(op, run)
        local name, on = op.args[1], op.args[2]
        if type(on) ~= "boolean" then return false, 'TDS:Golden("Tower", true or false)' end
        local ok, err = fire("event", "Inventory", on and "Equip" or "Unequip", "Golden", name)
        if not ok then return false, ("golden %s: %s"):format(name, tostring(err)) end
        task.wait(0.3)
        return true
    end,

    -- RemoteFunction:InvokeServer("Troops", "Place", { Rotation, Position }, name).
    -- Strategy lines carry no rotation; the capture sent the identity rotation, so
    -- that is what is sent. What the server returns has not been observed yet:
    -- an error or a literal false is a failed placement (retried), anything else
    -- is kept in run.towers[n] for Upgrade/Sell and printed so its meaning shows.
    Place = function(op, run)
        local name, x, y, z = op.args[1], op.args[2], op.args[3], op.args[4]
        local position = Vector3.new(x, y, z)
        local before = snapshot_towers()
        local ok, err, result = invoke("func", "Troops", "Place",
            { Rotation = CFrame.new(), Position = position }, name)
        if not ok then return false, err end
        print_once(("[cindral] Place %s as tower %d at (%.2f, %.2f, %.2f) -> %s")
            :format(name, op.tower, x, y, z, brief(result)))
        local why = refusal_of(result)
        if why then return false, why, is_cash_refusal(why) and "cash" or nil end

        local inst = (typeof(result) == "Instance") and result or wait_for_new_tower(position, run, before)
        run.towers[op.tower] = { name = name, position = position, inst = inst }
        if inst then tower_types[inst] = name end
        if not inst then
            print(("[cindral] tower %d placed but not seen in %s yet - will look again when it is used")
                :format(op.tower, config.towers_folder))
        end
        return true
    end,
    -- RemoteFunction:InvokeServer("Troops", "Upgrade", "Set", { Troop = tower }),
    -- plus Path = n for Upgrade(tower, n) (see the path note in the header). A plain
    -- Upgrade sends no Path, exactly as the game's own upgrades did in the captures.
    Upgrade = function(op, run)
        local tower, err = tower_for(op.args[1], run)
        if not tower then return false, err end
        local fields = { Troop = tower }
        local label = "Upgrade"
        if op.args[2] ~= nil then
            fields.Path = op.args[2]
            label = ("Upgrade path %s"):format(tostring(op.args[2]))
        end
        local ok, why, kind = troop_call(label, op.args[1], true, "Upgrade", "Set", fields)
        if ok then return true end
        -- a recorded upgrade went through when it was recorded, so a refusal now
        -- is taken as not enough cash yet (max level would also answer false)
        if kind == "refused" then
            return false, (why == "server answered false") and "upgrade refused - not enough cash yet?" or why, "cash"
        end
        return false, why
    end,

    -- RemoteFunction:InvokeServer("Troops", "Sell", { Troop = tower }).
    Sell = function(op, run)
        local n = op.args[1]
        local tower, err = tower_for(n, run)
        if not tower then return false, err end
        local ok, serr = troop_call("Sell", n, false, "Sell", { Troop = tower })
        if ok then
            run.towers[n].sold = true
            run.towers[n].inst = nil
        end
        return ok, serr
    end,

    -- RemoteFunction:InvokeServer("Troops", "Target", "Set", { Troop, Target = "Last" }).
    -- Only "Last" has been seen; other names are passed through as written and the
    -- server decides whether they exist.
    Priority = function(op, run)
        local n, target = op.args[1], op.args[2]
        if type(target) ~= "string" then return false, "TDS:Priority(tower, \"Target\") needs a target name" end
        local tower, err = tower_for(n, run)
        if not tower then return false, err end
        return troop_call("Target " .. target, n, false, "Target", "Set", { Troop = tower, Target = target })
    end,
    -- RemoteFunction:InvokeServer("Troops", "Option", "Set", { Name, Troop, Value }):
    -- TDS:SetOption(n, "Track", "Green") for the DJ Booth. A false answer is retried
    -- (the capture shows Red refused, then accepted a second later).
    SetOption = function(op, run)
        local n, name, value = op.args[1], op.args[2], op.args[3]
        local tower, err = tower_for(n, run)
        if not tower then return false, err end
        return troop_call(("Option %s=%s"):format(tostring(name), tostring(value)), n, false,
            "Option", "Set", { Name = name, Troop = tower, Value = value })
    end,
    -- RemoteEvent:FireServer("LobbyVoting", "Ready"): the start-of-game ready vote.
    -- FireServer returns nothing, so whether it counted is not visible here.
    Ready = function(op, run)
        return misc.ready_vote()
    end,

    -- RemoteEvent:FireServer("LobbyVoting", "Vote", map, pad_position). The pad
    -- position comes from the recording; a map that is not on offer this round
    -- simply gets no vote.
    -- Votes by name on the board that shows the map this round; the recorded
    -- position is only used when the boards cannot be read.
    VoteMap = function(op, run)
        local x, y, z = op.args[2], op.args[3], op.args[4]
        local fallback = (x and y and z) and Vector3.new(x, y, z) or nil
        return vote_then_ready(op.args[1], fallback)
    end,
    -- Mode sends nothing: it decides which elevator (Difficulty) the lobby run enters.
    Mode = function(op, run)
        local g = gamemode_by_name(op.args[1])
        if not g then
            return false, ("unknown gamemode %q - known: %s"):format(tostring(op.args[1]), gamemode_names())
        end
        run.want_mode = g.name
        return true
    end,
    -- Map("Ruby Escort"): vote for that map in the match (same as VoteMap by name).
    Map = function(op, run) return vote_then_ready(op.args[1], nil) end,
    -- the modifier table is voted first (one BulkVoteModifiers call), then the map
    GameInfo = function(op, run)
        local chosen = modifiers_from_dsl(op.args[2])
        if next(chosen) then
            local ok, err = vote_modifiers(chosen)
            if not ok then print("[cindral] modifier vote: " .. tostring(err)) end
        end
        return vote_then_ready(op.args[1], nil)
    end,
    -- RemoteFunction:InvokeServer("Troops", "Abilities", "Activate",
    --     { Data = {...}, Name = ability, Troop = tower })   (captured 2026-12-20)
    -- TDS:Ability(n, "Drop The Beat") or TDS:Ability(n, "Hologram Tower",
    -- {towerPosition = Vector3.new(x, y, z), towerToClone = 2}); tower numbers in the
    -- data (config.ability_tower_keys) are turned back into the placed tower.
    -- A false answer is taken as the ability still cooling down, and retried.
    Ability = function(op, run)
        local n, name, raw = op.args[1], op.args[2], op.args[3]
        if type(name) ~= "string" then return false, "TDS:Ability(tower, \"Ability Name\") needs the ability name" end
        local tower, err = tower_for(n, run)
        if not tower then return false, err end
        local data = {}
        if type(raw) == "table" and raw.__table then
            for _, e in ipairs(raw.__table) do
                local v = e.value
                if type(v) == "table" and v.__vector3 then
                    v = Vector3.new(v.__vector3[1], v.__vector3[2], v.__vector3[3])
                elseif config.ability_tower_keys[e.key] and type(v) == "number" then
                    local other, oerr = tower_for(v, run)
                    if not other then return false, ("%s: %s"):format(tostring(e.key), tostring(oerr)) end
                    v = other
                end
                if e.key ~= nil then data[e.key] = v end
            end
        end
        local ok, why, kind = troop_call("Ability " .. name, n, false, "Abilities", "Activate",
            { Data = data, Name = name, Troop = tower })
        if ok then return true end
        if kind == "refused" then return false, name .. " not ready yet (cooldown?)", "cash" end
        return false, why
    end,
}

-- ---------------------------------------------------------------------------
-- wave counter
-- ---------------------------------------------------------------------------
local wave = { inst = nil, path = config.wave_label_path }

-- pure: "Wave 12" / "WAVE: 12/40" -> 12, anything else -> nil
local function parse_wave_text(text)
    if type(text) ~= "string" then return nil end
    local n = text:match("^%s*[Ww][Aa][Vv][Ee]%s*:?%s*(%d+)")
    return n and tonumber(n) or nil
end

-- pure: the counter label's own text, "4 / 20" (or a bare "4") -> 4
local function parse_wave_value(text)
    if type(text) ~= "string" then return nil end
    local n = text:match("^%s*(%d+)%s*/%s*%d+%s*$") or text:match("^%s*(%d+)%s*$")
    return n and tonumber(n) or nil
end

local function wave_counter_label()
    local lp = Players.LocalPlayer
    local node = lp and lp:FindFirstChildOfClass("PlayerGui")
    for seg in tostring(config.wave_label_gui or ""):gmatch("[^%.]+") do
        if not node then return nil end
        node = node:FindFirstChild(seg)
    end
    return node
end

local function find_wave_label()
    if wave.path then return resolve(wave.path) end
    local lp = Players.LocalPlayer
    local gui = lp and lp:FindFirstChildOfClass("PlayerGui")
    if not gui then return nil end
    local ok, list = pcall(function() return gui:GetDescendants() end)
    if not ok then return nil end
    for _, d in ipairs(list) do
        local is_text = false
        pcall(function() is_text = d:IsA("TextLabel") end)
        if is_text and parse_wave_text(d.Text) then
            say("wave counter: " .. d:GetFullName())
            return d
        end
    end
    return nil
end

local function current_wave()
    if config.wave_label_gui and not wave.path then
        local counter = wave_counter_label()
        if counter then
            local ok, text = pcall(function() return counter.Text end)
            local n = ok and parse_wave_value(text)
            if n then
                if wave.counter ~= counter then
                    wave.counter = counter
                    say("wave counter: " .. counter:GetFullName())
                end
                return n
            end
        end
    end
    if not (wave.inst and wave.inst.Parent) then wave.inst = find_wave_label() end
    if not wave.inst then return nil end
    local ok, text = pcall(function() return wave.inst.Text end)
    return ok and parse_wave_text(text) or nil
end
misc.current_wave = current_wave   -- for code above this point (VoteSkip)

-- ---------------------------------------------------------------------------
-- profile
-- ---------------------------------------------------------------------------
-- pure: 1602 -> "1,602"; nil -> "-"
local function format_count(n)
    if type(n) ~= "number" then return "-" end
    local neg = n < 0
    local s = tostring(math.floor(math.abs(n)))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if out:sub(1, 1) == "," then out = out:sub(2) end
    return (neg and "-" or "") .. out
end

-- pure: wins / losses to two decimals, as the game's own profile shows it
local function win_ratio(wins, losses)
    if type(wins) ~= "number" or type(losses) ~= "number" then return "-" end
    if losses == 0 then return ("%.2f"):format(wins) end
    return ("%.2f"):format(wins / losses)
end

-- { wins, losses, level, coins, gems } as numbers, nil where the value is missing
local function read_profile(player)
    local out = {}
    for key, value_name in pairs(config.profile.values) do
        local v = player and player:FindFirstChild(value_name)
        local ok, n = pcall(function() return v and v.Value end)
        out[key] = (ok and type(n) == "number") and n or nil
    end
    return out
end

-- ---------------------------------------------------------------------------
-- files
-- ---------------------------------------------------------------------------
-- pure: keeps a name usable as a file name on every executor
local function clean_name(name)
    local s = tostring(name or "")
    s = s:gsub("%.txt$", "")
    s = s:gsub("[^%w%s%-_%(%)]", "")
    s = s:gsub("^%s+", "")
    s = s:gsub("%s+$", "")
    if s == "" then s = "My Strategy" end
    return s:sub(1, 48)
end

local function folder()
    if env.isfolder and env.makefolder then
        local ok, exists = pcall(env.isfolder, config.folder)
        if ok and exists ~= true then pcall(env.makefolder, config.folder) end
    end
    return config.folder
end

local function file_of(name)
    return ("%s/%s.txt"):format(folder(), clean_name(name))
end

local function exists(name)
    if not env.isfile then return false end
    local ok, yes = pcall(env.isfile, file_of(name))
    return ok and yes == true
end

-- "frost" -> "frost (2)" when taken, so a save never overwrites another strategy
local function unique_name(name)
    local base = clean_name(name)
    if not exists(base) then return base end
    for i = 2, 999 do
        local candidate = ("%s (%d)"):format(base, i)
        if not exists(candidate) then return candidate end
    end
    return base .. " " .. tostring(os.time())
end

local function list_strategies()
    local names = {}
    if not env.listfiles then return names end
    local ok, files = pcall(env.listfiles, folder())
    if not ok or type(files) ~= "table" then return names end
    for _, f in ipairs(files) do
        local base = tostring(f):match("([^/\\]+)%.txt$")
        if base then names[#names + 1] = base end
    end
    table.sort(names, function(a, b) return a:lower() < b:lower() end)
    return names
end

local function read_strategy(name)
    if not env.readfile then return nil, "executor has no readfile" end
    if not exists(name) then return nil, ("%s.txt not found"):format(tostring(name)) end
    local ok, text = pcall(env.readfile, file_of(name))
    if not ok then return nil, "read failed" end
    return text
end

-- overwrite only when saving back the strategy opened with File Action > Edit
local function save_strategy(text, name)
    if not env.writefile then return false, "executor has no writefile" end
    local parsed = parse_dsl(text)
    local usable = 0
    for _, op in ipairs(parsed.ops) do if not op.bad then usable = usable + 1 end end
    if usable == 0 then
        return false, #parsed.errors > 0 and parsed.errors[1] or "no TDS lines found"
    end
    -- lines Cindral cannot read do not block the save; Enable names them when started
    local final = (state.editing and clean_name(name) == state.editing) and state.editing or unique_name(name)
    local ok, err = pcall(env.writefile, file_of(final), text)
    if not ok then return false, tostring(err) end
    return true, final, parsed
end

local function delete_strategy(name)
    if not env.delfile then return false, "executor has no delfile" end
    if not exists(name) then return false, "not found" end
    local ok, err = pcall(env.delfile, file_of(name))
    if not ok then return false, tostring(err) end
    return true
end

local function duplicate_strategy(name)
    local text, err = read_strategy(name)
    if not text then return false, err end
    local final = unique_name(name)
    local ok, werr = pcall(env.writefile, file_of(final), text)
    if not ok then return false, tostring(werr) end
    return true, final
end

local function save_settings()
    if misc.locked then return end       -- the key has ended: what was switched on stays saved
    if not env.writefile then return end
    local ok, encoded = pcall(function()
        return HttpService:JSONEncode({
            selected = state.selected, enabled = state.enabled, restart = state.restart,
            ui_language = state.ui_language,
            anti_lag = state.anti_lag, black_screen = state.black_screen,
            modifiers = state.modifiers, auto_modifiers = state.auto_modifiers,
            progress_mode = state.progress_mode, progress_on = state.progress_on, progress_stage2 = state.progress_stage2, progress_stage3 = state.progress_stage3,
            max_mode = state.max_mode, progress_max = state.progress_max, progress_win = state.progress_win, skill_total = state.skill_total, earn_pending = state.earn_pending, earn_total = state.earn_total, road_owned = state.road_owned,
            webhook_on = state.webhook_on, webhook_url = state.webhook_url,
            auto_quest = state.auto_quest, auto_rewards = state.auto_rewards,
            auto_achievements = state.auto_achievements, auto_crates = state.auto_crates,
            auto_skip = state.auto_skip, auto_gatling = state.auto_gatling, auto_ready = state.auto_ready,
            auto_sell = state.auto_sell, sell_target = state.sell_target, sell_wave = state.sell_wave,
            timescale = state.timescale, auto_dj = state.auto_dj, auto_mercenary = state.auto_mercenary,
            auto_load = state.auto_load ~= false, cur_on = state.cur_on, cur_kind = state.cur_kind, cur_limits = state.cur_limits,
            auto_chain = state.auto_chain, auto_caravan = state.auto_caravan,
            arcade_on = state.arcade_on, arcade_mode = state.arcade_mode,
            spoof_on = state.spoof_on, spoof_name = state.spoof_name,
            auto_pickups = state.auto_pickups, pickup_method = state.pickup_method,
            auto_dialogue = state.auto_dialogue, auto_unfreeze = state.auto_unfreeze, auto_relight = state.auto_relight,
            auto_necro = state.auto_necro, auto_bliss = state.auto_bliss, bliss_wave = state.bliss_wave,
            auto_emergency = state.auto_emergency, xp_towers = state.xp_towers, buy_order = state.buy_order, xp_on = state.xp_on,
        })
    end)
    if ok then pcall(env.writefile, config.settings_file, encoded) end
end


local function load_settings()
    if not (env.readfile and env.isfile) then return end
    local ok, yes = pcall(env.isfile, config.settings_file)
    if not ok or yes ~= true then return end
    local r_ok, raw = pcall(env.readfile, config.settings_file)
    if not r_ok then return end
    local d_ok, data = pcall(function() return HttpService:JSONDecode(raw) end)
    if not d_ok or type(data) ~= "table" then return end
    state.selected = type(data.selected) == "string" and data.selected or nil
    state.ui_language = data.ui_language == "en" and "en" or "ru"
    UI_LANGUAGE = state.ui_language
    state.enabled  = data.enabled == true
    state.restart  = data.restart == true
    state.anti_lag = data.anti_lag == true
    state.black_screen = data.black_screen == true
    state.auto_modifiers = data.auto_modifiers == true
    state.progress_mode = type(data.progress_mode) == "string" and data.progress_mode or "None"
    if state.progress_mode == "Auto Farm Until Unlocked Gatling Gun" then   -- old name
        state.progress_mode = config.progress.mode_names[3]
    end
    state.progress_on = data.progress_on == true
    state.max_mode = "None"
    for _, name in ipairs(config.progress.max_names) do
        if data.max_mode == name then state.max_mode = name end
    end
    state.progress_max = data.progress_max == true
    state.progress_win = data.progress_win == true
    -- the settings are shared by both editions: Auto Max only goes on in Premium
    if state.progress_max and not config.premium then state.progress_max, state.progress_on = false, false end
    -- and Premium has no Auto Progress: one that was left running by Standard is switched off
    if config.premium and not state.progress_max then state.progress_max, state.progress_on = true, false end
    state.progress_stage2 = data.progress_stage2 == true
    state.earn_total = type(data.earn_total) == "table" and data.earn_total or nil
    state.earn_pending = type(data.earn_pending) == "table" and data.earn_pending or nil
    state.skill_total = type(data.skill_total) == "table" and data.skill_total or nil
    state.road_owned = type(data.road_owned) == "table" and data.road_owned or nil
    state.progress_stage3 = data.progress_stage3 == true   -- gem stage of Auto Progression
    state.webhook_on = data.webhook_on == true
    state.webhook_url = type(data.webhook_url) == "string" and data.webhook_url or ""
    state.modifiers = {}
    if type(data.modifiers) == "table" then
        for _, k in ipairs(data.modifiers) do
            if type(k) == "string" then state.modifiers[#state.modifiers + 1] = k end
        end
    end
    state.auto_quest = data.auto_quest == true
    state.auto_rewards = data.auto_rewards == true
    state.auto_achievements = data.auto_achievements == true
    state.auto_crates = data.auto_crates == true
    state.auto_skip = data.auto_skip == true
    state.auto_ready = data.auto_ready == true
    state.auto_gatling = data.auto_gatling == true
    state.auto_sell = data.auto_sell == true
    state.timescale = data.timescale == true
    state.auto_dj = data.auto_dj == true
    state.auto_load = data.auto_load ~= false   -- on unless turned off
    state.cur_on = data.cur_on == true
    state.cur_kind = (data.cur_kind == "Coins" or data.cur_kind == "Premium Coins") and data.cur_kind or "Gems"
    state.cur_limits = {}
    if type(data.cur_limits) == "table" then
        for _, name in ipairs({ "Coins", "Premium Coins", "Gems" }) do
            local n = tonumber(data.cur_limits[name])
            if n and n > 0 and n < math.huge then state.cur_limits[name] = math.floor(n) end
        end
    end
    state.auto_mercenary = data.auto_mercenary == true
    state.auto_chain = data.auto_chain == true
    state.auto_caravan = data.auto_caravan == true
    state.arcade_on = data.arcade_on == true
    state.auto_necro = data.auto_necro == true
    state.auto_bliss = data.auto_bliss == true
    state.bliss_wave = tonumber(data.bliss_wave)
    state.auto_emergency = data.auto_emergency == true
    state.buy_order = {}
    for _, name in ipairs(type(data.buy_order) == "table" and data.buy_order or {}) do
        if type(name) == "string" then state.buy_order[#state.buy_order + 1] = name end
    end
    state.xp_towers = type(data.xp_towers) == "table" and data.xp_towers or {}
    state.xp_on = data.xp_on == true
    state.arcade_mode = type(data.arcade_mode) == "string" and data.arcade_mode or nil
    if state.arcade_mode == "Christmas Incident" then state.arcade_mode = "Christmas Incident (Hard)" end   -- renamed
    state.auto_dialogue = data.auto_dialogue ~= false      -- on unless switched off
    state.auto_unfreeze = data.auto_unfreeze ~= false
    state.auto_relight = data.auto_relight == true
    state.auto_pickups = data.auto_pickups == true
    state.spoof_on = data.spoof_on == true
    state.spoof_name = misc.clean_spoof(data.spoof_name)
    state.pickup_method = data.pickup_method == "Instant" and "Instant" or "Pathfinding"
    state.sell_target = (data.sell_target == "All Towers") and "All Towers" or "Farms"
    state.sell_wave = tonumber(data.sell_wave)
end

-- ---------------------------------------------------------------------------
-- joining a match (lobby)
-- ---------------------------------------------------------------------------
local function attr(inst, key)
    local ok, v = pcall(function() return inst:GetAttribute(key) end)
    return ok and v or nil
end

local function lower(v) return type(v) == "string" and v:lower() or nil end

local function player_level()
    local lp = Players.LocalPlayer
    local v = lp and lp:FindFirstChild("Level")
    local ok, n = pcall(function() return v and v.Value end)
    return ok and tonumber(n) or nil
end

-- every elevator in every difficulty area, with what it currently offers
local function list_elevators()
    local root, err = resolve(config.elevators.root)
    if not root then return nil, "elevator areas " .. tostring(err) end
    local list = {}
    for a, area in ipairs(root:GetChildren()) do
        for _, child in ipairs(area:GetChildren()) do
            local difficulty = attr(child, "Difficulty")
            if difficulty ~= nil then
                list[#list + 1] = {
                    inst = child, area = a,
                    difficulty = tostring(difficulty), map = tostring(attr(child, "Map") or "?"),
                    players = tonumber(attr(child, "Players")) or 0,
                    capacity = tonumber(attr(child, "Capacity")) or 4,
                    level = tonumber(attr(child, "Level")) or 0,
                }
            end
        end
    end
    if #list == 0 then return nil, "no elevators with a Difficulty attribute under " .. config.elevators.root end
    return list
end

-- pure: does elevator info e have the wanted gamemode (its Difficulty)
local function elevator_matches(e, want_mode)
    return lower(e.difficulty) == lower(want_mode)
end

local function describe_elevators(list)
    local parts = {}
    for _, e in ipairs(list) do
        parts[#parts + 1] = ("%s %d/%d"):format(e.difficulty, e.players, e.capacity)
    end
    return table.concat(parts, ", ")
end

-- The meaning of RF:Enter's return value has not been observed: an error or a
-- literal false counts as refused, anything else as accepted. Every answer is
-- printed so the real meaning shows on the console.
-- still_running: optional function, false once the caller's run was stopped
local function join_elevator(want_mode, still_running)
    local remote, rerr = resolve(config.elevators.remote)
    if not remote then return false, "RF:Enter " .. tostring(rerr) end
    if not remote:IsA("RemoteFunction") then return false, "RF:Enter is not a RemoteFunction" end
    if still_running and not still_running() then return false, "stopped" end

    local list, lerr = list_elevators()
    if not list then return false, lerr end
    local level = player_level()

    local any, candidates = false, {}
    for _, e in ipairs(list) do
        if elevator_matches(e, want_mode) then
            any = true
            if e.players < e.capacity and (not level or level >= e.level) then
                candidates[#candidates + 1] = e
            end
        end
    end
    if not any then
        return false, ("no '%s' elevator. Gamemodes in this lobby: %s")
            :format(tostring(want_mode), describe_elevators(list))
    end
    if #candidates == 0 then
        return false, ("every %s elevator is full or above your level"):format(tostring(want_mode))
    end
    -- emptiest first, so a solo run does not walk into someone else's lobby
    table.sort(candidates, function(a, b) return a.players < b.players end)

    for _, e in ipairs(candidates) do
        local ok, result = pcall(function() return remote:InvokeServer(e.inst) end)
        print(("[cindral] RF:Enter %s (%d/%d) -> %s"):format(e.difficulty, e.players, e.capacity,
            ok and brief(result) or ("error: " .. tostring(result))))
        if ok and result ~= false then
            task.delay(2, function()
                print(("[cindral] after Enter, %s elevator shows Players=%s LeaderUserId=%s Timer=%s")
                    :format(e.difficulty, tostring(attr(e.inst, "Players")),
                            tostring(attr(e.inst, "LeaderUserId")), tostring(attr(e.inst, "Timer"))))
            end)
            return true, e.difficulty
        end
        task.wait(config.elevators.gap)
    end
    return false, ("no %s elevator accepted"):format(tostring(want_mode))
end

-- how to join a mode whose arguments are not built in (Krampus): learned from the
-- player's own PLAY start while that mode is the Arcade pick with Auto Arcade on, kept
-- on disk, forgotten when the server refuses it
misc.JOIN_FILE = "cindral_joins.json"
function misc.learned_joins()
    if not misc.joins then
        misc.joins = {}
        local ok, data = pcall(function() return HttpService:JSONDecode(env.readfile(misc.JOIN_FILE)) end)
        if ok and type(data) == "table" then misc.joins = data end
    end
    return misc.joins
end
function misc.save_join(name, args)
    misc.learned_joins()[name] = args
    if env.writefile then
        pcall(function() env.writefile(misc.JOIN_FILE, HttpService:JSONEncode(misc.joins)) end)
    end
end
function misc.can_join(name)
    local g = gamemode_by_name(name)
    return g ~= nil and (g.mode ~= nil or type(misc.learned_joins()[g.name]) == "table")
end

-- PLAY menu: solo group, then start with the gamemode's arguments. A false answer
-- from v2:start is a refusal; anything else is reported as started.
local function join_play(name)
    local g = gamemode_by_name(name)
    if not g then return false, ("unknown gamemode %s"):format(tostring(name)) end
    local learned = not g.mode and misc.learned_joins()[g.name] or nil
    if not g.mode and type(learned) ~= "table" then return false, ("start %s yourself from PLAY - the strategy runs in the match"):format(g.name) end
    local difficulty = g.name
    local ok, err, created = invoke("func", "Multiplayer", "single_create")
    print(("[cindral] Multiplayer single_create -> %s"):format(ok and brief(created) or ("error: " .. tostring(err))))
    if not ok then return false, "single_create: " .. tostring(err) end
    task.wait(0.5)
    local args = { count = config.play.count, mode = g.mode }
    if g.difficulty ~= nil then args.difficulty = g.difficulty end
    for k, v in pairs(g.extra or {}) do args[k] = v end
    if learned then
        for k, v in pairs(learned) do if k ~= "count" then args[k] = v end end
    end
    local s_ok, s_err, started = invoke("func", "Multiplayer", "v2:start", args)
    print(("[cindral] Multiplayer v2:start %s -> %s"):format(difficulty,
        s_ok and brief(started) or ("error: " .. tostring(s_err))))
    if not s_ok then return false, "v2:start: " .. tostring(s_err) end
    if started == false and learned then misc.save_join(g.name, nil) end
    if started == false then return false, ("the server refused %s"):format(difficulty) end
    return true, difficulty
end

-- Auto Arcade's strategies, built in (recorded by the user), by name
misc.BUILTIN_STRATS = {
    -- Auto Progression farm strategies go here too, each listed in PROGRESS_MAPS
    ["Tropical Isles (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Tropical Isles", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(8.5)
TDS:Place("Scout", 5.469817161560059, 0.24999366700649261, 38.86677551269531)

-- [ Wave 1 ] --
TDS:At(2.6)
TDS:Upgrade(1)
TDS:At(2.8)
TDS:Upgrade(1)
TDS:At(4)
TDS:VoteSkip(1)
TDS:At(13.9)
TDS:Place("Scout", 5.180070877075195, 0.24999314546585083, 41.99789810180664)

-- [ Wave 2 ] --
TDS:At(0.7)
TDS:Upgrade(2)
TDS:At(4.2)
TDS:VoteSkip(2)
TDS:At(4.5)
TDS:Place("Scout", 4.830557823181152, 0.24999263882637024, 45.16082763671875)
TDS:At(11.2)
TDS:Upgrade(3)
TDS:At(11.9)
TDS:Upgrade(3)

-- [ Wave 3 ] --
TDS:At(3.9)
TDS:VoteSkip(3)
TDS:At(18.5)
TDS:Place("Scout", 5.185471534729004, 0.24999213218688965, 48.34693145751953)

-- [ Wave 4 ] --
TDS:At(0.7)
TDS:Upgrade(4)
TDS:At(1.2)
TDS:Upgrade(4)
TDS:At(4)
TDS:VoteSkip(4)
TDS:At(5.1)
TDS:Place("Scout", -0.27037763595581055, 0.2499920129776001, 48.978878021240234)
TDS:At(6.2)
TDS:Upgrade(5)
TDS:At(16.3)
TDS:Upgrade(5)

-- [ Wave 5 ] --
TDS:At(4)
TDS:VoteSkip(5)
TDS:At(12.8)
TDS:Place("Scout", -1.4560434818267822, 0.2499924749135971, 46.12437438964844)
TDS:At(13.8)
TDS:Upgrade(6)
TDS:At(14)
TDS:Upgrade(6)

-- [ Wave 6 ] --
TDS:At(0.2)
TDS:Place("Scout", -1.4126300811767578, 0.2499929666519165, 43.045318603515625)
TDS:At(1.4)
TDS:Upgrade(7)
TDS:At(2.2)
TDS:Upgrade(7)
TDS:At(4.2)
TDS:VoteSkip(6)
TDS:At(12.6)
TDS:Upgrade(2)
TDS:At(23.5)
TDS:Place("Scout", -1.0529725551605225, 0.2499934732913971, 39.97449493408203)
TDS:At(24.5)
TDS:Upgrade(8)

-- [ Wave 7 ] --
TDS:At(0)
TDS:VoteSkip(7)
TDS:At(1.4)
TDS:Upgrade(4)
TDS:At(14.1)
TDS:Place("Scout", -0.4093613624572754, 0.2499939650297165, 36.98479461669922)
TDS:At(16.8)
TDS:Upgrade(9)
TDS:At(17.3)
TDS:Upgrade(9)

-- [ Wave 8 ] --
TDS:At(0)
TDS:VoteSkip(8)
TDS:At(18.7)
TDS:Place("Scout", 7.828741073608398, 0.24999244511127472, 46.378517150878906)
TDS:At(19.7)
TDS:Upgrade(10)
TDS:At(20)
TDS:Upgrade(10)
TDS:At(22.4)
TDS:Upgrade(4)

-- [ Wave 9 ] --
TDS:At(0)
TDS:VoteSkip(9)
TDS:At(18.5)
TDS:Upgrade(3)

-- [ Wave 10 ] --
TDS:At(0)
TDS:VoteSkip(10)
TDS:At(14.5)
TDS:Upgrade(5)

-- [ Wave 11 ] --
TDS:At(0)
TDS:VoteSkip(11)
TDS:At(0.5)
TDS:Upgrade(1)
TDS:At(9.9)
TDS:Upgrade(8)
TDS:At(19.9)
TDS:Upgrade(10)

-- [ Wave 12 ] --
TDS:At(0)
TDS:VoteSkip(12)
TDS:At(15.3)
TDS:Upgrade(10)
TDS:At(23.3)
TDS:Upgrade(5)

-- [ Wave 13 ] --
TDS:At(0)
TDS:VoteSkip(13)
TDS:At(12.5)
TDS:Upgrade(7)

-- [ Wave 14 ] --
TDS:At(0)
TDS:VoteSkip(14)
TDS:At(1.6)
TDS:Upgrade(6)
TDS:At(16.8)
TDS:Upgrade(2)

-- [ Wave 15 ] --
TDS:VoteSkip(15)
TDS:At(3.1)
TDS:Upgrade(6)
TDS:At(10.4)
TDS:Upgrade(9)
TDS:At(13.2)
TDS:Place("Scout", -0.6985187530517578, 0.2499944567680359, 33.95447540283203)
TDS:At(14.1)
TDS:Upgrade(11)
TDS:At(14.5)
TDS:Upgrade(11)
TDS:At(17.8)
TDS:Place("Scout", 5.585236549377441, 0.2499942183494568, 35.429779052734375)
TDS:At(19)
TDS:Upgrade(12)
TDS:At(21.5)
TDS:Place("Scout", 5.779941558837891, 0.24999479949474335, 31.91940689086914)
TDS:At(23.9)
TDS:Place("Scout", -0.8854494094848633, 0.24999499320983887, 30.695011138916016)
TDS:At(24.7)
TDS:Upgrade(14)

-- [ Wave 16 ] --
TDS:At(0)
TDS:VoteSkip(16)
TDS:At(0.2)
TDS:Upgrade(14)
TDS:At(1)
TDS:Upgrade(14)
TDS:At(3.5)
TDS:Upgrade(13)
TDS:At(3.7)
TDS:Upgrade(13)
TDS:At(3.9)
TDS:Upgrade(13)
TDS:At(15.1)
TDS:Place("Scout", 8.188484191894531, 0.2499929964542389, 42.984275817871094)
TDS:At(16.2)
TDS:Upgrade(15)
TDS:At(16.5)
TDS:Upgrade(15)
TDS:At(26.5)
TDS:Upgrade(15)

-- [ Wave 17 ] --
TDS:At(0)
TDS:VoteSkip(17)
TDS:At(0.1)
TDS:Upgrade(15)
TDS:At(2.9)
TDS:Upgrade(8)
TDS:At(19.5)
TDS:Upgrade(8)
TDS:At(23.4)
TDS:Upgrade(7)

-- [ Wave 18 ] --
TDS:At(0)
TDS:VoteSkip(18)
TDS:At(8)
TDS:Upgrade(3)
TDS:At(19.5)
TDS:Upgrade(1)
TDS:At(23.1)
TDS:Place("Scout", 5.570455551147461, 0.24999532103538513, 28.676668167114258)
TDS:At(24.1)
TDS:Upgrade(16)
TDS:At(24.4)
TDS:Upgrade(16)

-- [ Wave 19 ] --
TDS:VoteSkip(19)
TDS:At(0.3)
TDS:Upgrade(16)
TDS:At(3.2)
TDS:Place("Scout", -0.20782852172851562, 0.24999551475048065, 27.575756072998047)
TDS:At(4.2)
TDS:Upgrade(17)
TDS:At(4.5)
TDS:Upgrade(17)
TDS:At(4.7)
TDS:Upgrade(17)
TDS:At(18)
TDS:Upgrade(2)
TDS:At(21.8)
TDS:Upgrade(14)
TDS:At(24.5)
TDS:Upgrade(11)

-- [ Wave 20 ] --
TDS:At(0)
TDS:VoteSkip(20)
TDS:At(4.1)
TDS:Upgrade(12)
TDS:At(4.3)
TDS:Upgrade(12)
TDS:At(19.6)
TDS:Upgrade(9)
TDS:At(32.1)
TDS:Upgrade(11)
TDS:At(45.4)
TDS:Upgrade(17)
TDS:At(46.9)
TDS:Upgrade(16)
TDS:At(47.8)
TDS:Upgrade(13)
TDS:At(49.2)
TDS:Upgrade(12)
TDS:At(52.7)
TDS:Place("Scout", 8.125347137451172, 0.24998024106025696, 26.965274810791016)
TDS:At(53.7)
TDS:Upgrade(18)
TDS:At(53.9)
TDS:Upgrade(18)
TDS:At(54)
TDS:Upgrade(18)
TDS:At(54.1)
TDS:Upgrade(18)
TDS:At(56.1)
TDS:Place("Scout", 11.694085121154785, 0.24998024106025696, 27.198131561279297)
TDS:At(57)
TDS:Upgrade(19)
TDS:At(57.2)
TDS:Upgrade(19)
TDS:At(57.5)
TDS:Upgrade(19)
TDS:At(57.7)
TDS:Upgrade(19)
TDS:At(59.9)
TDS:Place("Scout", 10.0829496383667, 0.24998024106025696, 20.428035736083984)
TDS:At(60.8)
TDS:Upgrade(20)
TDS:At(61)
TDS:Upgrade(20)
TDS:At(61.1)
TDS:Upgrade(20)
TDS:At(61.4)
TDS:Upgrade(20)
]==],
    ["Grass Isle (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Grass Isle", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(3.8)
TDS:Place("Scout", 11.175658226013184, 1.0000028610229492, -17.164573669433594)
TDS:At(4.6)
TDS:Upgrade(1)
TDS:At(4.7)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.1)
TDS:VoteSkip(1)
TDS:At(11.8)
TDS:Place("Scout", 11.255507469177246, 1.0000033378601074, -20.497562408447266)
TDS:At(12.8)
TDS:Upgrade(2)

-- [ Wave 2 ] --
TDS:At(1.6)
TDS:Place("Scout", 8.151721954345703, 1.0000028610229492, -17.17502784729004)
TDS:At(4)
TDS:VoteSkip(2)
TDS:At(11.1)
TDS:Place("Scout", 8.214982032775879, 1.0000033378601074, -20.309858322143555)
TDS:At(12.2)
TDS:Upgrade(4)

-- [ Wave 3 ] --
TDS:At(2.6)
TDS:Place("Scout", 14.275667190551758, 1.0000033378601074, -20.620683670043945)
TDS:At(3.6)
TDS:Upgrade(5)
TDS:At(4.1)
TDS:VoteSkip(3)
TDS:At(6.2)
TDS:Place("Scout", 14.280717849731445, 1.0000028610229492, -17.319467544555664)
TDS:At(12.8)
TDS:Upgrade(6)
TDS:At(16)
TDS:Place("Scout", 14.25755500793457, 1.0000022649765015, -14.130300521850586)
TDS:At(16.9)
TDS:Upgrade(7)
TDS:At(17.4)
TDS:Upgrade(7)

-- [ Wave 4 ] --
TDS:At(4.1)
TDS:VoteSkip(4)
TDS:At(6.3)
TDS:Place("Scout", 11.14560317993164, 1.0000022649765015, -13.933843612670898)

-- [ Wave 5 ] --
TDS:At(3.1)
TDS:Place("Scout", 7.89475679397583, 1.0000022649765015, -13.902739524841309)
TDS:At(4.1)
TDS:VoteSkip(5)
TDS:At(6.7)
TDS:Place("Scout", 8.494467735290527, 1.0000038146972656, -23.661724090576172)
TDS:At(10.7)
TDS:Place("Scout", 11.876463890075684, 1.0000038146972656, -23.647380828857422)
TDS:At(14.9)
TDS:Place("Scout", 17.266138076782227, 0.9999858736991882, -21.44632339477539)
TDS:At(17.8)
TDS:Place("Scout", 17.378271102905273, 1.0000029802322388, -18.24721908569336)

-- [ Wave 6 ] --
TDS:At(0.8)
TDS:Place("Scout", 12.380768775939941, 1.0000048875808716, -30.11819076538086)
TDS:At(3.6)
TDS:Place("Scout", 17.52832794189453, 1.0000025033950806, -15.168790817260742)
TDS:At(4.2)
TDS:VoteSkip(6)
TDS:At(6.8)
TDS:Place("Scout", 6.214957237243652, 1.0000042915344238, -26.458580017089844)
TDS:At(9.9)
TDS:Place("Scout", 12.963493347167969, 1.0000017881393433, -11.139758110046387)
TDS:At(12.5)
TDS:Place("Scout", 9.984529495239258, 1.0000017881393433, -10.606670379638672)
TDS:At(14.9)
TDS:Place("Scout", 6.432346343994141, 1.0000017881393433, -10.724613189697266)
TDS:At(17.3)
TDS:Upgrade(2)
TDS:At(23.2)
TDS:Place("Scout", 4.863797187805176, 1.0000027418136597, -17.17715072631836)
TDS:At(24.4)
TDS:Upgrade(20)

-- [ Wave 7 ] --
TDS:At(0)
TDS:VoteSkip(7)
TDS:Upgrade(20)
TDS:At(4.1)
TDS:Place("Scout", 4.023070335388184, 1.0000046491622925, -28.77449607849121)
TDS:At(6.7)
TDS:Place("Scout", 15.509783744812012, 1.000004768371582, -28.88945770263672)
TDS:At(10.3)
TDS:Place("Scout", 18.601224899291992, 0.99998539686203, -28.544334411621094)
TDS:At(11.7)
TDS:Upgrade(23)
TDS:At(12)
TDS:Upgrade(23)
TDS:At(21.5)
TDS:Upgrade(14)
TDS:At(21.8)
TDS:Upgrade(14)

-- [ Wave 8 ] --
TDS:VoteSkip(8)
TDS:At(9.9)
TDS:Upgrade(22)
TDS:At(10.3)
TDS:Upgrade(22)
TDS:At(16.1)
TDS:Upgrade(11)
TDS:At(16.4)
TDS:Upgrade(11)
TDS:At(19.5)
TDS:Upgrade(5)

-- [ Wave 9 ] --
TDS:At(0)
TDS:VoteSkip(9)
TDS:At(0.9)
TDS:Upgrade(11)
TDS:At(2.5)
TDS:Upgrade(16)
TDS:At(2.7)
TDS:Upgrade(16)
TDS:At(16.7)
TDS:Upgrade(10)
TDS:At(16.9)
TDS:Upgrade(10)
TDS:At(17.5)
TDS:Upgrade(10)

-- [ Wave 10 ] --
TDS:At(0)
TDS:VoteSkip(10)
TDS:At(6.7)
TDS:Upgrade(21)
TDS:At(7)
TDS:Upgrade(21)
TDS:At(19.7)
TDS:Upgrade(11)

-- [ Wave 11 ] --
TDS:VoteSkip(11)
TDS:At(17.9)
TDS:Upgrade(10)

-- [ Wave 12 ] --
TDS:At(0)
TDS:VoteSkip(12)
TDS:At(19.4)
TDS:Upgrade(22)

-- [ Wave 13 ] --
TDS:VoteSkip(13)
TDS:At(0.1)
TDS:Upgrade(22)
TDS:At(15.7)
TDS:Upgrade(2)

-- [ Wave 14 ] --
TDS:At(0)
TDS:VoteSkip(14)
TDS:At(9.1)
TDS:Upgrade(2)
TDS:At(22.6)
TDS:Upgrade(5)

-- [ Wave 15 ] --
TDS:At(0)
TDS:VoteSkip(15)
TDS:At(10.8)
TDS:Upgrade(5)
TDS:At(15.8)
TDS:Upgrade(4)
TDS:At(23.1)
TDS:Upgrade(4)

-- [ Wave 16 ] --
TDS:At(0)
TDS:VoteSkip(16)
TDS:At(5.7)
TDS:Upgrade(4)
TDS:At(15.9)
TDS:Upgrade(1)
TDS:At(22.5)
TDS:Upgrade(1)

-- [ Wave 17 ] --
TDS:At(0)
TDS:VoteSkip(17)
TDS:Upgrade(6)
TDS:At(0.3)
TDS:Upgrade(6)
TDS:At(7.3)
TDS:Upgrade(16)
TDS:At(21)
TDS:Upgrade(16)
TDS:At(23.4)
TDS:Upgrade(21)

-- [ Wave 18 ] --
TDS:At(0)
TDS:VoteSkip(18)
TDS:At(5.6)
TDS:Upgrade(21)
TDS:At(14.9)
TDS:Upgrade(14)
TDS:At(22)
TDS:Upgrade(14)
TDS:At(24.7)
TDS:Upgrade(23)

-- [ Wave 19 ] --
TDS:At(0)
TDS:VoteSkip(19)
TDS:At(2.8)
TDS:Upgrade(23)
TDS:At(16.8)
TDS:Upgrade(6)
TDS:At(21.1)
TDS:Upgrade(12)
TDS:At(21.5)
TDS:Upgrade(12)
TDS:At(22)
TDS:Upgrade(12)
TDS:At(22.6)
TDS:Upgrade(12)

-- [ Wave 20 ] --
TDS:At(0)
TDS:VoteSkip(20)
TDS:At(0.5)
TDS:Upgrade(13)
TDS:At(0.7)
TDS:Upgrade(13)
TDS:At(6)
TDS:Upgrade(15)
TDS:At(6.2)
TDS:Upgrade(15)
TDS:At(6.4)
TDS:Upgrade(15)
TDS:At(22.2)
TDS:Upgrade(13)
TDS:At(31.7)
TDS:Upgrade(7)
TDS:At(32)
TDS:Upgrade(7)
TDS:At(33)
TDS:Upgrade(15)
TDS:At(34.7)
TDS:Upgrade(8)
TDS:At(35)
TDS:Upgrade(8)
TDS:At(35.2)
TDS:Upgrade(8)
TDS:At(35.8)
TDS:Upgrade(8)
TDS:At(37.2)
TDS:Upgrade(9)
TDS:At(37.4)
TDS:Upgrade(9)
TDS:At(37.6)
TDS:Upgrade(9)
TDS:At(38.2)
TDS:Upgrade(9)
TDS:At(40)
TDS:Upgrade(17)
TDS:At(40.1)
TDS:Upgrade(17)
TDS:At(40.4)
TDS:Upgrade(17)
TDS:At(40.5)
TDS:Upgrade(17)
TDS:At(42.5)
TDS:Upgrade(18)
TDS:At(42.6)
TDS:Upgrade(18)
TDS:At(42.9)
TDS:Upgrade(18)
TDS:At(43)
TDS:Upgrade(18)
TDS:At(45.6)
TDS:Upgrade(19)
TDS:At(45.8)
TDS:Upgrade(19)
TDS:At(45.9)
TDS:Upgrade(19)
TDS:At(46.1)
TDS:Upgrade(19)
TDS:At(48.5)
TDS:Upgrade(20)
TDS:At(48.6)
TDS:Upgrade(20)
TDS:At(51.5)
TDS:Upgrade(13)
TDS:At(54.9)
TDS:Upgrade(3)
TDS:At(55.1)
TDS:Upgrade(3)
TDS:At(55.2)
TDS:Upgrade(3)
TDS:Upgrade(3)
]==],
    ["Toyboard (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Toyboard", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(5.8)
TDS:Place("Scout", 11.054588317871094, 1.6870002746582031, 2.7033114433288574)
TDS:At(6.9)
TDS:Upgrade(1)
TDS:At(7.1)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.2)
TDS:VoteSkip(1)
TDS:At(12.8)
TDS:Place("Scout", 11.302364349365234, 1.6870002746582031, -0.4959758520126343)

-- [ Wave 2 ] --
TDS:At(0.4)
TDS:Upgrade(2)
TDS:At(3.2)
TDS:Place("Scout", 11.08626937866211, 1.6870002746582031, 6.133635997772217)
TDS:At(4.2)
TDS:VoteSkip(2)
TDS:At(11.7)
TDS:Place("Scout", 19.60735511779785, 1.6870002746582031, 1.1589494943618774)
TDS:At(12.8)
TDS:Upgrade(4)

-- [ Wave 3 ] --
TDS:At(3.2)
TDS:Place("Scout", 22.553176879882812, 1.6870002746582031, 1.836222767829895)
TDS:At(4)
TDS:VoteSkip(3)
TDS:At(5.7)
TDS:Upgrade(5)
TDS:At(9)
TDS:Place("Scout", 19.64456558227539, 1.6870002746582031, -1.862021803855896)
TDS:At(17)
TDS:Place("Scout", 22.738224029541016, 1.6870002746582031, -1.6163238286972046)

-- [ Wave 4 ] --
TDS:At(1.4)
TDS:Upgrade(2)
TDS:At(4.2)
TDS:VoteSkip(4)
TDS:At(7.3)
TDS:Place("Scout", 19.94350814819336, 1.6870002746582031, -5.076155662536621)
TDS:At(11.1)
TDS:Place("Scout", 15.411554336547852, 1.6870002746582031, 7.71577262878418)
TDS:At(16.9)
TDS:Upgrade(9)
TDS:At(17.1)
TDS:Upgrade(9)

-- [ Wave 5 ] --
TDS:At(3.1)
TDS:Place("Scout", 18.58547592163086, 1.6870002746582031, 7.946872234344482)
TDS:At(4.1)
TDS:VoteSkip(5)
TDS:At(4.3)
TDS:Upgrade(10)
TDS:At(12.7)
TDS:Place("Scout", 21.712440490722656, 1.6870002746582031, 7.796008586883545)
TDS:At(13.7)
TDS:Upgrade(11)
TDS:At(16.1)
TDS:Upgrade(10)

-- [ Wave 6 ] --
TDS:At(3.2)
TDS:Upgrade(4)
TDS:At(4.2)
TDS:VoteSkip(6)
TDS:At(5.4)
TDS:Upgrade(6)
TDS:At(5.8)
TDS:Upgrade(6)
TDS:At(24.4)
TDS:Place("Scout", 12.390340805053711, 1.6870002746582031, 8.883456230163574)

-- [ Wave 7 ] --
TDS:At(3)
TDS:Upgrade(5)
TDS:At(4.1)
TDS:VoteSkip(7)
TDS:At(4.8)
TDS:Upgrade(11)
TDS:At(14)
TDS:Upgrade(7)
TDS:At(14.3)
TDS:Upgrade(7)
TDS:At(18.9)
TDS:Upgrade(10)

-- [ Wave 8 ] --
TDS:At(4.2)
TDS:VoteSkip(8)
TDS:At(4.9)
TDS:Place("Scout", 9.056306838989258, 1.6870002746582031, -2.5913186073303223)
TDS:At(5.8)
TDS:Upgrade(13)
TDS:At(9.9)
TDS:Place("Scout", 13.42584228515625, 1.6870002746582031, -2.740726947784424)
TDS:At(10.9)
TDS:Upgrade(14)
TDS:At(16.5)
TDS:Place("Scout", 23.1590576171875, 1.6870002746582031, -4.770008563995361)
TDS:At(17.4)
TDS:Upgrade(15)
TDS:At(20)
TDS:Upgrade(4)

-- [ Wave 9 ] --
TDS:At(4.2)
TDS:VoteSkip(9)
TDS:At(4.7)
TDS:Upgrade(8)
TDS:At(5.2)
TDS:Upgrade(8)
TDS:At(16)
TDS:Upgrade(7)

-- [ Wave 10 ] --
TDS:At(4.1)
TDS:VoteSkip(10)
TDS:At(16.3)
TDS:Place("Scout", 8.473648071289062, 1.6870002746582031, 1.0163699388504028)
TDS:At(17.2)
TDS:Upgrade(16)
TDS:At(17.5)
TDS:Upgrade(16)
TDS:At(18.1)
TDS:Upgrade(16)

-- [ Wave 11 ] --
TDS:At(4.2)
TDS:VoteSkip(11)
TDS:At(11)
TDS:Place("Scout", 13.94694709777832, 1.6870002746582031, 1.404290795326233)
TDS:At(11.9)
TDS:Upgrade(17)
TDS:At(12.2)
TDS:Upgrade(17)
TDS:At(18.9)
TDS:Upgrade(4)

-- [ Wave 12 ] --
TDS:At(4.3)
TDS:VoteSkip(12)
TDS:At(7.9)
TDS:Upgrade(6)
TDS:At(22.3)
TDS:Upgrade(8)

-- [ Wave 13 ] --
TDS:At(0)
TDS:VoteSkip(13)
TDS:At(2.3)
TDS:Upgrade(5)
TDS:At(15.3)
TDS:Upgrade(15)
TDS:At(15.7)
TDS:Upgrade(15)
TDS:At(18.6)
TDS:Upgrade(5)

-- [ Wave 14 ] --
TDS:At(0)
TDS:VoteSkip(14)
TDS:At(19.4)
TDS:Upgrade(14)
TDS:At(22)
TDS:Upgrade(17)
TDS:At(23.8)
TDS:Upgrade(3)
TDS:At(24)
TDS:Upgrade(3)

-- [ Wave 15 ] --
TDS:At(0)
TDS:VoteSkip(15)
TDS:At(1.3)
TDS:Upgrade(12)
TDS:At(1.5)
TDS:Upgrade(12)
TDS:At(13)
TDS:Upgrade(13)
TDS:At(15.8)
TDS:Upgrade(14)

-- [ Wave 16 ] --
TDS:At(0)
TDS:VoteSkip(16)
TDS:At(4.5)
TDS:Upgrade(9)
TDS:At(7.2)
TDS:Upgrade(2)
TDS:At(10.6)
TDS:Upgrade(11)
TDS:At(18.2)
TDS:Upgrade(12)
TDS:At(23.8)
TDS:Upgrade(6)

-- [ Wave 17 ] --
TDS:At(0)
TDS:VoteSkip(17)
TDS:At(1)
TDS:Upgrade(8)
TDS:At(14.8)
TDS:Place("Scout", 20.922889709472656, 1.6870002746582031, -8.021451950073242)
TDS:At(15.8)
TDS:Upgrade(18)
TDS:At(16.1)
TDS:Upgrade(18)
TDS:At(17.8)
TDS:Upgrade(18)
TDS:At(22.5)
TDS:Upgrade(11)

-- [ Wave 18 ] --
TDS:At(0)
TDS:VoteSkip(18)
TDS:At(8.4)
TDS:Upgrade(9)
TDS:At(19)
TDS:Upgrade(10)
TDS:At(22.6)
TDS:Upgrade(12)

-- [ Wave 19 ] --
TDS:At(0)
TDS:VoteSkip(19)
TDS:At(0.5)
TDS:Upgrade(13)
TDS:At(3.9)
TDS:Upgrade(3)
TDS:At(18.7)
TDS:Upgrade(1)
TDS:At(21.4)
TDS:Upgrade(3)
TDS:At(24.6)
TDS:Upgrade(17)

-- [ Wave 20 ] --
TDS:At(0)
TDS:VoteSkip(20)
TDS:At(1.4)
TDS:Upgrade(2)
TDS:At(19.2)
TDS:Upgrade(16)
TDS:At(24.8)
TDS:Upgrade(14)
TDS:At(30)
TDS:Upgrade(13)
TDS:At(33.1)
TDS:Place("Scout", 9.377664566040039, 1.6870002746582031, 9.121078491210938)
TDS:At(34.1)
TDS:Upgrade(19)
TDS:At(34.3)
TDS:Upgrade(19)
TDS:At(34.4)
TDS:Upgrade(19)
TDS:At(35.2)
TDS:Upgrade(19)
TDS:At(38.4)
TDS:Place("Scout", 2.3357601165771484, 1.6870002746582031, 2.851987361907959)
TDS:At(39.4)
TDS:Upgrade(20)
TDS:At(39.6)
TDS:Upgrade(20)
TDS:At(39.8)
TDS:Upgrade(20)
TDS:At(39.9)
TDS:Upgrade(20)
TDS:At(43.4)
TDS:Place("Scout", 2.209597587585449, 1.6870002746582031, -0.2105649709701538)
TDS:At(44.4)
TDS:Upgrade(21)
TDS:At(44.5)
TDS:Upgrade(21)
TDS:At(44.8)
TDS:Upgrade(21)
TDS:At(45)
TDS:Upgrade(21)
TDS:At(47)
TDS:Place("Scout", 2.6748971939086914, 1.6870002746582031, 6.275101184844971)
TDS:At(47.9)
TDS:Upgrade(22)
TDS:At(48.1)
TDS:Upgrade(22)
TDS:At(48.2)
TDS:Upgrade(22)
TDS:At(48.4)
TDS:Upgrade(22)
TDS:At(50.5)
TDS:Place("Scout", 1.9643707275390625, 1.6870002746582031, -3.6247076988220215)
TDS:At(51.6)
TDS:Upgrade(23)
TDS:At(51.8)
TDS:Upgrade(23)
TDS:At(51.9)
TDS:Upgrade(23)
TDS:At(52.5)
TDS:Upgrade(23)
]==],
    ["Four Seasons (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Four Seasons", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(6.8)
TDS:Place("Scout", 38.741607666015625, 0.7499991655349731, -0.8757286071777344)
TDS:At(7.7)
TDS:Upgrade(1)
TDS:At(7.9)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4)
TDS:VoteSkip(1)
TDS:At(8.1)
TDS:Place("Scout", 37.33473587036133, 0.7499987483024597, 1.8337655067443848)
TDS:At(9.1)
TDS:Upgrade(2)

-- [ Wave 2 ] --
TDS:At(4.1)
TDS:VoteSkip(2)
TDS:At(7.6)
TDS:Place("Scout", 40.54013442993164, 0.7499986886978149, 2.210775375366211)
TDS:At(8.7)
TDS:Upgrade(3)
TDS:At(8.9)
TDS:Upgrade(3)

-- [ Wave 3 ] --
TDS:At(4.1)
TDS:VoteSkip(3)
TDS:At(13.8)
TDS:Place("Scout", 35.62754821777344, 0.7499992251396179, -1.158778190612793)

-- [ Wave 4 ] --
TDS:At(1.3)
TDS:Place("Scout", 41.03807067871094, 0.7499995231628418, -3.1505727767944336)
TDS:At(3.9)
TDS:Place("Scout", 37.245784759521484, 0.7499996423721313, -3.6988887786865234)
TDS:At(4.2)
TDS:VoteSkip(4)
TDS:At(6.7)
TDS:Place("Scout", 40.67122268676758, 0.7500000596046448, -6.3209228515625)
TDS:At(9.3)
TDS:Place("Scout", 37.01641845703125, 0.7500001192092896, -6.7257585525512695)
TDS:At(13.3)
TDS:Place("Scout", 36.03273010253906, 0.7499982714653015, 4.645565509796143)
TDS:At(16.3)
TDS:Place("Scout", 39.08266067504883, 0.7499982118606567, 5.026197910308838)

-- [ Wave 5 ] --
TDS:At(2.4)
TDS:Place("Scout", 44.05992889404297, 0.7499986886978149, 2.0165703296661377)
TDS:At(4.1)
TDS:VoteSkip(5)
TDS:At(5.3)
TDS:Place("Scout", 36.077056884765625, 0.7499786019325256, 7.676886081695557)
TDS:At(9.1)
TDS:Place("Scout", 39.043209075927734, 0.7499976754188538, 8.209768295288086)
TDS:At(12.1)
TDS:Place("Scout", 34.21137237548828, 0.7499786019325256, 10.320581436157227)
TDS:At(14)
TDS:Upgrade(5)
TDS:Upgrade(5)

-- [ Wave 6 ] --
TDS:At(2.9)
TDS:Upgrade(14)
TDS:At(3.3)
TDS:Upgrade(14)
TDS:At(4.1)
TDS:VoteSkip(6)
TDS:At(7.3)
TDS:Place("Scout", 37.282894134521484, 0.7499972581863403, 10.968986511230469)
TDS:At(8.4)
TDS:Upgrade(15)
TDS:At(8.7)
TDS:Upgrade(15)
TDS:At(23.3)
TDS:Place("Scout", 32.966835021972656, 0.7499786019325256, 13.242377281188965)
TDS:At(24.3)
TDS:Upgrade(16)
TDS:Upgrade(16)

-- [ Wave 7 ] --
TDS:At(0)
TDS:VoteSkip(7)
TDS:At(2.1)
TDS:Place("Scout", 36.11066436767578, 0.7499967217445374, 14.112262725830078)
TDS:At(3)
TDS:Upgrade(17)
TDS:At(3.2)
TDS:Upgrade(17)
TDS:At(10.4)
TDS:Upgrade(6)
TDS:At(22.8)
TDS:Upgrade(4)
TDS:At(23.1)
TDS:Upgrade(4)

-- [ Wave 8 ] --
TDS:At(0)
TDS:VoteSkip(8)
TDS:At(12)
TDS:Upgrade(2)
TDS:At(21.3)
TDS:Upgrade(4)

-- [ Wave 9 ] --
TDS:At(0)
TDS:VoteSkip(9)
TDS:At(1.7)
TDS:Upgrade(6)
TDS:At(16.8)
TDS:Upgrade(1)
TDS:At(19.5)
TDS:Upgrade(5)

-- [ Wave 10 ] --
TDS:At(0)
TDS:VoteSkip(10)
TDS:At(2.8)
TDS:Upgrade(11)
TDS:At(3.2)
TDS:Upgrade(11)
TDS:At(10.3)
TDS:Place("Scout", 29.976585388183594, 0.7499982714653015, 4.462002754211426)
TDS:At(16.3)
TDS:Place("Scout", 29.59125518798828, 0.7499988079071045, 1.2282743453979492)

-- [ Wave 11 ] --
TDS:At(0)
TDS:VoteSkip(11)
TDS:At(6.3)
TDS:Upgrade(5)
TDS:At(8.1)
TDS:Upgrade(7)
TDS:At(15.4)
TDS:Upgrade(7)
TDS:At(17.7)
TDS:Upgrade(11)

-- [ Wave 12 ] --
TDS:At(0)
TDS:VoteSkip(12)
TDS:At(4)
TDS:Upgrade(8)
TDS:At(4.4)
TDS:Upgrade(8)
TDS:At(22.5)
TDS:Upgrade(7)
TDS:At(23.3)
TDS:Upgrade(7)

-- [ Wave 13 ] --
TDS:At(0)
TDS:VoteSkip(13)
TDS:At(15.5)
TDS:Upgrade(6)
TDS:At(17.9)
TDS:Upgrade(6)

-- [ Wave 14 ] --
TDS:At(0)
TDS:VoteSkip(14)
TDS:At(22.6)
TDS:Upgrade(3)

-- [ Wave 15 ] --
TDS:At(0)
TDS:VoteSkip(15)
TDS:At(6.8)
TDS:Upgrade(3)
TDS:At(22.6)
TDS:Upgrade(8)
TDS:At(24.3)
TDS:Upgrade(8)

-- [ Wave 16 ] --
TDS:VoteSkip(16)
TDS:At(15.1)
TDS:Upgrade(1)
TDS:At(22)
TDS:Upgrade(2)
TDS:At(23.3)
TDS:Upgrade(2)

-- [ Wave 17 ] --
TDS:At(0)
TDS:VoteSkip(17)
TDS:At(0.9)
TDS:Upgrade(10)
TDS:At(1.3)
TDS:Upgrade(10)
TDS:At(9.7)
TDS:Upgrade(10)
TDS:At(21.8)
TDS:Upgrade(10)

-- [ Wave 18 ] --
TDS:At(0)
TDS:VoteSkip(18)
TDS:At(0.2)
TDS:Upgrade(9)
TDS:At(0.6)
TDS:Upgrade(9)
TDS:At(1.2)
TDS:Upgrade(9)
TDS:At(11.1)
TDS:Upgrade(9)
TDS:At(19.9)
TDS:Upgrade(4)
TDS:At(22.5)
TDS:Upgrade(11)

-- [ Wave 19 ] --
TDS:At(0)
TDS:VoteSkip(19)
TDS:At(1.1)
TDS:Upgrade(12)
TDS:At(1.4)
TDS:Upgrade(12)
TDS:At(2)
TDS:Upgrade(12)
TDS:At(14.1)
TDS:Upgrade(12)
TDS:At(16.3)
TDS:Upgrade(13)
TDS:At(16.5)
TDS:Upgrade(13)
TDS:At(20.9)
TDS:Upgrade(13)
TDS:At(22.2)
TDS:Upgrade(13)
TDS:At(24.8)
TDS:Upgrade(19)

-- [ Wave 20 ] --
TDS:At(0)
TDS:VoteSkip(20)
TDS:At(0.2)
TDS:Upgrade(19)
TDS:At(4.9)
TDS:Upgrade(19)
TDS:At(20.5)
TDS:Upgrade(19)
TDS:At(22.9)
TDS:Upgrade(18)
TDS:At(23.4)
TDS:Upgrade(18)
TDS:At(25.5)
TDS:Upgrade(18)
TDS:At(33.5)
TDS:Upgrade(18)
TDS:At(35.5)
TDS:Upgrade(14)
TDS:At(35.7)
TDS:Upgrade(14)
TDS:At(39.6)
TDS:Upgrade(15)
TDS:At(39.8)
TDS:Upgrade(15)
TDS:At(41.3)
TDS:Upgrade(16)
TDS:At(41.6)
TDS:Upgrade(16)
TDS:At(43.9)
TDS:Upgrade(17)
TDS:At(45.1)
TDS:Upgrade(17)
TDS:At(47.4)
TDS:Place("Scout", 28.74502944946289, 0.7499786019325256, 8.184846878051758)
TDS:At(49.2)
TDS:Upgrade(20)
TDS:At(49.5)
TDS:Upgrade(20)
TDS:At(49.7)
TDS:Upgrade(20)
TDS:Upgrade(20)
TDS:At(52)
TDS:Place("Scout", 26.82665252685547, 0.7499786019325256, 10.668103218078613)
TDS:At(53)
TDS:Upgrade(21)
TDS:At(53.3)
TDS:Upgrade(21)
TDS:At(54.1)
TDS:Upgrade(21)
TDS:At(54.4)
TDS:Upgrade(21)
TDS:At(56.5)
TDS:Place("Scout", 32.01227951049805, 0.7499786019325256, 16.110321044921875)
TDS:At(57.6)
TDS:Upgrade(22)
TDS:At(57.7)
TDS:Upgrade(22)
TDS:Upgrade(22)
TDS:At(58)
TDS:Upgrade(22)
]==],
    ["Harbor (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Harbor", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(6.3)
TDS:Place("Scout", 28.631912231445312, -2.3498833179473877, 74.13505554199219)
TDS:At(7.3)
TDS:Upgrade(1)
TDS:At(7.5)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.3)
TDS:VoteSkip(1)
TDS:At(19.6)
TDS:Place("Scout", 30.903087615966797, -2.3498833179473877, 71.92716217041016)

-- [ Wave 2 ] --
TDS:At(0.3)
TDS:Upgrade(2)
TDS:At(4.5)
TDS:Place("Scout", 26.565025329589844, -2.3498833179473877, 71.93505096435547)
TDS:VoteSkip(2)
TDS:At(16.9)
TDS:Upgrade(3)

-- [ Wave 3 ] --
TDS:At(2.7)
TDS:Place("Scout", 34.028106689453125, -2.3498833179473877, 72.03372192382812)
TDS:At(4.5)
TDS:VoteSkip(3)
TDS:At(6.8)
TDS:Place("Scout", 27.603769302368164, -2.350024700164795, 65.17979431152344)
TDS:At(8.1)
TDS:Upgrade(5)
TDS:At(22.3)
TDS:Upgrade(2)

-- [ Wave 4 ] --
TDS:At(1.4)
TDS:Upgrade(3)
TDS:At(13.1)
TDS:Upgrade(4)
TDS:At(20.1)
TDS:VoteSkip(4)
TDS:At(22.3)
TDS:Upgrade(4)

-- [ Wave 5 ] --
TDS:At(4.9)
TDS:Place("Scout", 24.54092788696289, -2.3500261306762695, 65.33399963378906)
TDS:At(8.6)
TDS:Place("Scout", 27.873138427734375, -2.3499832153320312, 61.06330108642578)
TDS:At(18.7)
TDS:Place("Scout", 34.59673309326172, -2.3498833179473877, 68.69976043701172)
TDS:At(20.1)
TDS:VoteSkip(5)
TDS:At(24.2)
TDS:Place("Scout", 34.60881805419922, -2.350029230117798, 65.63554382324219)

-- [ Wave 6 ] --
TDS:At(8.2)
TDS:Place("Scout", 34.5042610168457, -2.3499927520751953, 62.010536193847656)
TDS:At(12.1)
TDS:Upgrade(10)
TDS:At(12.5)
TDS:Upgrade(10)
TDS:At(20.1)
TDS:VoteSkip(6)
TDS:At(21.9)
TDS:Upgrade(9)
TDS:At(22.2)
TDS:Upgrade(9)
TDS:At(24)
TDS:Upgrade(8)
TDS:At(24.5)
TDS:Upgrade(8)

-- [ Wave 7 ] --
TDS:At(8.7)
TDS:Upgrade(5)
TDS:At(20.1)
TDS:VoteSkip(7)
TDS:At(20.6)
TDS:Place("Scout", 23.542879104614258, -2.3498833179473877, 71.87936401367188)
TDS:At(24.5)
TDS:Place("Scout", 36.579017639160156, -2.3498833179473877, 73.91695404052734)

-- [ Wave 8 ] --
TDS:At(3.8)
TDS:Place("Scout", 23.01275634765625, -2.3498833179473877, 75.15003204345703)
TDS:At(7.7)
TDS:Place("Scout", 26.1171817779541, -2.3498833179473877, 76.08995819091797)
TDS:At(11.2)
TDS:Place("Scout", 28.97437286376953, -2.3498833179473877, 77.33333587646484)
TDS:At(14.1)
TDS:Place("Scout", 31.940677642822266, -2.3498833179473877, 74.98565673828125)
TDS:At(16.5)
TDS:Place("Scout", 34.64430236816406, -2.3498833179473877, 76.6639633178711)
TDS:At(20)
TDS:VoteSkip(8)
TDS:At(21.6)
TDS:Place("Scout", 34.65354919433594, -2.3499600887298584, 58.76123046875)

-- [ Wave 9 ] --
TDS:At(6.9)
TDS:Place("Scout", 24.74490737915039, -2.3499789237976074, 60.63643264770508)
TDS:At(12.3)
TDS:Place("Scout", 19.678030014038086, -2.3498833179473877, 65.83734130859375)
TDS:At(14.3)
TDS:Upgrade(20)
TDS:Upgrade(20)
TDS:At(18.3)
TDS:Upgrade(6)
TDS:At(18.5)
TDS:Upgrade(6)
TDS:At(20)
TDS:VoteSkip(9)
TDS:At(22.2)
TDS:Upgrade(10)

-- [ Wave 10 ] --
TDS:At(9.1)
TDS:Place("Scout", 27.27227210998535, -2.349951982498169, 57.95437240600586)
TDS:At(12.4)
TDS:Place("Scout", 34.59309768676758, -2.3499276638031006, 55.527626037597656)
TDS:At(16.6)
TDS:Place("Scout", 27.698196411132812, -2.3499178886413574, 54.56694793701172)
TDS:At(19.1)
TDS:Place("Scout", 34.62638854980469, -2.3498964309692383, 52.42998504638672)
TDS:At(20.1)
TDS:VoteSkip(10)
TDS:At(23.2)
TDS:Upgrade(10)

-- [ Wave 11 ] --
TDS:At(0.4)
TDS:Upgrade(7)
TDS:At(0.7)
TDS:Upgrade(7)
TDS:At(5.3)
TDS:Upgrade(21)
TDS:At(20)
TDS:VoteSkip(11)
TDS:At(20.1)
TDS:Upgrade(18)
TDS:At(20.4)
TDS:Upgrade(18)
TDS:At(22.9)
TDS:Upgrade(3)

-- [ Wave 12 ] --
TDS:At(17.9)
TDS:Upgrade(2)
TDS:At(20)
TDS:VoteSkip(12)
TDS:At(22.4)
TDS:Upgrade(5)

-- [ Wave 13 ] --
TDS:At(4.6)
TDS:Upgrade(21)
TDS:At(20.2)
TDS:VoteSkip(13)
TDS:At(23.9)
TDS:Upgrade(4)

-- [ Wave 14 ] --
TDS:At(1.2)
TDS:Upgrade(9)
TDS:At(8.5)
TDS:Upgrade(8)
TDS:At(20.2)
TDS:VoteSkip(14)
TDS:At(22.2)
TDS:Upgrade(9)

-- [ Wave 15 ] --
TDS:At(20)
TDS:VoteSkip(15)
TDS:At(22.7)
TDS:Upgrade(8)

-- [ Wave 16 ] --
TDS:At(0.2)
TDS:Upgrade(2)
TDS:At(14.8)
TDS:Upgrade(3)
TDS:At(22.1)
TDS:Upgrade(16)
TDS:At(22.4)
TDS:Upgrade(16)
TDS:At(29.1)
TDS:Upgrade(16)
TDS:At(30)
TDS:VoteSkip(16)
TDS:At(32.2)
TDS:Upgrade(16)

-- [ Wave 17 ] --
TDS:At(5.6)
TDS:Upgrade(1)
TDS:At(20.2)
TDS:VoteSkip(17)
TDS:At(21.9)
TDS:Upgrade(1)
TDS:At(24.6)
TDS:Upgrade(11)

-- [ Wave 18 ] --
TDS:At(0)
TDS:Upgrade(11)
TDS:At(0.5)
TDS:Upgrade(11)
TDS:At(20.1)
TDS:Upgrade(11)
TDS:VoteSkip(18)
TDS:At(22.2)
TDS:Upgrade(6)
TDS:At(23.9)
TDS:Upgrade(6)

-- [ Wave 19 ] --
TDS:At(2.9)
TDS:Upgrade(12)
TDS:At(3.4)
TDS:Upgrade(12)
TDS:At(16.1)
TDS:Upgrade(12)
TDS:At(20)
TDS:VoteSkip(19)
TDS:At(23.1)
TDS:Upgrade(12)

-- [ Wave 20 ] --
TDS:At(3.4)
TDS:Upgrade(17)
TDS:At(3.7)
TDS:Upgrade(17)
TDS:At(4.2)
TDS:Upgrade(17)
TDS:At(7.6)
TDS:Upgrade(17)
TDS:At(10)
TDS:Upgrade(15)
TDS:At(10.3)
TDS:Upgrade(15)
TDS:At(10.8)
TDS:Upgrade(15)
TDS:At(30)
TDS:Upgrade(15)
TDS:At(49.4)
TDS:Upgrade(7)
TDS:At(52.9)
TDS:Upgrade(7)
TDS:At(56.1)
TDS:Upgrade(13)
TDS:At(56.5)
TDS:Upgrade(13)
TDS:At(57.1)
TDS:Upgrade(13)
TDS:At(57.7)
TDS:Upgrade(13)
TDS:At(59)
TDS:Upgrade(14)
TDS:At(59.3)
TDS:Upgrade(14)
TDS:At(59.8)
TDS:Upgrade(14)
TDS:At(60.3)
TDS:Upgrade(14)
TDS:At(64.3)
TDS:Upgrade(20)
TDS:At(64.5)
TDS:Upgrade(20)
TDS:At(66.1)
TDS:Upgrade(5)
TDS:At(68.1)
TDS:Upgrade(19)
TDS:At(68.5)
TDS:Upgrade(19)
TDS:At(68.8)
TDS:Upgrade(19)
TDS:At(71.6)
TDS:Place("Scout", 34.737911224365234, -2.3498833179473877, 83.74847412109375)
TDS:At(72.9)
TDS:Upgrade(25)
TDS:At(73.3)
TDS:Upgrade(25)
TDS:At(73.5)
TDS:Upgrade(25)
TDS:At(75.2)
TDS:Upgrade(25)
]==],
    ["Sugar Rush (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Sugar Rush", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(8.1)
TDS:Place("Scout", -22.164236068725586, 13.224109649658203, -52.99558639526367)
TDS:At(9.1)
TDS:Upgrade(1)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4)
TDS:VoteSkip(1)
TDS:At(15.2)
TDS:Place("Scout", -21.70949935913086, 13.214476585388184, -56.0162467956543)

-- [ Wave 2 ] --
TDS:At(0.9)
TDS:Place("Scout", -18.5823917388916, 13.217510223388672, -56.3365478515625)
TDS:At(4)
TDS:VoteSkip(2)
TDS:At(14)
TDS:Place("Scout", -19.077144622802734, 13.218152046203613, -53.06789779663086)

-- [ Wave 3 ] --
TDS:At(0.9)
TDS:Place("Scout", -24.81722068786621, 13.220654487609863, -56.971580505371094)
TDS:At(3.9)
TDS:Place("Scout", -32.04222869873047, 13.221747398376465, -63.310752868652344)
TDS:At(4.2)
TDS:VoteSkip(3)
TDS:At(6.5)
TDS:Place("Scout", -23.902360916137695, 13.181817054748535, -65.6107177734375)
TDS:At(19.6)
TDS:Place("Scout", -27.858295440673828, 13.230436325073242, -57.23881530761719)
TDS:At(20.9)
TDS:Upgrade(8)
TDS:At(21.2)
TDS:Upgrade(8)

-- [ Wave 4 ] --
TDS:At(2)
TDS:Upgrade(7)
TDS:At(3.9)
TDS:Upgrade(6)
TDS:At(4)
TDS:VoteSkip(4)

-- [ Wave 5 ] --
TDS:At(4.1)
TDS:VoteSkip(5)
TDS:At(4.7)
TDS:Place("Scout", -15.403585433959961, 13.243464469909668, -56.633724212646484)
TDS:At(8.2)
TDS:Place("Scout", -12.186179161071777, 13.26697826385498, -56.856590270996094)
TDS:At(11.9)
TDS:Place("Scout", -20.497760772705078, 13.217826843261719, -65.30032348632812)
TDS:At(17.3)
TDS:Place("Scout", -25.06772232055664, 13.232772827148438, -53.8514289855957)
TDS:At(20.8)
TDS:Place("Scout", -18.080886840820312, 13.226409912109375, -50.227996826171875)

-- [ Wave 6 ] --
TDS:At(0.3)
TDS:Place("Scout", -21.3998966217041, 13.228572845458984, -50.06985092163086)
TDS:At(2.1)
TDS:Place("Scout", -24.639366149902344, 13.232465744018555, -50.69178771972656)
TDS:At(4)
TDS:VoteSkip(6)
TDS:At(5.5)
TDS:Place("Scout", -17.10545539855957, 13.257296562194824, -65.43072509765625)
TDS:At(9.4)
TDS:Place("Scout", -13.782463073730469, 13.282610893249512, -65.31564331054688)
TDS:At(13.1)
TDS:Place("Scout", -28.102951049804688, 13.242042541503906, -54.081398010253906)
TDS:At(18)
TDS:Place("Scout", -29.11256980895996, 13.20511245727539, -71.5897216796875)
TDS:At(18.9)
TDS:Upgrade(19)
TDS:At(19.1)
TDS:Upgrade(19)

-- [ Wave 7 ] --
TDS:At(6.3)
TDS:Upgrade(7)
TDS:At(8.6)
TDS:Upgrade(11)
TDS:At(9)
TDS:Upgrade(11)
TDS:At(12.6)
TDS:Upgrade(5)
TDS:At(13)
TDS:Upgrade(5)
TDS:At(20.1)
TDS:VoteSkip(7)
TDS:Place("Scout", -27.79351043701172, 13.242154121398926, -50.757179260253906)

-- [ Wave 8 ] --
TDS:At(0.6)
TDS:Place("Scout", -31.773244857788086, 13.230018615722656, -59.90735626220703)
TDS:At(1.7)
TDS:Upgrade(21)
TDS:At(2)
TDS:Upgrade(21)
TDS:At(5.6)
TDS:Place("Scout", -10.638771057128906, 13.295528411865234, -65.006103515625)
TDS:At(9.5)
TDS:Place("Scout", -25.887088775634766, 13.189596176147461, -71.60079956054688)
TDS:At(11.9)
TDS:Place("Scout", -23.144655227661133, 13.173556327819824, -69.1190185546875)
TDS:At(20)
TDS:VoteSkip(8)
TDS:At(22.4)
TDS:Upgrade(7)

-- [ Wave 10 ] --
TDS:At(3.3)
TDS:Upgrade(7)
TDS:At(8.1)
TDS:Upgrade(11)

-- [ Wave 11 ] --
TDS:At(0.4)
TDS:Upgrade(11)
TDS:At(18.1)
TDS:Upgrade(6)
TDS:At(19.2)
TDS:Upgrade(6)

-- [ Wave 12 ] --
TDS:At(20)
TDS:VoteSkip(12)
TDS:At(21.6)
TDS:Upgrade(6)
TDS:At(23.3)
TDS:Upgrade(2)
TDS:At(23.5)
TDS:Upgrade(2)

-- [ Wave 13 ] --
TDS:At(3.5)
TDS:Upgrade(21)
TDS:At(17.8)
TDS:Upgrade(2)

-- [ Wave 14 ] --
TDS:At(15.5)
TDS:Upgrade(2)
TDS:At(20.1)
TDS:VoteSkip(14)
TDS:At(24.2)
TDS:Upgrade(21)

-- [ Wave 15 ] --
TDS:At(10.2)
TDS:Upgrade(16)
TDS:At(10.5)
TDS:Upgrade(16)
TDS:At(18.3)
TDS:Upgrade(3)
TDS:At(18.6)
TDS:Upgrade(3)
TDS:At(19.9)
TDS:VoteSkip(15)
TDS:At(21.7)
TDS:Upgrade(3)

-- [ Wave 16 ] --
TDS:At(0.3)
TDS:Upgrade(3)
TDS:At(5.8)
TDS:Upgrade(5)
TDS:At(23)
TDS:Upgrade(5)
TDS:At(25.3)
TDS:Upgrade(9)
TDS:At(25.7)
TDS:Upgrade(9)
TDS:At(26.3)
TDS:Upgrade(9)

-- [ Wave 17 ] --
TDS:At(7.9)
TDS:Upgrade(9)
TDS:At(19.1)
TDS:Upgrade(1)
TDS:At(19.9)
TDS:VoteSkip(17)
TDS:At(22)
TDS:Upgrade(1)

-- [ Wave 18 ] --
TDS:At(0.8)
TDS:Upgrade(4)
TDS:At(1.1)
TDS:Upgrade(4)
TDS:At(1.7)
TDS:Upgrade(4)
TDS:At(19.4)
TDS:Upgrade(4)
TDS:At(20)
TDS:VoteSkip(18)
TDS:At(24.3)
TDS:Upgrade(12)
TDS:At(24.7)
TDS:Upgrade(12)

-- [ Wave 19 ] --
TDS:At(0.3)
TDS:Upgrade(12)
TDS:At(1.5)
TDS:Upgrade(12)
TDS:At(6.8)
TDS:Upgrade(24)
TDS:At(7.2)
TDS:Upgrade(24)
TDS:At(16.5)
TDS:Upgrade(24)
TDS:At(20.1)
TDS:VoteSkip(19)
TDS:At(21.8)
TDS:Upgrade(24)
TDS:At(23.7)
TDS:Upgrade(16)

-- [ Wave 20 ] --
TDS:At(4.9)
TDS:Upgrade(16)
TDS:At(14.7)
TDS:Upgrade(8)
TDS:At(31.3)
TDS:Upgrade(8)
TDS:At(35.3)
TDS:Upgrade(17)
TDS:At(35.7)
TDS:Upgrade(17)
TDS:At(36.4)
TDS:Upgrade(17)
TDS:At(37.3)
TDS:Upgrade(17)
TDS:At(41)
TDS:Upgrade(15)
TDS:At(41.2)
TDS:Upgrade(15)
TDS:Upgrade(15)
TDS:At(43.1)
TDS:Upgrade(15)
TDS:At(47.1)
TDS:Upgrade(10)
TDS:At(47.3)
TDS:Upgrade(10)
TDS:At(47.4)
TDS:Upgrade(10)
TDS:At(47.5)
TDS:Upgrade(10)
TDS:At(49.4)
TDS:Upgrade(22)
TDS:At(49.6)
TDS:Upgrade(22)
TDS:At(49.7)
TDS:Upgrade(22)
TDS:At(49.9)
TDS:Upgrade(22)
TDS:At(52.3)
TDS:Upgrade(13)
TDS:At(52.5)
TDS:Upgrade(13)
TDS:At(52.7)
TDS:Upgrade(13)
TDS:Upgrade(13)
TDS:At(55.4)
TDS:Upgrade(20)
TDS:At(55.5)
TDS:Upgrade(20)
TDS:At(55.7)
TDS:Upgrade(20)
TDS:At(55.9)
TDS:Upgrade(20)
TDS:At(57.7)
TDS:Upgrade(18)
TDS:Upgrade(18)
TDS:At(58)
TDS:Upgrade(18)
TDS:At(58.2)
TDS:Upgrade(18)
TDS:At(59.7)
TDS:Upgrade(14)
TDS:Upgrade(14)
TDS:At(59.9)
TDS:Upgrade(14)
TDS:At(60.1)
TDS:Upgrade(14)
]==],
    ["Portland (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Portland", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(4.3)
TDS:Place("Scout", -12.523755073547363, 4.039937973022461, 38.62154006958008)
TDS:At(5.3)
TDS:Upgrade(1)
TDS:At(5.7)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4)
TDS:VoteSkip(1)
TDS:At(8.8)
TDS:Place("Scout", -9.32210922241211, 4.039937973022461, 38.846195220947266)
TDS:At(10)
TDS:Upgrade(2)

-- [ Wave 2 ] --
TDS:At(3.3)
TDS:Place("Scout", -15.688667297363281, 4.039937973022461, 38.50044631958008)
TDS:At(4.1)
TDS:VoteSkip(2)
TDS:At(10.6)
TDS:Upgrade(2)

-- [ Wave 3 ] --
TDS:At(4.1)
TDS:VoteSkip(3)
TDS:At(6.7)
TDS:Place("Scout", -8.910555839538574, 4.039937973022461, 35.7588996887207)
TDS:At(13.5)
TDS:Place("Scout", -11.925893783569336, 4.039937973022461, 35.62528610229492)
TDS:At(16.4)
TDS:Place("Scout", -15.363204002380371, 3.9999232292175293, 35.34547424316406)

-- [ Wave 4 ] --
TDS:At(2.6)
TDS:Place("Scout", -9.181884765625, 4.039937973022461, 41.893775939941406)
TDS:At(4.2)
TDS:VoteSkip(4)
TDS:At(7.8)
TDS:Place("Scout", -12.5741605758667, 4.039937973022461, 41.758583068847656)
TDS:At(11.4)
TDS:Place("Scout", -15.937618255615234, 4.039937973022461, 41.69459915161133)
TDS:At(14.8)
TDS:Place("Scout", -5.721987247467041, 4.039937973022461, 35.90540313720703)

-- [ Wave 5 ] --
TDS:At(1.6)
TDS:Place("Scout", -6.095573425292969, 4.039937973022461, 38.89141082763672)
TDS:At(4.1)
TDS:VoteSkip(5)
TDS:At(5.3)
TDS:Place("Scout", -4.5943989753723145, 4.039937973022461, 41.675392150878906)
TDS:At(8.1)
TDS:Place("Scout", -2.6814041137695312, 4.039937973022461, 35.5536994934082)
TDS:At(10.9)
TDS:Place("Scout", -2.9935617446899414, 4.039937973022461, 38.77757263183594)
TDS:At(15.3)
TDS:Place("Scout", -11.6887788772583, 4.039937973022461, 47.7752685546875)

-- [ Wave 6 ] --
TDS:At(2.1)
TDS:Place("Scout", -4.646369457244873, 4.039937973022461, 44.74364471435547)
TDS:At(4.2)
TDS:VoteSkip(6)
TDS:At(5.2)
TDS:Place("Scout", -4.654966354370117, 4.039937973022461, 47.78025817871094)
TDS:At(9.5)
TDS:Place("Scout", -14.66733169555664, 4.039937973022461, 47.238494873046875)
TDS:At(14.2)
TDS:Place("Scout", -17.874526977539062, 4.039937973022461, 47.17918014526367)
TDS:At(18.3)
TDS:Upgrade(8)
TDS:At(18.5)
TDS:Upgrade(8)
TDS:At(20.3)
TDS:Upgrade(7)
TDS:At(20.7)
TDS:Upgrade(7)

-- [ Wave 7 ] --
TDS:At(0.2)
TDS:VoteSkip(7)
TDS:At(1.5)
TDS:Place("Scout", -1.501634120941162, 4.039937973022461, 41.554168701171875)
TDS:At(6.7)
TDS:Place("Scout", -20.90125846862793, 4.039937973022461, 47.18593978881836)
TDS:At(9.9)
TDS:Place("Scout", 0.3294548988342285, 4.039937973022461, 35.89668655395508)
TDS:At(12.5)
TDS:Place("Scout", 0.14002609252929688, 4.039937973022461, 38.975440979003906)
TDS:At(14.9)
TDS:Upgrade(3)
TDS:At(15.1)
TDS:Upgrade(3)
TDS:At(18.3)
TDS:Place("Scout", -1.5233850479125977, 4.039937973022461, 44.794464111328125)

-- [ Wave 8 ] --
TDS:At(0.8)
TDS:VoteSkip(8)
TDS:At(4.8)
TDS:Place("Scout", -11.870906829833984, 4.019938945770264, 50.828834533691406)
TDS:At(7.3)
TDS:Place("Scout", -4.996777534484863, 4.019938945770264, 50.89540100097656)
TDS:At(9.5)
TDS:Upgrade(25)
TDS:At(9.7)
TDS:Upgrade(25)
TDS:At(9.9)
TDS:Upgrade(25)
TDS:At(21.5)
TDS:Place("Scout", -1.627901554107666, 4.039937973022461, 48.01286315917969)

-- [ Wave 9 ] --
TDS:At(0.1)
TDS:VoteSkip(9)
TDS:At(10.4)
TDS:Upgrade(7)

-- [ Wave 10 ] --
TDS:At(0.8)
TDS:VoteSkip(10)
TDS:At(4.7)
TDS:Upgrade(7)
TDS:At(13.5)
TDS:Place("Scout", -14.891468048095703, 4.039937973022461, 50.36949920654297)
TDS:At(14.6)
TDS:Upgrade(28)
TDS:At(14.9)
TDS:Upgrade(28)

-- [ Wave 11 ] --
TDS:At(0.6)
TDS:VoteSkip(11)
TDS:At(3.8)
TDS:Upgrade(8)

-- [ Wave 12 ] --
TDS:At(0.3)
TDS:VoteSkip(12)
TDS:At(0.5)
TDS:Upgrade(8)
TDS:At(3.4)
TDS:Upgrade(12)
TDS:At(3.7)
TDS:Upgrade(12)
TDS:At(16.5)
TDS:Upgrade(1)
TDS:At(21.7)
TDS:Upgrade(9)
TDS:At(22.1)
TDS:Upgrade(9)
TDS:At(23)
TDS:Upgrade(9)

-- [ Wave 13 ] --
TDS:At(5.3)
TDS:Upgrade(12)
TDS:At(16.5)
TDS:Upgrade(12)

-- [ Wave 14 ] --
TDS:At(1.2)
TDS:Upgrade(20)
TDS:At(1.6)
TDS:Upgrade(20)
TDS:At(20.1)
TDS:VoteSkip(14)
TDS:At(23.3)
TDS:Upgrade(20)
TDS:At(24)
TDS:Upgrade(20)

-- [ Wave 15 ] --
TDS:At(16.5)
TDS:Upgrade(2)
TDS:At(20)
TDS:VoteSkip(15)
TDS:At(22.8)
TDS:Upgrade(2)

-- [ Wave 16 ] --
TDS:At(6.3)
TDS:Upgrade(4)
TDS:At(6.7)
TDS:Upgrade(4)
TDS:At(7.1)
TDS:Upgrade(4)
TDS:At(15.5)
TDS:Upgrade(4)
TDS:At(20.7)
TDS:Upgrade(1)

-- [ Wave 17 ] --
TDS:At(1.5)
TDS:Upgrade(16)
TDS:At(1.9)
TDS:Upgrade(16)
TDS:At(2.4)
TDS:Upgrade(16)
TDS:At(19.7)
TDS:Upgrade(16)
TDS:At(21.5)
TDS:Upgrade(3)
TDS:At(22)
TDS:Upgrade(3)

-- [ Wave 18 ] --
TDS:At(6.6)
TDS:Upgrade(24)
TDS:At(6.9)
TDS:Upgrade(24)
TDS:At(18)
TDS:Upgrade(24)
TDS:At(20.1)
TDS:VoteSkip(18)

-- [ Wave 19 ] --
TDS:At(5.1)
TDS:Upgrade(24)
TDS:At(8)
TDS:Upgrade(15)
TDS:At(8.3)
TDS:Upgrade(15)
TDS:At(8.7)
TDS:Upgrade(15)
TDS:At(9.2)
TDS:Upgrade(15)
TDS:At(10.8)
TDS:Upgrade(18)
TDS:At(11.3)
TDS:Upgrade(18)
TDS:At(18.1)
TDS:Upgrade(18)
TDS:At(20.1)
TDS:VoteSkip(19)

-- [ Wave 20 ] --
TDS:At(0.9)
TDS:Upgrade(18)
TDS:At(3.2)
TDS:Upgrade(6)
TDS:At(3.4)
TDS:Upgrade(6)
TDS:At(3.6)
TDS:Upgrade(6)
TDS:At(4.2)
TDS:Upgrade(6)
TDS:At(6.3)
TDS:Upgrade(5)
TDS:At(6.6)
TDS:Upgrade(5)
TDS:At(16.6)
TDS:Upgrade(5)
TDS:At(34.7)
TDS:Upgrade(5)
TDS:At(36.9)
TDS:Upgrade(10)
TDS:At(37.2)
TDS:Upgrade(10)
TDS:At(37.5)
TDS:Upgrade(10)
TDS:At(37.6)
TDS:Upgrade(10)
TDS:At(38.9)
TDS:Upgrade(13)
TDS:At(39.1)
TDS:Upgrade(13)
TDS:Upgrade(13)
TDS:At(39.3)
TDS:Upgrade(13)
TDS:At(40.3)
TDS:Upgrade(22)
TDS:At(40.5)
TDS:Upgrade(22)
TDS:At(40.7)
TDS:Upgrade(22)
TDS:At(40.9)
TDS:Upgrade(22)
TDS:At(42.5)
TDS:Upgrade(14)
TDS:At(42.6)
TDS:Upgrade(14)
TDS:At(42.9)
TDS:Upgrade(14)
TDS:At(43.1)
TDS:Upgrade(14)
TDS:At(44)
TDS:Upgrade(11)
TDS:At(44.1)
TDS:Upgrade(11)
TDS:At(44.4)
TDS:Upgrade(11)
TDS:At(44.7)
TDS:Upgrade(11)
TDS:At(45.8)
TDS:Upgrade(23)
TDS:At(45.9)
TDS:Upgrade(23)
TDS:At(46.1)
TDS:Upgrade(23)
TDS:At(46.2)
TDS:Upgrade(23)
TDS:At(48.1)
TDS:Upgrade(17)
TDS:At(48.3)
TDS:Upgrade(17)
TDS:At(48.4)
TDS:Upgrade(17)
TDS:At(48.6)
TDS:Upgrade(17)
]==],
    ["Marshlands (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Marshlands", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(15.3)
TDS:Place("Scout", -8.074288368225098, 3.0000040531158447, -25.218772888183594)
TDS:At(16.9)
TDS:Upgrade(1)
TDS:At(17.2)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(3.6)
TDS:VoteSkip(1)
TDS:At(8.5)
TDS:Place("Scout", -4.9453043937683105, 3.0000040531158447, -24.960922241210938)

-- [ Wave 2 ] --
TDS:At(3.8)
TDS:VoteSkip(2)
TDS:At(9.3)
TDS:Place("Scout", -4.883210182189941, 3.000004529953003, -27.96666145324707)

-- [ Wave 3 ] --
TDS:At(1.9)
TDS:Place("Scout", -7.964309215545654, 3.000004529953003, -28.391088485717773)
TDS:At(3.2)
TDS:Upgrade(4)
TDS:At(3.8)
TDS:VoteSkip(3)
TDS:At(6.2)
TDS:Place("Scout", -11.125946044921875, 3.0000040531158447, -25.367341995239258)
TDS:At(9.4)
TDS:Place("Scout", -10.968440055847168, 3.000004768371582, -28.668657302856445)
TDS:At(10.4)
TDS:Upgrade(6)
TDS:At(13.7)
TDS:Place("Scout", -14.148460388183594, 3.0000040531158447, -25.155162811279297)

-- [ Wave 4 ] --
TDS:At(3.7)
TDS:VoteSkip(4)
TDS:At(13)
TDS:Upgrade(6)
TDS:At(14.3)
TDS:Upgrade(5)
TDS:At(14.7)
TDS:Upgrade(5)

-- [ Wave 5 ] --
TDS:At(0.2)
TDS:Upgrade(2)
TDS:At(0.5)
TDS:Upgrade(2)
TDS:At(3.7)
TDS:VoteSkip(5)
TDS:At(5.4)
TDS:Place("Scout", -9.911467552185059, 3.0000052452087402, -31.90078353881836)
TDS:At(13.3)
TDS:Place("Scout", -3.057729721069336, 3.0000057220458984, -35.052642822265625)

-- [ Wave 6 ] --
TDS:At(3.6)
TDS:Place("Scout", -13.952610969543457, 3.000004529953003, -28.340673446655273)
TDS:At(3.9)
TDS:VoteSkip(6)
TDS:At(6.7)
TDS:Place("Scout", 1.7042779922485352, 3.0000052452087402, -32.93762969970703)
TDS:At(10.7)
TDS:Place("Scout", 1.8295774459838867, 2.9999990463256836, -29.401721954345703)
TDS:At(12.8)
TDS:Place("Scout", 1.9237079620361328, 2.9999935626983643, -26.29885482788086)
TDS:At(15.1)
TDS:Place("Scout", 1.4578018188476562, 2.9999871253967285, -23.312427520751953)
TDS:At(17.6)
TDS:Place("Scout", -13.129244804382324, 3.000005006790161, -31.397184371948242)

-- [ Wave 7 ] --
TDS:At(3)
TDS:Place("Scout", -17.0444393157959, 3.0000035762786865, -22.1995849609375)
TDS:At(3.9)
TDS:VoteSkip(7)
TDS:At(6.1)
TDS:Place("Scout", -17.22076416015625, 3.0000040531158447, -25.23096466064453)
TDS:At(9)
TDS:Place("Scout", -17.124475479125977, 3.000004529953003, -28.337190628051758)
TDS:At(11.5)
TDS:Place("Scout", -10.66997241973877, 3.000002861022949, -18.414966583251953)
TDS:At(14.5)
TDS:Place("Scout", -7.641846656799316, 3.0000030994415283, -18.790925979614258)
TDS:At(17.3)
TDS:Place("Scout", -4.574584007263184, 3.0000030994415283, -18.609886169433594)

-- [ Wave 8 ] --
TDS:At(0)
TDS:Place("Scout", -1.535064697265625, 2.9999938011169434, -18.652389526367188)
TDS:At(2.6)
TDS:Place("Scout", -20.2015438079834, 3.0000035762786865, -21.557830810546875)
TDS:At(3.6)
TDS:VoteSkip(8)
TDS:At(6.3)
TDS:Upgrade(4)
TDS:At(6.6)
TDS:Upgrade(4)
TDS:At(20.7)
TDS:Upgrade(4)

-- [ Wave 9 ] --
TDS:At(0.5)
TDS:Upgrade(3)
TDS:At(0.7)
TDS:Upgrade(3)
TDS:At(4.1)
TDS:VoteSkip(9)
TDS:At(15.7)
TDS:Upgrade(6)

-- [ Wave 10 ] --
TDS:At(3.5)
TDS:VoteSkip(10)
TDS:At(19.9)
TDS:Upgrade(6)

-- [ Wave 11 ] --
TDS:At(3.9)
TDS:VoteSkip(11)
TDS:At(10.5)
TDS:Upgrade(1)

-- [ Wave 12 ] --
TDS:At(1.7)
TDS:Upgrade(1)
TDS:At(3.5)
TDS:VoteSkip(12)
TDS:At(21.1)
TDS:Upgrade(7)
TDS:At(21.3)
TDS:Upgrade(7)
TDS:At(21.5)
TDS:Upgrade(7)
TDS:At(24.3)
TDS:Upgrade(3)

-- [ Wave 14 ] --
TDS:At(4.6)
TDS:Upgrade(3)
TDS:At(15.6)
TDS:Upgrade(5)
TDS:At(20.2)
TDS:VoteSkip(14)
TDS:At(22.7)
TDS:Upgrade(5)

-- [ Wave 15 ] --
TDS:At(14.3)
TDS:Upgrade(10)
TDS:At(14.5)
TDS:Upgrade(10)
TDS:Upgrade(10)
TDS:At(20.1)
TDS:VoteSkip(15)
TDS:At(22.8)
TDS:Upgrade(10)
TDS:At(24.8)
TDS:Upgrade(2)

-- [ Wave 16 ] --
TDS:At(12.8)
TDS:Upgrade(2)
TDS:At(21.3)
TDS:Upgrade(7)

-- [ Wave 17 ] --
TDS:At(0.7)
TDS:Upgrade(8)
TDS:At(1.1)
TDS:Upgrade(8)
TDS:At(1.5)
TDS:Upgrade(8)
TDS:At(17.4)
TDS:Upgrade(8)
TDS:At(19.7)
TDS:Upgrade(15)
TDS:At(20)
TDS:Upgrade(15)
TDS:At(20.7)
TDS:Upgrade(15)
TDS:At(21.7)
TDS:Upgrade(15)

-- [ Wave 18 ] --
TDS:At(2.3)
TDS:Upgrade(9)
TDS:At(16.1)
TDS:Upgrade(9)
TDS:At(16.5)
TDS:Upgrade(9)
TDS:At(20.1)
TDS:VoteSkip(18)

-- [ Wave 19 ] --
TDS:At(2.1)
TDS:Upgrade(9)
TDS:At(4.2)
TDS:Upgrade(11)
TDS:At(4.4)
TDS:Upgrade(11)
TDS:At(4.6)
TDS:Upgrade(11)
TDS:At(5.2)
TDS:Upgrade(11)
TDS:At(20.1)
TDS:VoteSkip(19)
TDS:At(22)
TDS:Upgrade(12)
TDS:At(22.2)
TDS:Upgrade(12)
TDS:At(22.4)
TDS:Upgrade(12)
TDS:At(22.9)
TDS:Upgrade(12)

-- [ Wave 20 ] --
TDS:At(7.3)
TDS:Upgrade(17)
TDS:At(7.5)
TDS:Upgrade(17)
TDS:Upgrade(17)
TDS:At(8)
TDS:Upgrade(17)
TDS:At(9.6)
TDS:Upgrade(13)
TDS:At(9.8)
TDS:Upgrade(13)
TDS:At(16.4)
TDS:Upgrade(13)
TDS:At(25)
TDS:Upgrade(13)
TDS:At(26.5)
TDS:Upgrade(14)
TDS:At(26.7)
TDS:Upgrade(14)
TDS:At(26.9)
TDS:Upgrade(14)
TDS:At(27.5)
TDS:Upgrade(14)
TDS:At(30.3)
TDS:Upgrade(16)
TDS:At(30.6)
TDS:Upgrade(16)
TDS:At(30.8)
TDS:Upgrade(16)
TDS:At(31.4)
TDS:Upgrade(16)
TDS:At(34.4)
TDS:Upgrade(20)
TDS:At(34.7)
TDS:Upgrade(20)
TDS:At(34.9)
TDS:Upgrade(20)
TDS:At(35.1)
TDS:Upgrade(20)
TDS:At(37.3)
TDS:Upgrade(21)
TDS:At(37.5)
TDS:Upgrade(21)
TDS:At(37.7)
TDS:Upgrade(21)
TDS:At(38.3)
TDS:Upgrade(21)
TDS:At(40.8)
TDS:Upgrade(22)
TDS:At(41)
TDS:Upgrade(22)
TDS:At(41.3)
TDS:Upgrade(22)
TDS:At(41.5)
TDS:Upgrade(22)
TDS:At(42.9)
TDS:Upgrade(19)
TDS:At(43.1)
TDS:Upgrade(19)
TDS:At(43.2)
TDS:Upgrade(19)
TDS:Upgrade(19)
TDS:At(45.2)
TDS:Upgrade(23)
TDS:Upgrade(23)
TDS:At(45.5)
TDS:Upgrade(23)
TDS:At(45.6)
TDS:Upgrade(23)
]==],
    ["Night Station (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Night Station", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(11.8)
TDS:Place("Scout", 139.86019897460938, 2.0749998092651367, -47.2510871887207)
TDS:At(12.8)
TDS:Upgrade(1)
TDS:At(13.2)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(3.8)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(0.1)
TDS:Place("Scout", 136.9304656982422, 2.0749998092651367, -48.47368621826172)
TDS:At(3.4)
TDS:Upgrade(2)
TDS:At(3.6)
TDS:VoteSkip(2)
TDS:At(6.6)
TDS:Place("Scout", 133.8446044921875, 2.0749998092651367, -48.07177734375)
TDS:At(10.9)
TDS:Place("Scout", 141.9935760498047, 2.0749998092651367, -49.46723175048828)

-- [ Wave 3 ] --
TDS:At(3.6)
TDS:Place("Scout", 141.14385986328125, 2.0749998092651367, -44.45417404174805)
TDS:At(4)
TDS:VoteSkip(3)
TDS:At(6.2)
TDS:Place("Scout", 137.62586975097656, 2.0749998092651367, -45.10115432739258)
TDS:At(8.8)
TDS:Place("Scout", 134.4073486328125, 2.0749998092651367, -45.028114318847656)

-- [ Wave 4 ] --
TDS:At(2.2)
TDS:Place("Scout", 138.69349670410156, 2.0749998092651367, -55.19599151611328)
TDS:At(3.6)
TDS:VoteSkip(4)
TDS:At(5.6)
TDS:Place("Scout", 131.87229919433594, 2.0749998092651367, -50.506771087646484)
TDS:At(9.9)
TDS:Place("Scout", 132.1228485107422, 2.0749998092651367, -53.74704360961914)
TDS:At(14.2)
TDS:Place("Scout", 132.44895935058594, 2.0749998092651367, -56.81623840332031)

-- [ Wave 5 ] --
TDS:At(0.7)
TDS:Place("Scout", 138.12936401367188, 2.0749998092651367, -58.239192962646484)
TDS:At(3.8)
TDS:VoteSkip(5)
TDS:At(7.1)
TDS:Place("Scout", 141.7509002685547, 2.0749998092651367, -55.06586456298828)
TDS:At(11.2)
TDS:Place("Scout", 144.81661987304688, 2.0749998092651367, -54.97926712036133)
TDS:At(15.6)
TDS:Place("Scout", 141.31109619140625, 2.0749998092651367, -58.21239471435547)

-- [ Wave 6 ] --
TDS:At(1.4)
TDS:Place("Scout", 141.99740600585938, 2.0749998092651367, -41.32695770263672)
TDS:At(4)
TDS:VoteSkip(6)
TDS:At(4.9)
TDS:Place("Scout", 138.9752960205078, 2.0749998092651367, -41.95228958129883)
TDS:At(8)
TDS:Place("Scout", 135.94415283203125, 2.0749998092651367, -41.898990631103516)
TDS:At(11)
TDS:Place("Scout", 131.92129516601562, 2.0749998092651367, -59.896240234375)
TDS:At(13.8)
TDS:Place("Scout", 138.25926208496094, 2.0749998092651367, -61.239662170410156)
TDS:At(16.3)
TDS:Place("Scout", 132.02304077148438, 2.0749998092651367, -63.2539176940918)
TDS:At(22.1)
TDS:Place("Scout", 130.43463134765625, 2.0749998092651367, -47.48579788208008)
TDS:At(24.5)
TDS:Place("Scout", 132.0507049560547, 2.0749998092651367, -42.38591766357422)

-- [ Wave 7 ] --
TDS:At(2)
TDS:Place("Scout", 128.6448974609375, 2.0749998092651367, -41.82623291015625)
TDS:At(5.1)
TDS:Place("Scout", 127.93476104736328, 2.0749998092651367, -45.11833953857422)
TDS:At(7.1)
TDS:Place("Scout", 128.4378662109375, 2.0749998092651367, -49.9886589050293)
TDS:At(9.2)
TDS:Place("Scout", 129.03274536132812, 2.0749998092651367, -53.277854919433594)
TDS:At(12.5)
TDS:Place("Scout", 129.37606811523438, 2.0749998092651367, -56.58999252319336)
TDS:At(15.8)
TDS:Upgrade(2)
TDS:At(18.6)
TDS:Upgrade(2)

-- [ Wave 8 ] --
TDS:At(0.1)
TDS:Upgrade(8)
TDS:At(0.6)
TDS:Upgrade(8)
TDS:At(21.2)
TDS:Upgrade(2)

-- [ Wave 9 ] --
TDS:At(17.3)
TDS:Upgrade(1)

-- [ Wave 10 ] --
TDS:At(20.5)
TDS:Upgrade(1)

-- [ Wave 11 ] --
TDS:At(2)
TDS:Upgrade(3)
TDS:At(2.3)
TDS:Upgrade(3)
TDS:At(7.8)
TDS:Upgrade(3)

-- [ Wave 12 ] --
TDS:At(0.2)
TDS:Upgrade(3)
TDS:At(20.1)
TDS:VoteSkip(12)
TDS:At(21.9)
TDS:Upgrade(8)
TDS:At(24.9)
TDS:Upgrade(4)

-- [ Wave 13 ] --
TDS:At(0.2)
TDS:Upgrade(4)
TDS:At(0.8)
TDS:Upgrade(4)
TDS:At(8)
TDS:Upgrade(7)
TDS:At(8.3)
TDS:Upgrade(7)
TDS:At(15.1)
TDS:Upgrade(7)
TDS:At(15.9)
TDS:Upgrade(7)

-- [ Wave 14 ] --
TDS:At(4.6)
TDS:Upgrade(9)
TDS:At(11.9)
TDS:Upgrade(9)
TDS:At(20.1)
TDS:VoteSkip(14)
TDS:At(21.7)
TDS:Upgrade(9)

-- [ Wave 15 ] --
TDS:At(15.8)
TDS:Upgrade(9)
TDS:At(17.8)
TDS:Upgrade(6)
TDS:At(18.4)
TDS:Upgrade(6)
TDS:At(20.1)
TDS:VoteSkip(15)
TDS:At(23.4)
TDS:Upgrade(6)

-- [ Wave 16 ] --
TDS:At(3.5)
TDS:Upgrade(6)
TDS:At(18.6)
TDS:Upgrade(8)
TDS:At(22.1)
TDS:Upgrade(4)
TDS:At(24)
TDS:Upgrade(10)
TDS:At(24.3)
TDS:Upgrade(10)

-- [ Wave 17 ] --
TDS:At(0)
TDS:Upgrade(10)
TDS:At(22.5)
TDS:Upgrade(10)

-- [ Wave 18 ] --
TDS:At(6.3)
TDS:Upgrade(14)
TDS:At(6.7)
TDS:Upgrade(14)
TDS:At(7.2)
TDS:Upgrade(14)
TDS:At(8)
TDS:Upgrade(14)
TDS:At(10.5)
TDS:Upgrade(5)
TDS:At(10.8)
TDS:Upgrade(5)
TDS:At(20.2)
TDS:VoteSkip(18)
TDS:At(20.7)
TDS:Upgrade(5)
TDS:At(23.1)
TDS:Upgrade(5)

-- [ Wave 19 ] --
TDS:At(5.6)
TDS:Upgrade(18)
TDS:At(5.9)
TDS:Upgrade(18)
TDS:At(6.5)
TDS:Upgrade(18)
TDS:At(7.1)
TDS:Upgrade(18)
TDS:At(14.3)
TDS:Upgrade(17)
TDS:At(14.5)
TDS:Upgrade(17)
TDS:At(19.1)
TDS:Upgrade(17)
TDS:At(20.2)
TDS:VoteSkip(19)
TDS:At(24.9)
TDS:Upgrade(17)

-- [ Wave 20 ] --
TDS:At(2.8)
TDS:Upgrade(16)
TDS:At(3)
TDS:Upgrade(16)
TDS:At(3.6)
TDS:Upgrade(16)
TDS:At(20.9)
TDS:Upgrade(16)
TDS:At(24.3)
TDS:Upgrade(23)
TDS:At(24.5)
TDS:Upgrade(23)
TDS:At(30.6)
TDS:Upgrade(23)
TDS:At(31.1)
TDS:Upgrade(23)
TDS:At(32.8)
TDS:Upgrade(13)
TDS:At(33.1)
TDS:Upgrade(13)
TDS:At(33.2)
TDS:Upgrade(13)
TDS:At(33.8)
TDS:Upgrade(13)
TDS:At(38.2)
TDS:Upgrade(15)
TDS:At(38.4)
TDS:Upgrade(15)
TDS:At(38.6)
TDS:Upgrade(15)
TDS:At(39.2)
TDS:Upgrade(15)
TDS:At(40.7)
TDS:Upgrade(11)
TDS:At(41)
TDS:Upgrade(11)
TDS:At(41.2)
TDS:Upgrade(11)
TDS:Upgrade(11)
TDS:At(43.1)
TDS:Upgrade(12)
TDS:At(43.3)
TDS:Upgrade(12)
TDS:At(43.4)
TDS:Upgrade(12)
TDS:At(43.6)
TDS:Upgrade(12)
TDS:At(45.4)
TDS:Upgrade(22)
TDS:At(45.5)
TDS:Upgrade(22)
TDS:At(45.9)
TDS:Upgrade(22)
TDS:At(46)
TDS:Upgrade(22)
TDS:At(48.5)
TDS:Upgrade(24)
TDS:At(48.6)
TDS:Upgrade(24)
TDS:At(48.7)
TDS:Upgrade(24)
TDS:At(48.9)
TDS:Upgrade(24)
TDS:At(50.2)
TDS:Upgrade(25)
TDS:Upgrade(25)
TDS:At(50.5)
TDS:Upgrade(25)
]==],
    ["Rocket Arena (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Rocket Arena", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(5.5)
TDS:Place("Scout", 12.114274978637695, 2, -3.4971086978912354)
TDS:At(6.9)
TDS:Upgrade(1)
TDS:At(7.1)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(12)
TDS:Place("Scout", 20.094449996948242, 2.0000007152557373, -3.5427894592285156)

-- [ Wave 2 ] --
TDS:At(2.4)
TDS:Place("Scout", 20.48918342590332, 2.0000007152557373, 3.4855940341949463)
TDS:At(4.2)
TDS:Upgrade(3)
TDS:At(10.7)
TDS:Place("Scout", 12.102021217346191, 2, 3.27134370803833)

-- [ Wave 3 ] --
TDS:At(4.9)
TDS:Place("Scout", 23.239315032958984, 2.0000007152557373, -3.273303508758545)
TDS:At(14)
TDS:Place("Scout", 8.946582794189453, 2, -2.9608211517333984)
TDS:At(17.1)
TDS:Place("Scout", 23.49778938293457, 2.0000007152557373, 3.9934370517730713)

-- [ Wave 4 ] --
TDS:At(3.5)
TDS:Place("Scout", 26.255708694458008, 2.0000007152557373, -3.144561290740967)
TDS:At(6.1)
TDS:Place("Scout", 26.4819393157959, 2.0000007152557373, 3.2114431858062744)
TDS:At(9.7)
TDS:Place("Scout", 8.8211088180542, 2, 3.2818307876586914)
TDS:At(14.9)
TDS:Place("Scout", 5.748797416687012, 2, 3.4355483055114746)

-- [ Wave 5 ] --
TDS:At(0.4)
TDS:Place("Scout", 5.873203277587891, 2, -3.544480085372925)
TDS:At(4.7)
TDS:Place("Scout", 20.897043228149414, 2.0000007152557373, 6.536195755004883)
TDS:At(7.1)
TDS:Place("Scout", 21.738412857055664, 2.0000007152557373, -6.157781600952148)
TDS:At(13.7)
TDS:Place("Scout", 3.4862747192382812, 2, -5.579475402832031)
TDS:At(16.8)
TDS:Place("Scout", 3.581793785095215, 2, 5.696444511413574)

-- [ Wave 6 ] --
TDS:At(3.1)
TDS:Place("Scout", 29.409679412841797, 2.0000007152557373, -3.7046616077423096)
TDS:At(6)
TDS:Place("Scout", 23.999568939208984, 2.0000007152557373, 7.12424898147583)
TDS:At(8.3)
TDS:Place("Scout", 27.224985122680664, 2.0000007152557373, 6.431290626525879)
TDS:At(11.3)
TDS:Place("Scout", 11.30777645111084, 2, 6.290579795837402)
TDS:At(13.6)
TDS:Place("Scout", 8.195960998535156, 2, 6.280200958251953)
TDS:At(18.7)
TDS:Place("Scout", 6.546135902404785, 2, -6.582400798797607)
TDS:At(21.4)
TDS:Upgrade(4)
TDS:At(21.7)
TDS:Upgrade(4)
TDS:At(24.4)
TDS:Upgrade(1)

-- [ Wave 7 ] --
TDS:At(2.2)
TDS:Place("Scout", 5.42045783996582, 2, 8.244630813598633)
TDS:At(4.6)
TDS:Place("Scout", 3.0151379108428955, 2, 10.375584602355957)
TDS:At(7.9)
TDS:Upgrade(5)
TDS:At(10.2)
TDS:Upgrade(7)

-- [ Wave 8 ] --
TDS:At(1)
TDS:Upgrade(7)
TDS:At(2.5)
TDS:Upgrade(7)

-- [ Wave 9 ] --
TDS:At(0.9)
TDS:Upgrade(4)
TDS:At(17.4)
TDS:Upgrade(4)

-- [ Wave 10 ] --
TDS:At(2.9)
TDS:Upgrade(3)
TDS:At(20.7)
TDS:Upgrade(3)

-- [ Wave 11 ] --
TDS:At(17.7)
TDS:Upgrade(3)

-- [ Wave 12 ] --
TDS:At(21.7)
TDS:Upgrade(1)
TDS:At(24.4)
TDS:Upgrade(6)
TDS:At(24.7)
TDS:Upgrade(6)
TDS:At(25.3)
TDS:Upgrade(6)

-- [ Wave 13 ] --
TDS:At(4.4)
TDS:Upgrade(10)
TDS:At(4.8)
TDS:Upgrade(10)
TDS:At(12.2)
TDS:VoteSkip(13)
TDS:At(15.4)
TDS:Upgrade(10)
TDS:At(17.9)
TDS:Upgrade(6)

-- [ Wave 14 ] --
TDS:At(0.8)
TDS:VoteSkip(14)
TDS:At(1.8)
TDS:Upgrade(5)
TDS:At(10.5)
TDS:Upgrade(14)
TDS:At(11)
TDS:Upgrade(14)

-- [ Wave 15 ] --
TDS:At(5.4)
TDS:Upgrade(2)
TDS:At(5.7)
TDS:Upgrade(2)
TDS:At(6.3)
TDS:Upgrade(2)
TDS:At(16.4)
TDS:Upgrade(10)
TDS:At(18.4)
TDS:Upgrade(12)
TDS:At(20.1)
TDS:VoteSkip(15)
TDS:At(21.4)
TDS:Upgrade(12)
TDS:At(22.1)
TDS:Upgrade(12)

-- [ Wave 16 ] --
TDS:At(2.1)
TDS:Upgrade(12)
TDS:At(4.7)
TDS:Upgrade(20)
TDS:At(8.4)
TDS:Upgrade(20)
TDS:At(17.8)
TDS:Upgrade(20)
TDS:At(22.9)
TDS:Upgrade(20)

-- [ Wave 17 ] --
TDS:At(7.2)
TDS:Upgrade(2)
TDS:At(11)
TDS:Upgrade(21)
TDS:At(11.4)
TDS:Upgrade(21)
TDS:At(19.1)
TDS:Upgrade(21)
TDS:At(21.5)
TDS:Upgrade(21)

-- [ Wave 18 ] --
TDS:At(1.5)
TDS:Upgrade(22)
TDS:At(1.9)
TDS:Upgrade(22)
TDS:At(10.6)
TDS:Upgrade(22)
TDS:At(20.2)
TDS:VoteSkip(18)
TDS:At(22.3)
TDS:Upgrade(22)

-- [ Wave 19 ] --
TDS:At(0.2)
TDS:Upgrade(15)
TDS:At(0.6)
TDS:Upgrade(15)
TDS:At(1.2)
TDS:Upgrade(15)
TDS:At(12.1)
TDS:Upgrade(15)
TDS:At(16.1)
TDS:Upgrade(11)
TDS:At(16.4)
TDS:Upgrade(11)
TDS:At(20.2)
TDS:VoteSkip(19)
TDS:At(24)
TDS:Upgrade(11)
TDS:At(24.6)
TDS:Upgrade(11)

-- [ Wave 20 ] --
TDS:At(1.2)
TDS:Upgrade(16)
TDS:At(1.4)
TDS:Upgrade(16)
TDS:At(1.6)
TDS:Upgrade(16)
TDS:At(5.7)
TDS:Upgrade(16)
TDS:At(19.3)
TDS:Upgrade(14)
TDS:At(31.3)
TDS:Upgrade(14)
TDS:At(33)
TDS:Upgrade(23)
TDS:At(33.3)
TDS:Upgrade(23)
TDS:At(33.7)
TDS:Upgrade(23)
TDS:At(35.5)
TDS:Upgrade(23)
TDS:At(38.2)
TDS:Upgrade(24)
TDS:At(38.4)
TDS:Upgrade(24)
TDS:At(38.6)
TDS:Upgrade(24)
TDS:At(38.8)
TDS:Upgrade(24)
TDS:At(40.7)
TDS:Place("Scout", -4.041155815124512, 2, -3.4719479084014893)
TDS:At(41.6)
TDS:Upgrade(25)
TDS:At(41.8)
TDS:Upgrade(25)
TDS:At(42)
TDS:Upgrade(25)
TDS:At(42.2)
TDS:Upgrade(25)
TDS:At(44.7)
TDS:Place("Scout", -4.308958053588867, 2, 4.110640048980713)
TDS:At(45.8)
TDS:Upgrade(26)
TDS:At(46.1)
TDS:Upgrade(26)
TDS:At(46.3)
TDS:Upgrade(26)
TDS:At(46.5)
TDS:Upgrade(26)
TDS:At(49.3)
TDS:Place("Scout", -7.081899642944336, 2, -3.7020998001098633)
TDS:At(50.2)
TDS:Upgrade(27)
TDS:At(50.4)
TDS:Upgrade(27)
TDS:At(50.5)
TDS:Upgrade(27)
TDS:At(50.7)
TDS:Upgrade(27)
TDS:At(52.7)
TDS:Place("Scout", -8.808480262756348, 2, 4.731706619262695)
TDS:At(53.6)
TDS:Upgrade(28)
TDS:At(53.8)
TDS:Upgrade(28)
TDS:At(53.9)
TDS:Upgrade(28)
TDS:At(54)
TDS:Upgrade(28)
TDS:At(56.5)
TDS:Place("Scout", -5.219213485717773, 2, -6.731801509857178)
TDS:At(57.4)
TDS:Upgrade(29)
TDS:At(57.6)
TDS:Upgrade(29)
TDS:At(57.7)
TDS:Upgrade(29)
TDS:Upgrade(29)
]==],
    ["Portland (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Portland", {})

TDS:At(4.5)
TDS:Place("Soldier", -7.475969314575195, 4.039937973022461, 41.95832824707031)
TDS:At(5.2)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.5)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(4.5)
TDS:VoteSkip(2)
TDS:At(15.3)
TDS:Place("Soldier", -10.511759757995605, 4.039937973022461, 41.965736389160156)
TDS:At(16)
TDS:Upgrade(2)
TDS:At(19.6)
TDS:Place("Soldier", -13.618062973022461, 4.039937973022461, 41.90193557739258)

-- [ Wave 3 ] --
TDS:At(1)
TDS:Upgrade(3)
TDS:At(4.5)
TDS:VoteSkip(3)

-- [ Wave 4 ] --
TDS:At(0.5)
TDS:Place("Soldier", -16.728836059570312, 4.039937973022461, 41.717041015625)
TDS:At(1.4)
TDS:Upgrade(4)
TDS:At(4.4)
TDS:VoteSkip(4)
TDS:At(12.3)
TDS:Upgrade(4)

-- [ Wave 5 ] --
TDS:At(4.6)
TDS:VoteSkip(5)

-- [ Wave 6 ] --
TDS:At(4.6)
TDS:VoteSkip(6)
TDS:At(4.9)
TDS:Upgrade(3)
TDS:At(11.9)
TDS:Upgrade(2)
TDS:At(17.9)
TDS:Upgrade(1)

-- [ Wave 7 ] --
TDS:At(4.6)
TDS:VoteSkip(7)
TDS:At(12)
TDS:Place("Soldier", -15.007741928100586, 4.039937973022461, 39.20705032348633)
TDS:At(12.9)
TDS:Upgrade(5)
TDS:At(13.9)
TDS:Upgrade(5)

-- [ Wave 8 ] --
TDS:At(4.6)
TDS:VoteSkip(8)
TDS:At(5.9)
TDS:Place("Soldier", -11.998151779174805, 4.039937973022461, 39.306251525878906)
TDS:At(7.1)
TDS:Upgrade(6)

-- [ Wave 9 ] --
TDS:At(2.1)
TDS:Upgrade(6)
TDS:At(4.5)
TDS:VoteSkip(9)
TDS:At(5.9)
TDS:Place("Soldier", -8.951156616210938, 4.039937973022461, 39.33209991455078)
TDS:At(6.9)
TDS:Upgrade(7)
TDS:At(16.8)
TDS:Upgrade(7)
TDS:At(22.6)
TDS:Place("Soldier", -5.887670993804932, 4.039937973022461, 39.344905853271484)
TDS:At(23.5)
TDS:Upgrade(8)
TDS:At(23.9)
TDS:Upgrade(8)

-- [ Wave 10 ] --
TDS:At(0.6)
TDS:VoteSkip(10)
TDS:At(12.9)
TDS:Place("Soldier", -16.934207916259766, 4.039937973022461, 36.899967193603516)
TDS:At(13.8)
TDS:Upgrade(9)
TDS:At(14)
TDS:Upgrade(9)

-- [ Wave 11 ] --
TDS:At(0.3)
TDS:VoteSkip(11)
TDS:At(3.5)
TDS:Place("Soldier", -13.990801811218262, 4.039937973022461, 36.29362106323242)
TDS:At(4.1)
TDS:Upgrade(10)
TDS:At(7.3)
TDS:Upgrade(10)
TDS:At(15.9)
TDS:Place("Soldier", -10.985311508178711, 4.039937973022461, 36.394752502441406)
TDS:At(16.6)
TDS:Upgrade(11)
TDS:At(17.1)
TDS:Upgrade(11)

-- [ Wave 12 ] --
TDS:At(0.8)
TDS:VoteSkip(12)
TDS:At(2.5)
TDS:Place("Soldier", -7.9423112869262695, 4.039937973022461, 36.50041198730469)
TDS:At(3.7)
TDS:Upgrade(12)
TDS:At(11)
TDS:Upgrade(12)
TDS:At(16.9)
TDS:Place("Soldier", -4.882822513580322, 4.039937973022461, 36.45221710205078)
TDS:At(17.4)
TDS:Upgrade(13)
TDS:At(17.8)
TDS:Upgrade(13)

-- [ Wave 13 ] --
TDS:At(0.4)
TDS:Place("Soldier", -4.445494651794434, 4.039937973022461, 42.01346206665039)
TDS:At(0.8)
TDS:VoteSkip(13)
TDS:At(1.1)
TDS:Upgrade(14)
TDS:At(9.2)
TDS:Upgrade(14)
TDS:At(15.8)
TDS:Upgrade(13)

-- [ Wave 14 ] --
TDS:At(0.3)
TDS:VoteSkip(14)
TDS:At(14.1)
TDS:Upgrade(12)
TDS:At(16.7)
TDS:Upgrade(11)

-- [ Wave 15 ] --
TDS:At(0.6)
TDS:VoteSkip(15)
TDS:At(16.4)
TDS:Upgrade(10)

-- [ Wave 16 ] --
TDS:At(0.9)
TDS:VoteSkip(16)
TDS:At(19)
TDS:Upgrade(9)
TDS:At(21.1)
TDS:Upgrade(5)
TDS:At(29.1)
TDS:Upgrade(6)
TDS:At(32.2)
TDS:Upgrade(7)
TDS:At(33.8)
TDS:Upgrade(8)

-- [ Wave 17 ] --
TDS:At(0.8)
TDS:VoteSkip(17)
TDS:At(15.1)
TDS:Upgrade(4)

-- [ Wave 18 ] --
TDS:At(0.1)
TDS:VoteSkip(18)
TDS:At(2.4)
TDS:Upgrade(3)
TDS:At(3.9)
TDS:Upgrade(2)
TDS:At(9.4)
TDS:Upgrade(1)
TDS:At(18.7)
TDS:Upgrade(14)

-- [ Wave 19 ] --
TDS:At(6.8)
TDS:Upgrade(13)
TDS:At(20.4)
TDS:Upgrade(8)

-- [ Wave 20 ] --
TDS:At(20.1)
TDS:VoteSkip(20)
TDS:At(22.1)
TDS:Upgrade(14)

-- [ Wave 21 ] --
TDS:At(10.1)
TDS:Upgrade(12)
TDS:At(20.3)
TDS:VoteSkip(21)
TDS:At(22)
TDS:Upgrade(7)

-- [ Wave 22 ] --
TDS:At(5.3)
TDS:Upgrade(1)
TDS:At(20.2)
TDS:VoteSkip(22)
TDS:At(21.2)
TDS:Upgrade(11)

-- [ Wave 23 ] --
TDS:At(8.7)
TDS:Upgrade(6)
TDS:At(17.5)
TDS:Upgrade(2)
TDS:At(20.3)
TDS:VoteSkip(23)
]==],
    ["Toyboard (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Toyboard", {})

TDS:At(3)
TDS:Place("Soldier", 19.87165069580078, 1.6870002746582031, 1.703199028968811)

-- [ Wave 1 ] --
TDS:At(0.6)
TDS:Upgrade(1)
TDS:At(4.4)
TDS:VoteSkip(1)
TDS:At(9.3)
TDS:Place("Soldier", 13.820184707641602, 1.6870002746582031, 5.677839756011963)

-- [ Wave 2 ] --
TDS:At(3.3)
TDS:Upgrade(2)
TDS:At(4.6)
TDS:VoteSkip(2)
TDS:At(12)
TDS:Place("Soldier", 13.861471176147461, 1.6870002746582031, 2.6540699005126953)

-- [ Wave 3 ] --
TDS:At(1.9)
TDS:Upgrade(3)
TDS:At(4.6)
TDS:VoteSkip(3)

-- [ Wave 4 ] --
TDS:At(1.2)
TDS:Place("Soldier", 11.133783340454102, 1.6870002746582031, 4.093906402587891)
TDS:At(1.8)
TDS:Upgrade(4)
TDS:At(4.6)
TDS:VoteSkip(4)
TDS:At(12.1)
TDS:Upgrade(4)

-- [ Wave 5 ] --
TDS:At(4.5)
TDS:VoteSkip(5)
TDS:At(12.8)
TDS:Upgrade(2)

-- [ Wave 6 ] --
TDS:At(4.6)
TDS:VoteSkip(6)
TDS:At(12.1)
TDS:Upgrade(3)
TDS:At(16.2)
TDS:Sell(1)

-- [ Wave 7 ] --
TDS:At(2.4)
TDS:Place("Soldier", 11.312501907348633, 1.6870002746582031, 1.0159202814102173)
TDS:At(3.4)
TDS:Upgrade(5)
TDS:At(4.7)
TDS:VoteSkip(7)
TDS:At(14.3)
TDS:Upgrade(5)

-- [ Wave 8 ] --
TDS:At(1.4)
TDS:Place("Soldier", 8.613128662109375, 1.6870002746582031, 2.3453850746154785)
TDS:At(2.2)
TDS:Upgrade(6)
TDS:At(2.4)
TDS:Upgrade(6)
TDS:At(4.6)
TDS:VoteSkip(8)
TDS:At(15)
TDS:Place("Soldier", 8.355766296386719, 1.6870002746582031, 5.4087605476379395)
TDS:At(15.5)
TDS:Upgrade(7)
TDS:At(15.8)
TDS:Upgrade(7)

-- [ Wave 9 ] --
TDS:At(4.4)
TDS:VoteSkip(9)
TDS:Place("Soldier", 11.018436431884766, 1.6870002746582031, 7.128232002258301)
TDS:At(6.4)
TDS:Upgrade(8)
TDS:At(22.1)
TDS:Upgrade(8)

-- [ Wave 10 ] --
TDS:At(0.7)
TDS:Place("Soldier", 8.237293243408203, 1.6870002746582031, 8.474499702453613)
TDS:At(1.5)
TDS:Upgrade(9)
TDS:At(6.7)
TDS:Upgrade(9)
TDS:At(13.2)
TDS:Place("Soldier", 13.629293441772461, 1.6870002746582031, 8.693880081176758)
TDS:At(14)
TDS:Upgrade(10)
TDS:At(14.4)
TDS:Upgrade(10)

-- [ Wave 11 ] --
TDS:At(2.5)
TDS:Place("Soldier", 8.658430099487305, 1.6870002746582031, -0.753132700920105)
TDS:At(4.2)
TDS:Upgrade(11)
TDS:At(16.1)
TDS:Upgrade(11)

-- [ Wave 12 ] --
TDS:At(1.1)
TDS:Place("Soldier", 8.046972274780273, 1.6870002746582031, -3.734161376953125)
TDS:At(1.8)
TDS:Upgrade(12)
TDS:At(2.3)
TDS:Upgrade(12)
TDS:At(10.2)
TDS:Place("Soldier", 13.961160659790039, 1.6870002746582031, -0.4411224126815796)
TDS:At(11)
TDS:Upgrade(13)
TDS:At(19.3)
TDS:Upgrade(13)

-- [ Wave 13 ] --
TDS:At(0.8)
TDS:Place("Soldier", 13.97365951538086, 1.6870002746582031, -3.5198984146118164)
TDS:At(1.4)
TDS:Upgrade(14)
TDS:At(1.7)
TDS:Upgrade(14)
TDS:At(7.5)
TDS:Place("Soldier", 10.959711074829102, 1.6870002746582031, -2.8120241165161133)
TDS:At(8.2)
TDS:Upgrade(15)
TDS:At(13.5)
TDS:Upgrade(15)

-- [ Wave 14 ] --
TDS:At(0.6)
TDS:Place("Soldier", 10.910367965698242, 1.6870002746582031, 10.167892456054688)
TDS:At(1.1)
TDS:Upgrade(16)
TDS:At(1.4)
TDS:Upgrade(16)
TDS:At(12.3)
TDS:Upgrade(7)

-- [ Wave 15 ] --
TDS:At(0.3)
TDS:Upgrade(9)

-- [ Wave 16 ] --
TDS:At(22.9)
TDS:Upgrade(6)
TDS:At(23.3)
TDS:Upgrade(11)
TDS:At(24.4)
TDS:Upgrade(12)

-- [ Wave 17 ] --
TDS:At(1.9)
TDS:Upgrade(16)
TDS:At(2.6)
TDS:Upgrade(8)
TDS:At(3.5)
TDS:Upgrade(4)
TDS:At(17.5)
TDS:Upgrade(9)

-- [ Wave 18 ] --
TDS:At(15.5)
TDS:Upgrade(5)
TDS:At(17.8)
TDS:Upgrade(15)
TDS:At(20.4)
TDS:VoteSkip(18)
TDS:At(22)
TDS:Upgrade(10)
TDS:At(23.2)
TDS:Upgrade(2)

-- [ Wave 19 ] --
TDS:At(7.5)
TDS:Upgrade(3)
TDS:At(16.1)
TDS:Upgrade(13)
TDS:At(18.1)
TDS:Upgrade(14)

-- [ Wave 20 ] --
TDS:At(1.8)
TDS:Place("Soldier", 16.428390502929688, 1.6870002746582031, 7.4361348152160645)
TDS:At(2.3)
TDS:Upgrade(17)
TDS:At(2.5)
TDS:Upgrade(17)
TDS:At(2.9)
TDS:Upgrade(17)
TDS:At(5.9)
TDS:Place("Soldier", 8.212408065795898, 1.6870002746582031, 11.518352508544922)
TDS:At(6.5)
TDS:Upgrade(18)
TDS:At(6.7)
TDS:Upgrade(18)
TDS:At(15.4)
TDS:Upgrade(18)
TDS:At(20.1)
TDS:VoteSkip(20)

-- [ Wave 21 ] --
TDS:At(9.6)
TDS:Upgrade(18)
TDS:At(20.3)
TDS:VoteSkip(21)
TDS:At(21.4)
TDS:Upgrade(16)

-- [ Wave 22 ] --
TDS:At(5)
TDS:Upgrade(7)
TDS:At(18.7)
TDS:Upgrade(8)
TDS:At(20.1)
TDS:VoteSkip(22)

-- [ Wave 23 ] --
TDS:At(8.6)
TDS:Upgrade(10)
TDS:At(22.4)
TDS:Upgrade(2)
TDS:At(22.9)
TDS:Upgrade(17)

-- [ Wave 24 ] --
TDS:At(12.3)
TDS:Upgrade(4)
TDS:At(19.4)
TDS:Upgrade(6)

-- [ Wave 25 ] --
TDS:At(14.8)
TDS:Upgrade(5)
TDS:At(23.2)
TDS:VoteSkip(25)
TDS:At(24.9)
TDS:Upgrade(11)

-- [ Wave 26 ] --
TDS:At(6.3)
TDS:Upgrade(3)
TDS:At(21.4)
TDS:Upgrade(12)
TDS:At(25.1)
TDS:VoteSkip(26)
TDS:At(26)
TDS:Upgrade(15)

-- [ Wave 27 ] --
TDS:At(0.4)
TDS:Upgrade(13)
TDS:At(3.1)
TDS:Upgrade(14)
TDS:At(5.1)
TDS:Place("Soldier", 2.9529037475585938, 1.6870002746582031, 6.262378692626953)
TDS:At(5.6)
TDS:Upgrade(19)
TDS:At(5.8)
TDS:Upgrade(19)
TDS:At(11.4)
TDS:Place("Soldier", 2.8447256088256836, 1.6870002746582031, 3.1378731727600098)
TDS:At(11.9)
TDS:Upgrade(20)
TDS:At(12.1)
TDS:Upgrade(20)
TDS:At(17.9)
TDS:Upgrade(19)
TDS:At(20.3)
TDS:VoteSkip(27)
TDS:At(22)
TDS:Place("Soldier", 2.7734479904174805, 1.6870002746582031, 0.08390772342681885)
TDS:At(22.8)
TDS:Upgrade(21)
TDS:At(23)
TDS:Upgrade(21)
TDS:At(23.2)
TDS:Upgrade(21)
]==],
    ["Sky Islands (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Sky Islands", {})

-- [ Wave 1 ] --
TDS:At(2.5)
TDS:Place("Soldier", 8.78225326538086, 0.9999966025352478, 20.932796478271484)
TDS:At(3.4)
TDS:Upgrade(1)
TDS:At(4.7)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(1.4)
TDS:Place("Soldier", 5.782269477844238, 0.9999966621398926, 20.605669021606445)
TDS:At(4.6)
TDS:VoteSkip(2)
TDS:At(5.5)
TDS:Upgrade(2)
TDS:At(13.7)
TDS:Place("Soldier", 2.751537799835205, 0.9999967217445374, 20.308666229248047)

-- [ Wave 3 ] --
TDS:At(4.5)
TDS:Upgrade(3)
TDS:VoteSkip(3)

-- [ Wave 4 ] --
TDS:At(0.2)
TDS:Place("Soldier", 11.244306564331055, 0.9999969005584717, 19.05208969116211)
TDS:At(0.9)
TDS:Upgrade(4)
TDS:At(4.8)
TDS:VoteSkip(4)
TDS:At(13.3)
TDS:Place("Soldier", 14.085199356079102, 0.9999967217445374, 20.246395111083984)
TDS:At(13.9)
TDS:Upgrade(5)

-- [ Wave 5 ] --
TDS:At(0.5)
TDS:Place("Soldier", 10.630946159362793, 0.9999958276748657, 25.28240203857422)
TDS:At(4.6)
TDS:VoteSkip(5)
TDS:At(7.2)
TDS:Upgrade(6)
TDS:At(14.6)
TDS:Place("Soldier", 8.080510139465332, 0.9999955892562866, 26.9592227935791)

-- [ Wave 6 ] --
TDS:At(0.4)
TDS:Upgrade(7)
TDS:At(4.3)
TDS:Place("Soldier", 5.166813850402832, 0.9999954700469971, 27.75824737548828)
TDS:At(4.7)
TDS:VoteSkip(6)
TDS:At(8.5)
TDS:Upgrade(8)
TDS:At(16.2)
TDS:Upgrade(5)

-- [ Wave 7 ] --
TDS:At(4.6)
TDS:VoteSkip(7)
TDS:At(12.9)
TDS:Upgrade(4)

-- [ Wave 8 ] --
TDS:At(4.2)
TDS:Upgrade(1)
TDS:At(4.5)
TDS:VoteSkip(8)
TDS:At(13.3)
TDS:Upgrade(2)

-- [ Wave 9 ] --
TDS:At(2.8)
TDS:Upgrade(3)
TDS:At(4.6)
TDS:VoteSkip(9)
TDS:At(12.5)
TDS:Upgrade(6)
TDS:At(21.2)
TDS:Upgrade(7)
TDS:At(22.8)
TDS:Upgrade(8)

-- [ Wave 10 ] --
TDS:At(0.2)
TDS:VoteSkip(10)
TDS:At(12.8)
TDS:Place("Soldier", 13.919804573059082, 0.9999971985816956, 17.21186065673828)
TDS:At(13.3)
TDS:Upgrade(9)
TDS:At(13.6)
TDS:Upgrade(9)

-- [ Wave 11 ] --
TDS:At(1)
TDS:VoteSkip(11)
TDS:At(2.2)
TDS:Place("Soldier", 13.667489051818848, 0.9999958276748657, 25.673070907592773)
TDS:At(2.8)
TDS:Upgrade(10)
TDS:At(8.1)
TDS:Upgrade(10)
TDS:At(14.6)
TDS:Place("Soldier", 2.1320996284484863, 0.9999954700469971, 27.797433853149414)
TDS:At(15.2)
TDS:Upgrade(11)
TDS:At(15.8)
TDS:Upgrade(11)

-- [ Wave 12 ] --
TDS:At(0.7)
TDS:VoteSkip(12)
TDS:At(1.4)
TDS:Place("Soldier", 8.020347595214844, 0.9999950528144836, 30.11309051513672)
TDS:At(2.2)
TDS:Upgrade(12)
TDS:At(12.2)
TDS:Upgrade(12)
TDS:At(18.4)
TDS:Place("Soldier", 10.662616729736328, 0.9999953508377075, 28.575851440429688)
TDS:At(18.9)
TDS:Upgrade(13)
TDS:At(19.3)
TDS:Upgrade(13)

-- [ Wave 13 ] --
TDS:At(0.2)
TDS:VoteSkip(13)
TDS:At(5.2)
TDS:Place("Soldier", 13.732114791870117, 0.9999953508377075, 28.734161376953125)
TDS:At(5.9)
TDS:Upgrade(14)
TDS:At(13.2)
TDS:Upgrade(14)
TDS:At(17.6)
TDS:Place("Soldier", 16.34192657470703, 0.9999955892562866, 27.19196128845215)

-- [ Wave 14 ] --
TDS:At(0.4)
TDS:Upgrade(15)
TDS:At(0.7)
TDS:Upgrade(15)
TDS:At(0.8)
TDS:VoteSkip(14)
TDS:At(12.9)
TDS:Upgrade(5)
TDS:At(15.9)
TDS:Upgrade(4)

-- [ Wave 15 ] --
TDS:At(0.4)
TDS:VoteSkip(15)
TDS:At(13.4)
TDS:Upgrade(9)
TDS:At(19.7)
TDS:Upgrade(1)

-- [ Wave 16 ] --
TDS:At(1)
TDS:VoteSkip(16)
TDS:At(21.5)
TDS:Upgrade(2)
TDS:At(29.1)
TDS:Upgrade(3)

-- [ Wave 17 ] --
TDS:At(0.5)
TDS:VoteSkip(17)
TDS:At(7.3)
TDS:Upgrade(6)
TDS:At(7.9)
TDS:Upgrade(10)
TDS:At(8.3)
TDS:Upgrade(15)
TDS:At(16.6)
TDS:Upgrade(7)
TDS:At(17.1)
TDS:Upgrade(8)

-- [ Wave 18 ] --
TDS:At(0.2)
TDS:VoteSkip(18)
TDS:At(2.4)
TDS:Upgrade(11)
TDS:At(17.4)
TDS:Upgrade(12)
TDS:At(20.6)
TDS:Upgrade(13)
TDS:At(23.2)
TDS:Upgrade(14)

-- [ Wave 19 ] --
TDS:At(17.9)
TDS:Upgrade(9)

-- [ Wave 20 ] --
TDS:At(12.9)
TDS:Upgrade(5)
TDS:At(20.3)
TDS:VoteSkip(20)

-- [ Wave 21 ] --
TDS:At(7.7)
TDS:Upgrade(4)
TDS:At(20)
TDS:Upgrade(1)
TDS:At(20.3)
TDS:VoteSkip(21)
TDS:At(24.3)
TDS:Upgrade(2)

-- [ Wave 22 ] --
TDS:At(12.2)
TDS:Upgrade(3)
TDS:At(20.2)
TDS:VoteSkip(22)
TDS:At(23)
TDS:Upgrade(6)

-- [ Wave 23 ] --
TDS:At(14.1)
TDS:Upgrade(10)
TDS:At(20.4)
TDS:Upgrade(7)

-- [ Wave 24 ] --
TDS:At(9)
TDS:Upgrade(15)
TDS:At(17.6)
TDS:Upgrade(8)

-- [ Wave 25 ] --
TDS:At(10)
TDS:Upgrade(11)
TDS:At(21.4)
TDS:Upgrade(12)
TDS:At(23.3)
TDS:VoteSkip(25)

-- [ Wave 26 ] --
TDS:At(14.5)
TDS:Upgrade(13)
TDS:At(18.2)
TDS:Upgrade(14)
TDS:At(21.3)
TDS:Place("Soldier", 16.7396183013916, 0.9999969601631165, 18.511486053466797)
TDS:At(21.9)
TDS:Upgrade(16)
TDS:At(22.1)
TDS:Upgrade(16)
TDS:At(22.3)
TDS:Upgrade(16)
TDS:At(25.3)
TDS:VoteSkip(26)
TDS:At(26.3)
TDS:Upgrade(16)
TDS:At(28.1)
TDS:Place("Soldier", 18.824743270874023, 0.9999973773956299, 16.192094802856445)
TDS:At(28.7)
TDS:Upgrade(17)
TDS:At(29)
TDS:Upgrade(17)
TDS:At(29.2)
TDS:Upgrade(17)
TDS:At(29.4)
TDS:Upgrade(17)

-- [ Wave 27 ] --
TDS:At(2.3)
TDS:Place("Soldier", 7.843266487121582, 0.9999977350234985, 13.984931945800781)
TDS:At(4.8)
TDS:Upgrade(18)
TDS:At(10.2)
TDS:Upgrade(18)
TDS:At(15.9)
TDS:Upgrade(18)
TDS:At(20.2)
TDS:VoteSkip(27)

-- [ Wave 28 ] --
TDS:At(3.5)
TDS:Upgrade(18)
TDS:At(7.3)
TDS:Place("Soldier", 4.805380344390869, 0.9999977350234985, 13.948516845703125)
TDS:At(7.9)
TDS:Upgrade(19)
TDS:At(8.1)
TDS:Upgrade(19)
TDS:At(8.4)
TDS:Upgrade(19)
]==],
    ["Necropolis (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Necropolis", {})

TDS:At(5.9)
TDS:Place("Soldier", -8.40322494506836, 1, -18.953786849975586)
TDS:At(6.5)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.6)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(0.8)
TDS:Place("Soldier", -5.342803955078125, 1, -19.055801391601562)
TDS:At(4.5)
TDS:VoteSkip(2)
TDS:At(5.8)
TDS:Upgrade(2)

-- [ Wave 3 ] --
TDS:At(4.6)
TDS:VoteSkip(3)

-- [ Wave 4 ] --
TDS:At(0.6)
TDS:Upgrade(1)
TDS:At(4.4)
TDS:VoteSkip(4)
TDS:At(13)
TDS:Upgrade(2)
TDS:At(15.7)
TDS:Place("Soldier", -9.24250602722168, 1, -21.84787368774414)

-- [ Wave 5 ] --
TDS:At(0.5)
TDS:Upgrade(3)
TDS:At(4.5)
TDS:VoteSkip(5)
TDS:At(15.5)
TDS:Upgrade(3)

-- [ Wave 6 ] --
TDS:At(4.5)
TDS:VoteSkip(6)
TDS:At(11.7)
TDS:Place("Soldier", -11.341796875, 1, -19.618480682373047)
TDS:At(15.2)
TDS:Upgrade(4)
TDS:At(19.3)
TDS:Upgrade(4)

-- [ Wave 7 ] --
TDS:At(4.6)
TDS:VoteSkip(7)

-- [ Wave 8 ] --
TDS:At(4.5)
TDS:VoteSkip(8)
TDS:At(14.6)
TDS:Upgrade(2)

-- [ Wave 9 ] --
TDS:At(4.5)
TDS:VoteSkip(9)
TDS:At(21.8)
TDS:Upgrade(1)

-- [ Wave 11 ] --
TDS:At(0.6)
TDS:Upgrade(3)
TDS:At(17.3)
TDS:Upgrade(4)

-- [ Wave 12 ] --
TDS:At(4)
TDS:Place("Soldier", -6.142599105834961, 1, -16.107402801513672)
TDS:At(4.6)
TDS:Upgrade(5)
TDS:At(5)
TDS:Upgrade(5)
TDS:At(20.3)
TDS:VoteSkip(12)
TDS:At(22.3)
TDS:Upgrade(5)

-- [ Wave 13 ] --
TDS:At(0.7)
TDS:VoteSkip(13)
TDS:At(1)
TDS:Place("Soldier", -2.2557716369628906, 1.0124974250793457, -18.998336791992188)
TDS:At(1.6)
TDS:Upgrade(6)
TDS:At(10.1)
TDS:Upgrade(6)
TDS:At(19.3)
TDS:Upgrade(6)

-- [ Wave 14 ] --
TDS:At(0.6)
TDS:VoteSkip(14)
TDS:At(4.6)
TDS:Place("Soldier", -3.1304931640625, 1, -16.11054039001465)
TDS:At(5.2)
TDS:Upgrade(7)
TDS:At(11.2)
TDS:Upgrade(7)
TDS:At(20.9)
TDS:Upgrade(7)

-- [ Wave 15 ] --
TDS:At(0.3)
TDS:VoteSkip(15)
TDS:At(7.1)
TDS:Place("Soldier", -9.041988372802734, 1, -24.87158966064453)
TDS:At(7.9)
TDS:Upgrade(8)
TDS:At(8.2)
TDS:Upgrade(8)
TDS:At(20.6)
TDS:Upgrade(8)

-- [ Wave 16 ] --
TDS:At(1)
TDS:VoteSkip(16)
TDS:At(12.1)
TDS:Place("Soldier", -3.475795269012451, 1.0124969482421875, -24.62380027770996)
TDS:At(12.9)
TDS:Upgrade(9)
TDS:At(13.3)
TDS:Upgrade(9)
TDS:At(23.8)
TDS:Upgrade(9)
TDS:At(31)
TDS:Place("Soldier", -3.484536647796631, 1.0124969482421875, -27.721763610839844)
TDS:At(31.6)
TDS:Upgrade(10)
TDS:At(33.2)
TDS:Upgrade(10)
TDS:At(33.8)
TDS:Upgrade(10)

-- [ Wave 17 ] --
TDS:At(0.1)
TDS:Place("Soldier", -0.4131898880004883, 1.0124969482421875, -24.560546875)
TDS:At(0.8)
TDS:VoteSkip(17)
TDS:At(1.5)
TDS:Upgrade(11)
TDS:At(1.9)
TDS:Upgrade(11)
TDS:At(6.5)
TDS:Upgrade(11)
TDS:At(10.2)
TDS:Place("Soldier", -0.45801687240600586, 1.0124969482421875, -27.65725326538086)
TDS:At(11.5)
TDS:Upgrade(12)
TDS:At(12.2)
TDS:Upgrade(12)
TDS:At(18.9)
TDS:Upgrade(12)

-- [ Wave 18 ] --
TDS:At(0.8)
TDS:VoteSkip(18)
TDS:At(1.1)
TDS:Place("Soldier", 2.59490966796875, 1, -24.67227554321289)
TDS:At(1.8)
TDS:Upgrade(13)
TDS:At(2.1)
TDS:Upgrade(13)
TDS:At(2.7)
TDS:Upgrade(13)
TDS:At(11.4)
TDS:Place("Soldier", -3.496767044067383, 1.0124969482421875, -30.815156936645508)
TDS:At(15.2)
TDS:Upgrade(14)
TDS:At(15.4)
TDS:Upgrade(14)
TDS:At(21)
TDS:Upgrade(14)
TDS:At(23.7)
TDS:Place("Soldier", -0.4735832214355469, 1.0124969482421875, -30.7039852142334)
TDS:At(24.4)
TDS:Upgrade(15)
TDS:At(24.8)
TDS:Upgrade(15)

-- [ Wave 19 ] --
TDS:At(0.7)
TDS:Upgrade(15)
TDS:At(7.5)
TDS:Place("Soldier", 2.5576324462890625, 1, -27.685976028442383)
TDS:At(8)
TDS:Upgrade(16)
TDS:At(8.3)
TDS:Upgrade(16)
TDS:At(9.3)
TDS:Upgrade(16)
TDS:At(11.9)
TDS:Place("Soldier", 2.5523338317871094, 1, -30.80328941345215)
TDS:At(12.5)
TDS:Upgrade(17)
TDS:At(17.2)
TDS:Upgrade(17)
TDS:At(18.5)
TDS:Upgrade(17)
TDS:At(22.4)
TDS:Place("Soldier", -11.638957977294922, 1, -26.407188415527344)
TDS:At(22.8)
TDS:Upgrade(18)
TDS:At(23.1)
TDS:Upgrade(18)
TDS:At(23.3)
TDS:Upgrade(18)

-- [ Wave 20 ] --
TDS:At(2.2)
TDS:Place("Soldier", -9.002954483032227, 1, -27.88187599182129)
TDS:At(2.7)
TDS:Upgrade(19)
TDS:At(8.2)
TDS:Upgrade(19)
TDS:At(16.8)
TDS:Upgrade(19)
TDS:At(19.7)
TDS:Place("Soldier", -9.338933944702148, 1, -30.879819869995117)
TDS:At(20.3)
TDS:VoteSkip(20)
TDS:At(20.5)
TDS:Upgrade(20)
TDS:At(24)
TDS:Upgrade(20)

-- [ Wave 21 ] --
TDS:At(0.6)
TDS:Upgrade(20)
TDS:At(2.7)
TDS:Place("Soldier", -12.041051864624023, 1, -29.38290023803711)
TDS:At(3.3)
TDS:Upgrade(21)
TDS:At(3.7)
TDS:Upgrade(21)
TDS:At(10.4)
TDS:Upgrade(21)
TDS:At(13.7)
TDS:Place("Soldier", -14.20785903930664, 1, -31.477502822875977)
TDS:At(14.3)
TDS:Upgrade(22)
TDS:At(14.5)
TDS:Upgrade(22)
TDS:At(14.8)
TDS:Upgrade(22)
TDS:At(17.2)
TDS:Place("Soldier", -15.000789642333984, 1, -28.48384666442871)
TDS:At(17.9)
TDS:Upgrade(23)
TDS:At(18.2)
TDS:Upgrade(23)
TDS:At(20.3)
TDS:VoteSkip(21)
TDS:At(21.9)
TDS:Upgrade(23)

-- [ Wave 22 ] --
TDS:At(3.2)
TDS:Place("Soldier", -17.124130249023438, 1, -30.663381576538086)
TDS:At(4)
TDS:Upgrade(24)
TDS:At(4.3)
TDS:Upgrade(24)
TDS:At(5)
TDS:Upgrade(24)
TDS:At(8.3)
TDS:Place("Soldier", -19.615371704101562, 1, -28.9324951171875)
TDS:At(9)
TDS:Upgrade(25)
TDS:At(9.2)
TDS:Upgrade(25)
TDS:At(9.8)
TDS:Upgrade(25)
TDS:At(14.4)
TDS:Place("Soldier", -0.19452404975891113, 1.0124974250793457, -16.808992385864258)
TDS:At(15)
TDS:Upgrade(26)
TDS:At(15.3)
TDS:Upgrade(26)
TDS:At(15.9)
TDS:Upgrade(26)
TDS:At(17.4)
TDS:Place("Soldier", 1.8716201782226562, 1.0124974250793457, -19.054967880249023)
TDS:At(17.9)
TDS:Upgrade(27)
TDS:At(18.2)
TDS:Upgrade(27)
TDS:At(20.2)
TDS:VoteSkip(22)
TDS:At(21.5)
TDS:Upgrade(27)
TDS:At(24.3)
TDS:Place("Soldier", -3.4788742065429688, 1, -33.85293960571289)
TDS:At(24.8)
TDS:Upgrade(28)

-- [ Wave 23 ] --
TDS:At(0.1)
TDS:Upgrade(28)
TDS:At(0.7)
TDS:Upgrade(28)
TDS:At(2.3)
TDS:Place("Soldier", -0.39642333984375, 1, -33.73627471923828)
TDS:At(3.1)
TDS:Upgrade(29)
TDS:At(11.1)
TDS:Upgrade(29)
TDS:At(20.1)
TDS:VoteSkip(23)
TDS:At(20.5)
TDS:Upgrade(29)
]==],
    ["Harbor (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Harbor", {})

TDS:At(8.8)
TDS:Place("Soldier", 28.254364013671875, -2.3498833179473877, 65.77831268310547)
TDS:At(9.3)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.6)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(0)
TDS:Place("Soldier", 25.221954345703125, -2.3498833179473877, 65.76128387451172)
TDS:At(4.4)
TDS:VoteSkip(2)
TDS:At(7.6)
TDS:Upgrade(2)

-- [ Wave 3 ] --
TDS:At(4.5)
TDS:VoteSkip(3)

-- [ Wave 4 ] --
TDS:At(4.6)
TDS:VoteSkip(4)

-- [ Wave 5 ] --
TDS:At(4.7)
TDS:VoteSkip(5)
TDS:At(23.3)
TDS:Upgrade(1)
TDS:At(23.8)
TDS:Upgrade(2)

-- [ Wave 6 ] --
TDS:At(16.5)
TDS:Place("Soldier", 31.917264938354492, -2.3498833179473877, 70.91023254394531)
TDS:At(17.3)
TDS:Upgrade(3)
TDS:At(17.6)
TDS:Upgrade(3)
TDS:At(20.2)
TDS:VoteSkip(6)
TDS:At(22.3)
TDS:Place("Soldier", 28.9011173248291, -2.3498833179473877, 70.91834259033203)
TDS:At(22.8)
TDS:Upgrade(4)

-- [ Wave 7 ] --
TDS:At(19)
TDS:Upgrade(4)

-- [ Wave 8 ] --
TDS:At(0.4)
TDS:Place("Soldier", 25.847644805908203, -2.3498833179473877, 70.90777587890625)
TDS:At(0.9)
TDS:Upgrade(5)
TDS:At(12.9)
TDS:Upgrade(5)
TDS:At(21.4)
TDS:Place("Soldier", 22.74510955810547, -2.3498833179473877, 70.88400268554688)
TDS:At(22.8)
TDS:Upgrade(6)
TDS:At(23.1)
TDS:Upgrade(6)

-- [ Wave 9 ] --
TDS:At(12)
TDS:Place("Soldier", 30.38908576965332, -2.3498833179473877, 73.52980041503906)
TDS:At(13.9)
TDS:Upgrade(7)
TDS:At(20.2)
TDS:VoteSkip(9)
TDS:At(21.7)
TDS:Upgrade(7)

-- [ Wave 10 ] --
TDS:At(1.2)
TDS:Place("Soldier", 27.36790657043457, -2.3498833179473877, 73.52687072753906)
TDS:At(6.5)
TDS:Upgrade(8)

-- [ Wave 11 ] --
TDS:At(5.8)
TDS:Upgrade(8)

-- [ Wave 12 ] --
TDS:At(5.4)
TDS:Place("Soldier", 24.157554626464844, -2.3498833179473877, 73.53263854980469)
TDS:At(5.9)
TDS:Upgrade(9)
TDS:At(6.3)
TDS:Upgrade(9)
TDS:At(9.9)
TDS:Place("Soldier", 21.414060592651367, -2.3498833179473877, 74.8397216796875)
TDS:At(10.4)
TDS:Upgrade(10)
TDS:At(10.7)
TDS:Upgrade(10)
TDS:At(14.6)
TDS:Place("Soldier", 33.438690185546875, -2.3498833179473877, 73.58773803710938)
TDS:At(15.2)
TDS:Upgrade(11)
TDS:At(16.2)
TDS:Upgrade(11)
TDS:At(20.3)
TDS:VoteSkip(12)
TDS:At(23)
TDS:Place("Soldier", 21.735721588134766, -2.3498833179473877, 77.83827209472656)
TDS:At(23.5)
TDS:Upgrade(12)
TDS:At(24)
TDS:Upgrade(12)

-- [ Wave 13 ] --
TDS:At(6.5)
TDS:Place("Soldier", 24.513452529907227, -2.3498833179473877, 76.52825927734375)
TDS:At(7.9)
TDS:Upgrade(13)
TDS:At(15.2)
TDS:Upgrade(13)
TDS:At(20.2)
TDS:VoteSkip(13)

-- [ Wave 14 ] --
TDS:At(0.1)
TDS:Place("Soldier", 27.571775436401367, -2.3498833179473877, 76.54251098632812)
TDS:At(0.7)
TDS:VoteSkip(14)
TDS:Upgrade(14)
TDS:At(1.1)
TDS:Upgrade(14)
TDS:At(10.6)
TDS:Place("Soldier", 30.633136749267578, -2.3498833179473877, 76.5567398071289)
TDS:At(11.4)
TDS:Upgrade(15)
TDS:At(11.7)
TDS:Upgrade(15)
TDS:At(24)
TDS:Place("Soldier", 33.69320297241211, -2.3498833179473877, 76.70758819580078)
TDS:At(24.6)
TDS:Upgrade(16)
TDS:At(25.1)
TDS:Upgrade(16)

-- [ Wave 15 ] --
TDS:At(0.3)
TDS:VoteSkip(15)
TDS:At(2.5)
TDS:Place("Soldier", 34.92478942871094, -2.3498833179473877, 70.94926452636719)
TDS:At(3)
TDS:Upgrade(17)
TDS:At(3.3)
TDS:Upgrade(17)
TDS:At(5.7)
TDS:Place("Soldier", 36.48712921142578, -2.3498833179473877, 73.58702087402344)
TDS:At(6.2)
TDS:Upgrade(18)
TDS:At(14.3)
TDS:Upgrade(18)
TDS:At(17)
TDS:Place("Soldier", 36.69879150390625, -2.3498833179473877, 76.65724182128906)
TDS:At(17.6)
TDS:Upgrade(19)
TDS:At(26.5)
TDS:Upgrade(19)

-- [ Wave 16 ] --
TDS:At(1.4)
TDS:Sell(1)
TDS:At(1.9)
TDS:Sell(2)
TDS:At(4.1)
TDS:Upgrade(6)

-- [ Wave 17 ] --
TDS:At(11)
TDS:Upgrade(6)
TDS:At(12.3)
TDS:Upgrade(10)
TDS:At(15.6)
TDS:Upgrade(9)
TDS:At(20.1)
TDS:VoteSkip(17)
TDS:At(22.1)
TDS:Upgrade(12)
TDS:At(23.2)
TDS:Upgrade(13)

-- [ Wave 18 ] --
TDS:At(18.3)
TDS:Upgrade(8)
TDS:At(20.1)
TDS:VoteSkip(18)
TDS:At(24.7)
TDS:Upgrade(14)

-- [ Wave 19 ] --
TDS:At(0.5)
TDS:Upgrade(5)
TDS:At(1.1)
TDS:Upgrade(4)
TDS:At(14.5)
TDS:Upgrade(15)
TDS:At(17.6)
TDS:Upgrade(7)
TDS:At(20.3)
TDS:VoteSkip(19)
TDS:At(21.9)
TDS:Upgrade(3)
TDS:At(22.8)
TDS:Upgrade(11)

-- [ Wave 20 ] --
TDS:At(9.4)
TDS:Upgrade(16)
TDS:At(18.2)
TDS:Upgrade(19)
TDS:At(20.2)
TDS:VoteSkip(20)
TDS:At(21.9)
TDS:Upgrade(18)
TDS:At(24)
TDS:Upgrade(17)

-- [ Wave 21 ] --
TDS:At(19.6)
TDS:Upgrade(5)
TDS:At(20.3)
TDS:VoteSkip(21)

-- [ Wave 22 ] --
TDS:At(6.5)
TDS:Upgrade(9)
TDS:At(16)
TDS:Upgrade(10)
TDS:At(20.2)
TDS:VoteSkip(22)

-- [ Wave 23 ] --
TDS:At(2.6)
TDS:Upgrade(13)
TDS:At(20.4)
TDS:VoteSkip(23)
TDS:At(21.8)
TDS:Upgrade(12)

-- [ Wave 24 ] --
TDS:At(7.6)
TDS:Upgrade(14)
TDS:At(17.7)
TDS:Upgrade(8)
TDS:At(20.3)
TDS:VoteSkip(24)
TDS:At(22.2)
TDS:Upgrade(4)

-- [ Wave 25 ] --
TDS:At(21.7)
TDS:Upgrade(7)
TDS:At(23.3)
TDS:VoteSkip(25)
TDS:At(25)
TDS:Upgrade(15)

-- [ Wave 26 ] --
TDS:At(17.6)
TDS:Upgrade(16)
TDS:At(25.3)
TDS:VoteSkip(26)
TDS:At(25.9)
TDS:Upgrade(19)
TDS:At(29.1)
TDS:Upgrade(18)

-- [ Wave 27 ] --
TDS:At(6.2)
TDS:Upgrade(11)
TDS:At(20.1)
TDS:VoteSkip(27)
TDS:At(21.4)
TDS:Upgrade(17)

-- [ Wave 28 ] --
TDS:At(1.9)
TDS:Upgrade(3)
]==],
    ["Grass Isle (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Grass Isle", {})

TDS:At(5.3)
TDS:Place("Soldier", 6.233545780181885, 1.0000033378601074, -20.66350555419922)
TDS:At(5.7)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.5)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(4.5)
TDS:VoteSkip(2)
TDS:At(17)
TDS:Upgrade(1)

-- [ Wave 3 ] --
TDS:At(4.5)
TDS:VoteSkip(3)
TDS:At(12.6)
TDS:Place("Soldier", 4.307353973388672, 1.0000029802322388, -18.31414031982422)
TDS:At(13.1)
TDS:Upgrade(2)

-- [ Wave 4 ] --
TDS:At(4.5)
TDS:VoteSkip(4)
TDS:At(11.9)
TDS:Upgrade(2)

-- [ Wave 5 ] --
TDS:At(4.5)
TDS:VoteSkip(5)
TDS:At(5.4)
TDS:Place("Soldier", 7.266077041625977, 1.0000028610229492, -17.78901481628418)
TDS:At(6.4)
TDS:Upgrade(3)
TDS:At(14.6)
TDS:Upgrade(3)

-- [ Wave 6 ] --
TDS:At(4.6)
TDS:VoteSkip(6)
TDS:At(8.8)
TDS:Place("Soldier", 9.287174224853516, 1.0000033378601074, -20.085235595703125)
TDS:At(11.5)
TDS:Upgrade(4)
TDS:At(16.5)
TDS:Upgrade(4)

-- [ Wave 7 ] --
TDS:At(4.5)
TDS:VoteSkip(7)

-- [ Wave 8 ] --
TDS:At(4.6)
TDS:VoteSkip(8)
TDS:At(10.6)
TDS:Upgrade(2)

-- [ Wave 9 ] --
TDS:At(4.5)
TDS:VoteSkip(9)
TDS:At(20.9)
TDS:Upgrade(3)

-- [ Wave 10 ] --
TDS:At(13.8)
TDS:Upgrade(1)

-- [ Wave 11 ] --
TDS:At(15.6)
TDS:Upgrade(4)
TDS:At(17.9)
TDS:Place("Soldier", 10.241039276123047, 1.0000028610229492, -17.217294692993164)

-- [ Wave 12 ] --
TDS:At(0.5)
TDS:Upgrade(5)
TDS:At(2.7)
TDS:Upgrade(5)
TDS:At(19.2)
TDS:Upgrade(5)

-- [ Wave 13 ] --
TDS:At(3)
TDS:Place("Soldier", 5.308543682098389, 1.0000025033950806, -15.445028305053711)
TDS:At(3.6)
TDS:Upgrade(6)
TDS:At(7.3)
TDS:Upgrade(6)
TDS:At(17)
TDS:Upgrade(6)

-- [ Wave 14 ] --
TDS:At(3.1)
TDS:Place("Soldier", 8.291716575622559, 1.000002384185791, -14.914024353027344)
TDS:At(3.8)
TDS:Upgrade(7)
TDS:At(10.5)
TDS:Upgrade(7)
TDS:At(16.5)
TDS:Upgrade(7)

-- [ Wave 15 ] --
TDS:At(1.6)
TDS:Place("Soldier", 11.256355285644531, 1.000002384185791, -14.374746322631836)
TDS:At(3.1)
TDS:Upgrade(8)
TDS:At(8)
TDS:Upgrade(8)
TDS:At(17.4)
TDS:Upgrade(8)
TDS:At(19.6)
TDS:Place("Soldier", 12.276053428649902, 1.0000032186508179, -19.508188247680664)
TDS:At(20.3)
TDS:Upgrade(9)

-- [ Wave 16 ] --
TDS:At(7.4)
TDS:Upgrade(9)
TDS:At(22.3)
TDS:Place("Soldier", 2.2938828468322754, 1.0000026226043701, -16.007997512817383)
TDS:At(23.1)
TDS:Upgrade(10)
TDS:At(23.7)
TDS:Upgrade(10)
TDS:At(29)
TDS:Upgrade(10)
TDS:At(32.2)
TDS:Place("Soldier", 13.3091402053833, 1.0000027418136597, -16.61709976196289)
TDS:At(32.8)
TDS:Upgrade(11)
TDS:At(33.2)
TDS:Upgrade(11)
TDS:At(33.7)
TDS:Upgrade(11)

-- [ Wave 17 ] --
TDS:At(0.5)
TDS:Place("Soldier", 14.191031455993652, 1.0000022649765015, -13.736966133117676)
TDS:At(1.2)
TDS:Upgrade(12)
TDS:At(1.4)
TDS:Upgrade(12)
TDS:At(11)
TDS:Upgrade(12)
TDS:At(13.2)
TDS:Place("Soldier", 15.273979187011719, 1.0000030994415283, -18.937793731689453)
TDS:At(14.2)
TDS:Upgrade(13)
TDS:At(14.7)
TDS:Upgrade(13)
TDS:At(17.1)
TDS:Upgrade(13)

-- [ Wave 18 ] --
TDS:At(1.8)
TDS:Place("Soldier", 12.162565231323242, 1.0000019073486328, -11.422332763671875)
TDS:At(2.3)
TDS:Upgrade(14)
TDS:At(2.7)
TDS:Upgrade(14)
TDS:At(10.7)
TDS:Upgrade(14)
TDS:At(18)
TDS:Place("Soldier", 9.143155097961426, 1.0000019073486328, -11.976631164550781)
TDS:At(18.5)
TDS:Upgrade(15)
TDS:At(18.9)
TDS:Upgrade(15)
TDS:At(20.2)
TDS:VoteSkip(18)
TDS:At(21.8)
TDS:Upgrade(15)
TDS:At(24.4)
TDS:Place("Soldier", 6.07798957824707, 1.0000020265579224, -12.476037979125977)

-- [ Wave 19 ] --
TDS:At(0)
TDS:Upgrade(16)
TDS:At(0.3)
TDS:Upgrade(16)
TDS:At(3)
TDS:Upgrade(16)
TDS:At(7.1)
TDS:Place("Soldier", 3.099703311920166, 1.000002145767212, -13.080181121826172)
TDS:At(7.8)
TDS:Upgrade(17)
TDS:At(8.2)
TDS:Upgrade(17)
TDS:At(15.9)
TDS:Upgrade(17)
TDS:At(19.5)
TDS:Place("Soldier", 16.261425018310547, 1.0000026226043701, -16.035480499267578)
TDS:At(20)
TDS:Upgrade(18)
TDS:At(20.4)
TDS:Upgrade(18)
TDS:At(21)
TDS:Upgrade(18)

-- [ Wave 20 ] --
TDS:At(0.1)
TDS:Place("Soldier", 15.23341178894043, 1.0000017881393433, -10.831380844116211)
TDS:At(0.6)
TDS:Upgrade(19)
TDS:At(1)
TDS:Upgrade(19)
TDS:At(6.6)
TDS:Upgrade(19)
TDS:At(9.2)
TDS:Place("Soldier", 17.198440551757812, 1.000002145767212, -13.157037734985352)
TDS:At(9.9)
TDS:Upgrade(20)
TDS:At(12.2)
TDS:Upgrade(20)
TDS:At(20.1)
TDS:VoteSkip(20)
TDS:At(21.5)
TDS:Upgrade(20)

-- [ Wave 21 ] --
TDS:At(2.6)
TDS:Place("Soldier", 18.76348876953125, 1.0000028610229492, -17.76063346862793)
TDS:At(3.2)
TDS:Upgrade(21)
TDS:At(3.5)
TDS:Upgrade(21)
TDS:At(4)
TDS:Upgrade(21)
TDS:At(6.4)
TDS:Place("Soldier", 17.81535530090332, 1.0000033378601074, -20.655189514160156)
TDS:At(7.2)
TDS:Upgrade(22)
TDS:At(7.7)
TDS:Upgrade(22)
TDS:At(9)
TDS:Upgrade(22)
TDS:At(12.8)
TDS:Place("Soldier", 14.346656799316406, 1.0000035762786865, -21.82521629333496)
TDS:At(13.4)
TDS:Upgrade(23)
TDS:At(13.8)
TDS:Upgrade(23)
TDS:At(16.5)
TDS:Upgrade(23)
TDS:At(19.6)
TDS:Place("Soldier", 11.31790828704834, 1.000003695487976, -22.394445419311523)
TDS:At(20.3)
TDS:VoteSkip(21)
TDS:Upgrade(24)
TDS:At(21)
TDS:Upgrade(24)
TDS:At(22)
TDS:Upgrade(24)

-- [ Wave 22 ] --
TDS:At(0)
TDS:Place("Soldier", 8.290550231933594, 1.000003695487976, -22.970352172851562)
TDS:At(0.5)
TDS:Upgrade(25)
TDS:At(0.8)
TDS:Upgrade(25)
TDS:At(1.4)
TDS:Upgrade(25)
TDS:At(4.4)
TDS:Place("Soldier", 5.7088623046875, 1.0000040531158447, -24.5476131439209)
TDS:At(5.4)
TDS:Upgrade(26)
TDS:At(5.8)
TDS:Upgrade(26)
TDS:At(6.2)
TDS:Upgrade(26)
TDS:At(9.2)
TDS:Place("Soldier", 6.1371564865112305, 1.000004529953003, -27.52577018737793)
TDS:At(9.8)
TDS:Upgrade(27)
TDS:At(10.1)
TDS:Upgrade(27)
TDS:At(10.4)
TDS:Upgrade(27)
TDS:At(15.7)
TDS:Place("Soldier", 10.171988487243652, 1.0000014305114746, -9.119305610656738)
TDS:At(16.2)
TDS:Upgrade(28)
TDS:At(16.5)
TDS:Upgrade(28)
TDS:At(20.2)
TDS:VoteSkip(22)
TDS:At(21.1)
TDS:Upgrade(28)
TDS:At(22.9)
TDS:Place("Soldier", 7.120306015014648, 1.0000015497207642, -9.649531364440918)
TDS:At(23.5)
TDS:Upgrade(29)
TDS:At(23.7)
TDS:Upgrade(29)
TDS:At(24.3)
TDS:Upgrade(29)

-- [ Wave 23 ] --
TDS:At(1.6)
TDS:Place("Soldier", 4.108992099761963, 1.0000016689300537, -10.139864921569824)
TDS:At(2)
TDS:Upgrade(30)
TDS:At(2.3)
TDS:Upgrade(30)
TDS:At(8.2)
TDS:Upgrade(30)
TDS:At(10.2)
TDS:Place("Soldier", 1.1107826232910156, 1.0000017881393433, -10.759322166442871)
TDS:At(10.6)
TDS:Upgrade(31)
TDS:At(10.9)
TDS:Upgrade(31)
TDS:At(14.2)
TDS:Upgrade(31)
TDS:At(16.9)
TDS:Place("Soldier", 0.10921764373779297, 1.000002145767212, -13.639123916625977)
TDS:At(17.4)
TDS:Upgrade(32)
TDS:At(17.7)
TDS:Upgrade(32)
TDS:At(18)
TDS:Upgrade(32)
TDS:At(21.7)
TDS:Place("Soldier", -0.6771388053894043, 1.0000026226043701, -16.582271575927734)

-- [ Wave 24 ] --
TDS:At(0.1)
TDS:Upgrade(33)
TDS:At(0.4)
TDS:Upgrade(33)
TDS:At(0.6)
TDS:Upgrade(33)
TDS:At(4)
TDS:Place("Soldier", 3.1968393325805664, 1.0000042915344238, -26.73093032836914)
TDS:At(4.6)
TDS:Upgrade(34)
TDS:At(4.8)
TDS:Upgrade(34)
TDS:At(5.7)
TDS:Upgrade(34)
TDS:At(9.8)
TDS:Place("Soldier", -2.8561816215515137, 1.000002384185791, -14.393856048583984)
TDS:At(10.5)
TDS:Upgrade(35)
TDS:At(10.8)
TDS:Upgrade(35)
TDS:At(11.2)
TDS:Upgrade(35)
TDS:At(15.2)
TDS:Place("Soldier", 11.710789680480957, 1.000004768371582, -29.309043884277344)
TDS:At(15.8)
TDS:Upgrade(36)
TDS:At(16.2)
TDS:Upgrade(36)
TDS:At(16.9)
TDS:Upgrade(36)
TDS:At(20.1)
TDS:Place("Soldier", 9.807065963745117, 1.0000051259994507, -31.72962188720703)
TDS:At(20.8)
TDS:Upgrade(37)
TDS:At(21)
TDS:Upgrade(37)
TDS:At(21.5)
TDS:Upgrade(37)

-- [ Wave 25 ] --
TDS:At(1.4)
TDS:Place("Soldier", 14.645064353942871, 1.0000046491622925, -28.67145538330078)
TDS:At(2)
TDS:Upgrade(38)
TDS:At(2.2)
TDS:Upgrade(38)
TDS:At(2.7)
TDS:Upgrade(38)
TDS:At(6.4)
TDS:Place("Soldier", 17.729047775268555, 0.99998539686203, -28.16521453857422)
TDS:At(7)
TDS:Upgrade(39)
TDS:At(7.3)
TDS:Upgrade(39)
TDS:At(7.6)
TDS:Upgrade(39)
TDS:At(9.2)
TDS:Place("Soldier", 20.1839542388916, 0.99998539686203, -26.309757232666016)
TDS:At(9.7)
TDS:Upgrade(40)
TDS:At(12.6)
TDS:Upgrade(40)
TDS:At(17.4)
TDS:Upgrade(40)
TDS:At(23.2)
TDS:VoteSkip(25)

-- [ Wave 26 ] --
TDS:At(15.3)
TDS:Upgrade(29)
TDS:At(17.4)
TDS:Upgrade(28)
TDS:At(18.9)
TDS:Upgrade(30)
TDS:At(25.1)
TDS:Upgrade(31)
TDS:At(25.4)
TDS:VoteSkip(26)
TDS:At(29.6)
TDS:Upgrade(35)

-- [ Wave 27 ] --
TDS:At(17.4)
TDS:Upgrade(32)
TDS:At(20)
TDS:VoteSkip(27)
]==],
    ["Retro Stained Temple (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Retro Stained Temple", {})

TDS:At(4.2)
TDS:Place("Soldier", -5.943058013916016, 0.9999982714653015, -7.974038124084473)
TDS:At(4.8)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.4)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(4.5)
TDS:VoteSkip(2)
TDS:At(17)
TDS:Upgrade(1)

-- [ Wave 3 ] --
TDS:At(4.5)
TDS:VoteSkip(3)
TDS:At(12.2)
TDS:Place("Soldier", -2.917538642883301, 0.9999982714653015, -7.961633682250977)
TDS:At(13.4)
TDS:Upgrade(2)

-- [ Wave 4 ] --
TDS:At(4.5)
TDS:VoteSkip(4)
TDS:At(11.5)
TDS:Upgrade(2)

-- [ Wave 5 ] --
TDS:At(3.5)
TDS:Place("Soldier", -4.497612953186035, 0.9999982714653015, -5.332952976226807)
TDS:At(4.2)
TDS:Upgrade(3)
TDS:At(4.6)
TDS:VoteSkip(5)
TDS:At(11.8)
TDS:Upgrade(3)

-- [ Wave 6 ] --
TDS:At(4.6)
TDS:VoteSkip(6)
TDS:At(12.6)
TDS:Place("Soldier", -1.4609265327453613, 0.9999982714653015, -5.3156843185424805)
TDS:At(13.1)
TDS:Upgrade(4)
TDS:At(16.3)
TDS:Upgrade(4)

-- [ Wave 7 ] --
TDS:At(4.6)
TDS:VoteSkip(7)
TDS:At(13.1)
TDS:Place("Soldier", 0.11125373840332031, 0.9999982714653015, -7.958773612976074)
TDS:At(14.1)
TDS:Upgrade(5)
TDS:At(14.6)
TDS:Upgrade(5)

-- [ Wave 8 ] --
TDS:At(1.6)
TDS:Place("Soldier", -6.605210304260254, 0.9999982714653015, -3.1253695487976074)
TDS:At(4.8)
TDS:VoteSkip(8)
TDS:At(5.2)
TDS:Upgrade(6)
TDS:At(12.8)
TDS:Upgrade(6)

-- [ Wave 9 ] --
TDS:At(4.5)
TDS:VoteSkip(9)
TDS:At(22)
TDS:Upgrade(1)

-- [ Wave 10 ] --
TDS:At(13.6)
TDS:Upgrade(2)

-- [ Wave 11 ] --
TDS:At(15.5)
TDS:Upgrade(3)

-- [ Wave 12 ] --
TDS:At(20.8)
TDS:Upgrade(6)

-- [ Wave 13 ] --
TDS:At(8.3)
TDS:Upgrade(5)
TDS:At(18.1)
TDS:Upgrade(4)

-- [ Wave 14 ] --
TDS:At(7.4)
TDS:Place("Soldier", -9.50606632232666, 0.9999982714653015, -3.979254722595215)
TDS:At(8.4)
TDS:Upgrade(7)
TDS:At(8.6)
TDS:Upgrade(7)
TDS:At(16.6)
TDS:Upgrade(7)

-- [ Wave 15 ] --
TDS:At(3.3)
TDS:Place("Soldier", -12.544260025024414, 0.9999982714653015, -3.990297794342041)
TDS:At(4.7)
TDS:Upgrade(8)
TDS:At(7.7)
TDS:Upgrade(8)
TDS:At(17.6)
TDS:Upgrade(8)

-- [ Wave 16 ] --
TDS:At(2.6)
TDS:Place("Soldier", -15.562795639038086, 0.9999982714653015, -3.9190216064453125)
TDS:At(3.4)
TDS:Upgrade(9)
TDS:At(10.3)
TDS:Upgrade(9)
TDS:At(23)
TDS:Upgrade(9)
TDS:At(30.1)
TDS:Place("Soldier", -17.78696632385254, 0.9999982714653015, -1.9048805236816406)
TDS:At(31.1)
TDS:Upgrade(10)
TDS:At(31.7)
TDS:Upgrade(10)
TDS:At(32.8)
TDS:Upgrade(10)

-- [ Wave 17 ] --
TDS:At(0.3)
TDS:Place("Soldier", -13.976419448852539, 0.9999982714653015, -1.2902907133102417)
TDS:At(1.4)
TDS:Upgrade(11)
TDS:At(1.7)
TDS:Upgrade(11)
TDS:At(3.7)
TDS:Upgrade(11)
TDS:At(7.7)
TDS:Place("Soldier", -10.946239471435547, 0.9999982714653015, -1.3117367029190063)
TDS:At(8.7)
TDS:Upgrade(12)
TDS:At(11.4)
TDS:Upgrade(12)
TDS:At(18.9)
TDS:Upgrade(12)

-- [ Wave 18 ] --
TDS:At(2.7)
TDS:Place("Soldier", -8.046738624572754, 0.9999982714653015, -0.39612436294555664)
TDS:At(3.3)
TDS:Upgrade(13)
TDS:At(3.7)
TDS:Upgrade(13)
TDS:At(4.1)
TDS:Upgrade(13)
TDS:At(7.9)
TDS:Place("Soldier", -3.040564775466919, 0.9999982714653015, -2.642569065093994)
TDS:At(8.6)
TDS:Upgrade(14)
TDS:At(11.2)
TDS:Upgrade(14)
TDS:At(19.7)
TDS:Upgrade(14)
TDS:At(20.1)
TDS:VoteSkip(18)
TDS:At(23.7)
TDS:Place("Soldier", -4.990155220031738, 0.9999982714653015, -0.3335442543029785)
TDS:At(24.2)
TDS:Upgrade(15)
TDS:At(24.5)
TDS:Upgrade(15)

-- [ Wave 19 ] --
TDS:At(0.3)
TDS:Upgrade(15)
TDS:At(3.7)
TDS:Place("Soldier", -10.313755989074707, 0.9999982714653015, 1.6690582036972046)
TDS:At(4.4)
TDS:Upgrade(16)
TDS:At(4.8)
TDS:Upgrade(16)
TDS:At(9.9)
TDS:Upgrade(16)
TDS:At(14.3)
TDS:Place("Soldier", -13.401779174804688, 0.9999982714653015, 1.7180447578430176)
TDS:At(14.9)
TDS:Upgrade(17)
TDS:At(17)
TDS:Upgrade(17)
TDS:At(19.6)
TDS:Upgrade(17)
TDS:At(20.3)
TDS:VoteSkip(19)
TDS:At(23)
TDS:Place("Soldier", -16.232311248779297, 0.9999982714653015, 0.7118675708770752)
TDS:At(23.6)
TDS:Upgrade(18)
TDS:At(23.9)
TDS:Upgrade(18)
TDS:At(24.4)
TDS:Upgrade(18)

-- [ Wave 20 ] --
TDS:At(3.4)
TDS:Place("Soldier", -17.973243713378906, 0.9999982714653015, 3.21274471282959)
TDS:At(4.1)
TDS:Upgrade(19)
TDS:At(6.5)
TDS:Upgrade(19)
TDS:At(17.9)
TDS:Upgrade(19)
TDS:At(20.2)
TDS:VoteSkip(20)
TDS:At(22.1)
TDS:Place("Soldier", -15.12280559539795, 0.9999982714653015, 4.232168674468994)
TDS:At(22.8)
TDS:Upgrade(20)
TDS:At(23.1)
TDS:Upgrade(20)
TDS:At(23.6)
TDS:Upgrade(20)

-- [ Wave 21 ] --
TDS:At(4)
TDS:Place("Soldier", -2.9391632080078125, 0.9999982714653015, 1.8846120834350586)
TDS:At(4.5)
TDS:Upgrade(21)
TDS:At(4.8)
TDS:Upgrade(21)
TDS:At(11.6)
TDS:Upgrade(21)
TDS:At(13.3)
TDS:Place("Soldier", -0.9516315460205078, 0.9999982714653015, -0.48856306076049805)
TDS:At(14)
TDS:Upgrade(22)
TDS:At(14.8)
TDS:Upgrade(22)
TDS:At(15.2)
TDS:Upgrade(22)
TDS:At(17.2)
TDS:Place("Soldier", 0.6038310527801514, 0.9999982714653015, -3.1091508865356445)
TDS:At(17.8)
TDS:Upgrade(23)
TDS:At(18.1)
TDS:Upgrade(23)
TDS:At(20.3)
TDS:VoteSkip(21)
TDS:At(21.7)
TDS:Upgrade(23)

-- [ Wave 22 ] --
TDS:At(0.8)
TDS:Place("Soldier", 0.7993364334106445, 0.9999982714653015, 1.99985671043396)
TDS:At(1.3)
TDS:Upgrade(24)
TDS:At(1.5)
TDS:Upgrade(24)
TDS:At(2.3)
TDS:Upgrade(24)
TDS:At(8)
TDS:Place("Soldier", 3.1314125061035156, 0.9999982714653015, 0.034003257751464844)
TDS:At(8.6)
TDS:Upgrade(25)
TDS:At(9)
TDS:Upgrade(25)
TDS:At(9.4)
TDS:Upgrade(25)
TDS:At(11.4)
TDS:Place("Soldier", 2.157423496246338, 0.9999982714653015, -5.72698974609375)
TDS:At(12)
TDS:Upgrade(26)
TDS:At(12.3)
TDS:Upgrade(26)
TDS:At(13.1)
TDS:Upgrade(26)
TDS:At(16.2)
TDS:Place("Soldier", 4.284494400024414, 0.9999982714653015, -7.9126996994018555)
TDS:At(16.8)
TDS:Upgrade(27)
TDS:At(17.1)
TDS:Upgrade(27)
TDS:At(20.2)
TDS:VoteSkip(22)
TDS:At(21.5)
TDS:Upgrade(27)

-- [ Wave 23 ] --
TDS:At(3.1)
TDS:Place("Soldier", -8.940010070800781, 0.9999982714653015, 7.0639777183532715)
TDS:At(3.6)
TDS:Upgrade(28)
TDS:At(4)
TDS:Upgrade(28)
TDS:At(4.6)
TDS:Upgrade(28)
TDS:At(6.3)
TDS:Place("Soldier", -5.838611125946045, 0.9999982714653015, 7.078094959259033)
TDS:At(6.9)
TDS:Upgrade(29)
TDS:At(13.2)
TDS:Upgrade(29)
TDS:At(15.7)
TDS:Upgrade(29)
TDS:At(17)
TDS:Place("Soldier", -2.778858184814453, 0.9999982714653015, 7.111560344696045)
TDS:At(17.6)
TDS:Upgrade(30)
TDS:At(17.9)
TDS:Upgrade(30)
TDS:At(18.6)
TDS:Upgrade(30)
TDS:At(20.2)
TDS:VoteSkip(23)
TDS:At(21.4)
TDS:Place("Soldier", -7.431530475616455, 0.9999982714653015, 9.65830135345459)
TDS:At(21.9)
TDS:Upgrade(31)
TDS:At(22.1)
TDS:Upgrade(31)
TDS:At(22.4)
TDS:Upgrade(31)

-- [ Wave 24 ] --
TDS:At(4.3)
TDS:Place("Soldier", -11.01356315612793, 0.9999982714653015, -9.14950942993164)
TDS:At(4.8)
TDS:Upgrade(32)
TDS:At(5)
TDS:Upgrade(32)
TDS:At(5.4)
TDS:Upgrade(32)
TDS:At(7.6)
TDS:Place("Soldier", -14.09619140625, 0.9999982714653015, -9.002023696899414)
TDS:At(8.1)
TDS:Upgrade(33)
TDS:At(8.4)
TDS:Upgrade(33)
TDS:At(8.7)
TDS:Upgrade(33)
TDS:At(11.4)
TDS:Place("Soldier", -12.591597557067871, 0.9999982714653015, -11.709968566894531)
TDS:At(11.9)
TDS:Upgrade(34)
TDS:At(12.2)
TDS:Upgrade(34)
TDS:At(13.4)
TDS:Upgrade(34)
TDS:At(20.1)
TDS:VoteSkip(24)
TDS:At(20.3)
TDS:Place("Soldier", -9.849695205688477, 0.9999982714653015, -13.045656204223633)
TDS:At(20.7)
TDS:Upgrade(35)
TDS:At(21.1)
TDS:Upgrade(35)
TDS:At(21.6)
TDS:Upgrade(35)
TDS:At(23.5)
TDS:Place("Soldier", -6.713940143585205, 0.9999982714653015, -13.081090927124023)
TDS:At(24.2)
TDS:Upgrade(36)
TDS:At(24.4)
TDS:Upgrade(36)
TDS:At(24.8)
TDS:Upgrade(36)

-- [ Wave 25 ] --
TDS:At(1.5)
TDS:Place("Soldier", -3.5953445434570312, 0.9999982714653015, -13.057750701904297)
TDS:At(2)
TDS:Upgrade(37)
TDS:At(2.3)
TDS:Upgrade(37)
TDS:At(2.6)
TDS:Upgrade(37)
TDS:At(5.2)
TDS:Place("Soldier", -0.5622596740722656, 0.9999982714653015, -13.007694244384766)
TDS:At(5.7)
TDS:Upgrade(38)
TDS:At(6)
TDS:Upgrade(38)
TDS:At(14.6)
TDS:Upgrade(38)
TDS:At(16.6)
TDS:Place("Soldier", 1.9207139015197754, 0.9999982714653015, -14.788674354553223)
TDS:At(17.2)
TDS:Upgrade(39)
TDS:At(18.2)
TDS:Upgrade(39)
TDS:At(19.2)
TDS:Upgrade(39)
TDS:At(23.2)
TDS:VoteSkip(25)

-- [ Wave 26 ] --
TDS:At(1.6)
TDS:Upgrade(32)
TDS:At(17.9)
TDS:Upgrade(33)
TDS:At(20.9)
TDS:Upgrade(34)
TDS:At(25.1)
TDS:VoteSkip(26)
TDS:At(26.4)
TDS:Upgrade(35)
TDS:At(29.5)
TDS:Upgrade(36)

-- [ Wave 27 ] --
TDS:At(8.5)
TDS:Upgrade(37)
TDS:At(20.3)
TDS:VoteSkip(27)
TDS:At(21.5)
TDS:Upgrade(38)
]==],
    ["Wrecked Battlefield II (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Wrecked Battlefield II", {})

TDS:At(11.3)
TDS:Place("Soldier", -7.394994735717773, 0.24575883150100708, 3.501201629638672)
TDS:At(11.7)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.7)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(4.6)
TDS:VoteSkip(2)
TDS:At(18.9)
TDS:Upgrade(1)

-- [ Wave 3 ] --
TDS:At(4.4)
TDS:VoteSkip(3)
TDS:At(16.5)
TDS:Place("Soldier", -7.798164367675781, 0.06934112310409546, 8.52570629119873)
TDS:At(18.7)
TDS:Upgrade(2)

-- [ Wave 4 ] --
TDS:At(4.7)
TDS:VoteSkip(4)
TDS:At(15.5)
TDS:Upgrade(2)

-- [ Wave 5 ] --
TDS:At(4.5)
TDS:VoteSkip(5)
TDS:At(5.5)
TDS:Place("Soldier", -2.1657638549804688, 0.1758784055709839, 3.684929847717285)
TDS:At(6.3)
TDS:Upgrade(3)
TDS:At(17.5)
TDS:Upgrade(3)

-- [ Wave 6 ] --
TDS:At(4.4)
TDS:VoteSkip(6)
TDS:At(18.7)
TDS:Place("Soldier", -2.6871304512023926, -0.010243356227874756, 8.776636123657227)
TDS:At(19.8)
TDS:Upgrade(4)
TDS:At(21.8)
TDS:Upgrade(4)

-- [ Wave 7 ] --
TDS:At(0.7)
TDS:VoteSkip(7)

-- [ Wave 8 ] --
TDS:At(0.7)
TDS:VoteSkip(8)
TDS:At(19.7)
TDS:Upgrade(1)

-- [ Wave 9 ] --
TDS:At(0.5)
TDS:VoteSkip(9)
TDS:At(22.5)
TDS:Upgrade(2)

-- [ Wave 10 ] --

-- [ Wave 11 ] --

-- [ Wave 12 ] --
TDS:At(15.9)
TDS:Upgrade(4)
TDS:At(16.9)
TDS:Upgrade(3)
TDS:At(20.2)
TDS:VoteSkip(12)
TDS:At(21.5)
TDS:Place("Soldier", 0.30995845794677734, -0.19443866610527039, 8.977965354919434)
TDS:At(22.3)
TDS:Upgrade(5)
TDS:At(22.6)
TDS:Upgrade(5)
TDS:At(23.1)
TDS:Upgrade(5)

-- [ Wave 13 ] --
TDS:At(17.2)
TDS:Place("Soldier", 0.9111948013305664, 0.0821722149848938, 3.836240768432617)
TDS:At(17.9)
TDS:Upgrade(6)
TDS:At(19.7)
TDS:Upgrade(6)

-- [ Wave 14 ] --
TDS:At(7.1)
TDS:Upgrade(6)
TDS:At(13.3)
TDS:Place("Soldier", -2.969965934753418, -0.032039642333984375, 11.769096374511719)
TDS:At(13.9)
TDS:Upgrade(7)
TDS:At(16.7)
TDS:Upgrade(7)
TDS:At(22.3)
TDS:Upgrade(7)

-- [ Wave 15 ] --
TDS:At(12.8)
TDS:Place("Soldier", 0.09465646743774414, 0.019151747226715088, 11.97196102142334)
TDS:At(13.4)
TDS:Upgrade(8)
TDS:At(15.7)
TDS:Upgrade(8)
TDS:At(20.3)
TDS:VoteSkip(15)

-- [ Wave 16 ] --
TDS:At(5.2)
TDS:Upgrade(8)
TDS:At(15.5)
TDS:Place("Soldier", -3.211167812347412, -0.18106770515441895, 14.80612564086914)
TDS:At(17.1)
TDS:Upgrade(9)
TDS:At(27.3)
TDS:Upgrade(9)
TDS:At(34.9)
TDS:Upgrade(9)
TDS:At(38.4)
TDS:Place("Soldier", -0.1602931022644043, -0.1646086573600769, 14.989706993103027)

-- [ Wave 17 ] --
TDS:At(0.2)
TDS:Upgrade(10)
TDS:At(0.7)
TDS:Upgrade(10)
TDS:At(1.2)
TDS:Upgrade(10)
TDS:At(12.6)
TDS:Place("Soldier", 2.210315465927124, -0.6981913447380066, 16.80064582824707)
TDS:At(13.4)
TDS:Upgrade(11)
TDS:At(13.7)
TDS:Upgrade(11)
TDS:At(14.2)
TDS:Upgrade(11)
TDS:At(18.8)
TDS:Place("Soldier", 5.480737686157227, -1.0916531085968018, 15.774826049804688)
TDS:At(19.6)
TDS:Upgrade(12)
TDS:At(20)
TDS:Upgrade(12)
TDS:At(20.3)
TDS:VoteSkip(17)
TDS:At(21.5)
TDS:Upgrade(12)
TDS:At(24.4)
TDS:Place("Soldier", 6.583813190460205, -0.993493914604187, 12.901163101196289)

-- [ Wave 18 ] --
TDS:At(0)
TDS:Upgrade(13)
TDS:At(0.4)
TDS:Upgrade(13)
TDS:At(12.7)
TDS:Upgrade(13)
TDS:At(17.3)
TDS:Place("Soldier", 5.940274238586426, -0.7108213901519775, 9.945757865905762)
TDS:At(20.2)
TDS:VoteSkip(18)
TDS:At(21.6)
TDS:Upgrade(14)
TDS:At(22.1)
TDS:Upgrade(14)
TDS:At(22.6)
TDS:Upgrade(14)

-- [ Wave 19 ] --
TDS:At(2.9)
TDS:Place("Soldier", 3.000746250152588, -0.3372255861759186, 10.505084991455078)
TDS:At(3.4)
TDS:Upgrade(15)
TDS:At(3.7)
TDS:Upgrade(15)
TDS:At(4.2)
TDS:Upgrade(15)
TDS:At(9.7)
TDS:Place("Soldier", 2.792965888977051, -0.3496193289756775, 13.581842422485352)
TDS:At(12.2)
TDS:Upgrade(16)
TDS:At(15.3)
TDS:Upgrade(16)
TDS:At(19)
TDS:Upgrade(16)
TDS:At(20.3)
TDS:VoteSkip(19)

-- [ Wave 20 ] --
TDS:At(0.5)
TDS:Place("Soldier", -8.209259986877441, -0.03715282678604126, 11.503801345825195)
TDS:At(1.2)
TDS:Upgrade(17)
TDS:At(1.6)
TDS:Upgrade(17)
TDS:At(2.2)
TDS:Upgrade(17)
TDS:At(7.8)
TDS:Place("Soldier", -1.9500389099121094, 0.2843538522720337, 0.6446323394775391)
TDS:At(8.4)
TDS:Upgrade(18)
TDS:At(8.8)
TDS:Upgrade(18)
TDS:At(16.1)
TDS:Place("Soldier", 1.0477313995361328, 0.11330968141555786, 0.7937402725219727)
TDS:At(16.9)
TDS:Upgrade(19)
TDS:At(17.5)
TDS:Upgrade(19)
TDS:At(20.2)
TDS:VoteSkip(20)
TDS:At(22.4)
TDS:Upgrade(19)

-- [ Wave 21 ] --
TDS:At(20.2)
TDS:VoteSkip(21)
TDS:At(21.9)
TDS:Upgrade(18)

-- [ Wave 22 ] --
TDS:At(0.2)
TDS:Place("Soldier", 3.934478759765625, -0.09428125619888306, 4.008242607116699)
TDS:At(0.8)
TDS:Upgrade(20)
TDS:At(1.2)
TDS:Upgrade(20)
TDS:At(1.6)
TDS:Upgrade(20)
TDS:At(10.2)
TDS:Upgrade(20)
TDS:At(10.8)
TDS:Upgrade(6)
TDS:At(19.6)
TDS:Upgrade(3)
TDS:At(20.2)
TDS:VoteSkip(22)

-- [ Wave 23 ] --
TDS:At(15.2)
TDS:Upgrade(18)
TDS:At(19.5)
TDS:Upgrade(19)
TDS:At(20.3)
TDS:VoteSkip(23)

-- [ Wave 24 ] --
TDS:At(7)
TDS:Upgrade(1)
TDS:At(17.2)
TDS:Upgrade(2)
TDS:At(20.2)
TDS:VoteSkip(24)
TDS:At(22.7)
TDS:Upgrade(17)

-- [ Wave 25 ] --
TDS:At(20.1)
TDS:Upgrade(4)
TDS:At(23.3)
TDS:VoteSkip(25)
TDS:At(25)
TDS:Upgrade(5)

-- [ Wave 26 ] --
TDS:At(18.9)
TDS:Upgrade(7)
TDS:At(23.1)
TDS:Upgrade(15)
TDS:At(25.2)
TDS:VoteSkip(26)
TDS:At(26.7)
TDS:Upgrade(8)

-- [ Wave 27 ] --
TDS:At(5.9)
TDS:Upgrade(9)
TDS:At(20.2)
TDS:VoteSkip(27)
TDS:At(20.5)
TDS:Upgrade(10)
TDS:At(22.1)
TDS:Upgrade(16)
]==],
    ["Simplicity (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Simplicity", {})

TDS:At(8)
TDS:Place("Soldier", -12.197395324707031, 1.0000005960464478, -3.397083282470703)
TDS:At(8.7)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.8)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(4.8)
TDS:VoteSkip(2)
TDS:At(16.9)
TDS:Upgrade(1)

-- [ Wave 3 ] --
TDS:At(4.8)
TDS:VoteSkip(3)
TDS:At(12.6)
TDS:Place("Soldier", -9.197126388549805, 1.0000007152557373, -3.746286392211914)
TDS:At(13.8)
TDS:Upgrade(2)

-- [ Wave 4 ] --
TDS:At(4.8)
TDS:VoteSkip(4)
TDS:At(13.1)
TDS:Upgrade(2)

-- [ Wave 5 ] --
TDS:At(2.7)
TDS:Place("Soldier", -12.633511543273926, 1.0000001192092896, -0.4158058166503906)
TDS:At(3.4)
TDS:Upgrade(3)
TDS:At(4.7)
TDS:VoteSkip(5)
TDS:At(11.8)
TDS:Upgrade(3)

-- [ Wave 6 ] --
TDS:At(4.8)
TDS:VoteSkip(6)
TDS:At(9.8)
TDS:Place("Soldier", -9.619257926940918, 0.9999831914901733, -0.7565898895263672)
TDS:At(11.2)
TDS:Upgrade(4)
TDS:At(16.6)
TDS:Upgrade(4)

-- [ Wave 7 ] --
TDS:At(4.7)
TDS:VoteSkip(7)
TDS:At(14)
TDS:Place("Soldier", -6.1915082931518555, 0.9999878406524658, -3.0853137969970703)
TDS:At(15.2)
TDS:Upgrade(5)
TDS:At(15.6)
TDS:Upgrade(5)

-- [ Wave 8 ] --
TDS:At(3.6)
TDS:Place("Soldier", -7.788799285888672, 0.9999997615814209, 1.6946697235107422)
TDS:At(4.5)
TDS:Upgrade(6)
TDS:At(4.8)
TDS:VoteSkip(8)
TDS:At(12.3)
TDS:Upgrade(6)

-- [ Wave 9 ] --
TDS:At(4.8)
TDS:VoteSkip(9)
TDS:At(22.4)
TDS:Upgrade(5)

-- [ Wave 10 ] --
TDS:At(15.8)
TDS:Upgrade(6)

-- [ Wave 11 ] --
TDS:At(16.4)
TDS:Upgrade(2)

-- [ Wave 12 ] --
TDS:At(20.3)
TDS:Upgrade(4)

-- [ Wave 13 ] --
TDS:At(8.9)
TDS:Upgrade(1)
TDS:At(17.4)
TDS:Upgrade(3)

-- [ Wave 14 ] --
TDS:At(4.8)
TDS:Place("Soldier", -10.820672988891602, 0.9999997615814209, 2.0585999488830566)
TDS:At(5.9)
TDS:Upgrade(7)
TDS:At(8.6)
TDS:Upgrade(7)
TDS:At(16.2)
TDS:Upgrade(7)

-- [ Wave 15 ] --
TDS:At(2.4)
TDS:Place("Soldier", -3.147484302520752, 0.9999915957450867, -3.3104753494262695)
TDS:At(3)
TDS:Upgrade(8)
TDS:At(9.5)
TDS:Upgrade(8)
TDS:At(19.4)
TDS:Upgrade(8)

-- [ Wave 16 ] --
TDS:At(2.8)
TDS:Place("Soldier", -0.1462714672088623, 0.9999831914901733, -3.1993188858032227)
TDS:At(3.7)
TDS:Upgrade(9)
TDS:At(8.1)
TDS:Upgrade(9)
TDS:At(17.7)
TDS:Place("Soldier", 2.905507802963257, 0.9999831914901733, -3.2948694229125977)
TDS:At(19)
TDS:Upgrade(10)
TDS:At(23)
TDS:Upgrade(10)
TDS:At(29.8)
TDS:Upgrade(9)
TDS:At(33.2)
TDS:Upgrade(10)

-- [ Wave 17 ] --
TDS:At(1.8)
TDS:Place("Soldier", -2.5650579929351807, 0.9999831914901733, 2.2177014350891113)
TDS:At(2.3)
TDS:Upgrade(11)
TDS:At(2.8)
TDS:Upgrade(11)
TDS:At(4.3)
TDS:Upgrade(11)
TDS:At(8)
TDS:Place("Soldier", 0.5145926475524902, 0.9999831914901733, 2.254673480987549)
TDS:At(8.8)
TDS:Upgrade(12)
TDS:At(10.8)
TDS:Upgrade(12)
TDS:At(18.7)
TDS:Upgrade(12)

-- [ Wave 18 ] --
TDS:At(2.6)
TDS:Place("Soldier", 3.5662875175476074, 0.9999831914901733, 2.282136917114258)
TDS:At(3.6)
TDS:Upgrade(13)
TDS:At(4)
TDS:Upgrade(13)
TDS:At(4.5)
TDS:Upgrade(13)
TDS:At(7.1)
TDS:Place("Soldier", 6.636621475219727, 0.9999831914901733, 2.212493419647217)
TDS:At(7.7)
TDS:Upgrade(14)
TDS:At(11.1)
TDS:Upgrade(14)
TDS:At(19.8)
TDS:Upgrade(14)
TDS:At(20.2)
TDS:VoteSkip(18)
TDS:At(23.9)
TDS:Place("Soldier", -8.985445022583008, 0.9999993443489075, 4.503768444061279)
TDS:At(24.6)
TDS:Upgrade(15)
TDS:At(24.9)
TDS:Upgrade(15)

-- [ Wave 19 ] --
TDS:At(0.7)
TDS:Upgrade(15)
TDS:At(3.9)
TDS:Place("Soldier", 5.976873397827148, 0.9999831914901733, -3.171945571899414)
TDS:At(4.8)
TDS:Upgrade(16)
TDS:At(5.2)
TDS:Upgrade(16)
TDS:At(10.2)
TDS:Upgrade(16)
TDS:At(20.4)
TDS:VoteSkip(19)
TDS:At(23.7)
TDS:Upgrade(11)

-- [ Wave 20 ] --
TDS:At(20.4)
TDS:VoteSkip(20)
TDS:At(22)
TDS:Upgrade(12)

-- [ Wave 21 ] --
TDS:At(15)
TDS:Upgrade(13)
TDS:At(20.4)
TDS:VoteSkip(21)

-- [ Wave 22 ] --
TDS:At(4.1)
TDS:Upgrade(14)
TDS:At(13.4)
TDS:Upgrade(16)
TDS:At(20.4)
TDS:VoteSkip(22)
TDS:At(22.1)
TDS:Upgrade(10)

-- [ Wave 23 ] --
TDS:At(17.2)
TDS:Upgrade(9)
TDS:At(20.4)
TDS:VoteSkip(23)
TDS:At(24.4)
TDS:Upgrade(8)

-- [ Wave 24 ] --
TDS:At(11.8)
TDS:Upgrade(5)
TDS:At(20.4)
TDS:VoteSkip(24)
TDS:At(20.7)
TDS:Upgrade(1)

-- [ Wave 25 ] --
TDS:At(8.6)
TDS:Upgrade(2)
TDS:At(22.2)
TDS:Upgrade(4)
TDS:At(23.2)
TDS:VoteSkip(25)

-- [ Wave 26 ] --
TDS:At(9.3)
TDS:Upgrade(3)
TDS:At(20.4)
TDS:Upgrade(6)
TDS:At(25.2)
TDS:VoteSkip(26)
TDS:At(27.3)
TDS:Upgrade(7)
TDS:At(29.2)
TDS:Upgrade(15)

-- [ Wave 27 ] --
TDS:At(4)
TDS:Place("Soldier", 5.844444751739502, 0.9999935030937195, -6.238956451416016)
TDS:At(4.8)
TDS:Upgrade(17)
TDS:At(5)
TDS:Upgrade(17)
TDS:At(5.4)
TDS:Upgrade(17)
TDS:At(8)
TDS:Upgrade(17)
TDS:At(11.2)
TDS:Place("Soldier", 9.733922958374023, 0.9999632835388184, 2.250978946685791)
TDS:At(12.1)
TDS:Upgrade(18)
TDS:At(12.9)
TDS:Upgrade(18)
TDS:At(17.9)
TDS:Upgrade(18)
TDS:At(20.2)
TDS:VoteSkip(27)
TDS:At(20.5)
TDS:Place("Soldier", -7.804176330566406, 0.9999831914901733, 7.321430206298828)
TDS:At(21.1)
TDS:Upgrade(19)
TDS:At(21.4)
TDS:Upgrade(19)
TDS:At(21.7)
TDS:Upgrade(19)

-- [ Wave 28 ] --
TDS:At(2.5)
TDS:Upgrade(19)
TDS:At(9.1)
TDS:Place("Soldier", 12.423284530639648, 0.9999871850013733, 3.6137421131134033)
TDS:At(9.9)
TDS:Upgrade(20)
TDS:At(10.2)
TDS:Upgrade(20)
TDS:At(10.5)
TDS:Upgrade(20)
TDS:At(11.2)
TDS:Upgrade(20)
TDS:At(13.5)
TDS:Place("Soldier", 13.184600830078125, 0.9999917149543762, 0.6981821060180664)
TDS:At(14.2)
TDS:Upgrade(21)
TDS:At(14.4)
TDS:Upgrade(21)
TDS:At(14.7)
TDS:Upgrade(21)
TDS:At(18.5)
TDS:Upgrade(21)
TDS:At(21.2)
TDS:VoteSkip(28)
]==],
    ["Fungi Island (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Fungi Island", {})

TDS:At(12.6)
TDS:Place("Soldier", 21.396638870239258, 0.9999958276748657, 25.488746643066406)

-- [ Wave 1 ] --
TDS:At(0.9)
TDS:Upgrade(1)
TDS:At(4.6)
TDS:VoteSkip(1)
TDS:At(11)
TDS:Place("Soldier", 18.395740509033203, 0.9999958276748657, 25.485031127929688)

-- [ Wave 2 ] --
TDS:At(4.3)
TDS:Upgrade(2)
TDS:At(4.8)
TDS:VoteSkip(2)
TDS:At(12)
TDS:Place("Soldier", 15.357325553894043, 0.9999958276748657, 25.425825119018555)

-- [ Wave 3 ] --
TDS:At(3)
TDS:Upgrade(3)
TDS:At(4.5)
TDS:VoteSkip(3)
TDS:At(15.4)
TDS:Place("Soldier", 24.39615249633789, 0.999976634979248, 25.31996726989746)
TDS:At(16.6)
TDS:Upgrade(4)

-- [ Wave 4 ] --
TDS:At(4.6)
TDS:VoteSkip(4)
TDS:At(12.8)
TDS:Place("Soldier", 16.884464263916016, 0.9999963045120239, 22.82187843322754)
TDS:At(14.4)
TDS:Upgrade(5)

-- [ Wave 5 ] --
TDS:At(4.6)
TDS:VoteSkip(5)
TDS:At(7.3)
TDS:Place("Soldier", 19.92317771911621, 0.9999963045120239, 22.842742919921875)
TDS:At(12.2)
TDS:Upgrade(6)
TDS:At(14.3)
TDS:Place("Soldier", 22.953941345214844, 0.9999963045120239, 22.63507080078125)
TDS:At(15.1)
TDS:Upgrade(7)

-- [ Wave 6 ] --
TDS:At(4.5)
TDS:VoteSkip(6)
TDS:At(8.2)
TDS:Place("Soldier", 26.04734992980957, 0.9999963045120239, 22.65889549255371)
TDS:At(10.2)
TDS:Upgrade(8)
TDS:At(18)
TDS:Place("Soldier", 13.84473991394043, 0.9999963045120239, 22.80742645263672)
TDS:At(18.6)
TDS:Upgrade(9)

-- [ Wave 7 ] --
TDS:At(4.6)
TDS:VoteSkip(7)
TDS:At(14.5)
TDS:Upgrade(6)
TDS:At(16.5)
TDS:Upgrade(1)

-- [ Wave 8 ] --
TDS:At(4.6)
TDS:VoteSkip(8)
TDS:At(10.2)
TDS:Upgrade(7)
TDS:At(14.5)
TDS:Upgrade(4)

-- [ Wave 9 ] --
TDS:At(4.5)
TDS:VoteSkip(9)
TDS:At(7.4)
TDS:Upgrade(8)
TDS:At(22.2)
TDS:Upgrade(2)
TDS:At(23.5)
TDS:Upgrade(5)

-- [ Wave 10 ] --
TDS:At(12.1)
TDS:Upgrade(3)
TDS:At(13.5)
TDS:Upgrade(9)

-- [ Wave 11 ] --
TDS:At(17.6)
TDS:Upgrade(5)

-- [ Wave 12 ] --
TDS:At(18.5)
TDS:Upgrade(9)

-- [ Wave 13 ] --
TDS:At(5.4)
TDS:Upgrade(3)
TDS:At(16.8)
TDS:Upgrade(2)

-- [ Wave 14 ] --
TDS:At(12.6)
TDS:Upgrade(6)
TDS:At(17.1)
TDS:Upgrade(1)

-- [ Wave 15 ] --
TDS:At(18.7)
TDS:Upgrade(7)
TDS:At(21.1)
TDS:Upgrade(4)

-- [ Wave 16 ] --
TDS:At(24.1)
TDS:Upgrade(8)
TDS:At(27)
TDS:Place("Soldier", 24.514558792114258, 0.9999967813491821, 20.072402954101562)
TDS:At(27.6)
TDS:Upgrade(10)
TDS:At(29.6)
TDS:Upgrade(10)
TDS:At(31.7)
TDS:Place("Soldier", 21.286725997924805, 0.9999967217445374, 20.092681884765625)
TDS:At(32.2)
TDS:Upgrade(11)
TDS:At(32.5)
TDS:Upgrade(11)

-- [ Wave 17 ] --
TDS:At(0.1)
TDS:Place("Soldier", 18.25518226623535, 0.9999967217445374, 20.14522933959961)
TDS:At(0.7)
TDS:Upgrade(12)
TDS:At(0.9)
TDS:Upgrade(12)
TDS:At(4.6)
TDS:Place("Soldier", 15.678220748901367, 0.9999969601631165, 18.55735206604004)
TDS:At(5.2)
TDS:Upgrade(13)
TDS:At(5.6)
TDS:Upgrade(13)
TDS:At(6.5)
TDS:Upgrade(13)
TDS:At(14.3)
TDS:Upgrade(12)
TDS:At(17.8)
TDS:Upgrade(11)
TDS:At(19.7)
TDS:Upgrade(10)

-- [ Wave 18 ] --
TDS:At(1.9)
TDS:Place("Soldier", 22.878231048583984, 0.9999604225158691, 17.466777801513672)
TDS:At(2.6)
TDS:Upgrade(14)
TDS:At(9.7)
TDS:Upgrade(14)
TDS:At(12.2)
TDS:Place("Soldier", 19.806177139282227, 0.9999971389770508, 17.4786376953125)
TDS:At(12.9)
TDS:Upgrade(15)
TDS:At(18)
TDS:Upgrade(15)
TDS:At(20.2)
TDS:VoteSkip(18)
TDS:At(20.3)
TDS:Place("Soldier", 17.22992706298828, 0.9999974370002747, 15.924617767333984)
TDS:At(21)
TDS:Upgrade(16)
TDS:At(21.3)
TDS:Upgrade(16)

-- [ Wave 19 ] --
TDS:At(3.7)
TDS:Upgrade(15)
TDS:At(4.5)
TDS:Upgrade(14)
TDS:At(7.9)
TDS:Upgrade(16)
TDS:At(10.7)
TDS:Place("Soldier", 21.2773380279541, 0.9999692440032959, 14.851602554321289)
TDS:At(11.4)
TDS:Upgrade(17)
TDS:At(11.8)
TDS:Upgrade(17)
TDS:At(17.3)
TDS:Upgrade(17)

-- [ Wave 20 ] --
TDS:At(3)
TDS:Place("Soldier", 27.69710922241211, 0.999976634979248, 25.225860595703125)
TDS:At(3.6)
TDS:Upgrade(18)
TDS:At(3.9)
TDS:Upgrade(18)
TDS:At(4.6)
TDS:Upgrade(18)
TDS:At(6.4)
TDS:Place("Soldier", 29.91641616821289, 0.9999962449073792, 23.196340560913086)
TDS:At(6.9)
TDS:Upgrade(19)
TDS:At(7.2)
TDS:Upgrade(19)
TDS:At(13.7)
TDS:Upgrade(19)
TDS:At(18)
TDS:Place("Soldier", 24.368371963500977, 0.9999633431434631, 14.776674270629883)
TDS:At(18.5)
TDS:Upgrade(20)
TDS:At(18.9)
TDS:Upgrade(20)
TDS:At(20.3)
TDS:VoteSkip(20)
TDS:At(22.3)
TDS:Upgrade(20)

-- [ Wave 21 ] --
TDS:At(1.3)
TDS:Place("Soldier", 18.220104217529297, 0.9999978542327881, 13.089591979980469)
TDS:At(2.1)
TDS:Upgrade(21)
TDS:At(2.5)
TDS:Upgrade(21)
TDS:At(7.6)
TDS:Upgrade(21)
TDS:At(15.2)
TDS:Place("Soldier", 14.175271987915039, 0.9999974370002747, 15.816768646240234)
TDS:At(15.8)
TDS:Upgrade(22)
TDS:At(16.1)
TDS:Upgrade(22)
TDS:At(16.8)
TDS:Upgrade(22)
TDS:At(19.3)
TDS:Place("Soldier", 12.275199890136719, 0.9999958276748657, 25.40795135498047)
TDS:At(19.9)
TDS:Upgrade(23)
TDS:At(20.2)
TDS:VoteSkip(21)
TDS:Upgrade(23)
TDS:At(21.4)
TDS:Upgrade(23)

-- [ Wave 22 ] --
TDS:At(0.1)
TDS:Place("Soldier", 25.92810821533203, 0.9999668002128601, 12.102331161499023)
TDS:At(0.6)
TDS:Upgrade(24)
TDS:At(0.9)
TDS:Upgrade(24)
TDS:At(1.5)
TDS:Upgrade(24)
TDS:At(3.2)
TDS:Place("Soldier", 28.78853988647461, 0.9999604225158691, 13.29483413696289)
TDS:At(3.8)
TDS:Upgrade(25)
TDS:At(4.2)
TDS:Upgrade(25)
TDS:At(5.6)
TDS:Upgrade(25)
TDS:At(9.6)
TDS:Place("Soldier", 16.594768524169922, 0.9999982714653015, 10.555774688720703)
TDS:At(10.2)
TDS:Upgrade(26)
TDS:At(10.5)
TDS:Upgrade(26)
TDS:At(11.2)
TDS:Upgrade(26)
TDS:At(20.1)
TDS:VoteSkip(22)
TDS:Place("Soldier", 27.347999572753906, 0.9999706745147705, 9.377832412719727)
TDS:At(20.8)
TDS:Upgrade(27)
TDS:At(21.2)
TDS:Upgrade(27)
TDS:At(21.6)
TDS:Upgrade(27)
TDS:At(23)
TDS:Place("Soldier", 26.529693603515625, 0.9999794960021973, 6.430314540863037)
TDS:At(23.5)
TDS:Upgrade(28)
TDS:At(23.8)
TDS:Upgrade(28)
TDS:At(24.1)
TDS:Upgrade(28)

-- [ Wave 23 ] --
TDS:At(1.3)
TDS:Place("Soldier", 16.72870635986328, 0.9999987483024597, 7.481508731842041)
TDS:At(2.5)
TDS:Upgrade(29)
TDS:At(12.4)
TDS:Upgrade(29)
TDS:At(16.9)
TDS:Upgrade(29)
TDS:At(20.3)
TDS:VoteSkip(23)
TDS:At(20.7)
TDS:Place("Soldier", 17.759904861450195, 0.9999992251396179, 4.610085964202881)
TDS:At(21.2)
TDS:Upgrade(30)
TDS:At(21.5)
TDS:Upgrade(30)
TDS:At(22.3)
TDS:Upgrade(30)
TDS:At(24.8)
TDS:Place("Soldier", 20.096481323242188, 0.9999918937683105, 2.6029229164123535)

-- [ Wave 24 ] --
TDS:At(0.3)
TDS:Upgrade(31)
TDS:At(0.6)
TDS:Upgrade(31)
TDS:At(1.7)
TDS:Upgrade(31)
TDS:At(5)
TDS:Place("Soldier", 27.10857391357422, 0.9999891519546509, 3.359652042388916)
TDS:At(5.8)
TDS:Upgrade(32)
TDS:At(6.2)
TDS:Upgrade(32)
TDS:At(6.7)
TDS:Upgrade(32)
TDS:At(10.3)
TDS:Place("Soldier", 11.662941932678223, 0.9999976754188538, 14.075510025024414)
TDS:At(11.2)
TDS:Upgrade(33)
TDS:At(11.5)
TDS:Upgrade(33)
TDS:At(12.2)
TDS:Upgrade(33)
TDS:At(18)
TDS:Place("Soldier", 24.708337783813477, 0.9999915361404419, 1.4073140621185303)
TDS:At(18.5)
TDS:Upgrade(34)
TDS:At(18.8)
TDS:Upgrade(34)
TDS:At(19.2)
TDS:Upgrade(34)
TDS:At(20.3)
TDS:VoteSkip(24)
TDS:At(22)
TDS:Place("Soldier", 21.911399841308594, 0.9999825954437256, 0.17084169387817383)
TDS:At(22.5)
TDS:Upgrade(35)
TDS:At(22.8)
TDS:Upgrade(35)
TDS:At(23.1)
TDS:Upgrade(35)

-- [ Wave 25 ] --
TDS:At(0.9)
TDS:Place("Soldier", 19.548254013061523, 0.9999958872795105, -1.7827649116516113)
TDS:At(1.7)
TDS:Upgrade(36)
TDS:At(2)
TDS:Upgrade(36)
TDS:At(2.4)
TDS:Upgrade(36)
TDS:At(4.5)
TDS:Place("Soldier", 27.384334564208984, 0.999988317489624, -0.04083824157714844)
TDS:At(5)
TDS:Upgrade(37)
TDS:At(5.4)
TDS:Upgrade(37)
TDS:At(5.9)
TDS:Upgrade(37)
TDS:At(8.3)
TDS:Place("Soldier", 27.445253372192383, 0.9999882578849792, -3.1324806213378906)
TDS:At(9.1)
TDS:Upgrade(38)
TDS:At(9.5)
TDS:Upgrade(38)
TDS:At(15.5)
TDS:Upgrade(38)
TDS:At(18.3)
TDS:Place("Soldier", 24.80485725402832, 0.9999909400939941, -1.631195068359375)
TDS:At(19)
TDS:Upgrade(39)
TDS:At(19.3)
TDS:Upgrade(39)
TDS:At(20.1)
TDS:Upgrade(39)
TDS:At(22.5)
TDS:Place("Soldier", 22.25008201599121, 0.9999935626983643, -3.307522773742676)
TDS:At(23.1)
TDS:VoteSkip(25)
TDS:Upgrade(40)
TDS:At(23.5)
TDS:Upgrade(40)
TDS:At(24.9)
TDS:Upgrade(40)

-- [ Wave 26 ] --
TDS:At(12.2)
TDS:Upgrade(17)
TDS:At(19.9)
TDS:Upgrade(21)
TDS:At(25.3)
TDS:VoteSkip(26)
TDS:At(26.9)
TDS:Upgrade(26)
TDS:At(29.7)
TDS:Upgrade(16)

-- [ Wave 27 ] --
TDS:At(3.5)
TDS:Upgrade(22)
TDS:At(18.5)
TDS:Upgrade(33)
TDS:At(20.3)
TDS:VoteSkip(27)
TDS:At(21.8)
TDS:Upgrade(29)

-- [ Wave 28 ] --
TDS:At(4.7)
TDS:Upgrade(30)
TDS:At(10.1)
TDS:Upgrade(31)
TDS:At(17.1)
TDS:Upgrade(15)
TDS:At(18.1)
TDS:Upgrade(13)
TDS:At(21.2)
TDS:VoteSkip(28)
]==],
    ["Retro Crossroads (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Retro Crossroads", {})

TDS:At(4.3)
TDS:Place("Soldier", -125.88734436035156, -44.53631591796875, 29.07325553894043)
TDS:At(5.1)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.5)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(1)
TDS:Place("Soldier", -122.77825164794922, -44.53631591796875, 29.034299850463867)
TDS:At(4.6)
TDS:VoteSkip(2)
TDS:At(6.1)
TDS:Upgrade(2)
TDS:At(15.2)
TDS:Place("Soldier", -119.69895935058594, -44.53631591796875, 29.00762176513672)

-- [ Wave 3 ] --
TDS:At(4.6)
TDS:VoteSkip(3)
TDS:At(4.8)
TDS:Upgrade(3)
TDS:At(16.3)
TDS:Place("Soldier", -126.15216827392578, -44.486289978027344, 32.114051818847656)
TDS:At(16.8)
TDS:Upgrade(4)

-- [ Wave 4 ] --
TDS:At(4.7)
TDS:VoteSkip(4)
TDS:At(14.3)
TDS:Place("Soldier", -123.13707733154297, -44.53631591796875, 32.05350875854492)
TDS:At(15.3)
TDS:Upgrade(5)

-- [ Wave 5 ] --
TDS:At(1.3)
TDS:Place("Soldier", -120.1288833618164, -44.53631591796875, 32.02064895629883)
TDS:At(4.4)
TDS:VoteSkip(5)
TDS:At(10.3)
TDS:Upgrade(6)
TDS:At(16.6)
TDS:Upgrade(6)

-- [ Wave 6 ] --
TDS:At(4.6)
TDS:VoteSkip(6)
TDS:At(22)
TDS:Upgrade(5)

-- [ Wave 7 ] --
TDS:At(4.6)
TDS:VoteSkip(7)
TDS:At(5.7)
TDS:Upgrade(4)
TDS:At(17.3)
TDS:Upgrade(3)

-- [ Wave 8 ] --
TDS:At(4.5)
TDS:VoteSkip(8)
TDS:At(9.4)
TDS:Upgrade(2)
TDS:At(16.6)
TDS:Upgrade(1)

-- [ Wave 9 ] --
TDS:At(4.4)
TDS:VoteSkip(9)
TDS:At(5)
TDS:Place("Soldier", -124.52991485595703, -44.486289978027344, 34.77062225341797)
TDS:At(5.7)
TDS:Upgrade(7)
TDS:At(18.6)
TDS:Upgrade(7)
TDS:At(22.1)
TDS:Place("Soldier", -121.51992797851562, -44.53631591796875, 34.71244430541992)
TDS:At(22.8)
TDS:Upgrade(8)

-- [ Wave 10 ] --
TDS:At(8.4)
TDS:Upgrade(8)
TDS:At(15.3)
TDS:Place("Soldier", -122.96731567382812, -44.53631591796875, 37.36625671386719)
TDS:At(16)
TDS:Upgrade(9)
TDS:At(16.5)
TDS:Upgrade(9)

-- [ Wave 11 ] --
TDS:At(3.9)
TDS:Place("Soldier", -116.57823181152344, -44.53631591796875, 29.054473876953125)
TDS:At(7.6)
TDS:Upgrade(10)
TDS:At(17.4)
TDS:Upgrade(10)

-- [ Wave 12 ] --
TDS:At(1.3)
TDS:Place("Soldier", -117.08557891845703, -44.53631591796875, 32.017066955566406)
TDS:At(1.9)
TDS:Upgrade(11)
TDS:At(2.2)
TDS:Upgrade(11)
TDS:At(12.3)
TDS:Place("Soldier", -118.48001098632812, -44.53631591796875, 34.706546783447266)
TDS:At(13.6)
TDS:Upgrade(12)
TDS:At(20.3)
TDS:VoteSkip(12)
TDS:At(21.7)
TDS:Upgrade(12)

-- [ Wave 13 ] --
TDS:At(0.9)
TDS:VoteSkip(13)
TDS:Place("Soldier", -119.91451263427734, -44.53631591796875, 37.3584098815918)
TDS:At(1.9)
TDS:Upgrade(13)
TDS:At(2.3)
TDS:Upgrade(13)
TDS:At(12.7)
TDS:Place("Soldier", -124.01081085205078, -44.486289978027344, 40.19575500488281)
TDS:At(13.4)
TDS:Upgrade(14)
TDS:At(13.9)
TDS:Upgrade(14)

-- [ Wave 14 ] --
TDS:At(0.9)
TDS:VoteSkip(14)
TDS:At(2.8)
TDS:Place("Soldier", -126.2025146484375, -44.486289978027344, 42.274078369140625)
TDS:At(3.6)
TDS:Upgrade(15)
TDS:At(4)
TDS:Upgrade(15)
TDS:At(8.9)
TDS:Place("Soldier", -120.98733520507812, -44.53631591796875, 40.182186126708984)
TDS:At(9.6)
TDS:Upgrade(16)
TDS:At(10.1)
TDS:Upgrade(16)
TDS:At(12.8)
TDS:Place("Soldier", -117.97858428955078, -44.53631591796875, 39.7800178527832)
TDS:At(13.9)
TDS:Upgrade(17)
TDS:At(18.8)
TDS:Upgrade(17)

-- [ Wave 15 ] --
TDS:At(0.9)
TDS:VoteSkip(15)
TDS:At(1.8)
TDS:Place("Soldier", -116.60865783691406, -44.53631591796875, 37.06442642211914)
TDS:At(2.6)
TDS:Upgrade(18)
TDS:At(3)
TDS:Upgrade(18)
TDS:At(7.2)
TDS:Place("Soldier", -115.19811248779297, -44.53631591796875, 34.3759651184082)
TDS:At(8)
TDS:Upgrade(19)
TDS:At(12.3)
TDS:Upgrade(19)
TDS:At(19.2)
TDS:Place("Soldier", -114.24320983886719, -44.53631591796875, 30.954158782958984)
TDS:At(19.8)
TDS:Upgrade(20)
TDS:At(21.9)
TDS:Upgrade(20)

-- [ Wave 16 ] --
TDS:At(0.5)
TDS:VoteSkip(16)
TDS:At(4.4)
TDS:Place("Soldier", -122.5398941040039, -44.53631591796875, 42.836700439453125)
TDS:At(5.1)
TDS:Upgrade(21)
TDS:At(5.4)
TDS:Upgrade(21)
TDS:At(8.7)
TDS:Place("Soldier", -124.81878662109375, -44.53631591796875, 44.9521598815918)
TDS:At(16.5)
TDS:Upgrade(22)
TDS:At(24.3)
TDS:Upgrade(22)
TDS:At(26.5)
TDS:Place("Soldier", -121.92162322998047, -44.53631591796875, 45.8121452331543)
TDS:At(27.3)
TDS:Upgrade(23)
TDS:At(27.6)
TDS:Upgrade(23)
TDS:At(34.7)
TDS:Place("Soldier", -119.09056091308594, -44.53631591796875, 42.59479522705078)
TDS:At(35.2)
TDS:Upgrade(24)
TDS:At(35.5)
TDS:Upgrade(24)

-- [ Wave 17 ] --
TDS:At(0.1)
TDS:VoteSkip(17)
TDS:At(0.5)
TDS:Place("Soldier", -117.78569030761719, -44.53631591796875, 45.373287200927734)
TDS:At(1.1)
TDS:Upgrade(25)
TDS:At(1.4)
TDS:Upgrade(25)
TDS:At(5.2)
TDS:Place("Soldier", -113.53045654296875, -44.53631591796875, 36.94948959350586)
TDS:At(5.7)
TDS:Upgrade(26)
TDS:At(6)
TDS:Upgrade(26)
TDS:At(8.2)
TDS:Place("Soldier", -112.18118286132812, -44.53631591796875, 34.23362731933594)
TDS:At(8.9)
TDS:Upgrade(27)
TDS:At(9.4)
TDS:Upgrade(27)
TDS:At(11.7)
TDS:Place("Soldier", -110.48506164550781, -44.53631591796875, 36.7483024597168)
TDS:At(12.3)
TDS:Upgrade(28)
TDS:At(12.6)
TDS:Upgrade(28)
TDS:At(18.3)
TDS:Place("Soldier", -109.30667877197266, -44.53631591796875, 33.33373260498047)
TDS:At(18.9)
TDS:Upgrade(29)
TDS:At(19.2)
TDS:Upgrade(29)

-- [ Wave 18 ] --
TDS:At(0)
TDS:Place("Soldier", -111.17427825927734, -44.53631591796875, 30.918935775756836)
TDS:At(0.2)
TDS:VoteSkip(18)
TDS:At(0.6)
TDS:Upgrade(30)
TDS:At(0.9)
TDS:Upgrade(30)
TDS:At(5.8)
TDS:Upgrade(1)
TDS:At(6.7)
TDS:Upgrade(4)
TDS:At(20.6)
TDS:Upgrade(7)
TDS:At(23.8)
TDS:Upgrade(5)
TDS:At(25.2)
TDS:Upgrade(2)

-- [ Wave 19 ] --
TDS:At(10.8)
TDS:Upgrade(8)
TDS:At(14.1)
TDS:Upgrade(6)
TDS:At(20.1)
TDS:VoteSkip(19)
TDS:At(24.7)
TDS:Upgrade(3)

-- [ Wave 20 ] --
TDS:At(4.9)
TDS:Upgrade(9)
TDS:At(6.1)
TDS:Upgrade(14)
TDS:At(10.7)
TDS:Upgrade(15)
TDS:At(18.3)
TDS:Upgrade(21)
TDS:At(20.1)
TDS:VoteSkip(20)
TDS:At(21.7)
TDS:Upgrade(22)
TDS:At(24)
TDS:Upgrade(23)

-- [ Wave 21 ] --
TDS:At(11.7)
TDS:Upgrade(16)
TDS:At(13.5)
TDS:Upgrade(24)
TDS:At(19.8)
TDS:Upgrade(25)
TDS:At(20.1)
TDS:VoteSkip(21)

-- [ Wave 22 ] --
TDS:At(13.6)
TDS:Upgrade(17)
TDS:At(14.4)
TDS:Upgrade(13)
TDS:At(17.5)
TDS:Upgrade(6)
TDS:At(19.9)
TDS:Upgrade(12)
TDS:At(20.2)
TDS:VoteSkip(22)
TDS:At(20.4)
TDS:Upgrade(11)
TDS:At(21.8)
TDS:Upgrade(18)
TDS:At(22.6)
TDS:Upgrade(10)

-- [ Wave 23 ] --
TDS:At(15.7)
TDS:Upgrade(20)
TDS:At(17.7)
TDS:Upgrade(19)
TDS:At(18.2)
TDS:Upgrade(26)
TDS:At(18.7)
TDS:Upgrade(27)
TDS:At(19.8)
TDS:Upgrade(30)
TDS:At(20.1)
TDS:VoteSkip(23)
TDS:At(21.8)
TDS:Upgrade(28)
TDS:At(22.3)
TDS:Upgrade(29)

-- [ Wave 24 ] --
TDS:At(13.3)
TDS:Upgrade(29)
TDS:At(20.3)
TDS:VoteSkip(24)

-- [ Wave 25 ] --
TDS:At(0.9)
TDS:VoteSkip(25)

-- [ Wave 26 ] --
TDS:At(15)
TDS:Upgrade(1)
TDS:At(15.8)
TDS:Upgrade(2)
TDS:At(16.6)
TDS:Upgrade(4)
TDS:At(17.1)
TDS:Upgrade(5)
TDS:At(25.3)
TDS:VoteSkip(26)
TDS:At(27.4)
TDS:Upgrade(8)
TDS:At(28)
TDS:Upgrade(7)

-- [ Wave 27 ] --
TDS:At(2)
TDS:Upgrade(9)
TDS:At(10.6)
TDS:Upgrade(14)
TDS:At(20.3)
TDS:VoteSkip(27)
]==],
    ["Medieval Times (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:Golden("Soldier", false)
TDS:Mode("Molten")
TDS:GameInfo("Medieval Times", {})

TDS:At(6.4)
TDS:Place("Soldier", 6.579834938049316, 1.000009536743164, 9.49091625213623)
TDS:At(6.9)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.5)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(4.5)
TDS:VoteSkip(2)
TDS:At(19.7)
TDS:Upgrade(1)

-- [ Wave 3 ] --
TDS:At(4.7)
TDS:VoteSkip(3)
TDS:At(17)
TDS:Place("Soldier", 9.59225082397461, 1.000009536743164, 9.466529846191406)
TDS:At(17.9)
TDS:Upgrade(2)

-- [ Wave 4 ] --
TDS:At(4.6)
TDS:VoteSkip(4)
TDS:At(14.3)
TDS:Upgrade(2)

-- [ Wave 5 ] --
TDS:At(1.5)
TDS:Place("Soldier", 12.65533447265625, 1.000009536743164, 9.479653358459473)
TDS:At(3)
TDS:Upgrade(3)
TDS:At(4.5)
TDS:VoteSkip(5)
TDS:At(19)
TDS:Upgrade(3)

-- [ Wave 6 ] --
TDS:At(4.6)
TDS:VoteSkip(6)
TDS:At(16.2)
TDS:Place("Soldier", 15.681217193603516, 1.000009536743164, 9.445838928222656)
TDS:At(17.6)
TDS:Upgrade(4)
TDS:At(21.7)
TDS:Upgrade(4)

-- [ Wave 7 ] --
TDS:At(0.8)
TDS:VoteSkip(7)
TDS:At(19.3)
TDS:Place("Soldier", 18.492660522460938, 1.000009536743164, 8.223472595214844)
TDS:At(20.6)
TDS:Upgrade(5)
TDS:At(21.2)
TDS:Upgrade(5)

-- [ Wave 8 ] --
TDS:At(1)
TDS:VoteSkip(8)
TDS:At(22.3)
TDS:Upgrade(1)

-- [ Wave 9 ] --
TDS:At(1)
TDS:VoteSkip(9)

-- [ Wave 10 ] --
TDS:At(16.1)
TDS:Upgrade(2)

-- [ Wave 11 ] --
TDS:At(17.5)
TDS:Upgrade(3)

-- [ Wave 12 ] --
TDS:At(7.1)
TDS:Upgrade(4)
TDS:At(20.1)
TDS:VoteSkip(12)
TDS:At(22.8)
TDS:Upgrade(5)

-- [ Wave 13 ] --
TDS:At(10.4)
TDS:Place("Soldier", 3.578141212463379, 1.000009536743164, 9.271699905395508)
TDS:At(11.5)
TDS:Upgrade(6)

-- [ Wave 14 ] --
TDS:At(0.4)
TDS:Upgrade(6)
TDS:At(4.6)
TDS:Place("Soldier", 16.08742332458496, 1.000009536743164, 6.424805641174316)
TDS:At(5.8)
TDS:Upgrade(7)
TDS:At(6.2)
TDS:Upgrade(7)
TDS:At(17.5)
TDS:Upgrade(7)
TDS:At(23.7)
TDS:Place("Soldier", 18.489744186401367, 1.000009536743164, 4.534201145172119)

-- [ Wave 15 ] --
TDS:At(0.9)
TDS:Upgrade(8)
TDS:At(1.3)
TDS:Upgrade(8)
TDS:At(19.6)
TDS:Upgrade(8)
TDS:At(20.3)
TDS:VoteSkip(15)

-- [ Wave 16 ] --
TDS:At(5.5)
TDS:Upgrade(6)
TDS:At(17.1)
TDS:Place("Soldier", 13.086530685424805, 1.000009536743164, 6.459794998168945)
TDS:At(18.5)
TDS:Upgrade(9)
TDS:At(26.9)
TDS:Upgrade(9)
TDS:At(35.5)
TDS:Upgrade(9)

-- [ Wave 17 ] --
TDS:At(5.9)
TDS:Place("Soldier", 10.033745765686035, 1.000009536743164, 6.4933366775512695)
TDS:At(7.1)
TDS:Upgrade(10)
TDS:At(7.4)
TDS:Upgrade(10)
TDS:At(8.7)
TDS:Upgrade(10)
TDS:At(14.4)
TDS:Place("Soldier", 6.970060348510742, 1.000009536743164, 6.459892272949219)
TDS:At(15.5)
TDS:Upgrade(11)
TDS:At(16)
TDS:Upgrade(11)
TDS:At(16.6)
TDS:Upgrade(11)
TDS:At(19.7)
TDS:Place("Soldier", 3.88315486907959, 1.000009536743164, 6.2597880363464355)
TDS:At(20.3)
TDS:VoteSkip(17)
TDS:At(20.9)
TDS:Upgrade(12)
TDS:At(21.4)
TDS:Upgrade(12)
TDS:At(21.9)
TDS:Upgrade(12)

-- [ Wave 18 ] --
TDS:At(0.2)
TDS:Place("Soldier", 18.472126007080078, 1.000009536743164, 1.5233612060546875)
TDS:At(1.5)
TDS:Upgrade(13)
TDS:At(1.8)
TDS:Upgrade(13)
TDS:At(13)
TDS:Upgrade(13)
TDS:At(20.3)
TDS:VoteSkip(18)
TDS:At(21.6)
TDS:Place("Soldier", 15.664581298828125, 1.000009536743164, 3.369198799133301)
TDS:At(22.8)
TDS:Upgrade(14)
TDS:At(23.1)
TDS:Upgrade(14)
TDS:At(23.6)
TDS:Upgrade(14)

-- [ Wave 19 ] --
TDS:At(1.7)
TDS:Place("Soldier", 12.618520736694336, 1.000009536743164, 3.4533886909484863)
TDS:At(3)
TDS:Upgrade(15)
TDS:At(3.5)
TDS:Upgrade(15)
TDS:At(4.2)
TDS:Upgrade(15)
TDS:At(14.2)
TDS:Place("Soldier", 9.59371566772461, 1.000009536743164, 3.455641508102417)
TDS:At(15.5)
TDS:Upgrade(16)
TDS:At(16)
TDS:Upgrade(16)
TDS:At(20.3)
TDS:Upgrade(16)
TDS:VoteSkip(19)
TDS:At(23.9)
TDS:Place("Soldier", 6.520321846008301, 1.000009536743164, 3.4474234580993652)
TDS:At(24.7)
TDS:Upgrade(17)

-- [ Wave 20 ] --
TDS:At(0.1)
TDS:Upgrade(17)
TDS:At(0.7)
TDS:Upgrade(17)
TDS:At(3.6)
TDS:Place("Soldier", 3.420046329498291, 1.000009536743164, 3.2617647647857666)
TDS:At(4.2)
TDS:Upgrade(18)
TDS:At(4.6)
TDS:Upgrade(18)
TDS:At(14.1)
TDS:Upgrade(18)
TDS:At(20.3)
TDS:VoteSkip(20)
TDS:At(22.5)
TDS:Place("Soldier", 18.369373321533203, 1.000009536743164, -1.4794707298278809)
TDS:At(23.1)
TDS:Upgrade(19)
TDS:At(23.4)
TDS:Upgrade(19)
TDS:At(23.9)
TDS:Upgrade(19)

-- [ Wave 21 ] --
TDS:At(1.9)
TDS:Place("Soldier", 15.717973709106445, 1.000009536743164, 0.22847270965576172)
TDS:At(2.6)
TDS:Upgrade(20)
TDS:At(3)
TDS:Upgrade(20)
TDS:At(16.2)
TDS:Upgrade(20)
TDS:At(20.2)
TDS:VoteSkip(21)
TDS:At(21.8)
TDS:Place("Soldier", 12.664499282836914, 1.000009536743164, 0.4087820053100586)
TDS:At(22.5)
TDS:Upgrade(21)
TDS:At(22.9)
TDS:Upgrade(21)
TDS:At(23.3)
TDS:Upgrade(21)

-- [ Wave 22 ] --
TDS:At(5.2)
TDS:Place("Soldier", 9.648308753967285, 1.000009536743164, 0.3497133255004883)
TDS:At(8)
TDS:Upgrade(22)
TDS:At(9.1)
TDS:Upgrade(22)
TDS:At(9.7)
TDS:Upgrade(22)
TDS:At(16.3)
TDS:Place("Soldier", 6.6303253173828125, 1.000009536743164, 0.38922595977783203)
TDS:At(17.1)
TDS:Upgrade(23)
TDS:At(17.6)
TDS:Upgrade(23)
TDS:At(19.1)
TDS:Upgrade(23)
TDS:At(20.1)
TDS:VoteSkip(22)
TDS:At(22.9)
TDS:Place("Soldier", 3.5759732723236084, 1.000009536743164, 0.2063760757446289)
TDS:At(23.4)
TDS:Upgrade(24)
TDS:At(23.8)
TDS:Upgrade(24)
TDS:At(24.6)
TDS:Upgrade(24)

-- [ Wave 23 ] --
TDS:At(3.3)
TDS:Upgrade(19)
TDS:At(20.3)
TDS:VoteSkip(23)
TDS:At(21.3)
TDS:Upgrade(13)

-- [ Wave 24 ] --
TDS:At(1.3)
TDS:Upgrade(8)
TDS:At(10.4)
TDS:Upgrade(5)
TDS:At(19.6)
TDS:Upgrade(20)
TDS:At(20.2)
TDS:VoteSkip(24)

-- [ Wave 25 ] --
TDS:At(10.7)
TDS:Upgrade(14)
TDS:At(23.3)
TDS:VoteSkip(25)
TDS:At(25.1)
TDS:Upgrade(7)

-- [ Wave 26 ] --
TDS:At(12.1)
TDS:Upgrade(4)
TDS:At(25.3)
TDS:VoteSkip(26)
TDS:At(26.4)
TDS:Upgrade(21)
]==],
    -- [premium-strats] the build leaves these out of Standard
    ["Sugar Rush (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:GameInfo("Sugar Rush", {})
TDS:Golden("Soldier", false)
TDS:Mode("Molten")

TDS:At(8.3)
TDS:Place("Soldier", -18.193971633911133, 13.219907760620117, -56.905094146728516)
TDS:At(9.3)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.1)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(2.5)
TDS:Place("Soldier", -21.36193084716797, 13.204916954040527, -57.23212432861328)
TDS:At(4)
TDS:VoteSkip(2)
TDS:At(17.2)
TDS:Place("Soldier", -15.08726692199707, 13.244922637939453, -57.43717956542969)

-- [ Wave 3 ] --
TDS:At(4.2)
TDS:VoteSkip(3)
TDS:At(9.7)
TDS:Upgrade(3)
TDS:At(18.8)
TDS:Upgrade(2)

-- [ Wave 4 ] --
TDS:At(4.2)
TDS:VoteSkip(4)
TDS:At(5.5)
TDS:Place("Soldier", -24.370563507080078, 13.217129707336426, -57.30546569824219)
TDS:At(7.6)
TDS:Upgrade(4)
TDS:At(14.7)
TDS:Upgrade(1)

-- [ Wave 5 ] --
TDS:At(4.2)
TDS:VoteSkip(5)
TDS:At(17.9)
TDS:Upgrade(2)

-- [ Wave 6 ] --
TDS:At(4.1)
TDS:VoteSkip(6)
TDS:At(13.2)
TDS:Place("Soldier", -12.042442321777344, 13.267989158630371, -57.398963928222656)
TDS:At(16.4)
TDS:Upgrade(5)
TDS:At(23.2)
TDS:Place("Soldier", -27.427764892578125, 13.227090835571289, -57.551300048828125)

-- [ Wave 7 ] --
TDS:At(4.1)
TDS:VoteSkip(7)
TDS:At(4.2)
TDS:Upgrade(4)
TDS:At(8.4)
TDS:Upgrade(6)
TDS:At(19.3)
TDS:Place("Soldier", -18.003416061401367, 13.22589111328125, -53.87567138671875)

-- [ Wave 8 ] --
TDS:At(4.1)
TDS:VoteSkip(8)
TDS:At(5.9)
TDS:Place("Soldier", -21.130672454833984, 13.220563888549805, -54.13182830810547)
TDS:At(8.9)
TDS:Place("Soldier", -24.301105499267578, 13.230301856994629, -54.20024108886719)
TDS:At(11)
TDS:Upgrade(9)
TDS:At(11.9)
TDS:Upgrade(8)
TDS:At(14.1)
TDS:Upgrade(7)

-- [ Wave 9 ] --
TDS:At(4.2)
TDS:VoteSkip(9)
TDS:At(15.7)
TDS:Upgrade(7)
TDS:At(17.6)
TDS:Place("Soldier", -17.52056312561035, 13.230259895324707, -50.75836944580078)
TDS:At(19.7)
TDS:Place("Soldier", -20.93585777282715, 13.224984169006348, -50.724159240722656)
TDS:At(22.8)
TDS:Place("Soldier", -24.044116973876953, 13.230508804321289, -51.08003234863281)

-- [ Wave 10 ] --
TDS:At(1.7)
TDS:Place("Soldier", -27.353267669677734, 13.239622116088867, -54.43157958984375)
TDS:At(4.6)
TDS:Place("Soldier", -27.067949295043945, 13.239744186401367, -51.30841064453125)
TDS:At(11.5)
TDS:Upgrade(13)
TDS:At(12.8)
TDS:Upgrade(14)
TDS:At(14.7)
TDS:Upgrade(12)
TDS:At(18.3)
TDS:Place("Soldier", -24.27666664123535, 13.184955596923828, -64.89823913574219)

-- [ Wave 11 ] --
TDS:At(2.3)
TDS:Place("Soldier", -21.150896072387695, 13.179716110229492, -64.7212142944336)
TDS:At(8.2)
TDS:Place("Soldier", -18.075681686401367, 13.234209060668945, -65.17879486083984)
TDS:At(12.5)
TDS:Upgrade(3)
TDS:At(19.6)
TDS:Upgrade(5)

-- [ Wave 12 ] --
TDS:At(0.7)
TDS:Upgrade(15)
TDS:At(1.4)
TDS:Upgrade(15)
TDS:At(4)
TDS:Upgrade(16)
TDS:At(5.2)
TDS:Upgrade(17)
TDS:At(21.9)
TDS:Upgrade(15)

-- [ Wave 13 ] --
TDS:At(8.8)
TDS:Upgrade(9)
TDS:At(12.6)
TDS:Upgrade(10)
TDS:At(12.8)
TDS:Upgrade(10)
TDS:At(20.9)
TDS:Upgrade(8)

-- [ Wave 14 ] --
TDS:At(2.4)
TDS:Upgrade(12)
TDS:At(5.3)
TDS:Upgrade(14)
TDS:At(10.5)
TDS:Upgrade(13)
TDS:At(19.7)
TDS:Upgrade(6)
TDS:At(20.2)
TDS:Upgrade(6)

-- [ Wave 15 ] --
TDS:At(20.1)
TDS:VoteSkip(15)

-- [ Wave 16 ] --
TDS:At(0.2)
TDS:VoteSkip(16)
TDS:At(6.6)
TDS:Upgrade(7)
TDS:At(10)
TDS:Upgrade(8)
TDS:At(23.7)
TDS:Upgrade(10)

-- [ Wave 17 ] --
TDS:At(0.8)
TDS:VoteSkip(17)
TDS:At(1.2)
TDS:Upgrade(2)
TDS:At(3.8)
TDS:Upgrade(17)
TDS:At(4.4)
TDS:Upgrade(17)
TDS:At(6.3)
TDS:Upgrade(16)
TDS:At(11.7)
TDS:Upgrade(3)
TDS:At(21)
TDS:Upgrade(9)

-- [ Wave 18 ] --
TDS:At(0.4)
TDS:VoteSkip(18)
TDS:At(2.7)
TDS:Upgrade(11)
TDS:At(2.9)
TDS:Upgrade(11)
TDS:At(3.4)
TDS:Upgrade(11)
TDS:At(21.3)
TDS:Upgrade(12)
TDS:At(23.4)
TDS:Upgrade(14)

-- [ Wave 19 ] --
TDS:At(1.3)
TDS:Upgrade(5)
TDS:At(6.9)
TDS:Upgrade(16)
TDS:At(12.5)
TDS:Upgrade(4)
TDS:At(20.1)
TDS:VoteSkip(19)
TDS:At(23.2)
TDS:Upgrade(4)

-- [ Wave 20 ] --
TDS:At(20)
TDS:VoteSkip(20)
TDS:At(21.5)
TDS:Upgrade(10)

-- [ Wave 21 ] --
TDS:At(17.6)
TDS:Upgrade(11)
TDS:At(20.2)
TDS:VoteSkip(21)

-- [ Wave 22 ] --
TDS:At(11)
TDS:Upgrade(12)
TDS:At(12.1)
TDS:Upgrade(7)
TDS:At(20.1)
TDS:VoteSkip(22)

-- [ Wave 23 ] --
TDS:At(13.7)
TDS:Upgrade(6)
TDS:At(20)
TDS:VoteSkip(23)

-- [ Wave 24 ] --
TDS:At(1.5)
TDS:Upgrade(1)
TDS:At(1.7)
TDS:Upgrade(1)
TDS:At(7)
TDS:Upgrade(5)
TDS:At(14.4)
TDS:Upgrade(9)
TDS:At(23.1)
TDS:Upgrade(8)

-- [ Wave 25 ] --
TDS:At(19.2)
TDS:Upgrade(2)
TDS:At(23.1)
TDS:VoteSkip(25)

-- [ Wave 26 ] --
TDS:At(1.2)
TDS:Upgrade(14)
TDS:At(3.7)
TDS:Place("Soldier", -29.441116333007812, 13.247811317443848, -48.927101135253906)
TDS:At(4.7)
TDS:Upgrade(18)
TDS:At(8.6)
TDS:Upgrade(13)
TDS:At(20.2)
TDS:Upgrade(13)
TDS:At(22.8)
TDS:Upgrade(18)
TDS:At(23.2)
TDS:Upgrade(18)
TDS:At(25)
TDS:VoteSkip(26)
TDS:At(27.3)
TDS:Upgrade(18)

-- [ Wave 27 ] --
TDS:At(0.2)
TDS:Place("Soldier", -28.66360092163086, 13.24639892578125, -45.86445236206055)
TDS:At(1.2)
TDS:Upgrade(19)
TDS:At(1.8)
TDS:Upgrade(19)
TDS:At(2.3)
TDS:Upgrade(19)
TDS:At(8.1)
TDS:Upgrade(19)
]==],
    ["Retro Lighthouse (molten)"] = [==[
TDS:Loadout("Soldier")
TDS:GameInfo("Retro Lighthouse", {})
TDS:Golden("Soldier", false)
TDS:Mode("Molten")

TDS:At(20.8)
TDS:Place("Soldier", -36.77400207519531, -2.3245811462402344e-05, -14.749702453613281)
TDS:At(22.4)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(20.5)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(15.8)
TDS:Place("Soldier", -36.56651306152344, -2.2739171981811523e-05, -11.602603912353516)
TDS:At(20.1)
TDS:VoteSkip(2)
TDS:At(23.7)
TDS:Upgrade(2)

-- [ Wave 3 ] --
TDS:At(20.1)
TDS:VoteSkip(3)
TDS:At(21.6)
TDS:Place("Soldier", -33.58155059814453, -2.2649765014648438e-05, -11.10692024230957)

-- [ Wave 4 ] --
TDS:At(15.3)
TDS:Place("Soldier", -35.063697814941406, -2.364814281463623e-05, -17.229402542114258)
TDS:At(20.1)
TDS:VoteSkip(4)

-- [ Wave 5 ] --
TDS:At(0.8)
TDS:Place("Soldier", -33.89075469970703, -2.2158026695251465e-05, -8.048145294189453)
TDS:At(1.8)
TDS:Upgrade(5)
TDS:At(20.1)
TDS:VoteSkip(5)

-- [ Wave 6 ] --
TDS:At(1.5)
TDS:Upgrade(5)
TDS:At(20.1)
TDS:VoteSkip(6)
TDS:At(21.6)
TDS:Place("Soldier", -36.855098724365234, -2.2232532501220703e-05, -8.526660919189453)
TDS:At(22.7)
TDS:Upgrade(6)

-- [ Wave 7 ] --
TDS:At(3.7)
TDS:Upgrade(4)
TDS:At(20.1)
TDS:VoteSkip(7)
TDS:At(24.1)
TDS:Upgrade(6)

-- [ Wave 8 ] --
TDS:At(5.8)
TDS:Place("Soldier", -39.8409423828125, -2.212822437286377e-05, -7.868888854980469)
TDS:At(6.9)
TDS:Upgrade(7)
TDS:At(20)
TDS:VoteSkip(8)

-- [ Wave 9 ] --
TDS:At(2.1)
TDS:Upgrade(7)
TDS:At(20)
TDS:VoteSkip(9)
TDS:At(21.3)
TDS:Place("Soldier", -39.57012939453125, -2.2619962692260742e-05, -10.89718246459961)
TDS:At(22.4)
TDS:Upgrade(8)
TDS:At(22.7)
TDS:Upgrade(8)

-- [ Wave 10 ] --
TDS:At(1.6)
TDS:Place("Soldier", -39.94102478027344, -2.314150333404541e-05, -14.128192901611328)
TDS:At(2.8)
TDS:Upgrade(9)
TDS:At(13)
TDS:Place("Soldier", -42.878570556640625, -2.2217631340026855e-05, -8.433788299560547)
TDS:At(15.2)
TDS:Upgrade(10)
TDS:At(20)
TDS:VoteSkip(10)
TDS:At(21.5)
TDS:Upgrade(10)

-- [ Wave 11 ] --
TDS:At(2.8)
TDS:Upgrade(2)
TDS:At(5.2)
TDS:Upgrade(3)
TDS:At(20.1)
TDS:VoteSkip(11)

-- [ Wave 12 ] --
TDS:At(4.5)
TDS:Upgrade(1)
TDS:At(19.8)
TDS:Place("Soldier", -43.021297454833984, -2.275407314300537e-05, -11.738031387329102)
TDS:At(20)
TDS:VoteSkip(12)
TDS:At(21.3)
TDS:Upgrade(11)
TDS:At(22.8)
TDS:Upgrade(11)

-- [ Wave 13 ] --
TDS:At(7.5)
TDS:Upgrade(11)
TDS:At(20.1)
TDS:VoteSkip(13)

-- [ Wave 14 ] --
TDS:At(0.3)
TDS:Upgrade(2)
TDS:At(8.2)
TDS:Upgrade(4)
TDS:At(20)
TDS:VoteSkip(14)

-- [ Wave 15 ] --
TDS:At(0.5)
TDS:Upgrade(9)
TDS:At(5)
TDS:Upgrade(9)
TDS:At(20.2)
TDS:VoteSkip(15)
TDS:At(21.7)
TDS:Upgrade(7)

-- [ Wave 16 ] --
TDS:At(24.1)
TDS:Place("Soldier", -39.136619567871094, -2.3633241653442383e-05, -17.18509292602539)
TDS:At(25.3)
TDS:Upgrade(12)
TDS:At(25.6)
TDS:Upgrade(12)
TDS:At(40)
TDS:VoteSkip(16)
TDS:At(41.5)
TDS:Upgrade(12)

-- [ Wave 17 ] --
TDS:At(2.4)
TDS:Upgrade(1)
TDS:At(7.1)
TDS:Place("Soldier", -43.14668655395508, -2.327561378479004e-05, -14.947685241699219)
TDS:At(8)
TDS:Upgrade(13)
TDS:At(8.3)
TDS:Upgrade(13)
TDS:At(12.9)
TDS:Upgrade(13)
TDS:At(20.1)
TDS:VoteSkip(17)

-- [ Wave 18 ] --
TDS:At(3.4)
TDS:Place("Soldier", -42.25789260864258, -2.3752450942993164e-05, -17.926044464111328)
TDS:At(4.3)
TDS:Upgrade(14)
TDS:At(4.7)
TDS:Upgrade(14)
TDS:At(5.2)
TDS:Upgrade(14)
TDS:At(8.9)
TDS:Place("Soldier", -42.898643493652344, -2.4273991584777832e-05, -21.10866355895996)
TDS:At(9.7)
TDS:Upgrade(15)
TDS:At(10)
TDS:Upgrade(15)
TDS:At(10.3)
TDS:Upgrade(15)
TDS:At(20)
TDS:VoteSkip(18)

-- [ Wave 19 ] --
TDS:At(3.5)
TDS:Place("Soldier", -39.57000732421875, -2.4273991584777832e-05, -21.11410903930664)
TDS:At(4.6)
TDS:Upgrade(16)
TDS:At(4.8)
TDS:Upgrade(16)
TDS:At(5.2)
TDS:Upgrade(16)
TDS:At(7.5)
TDS:Place("Soldier", -36.323448181152344, -2.421438694000244e-05, -20.754844665527344)
TDS:At(8.5)
TDS:Upgrade(17)
TDS:At(8.8)
TDS:Upgrade(17)
TDS:At(13.3)
TDS:Upgrade(17)
TDS:At(20.1)
TDS:VoteSkip(19)
TDS:At(21.3)
TDS:Place("Soldier", -33.199790954589844, -2.4259090423583984e-05, -21.017135620117188)
TDS:At(22.3)
TDS:Upgrade(18)
TDS:At(22.8)
TDS:Upgrade(18)
TDS:At(23.3)
TDS:Upgrade(18)

-- [ Wave 20 ] --
TDS:At(1.7)
TDS:Upgrade(8)
TDS:At(18.9)
TDS:Upgrade(10)
TDS:At(20.1)
TDS:VoteSkip(20)

-- [ Wave 21 ] --
TDS:At(1.4)
TDS:Upgrade(12)
TDS:At(12.9)
TDS:Upgrade(4)
TDS:At(20.1)
TDS:VoteSkip(21)
TDS:At(23)
TDS:Upgrade(10)

-- [ Wave 22 ] --
TDS:At(17.6)
TDS:Upgrade(16)
TDS:At(20)
TDS:VoteSkip(22)
TDS:At(21.9)
TDS:Upgrade(17)

-- [ Wave 23 ] --
TDS:At(14)
TDS:Upgrade(4)
TDS:At(20)
TDS:VoteSkip(23)
]==],
    ["Sacred Mountains (fallen)"] = [==[
TDS:Loadout("Trapper", "Gatling Gun", "DJ Booth", "Mercenary Base", "Hacker")
TDS:GameInfo("Sacred Mountains", {})
TDS:Golden("Trapper", false)
TDS:Golden("Gatling Gun", false)
TDS:Golden("Mercenary Base", false)
TDS:Golden("Hacker", false)
TDS:Mode("Fallen")

TDS:At(6.4)
TDS:Place("Trapper", 17.509592056274414, 0.3999936580657959, 18.110889434814453)

-- [ Wave 1 ] --
TDS:At(4.2)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(0.2)
TDS:VoteSkip(2)
TDS:At(22)
TDS:Place("Trapper", 20.693504333496094, 0.3999987542629242, 17.909452438354492)

-- [ Wave 3 ] --
TDS:At(0.7)
TDS:VoteSkip(3)
TDS:At(22.6)
TDS:Upgrade(1)

-- [ Wave 4 ] --
TDS:At(0.4)
TDS:VoteSkip(4)

-- [ Wave 5 ] --
TDS:At(0.1)
TDS:VoteSkip(5)
TDS:At(23.2)
TDS:Upgrade(1)

-- [ Wave 6 ] --
TDS:At(0.5)
TDS:VoteSkip(6)

-- [ Wave 7 ] --
TDS:At(0.1)
TDS:VoteSkip(7)
TDS:At(7.5)
TDS:SetOption(1, "Trap", "Landmine")

-- [ Wave 8 ] --
TDS:At(0.7)
TDS:VoteSkip(8)

-- [ Wave 9 ] --
TDS:At(0.3)
TDS:VoteSkip(9)

-- [ Wave 10 ] --
TDS:At(0.7)
TDS:VoteSkip(10)
TDS:At(12)
TDS:Place("Gatling Gun", 26.40214729309082, 0.40000343322753906, 10.674650192260742)

-- [ Wave 11 ] --
TDS:At(0.5)
TDS:VoteSkip(11)
TDS:At(7.3)
TDS:Upgrade(3)

-- [ Wave 12 ] --
TDS:At(0.6)
TDS:VoteSkip(12)
TDS:At(3.8)
TDS:Place("DJ Booth", 27.077655792236328, 0.3999943137168884, 15.212008476257324)
TDS:At(5.4)
TDS:SetOption(4, "Track", "Green")
TDS:At(6)
TDS:Upgrade(4)
TDS:At(6.8)
TDS:Upgrade(4)

-- [ Wave 13 ] --
TDS:At(0.7)
TDS:VoteSkip(13)
TDS:At(13.3)
TDS:Upgrade(3)

-- [ Wave 14 ] --
TDS:At(0.5)
TDS:VoteSkip(14)

-- [ Wave 15 ] --
TDS:At(0.2)
TDS:VoteSkip(15)
TDS:At(11.6)
TDS:Upgrade(4)

-- [ Wave 16 ] --
TDS:At(0)
TDS:VoteSkip(16)

-- [ Wave 17 ] --
TDS:At(0.5)
TDS:VoteSkip(17)
TDS:At(2.8)
TDS:Upgrade(3)

-- [ Wave 18 ] --
TDS:At(0.6)
TDS:VoteSkip(18)

-- [ Wave 19 ] --
TDS:At(0.8)
TDS:VoteSkip(19)

-- [ Wave 20 ] --
TDS:At(0.8)
TDS:VoteSkip(20)
TDS:At(2.3)
TDS:Upgrade(3)
TDS:At(12.4)
TDS:Upgrade(4)

-- [ Wave 21 ] --
TDS:At(0.3)
TDS:VoteSkip(21)

-- [ Wave 22 ] --
TDS:At(0)
TDS:VoteSkip(22)

-- [ Wave 23 ] --
TDS:At(0)
TDS:VoteSkip(23)

-- [ Wave 24 ] --
TDS:At(0.5)
TDS:VoteSkip(24)

-- [ Wave 25 ] --
TDS:At(0.2)
TDS:VoteSkip(25)
TDS:At(5.3)
TDS:Upgrade(3)
TDS:At(23.4)
TDS:Upgrade(4)

-- [ Wave 26 ] --
TDS:At(0.3)
TDS:VoteSkip(26)

-- [ Wave 27 ] --
TDS:At(0)
TDS:VoteSkip(27)

-- [ Wave 28 ] --
TDS:At(0.8)
TDS:VoteSkip(28)

-- [ Wave 29 ] --
TDS:At(0.5)
TDS:VoteSkip(29)
TDS:At(13.9)
TDS:Upgrade(3)
TDS:At(18.7)
TDS:SetOption(4, "Track", "Red")

-- [ Wave 30 ] --
TDS:At(0.2)
TDS:VoteSkip(30)
TDS:At(5.6)
TDS:Place("Mercenary Base", 21.252710342407227, 0.4000028967857361, 14.063379287719727)
TDS:At(6.8)
TDS:Upgrade(5)
TDS:At(7.2)
TDS:Upgrade(5)
TDS:At(7.9)
TDS:Upgrade(5)
TDS:At(8.7)
TDS:Upgrade(5)
TDS:At(9.7)
TDS:Upgrade(5)
TDS:At(15.9)
TDS:SetOption(5, "Unit 1", "Riot Guard")
TDS:At(17.6)
TDS:SetOption(5, "Unit 2", "Riot Guard")
TDS:At(19.4)
TDS:SetOption(5, "Unit 3", "Riot Guard")

-- [ Wave 31 ] --
TDS:At(0.5)
TDS:VoteSkip(31)
TDS:At(17)
TDS:Upgrade(5)
TDS:At(20.6)
TDS:Place("Mercenary Base", 24.126375198364258, 0.39999622106552124, 19.556100845336914)
TDS:At(21.8)
TDS:Upgrade(6)
TDS:At(22.1)
TDS:Upgrade(6)
TDS:At(22.3)
TDS:Upgrade(6)
TDS:At(22.8)
TDS:Upgrade(6)
TDS:At(23.3)
TDS:Upgrade(6)
TDS:At(23.8)
TDS:Upgrade(6)

-- [ Wave 32 ] --
TDS:At(0.7)
TDS:VoteSkip(32)
TDS:At(2.7)
TDS:SetOption(6, "Unit 1", "Riot Guard")
TDS:At(4.3)
TDS:SetOption(6, "Unit 2", "Riot Guard")
TDS:At(5.9)
TDS:SetOption(6, "Unit 3", "Riot Guard")
TDS:At(9.1)
TDS:Place("Mercenary Base", 33.91657257080078, 0.39999258518218994, 19.22534942626953)
TDS:At(12.1)
TDS:Upgrade(7)
TDS:At(12.3)
TDS:Upgrade(7)
TDS:Upgrade(7)
TDS:At(13.9)
TDS:SetOption(7, "Unit 2", "Grenadier")
TDS:At(16)
TDS:SetOption(7, "Unit 1", "Grenadier")
TDS:At(25.1)
TDS:Upgrade(7)
TDS:At(27.3)
TDS:SetOption(7, "Unit 1", "Riot Guard")

-- [ Wave 33 ] --
TDS:At(0.6)
TDS:VoteSkip(33)
TDS:SetOption(7, "Unit 2", "Riot Guard")
TDS:At(2.9)
TDS:SetOption(7, "Unit 3", "Riot Guard")
TDS:At(5.1)
TDS:Upgrade(7)
TDS:At(18.3)
TDS:Upgrade(7)

-- [ Wave 34 ] --
TDS:At(0.8)
TDS:VoteSkip(34)
TDS:At(4.7)
TDS:Place("Hacker", -21.314533233642578, -0.6000101566314697, -11.862354278564453)
TDS:At(6.4)
TDS:Upgrade(8)
TDS:At(7)
TDS:Upgrade(8)
TDS:At(7.7)
TDS:Upgrade(8)
TDS:At(8.4)
TDS:Upgrade(8)
TDS:At(23.3)
TDS:Upgrade(8, 2)

-- [ Wave 35 ] --
TDS:At(0.2)
TDS:VoteSkip(35)

-- [ Wave 36 ] --
TDS:At(0.5)
TDS:VoteSkip(36)
TDS:At(9.6)
TDS:Upgrade(1)
TDS:At(10.3)
TDS:Upgrade(1)
TDS:At(11.5)
TDS:SetOption(1, "Trap", "Bear Traps")
TDS:At(13)
TDS:Upgrade(2)
TDS:At(13.3)
TDS:Upgrade(2)
TDS:At(13.5)
TDS:Upgrade(2)
TDS:Upgrade(2)
TDS:At(14.7)
TDS:SetOption(2, "Trap", "Bear Traps")

-- [ Wave 37 ] --
TDS:At(0)
TDS:VoteSkip(37)
TDS:At(6.8)
TDS:Ability(8, "Hologram Tower", {towerPosition = Vector3.new(16.14864158630371, -0.10497824102640152, 13.588297843933105), towerToClone = 3})

-- [ Wave 38 ] --
TDS:At(0.8)
TDS:VoteSkip(38)
TDS:At(11.8)
TDS:Place("Trapper", 13.957588195800781, 0.3999861180782318, 18.288921356201172)
TDS:At(13.3)
TDS:Upgrade(9)
TDS:At(13.5)
TDS:Upgrade(9)
TDS:At(13.8)
TDS:Upgrade(9)
TDS:At(14)
TDS:Upgrade(9)
TDS:At(15)
TDS:SetOption(9, "Trap", "Bear Traps")
TDS:At(17.2)
TDS:Place("Trapper", 10.839686393737793, 0.39999207854270935, 17.11651611328125)
TDS:At(18.7)
TDS:Upgrade(10)
TDS:At(19.6)
TDS:Upgrade(10)
TDS:At(20.1)
TDS:Upgrade(10)
TDS:At(20.6)
TDS:Upgrade(10)
TDS:At(21.5)
TDS:SetOption(10, "Trap", "Bear Traps")
TDS:At(24.8)
TDS:Place("Trapper", 18.78572654724121, 0.3999936580657959, 21.088808059692383)
TDS:At(25.8)
TDS:Upgrade(11)
TDS:At(26)
TDS:Upgrade(11)
TDS:At(26.2)
TDS:Upgrade(11)
TDS:At(26.5)
TDS:Upgrade(11)
TDS:At(28)
TDS:SetOption(11, "Trap", "Bear Traps")
TDS:At(32)
TDS:Place("Trapper", 7.65526008605957, 0.399998277425766, 23.999855041503906)
TDS:At(33)
TDS:Upgrade(12)
TDS:At(33.3)
TDS:Upgrade(12)
TDS:At(33.4)
TDS:Upgrade(12)
TDS:At(33.6)
TDS:Upgrade(12)
TDS:At(35.4)
TDS:SetOption(12, "Trap", "Bear Traps")
TDS:At(38)
TDS:Place("Trapper", 10.285507202148438, 0.3999948799610138, 26.040847778320312)
TDS:At(39.1)
TDS:Upgrade(13)
TDS:At(39.3)
TDS:Upgrade(13)
TDS:At(39.4)
TDS:Upgrade(13)
TDS:At(39.6)
TDS:Upgrade(13)
TDS:At(40.7)
TDS:SetOption(13, "Trap", "Bear Traps")

-- [ Wave 39 ] --
TDS:At(0.6)
TDS:VoteSkip(39)
TDS:At(6.9)
TDS:Place("Hacker", -20.543916702270508, -0.6000101566314697, -14.877755165100098)
TDS:At(8.5)
TDS:Upgrade(14)
TDS:At(8.8)
TDS:Upgrade(14)
TDS:At(9.6)
TDS:Upgrade(14)
TDS:At(10.1)
TDS:Upgrade(14)
TDS:At(11.2)
TDS:Upgrade(14, 2)

-- [ Wave 40 ] --
TDS:At(0.3)
TDS:VoteSkip(40)
]==],
    -- [/premium-strats]
    ["The Heights (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("The Heights", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

-- [ Wave 1 ] --
TDS:At(5.3)
TDS:Place("Scout", -8.901269912719727, 1.4870851039886475, 19.779857635498047)
TDS:At(6.4)
TDS:Upgrade(1)
TDS:At(7.2)
TDS:Upgrade(1)

-- [ Wave 2 ] --
TDS:At(3.8)
TDS:Place("Scout", -6.481823921203613, 1.399980068206787, 5.5403547286987305)
TDS:At(5.1)
TDS:Upgrade(2)
TDS:At(13.4)
TDS:Upgrade(2)

-- [ Wave 3 ] --
TDS:At(15.3)
TDS:Place("Scout", -11.369377136230469, 1.4870944023132324, 17.8142147064209)
TDS:At(17.7)
TDS:Upgrade(3)
TDS:At(18.1)
TDS:Upgrade(3)

-- [ Wave 5 ] --
TDS:At(7.9)
TDS:Place("Scout", -3.2873828411102295, 0.49999022483825684, 5.4685587882995605)
TDS:At(12.2)
TDS:Place("Scout", -0.520747184753418, 0.9999854564666748, 9.059799194335938)
TDS:At(17.2)
TDS:Place("Scout", -9.558467864990234, 1.3999799489974976, 5.424309253692627)
TDS:At(20.7)
TDS:Place("Scout", 2.567915916442871, 1.0336074829101562, 9.603622436523438)

-- [ Wave 6 ] --
TDS:At(2.3)
TDS:Place("Scout", -7.288715839385986, 1.399970293045044, 2.427361011505127)
TDS:At(5.9)
TDS:Place("Scout", -0.740942120552063, 0.8099966049194336, 3.8396294116973877)
TDS:At(10.5)
TDS:Place("Scout", -13.093703269958496, 1.4871031045913696, 13.71401596069336)
TDS:At(13.7)
TDS:Place("Scout", -14.318592071533203, 1.4870901107788086, 16.703527450561523)
TDS:At(15.6)
TDS:Upgrade(1)
TDS:At(21)
TDS:VoteSkip(6)

-- [ Wave 7 ] --
TDS:VoteSkip(7)
TDS:At(5.5)
TDS:Upgrade(11)
TDS:At(5.8)
TDS:Upgrade(11)
TDS:At(19.9)
TDS:Place("Scout", -10.501687049865723, 1.3999699354171753, 2.4387879371643066)
TDS:At(21.3)
TDS:Upgrade(12)
TDS:At(21.5)
TDS:Upgrade(12)
TDS:At(23.4)
TDS:Upgrade(12)

-- [ Wave 8 ] --
TDS:VoteSkip(8)
TDS:At(12)
TDS:Upgrade(7)
TDS:At(12.3)
TDS:Upgrade(7)
TDS:At(23.5)
TDS:Upgrade(3)

-- [ Wave 9 ] --
TDS:At(0)
TDS:VoteSkip(9)
TDS:At(6.6)
TDS:Place("Scout", -11.093160629272461, 0.9999827146530151, -0.5386753082275391)
TDS:At(10.3)
TDS:Upgrade(10)
TDS:At(10.5)
TDS:Upgrade(10)
TDS:At(13.1)
TDS:Upgrade(4)
TDS:At(13.4)
TDS:Upgrade(4)
TDS:At(19.8)
TDS:Upgrade(9)
TDS:At(20.1)
TDS:Upgrade(9)

-- [ Wave 10 ] --
TDS:At(0)
TDS:VoteSkip(10)
TDS:At(1.4)
TDS:Upgrade(4)
TDS:At(21.9)
TDS:Upgrade(1)

-- [ Wave 11 ] --
TDS:At(0)
TDS:VoteSkip(11)
TDS:At(21.9)
TDS:Upgrade(3)

-- [ Wave 12 ] --
TDS:At(0)
TDS:VoteSkip(12)
TDS:At(15.5)
TDS:Upgrade(5)
TDS:At(15.7)
TDS:Upgrade(5)

-- [ Wave 13 ] --
TDS:At(0)
TDS:VoteSkip(13)
TDS:At(6.7)
TDS:Upgrade(11)
TDS:At(11.2)
TDS:Upgrade(5)
TDS:At(14.8)
TDS:Upgrade(6)
TDS:At(15.1)
TDS:Upgrade(6)

-- [ Wave 14 ] --
TDS:At(0)
TDS:VoteSkip(14)
TDS:At(9.1)
TDS:Upgrade(11)
TDS:At(15.2)
TDS:Upgrade(7)
TDS:At(24)
TDS:Upgrade(5)

-- [ Wave 15 ] --
TDS:At(0)
TDS:VoteSkip(15)
TDS:At(12.1)
TDS:Upgrade(8)
TDS:At(12.5)
TDS:Upgrade(8)
TDS:At(21.9)
TDS:Upgrade(12)

-- [ Wave 16 ] --
TDS:At(0)
TDS:VoteSkip(16)
TDS:At(3)
TDS:Upgrade(8)
TDS:At(8.8)
TDS:Upgrade(4)
TDS:At(23)
TDS:Upgrade(10)
TDS:At(27.2)
TDS:Upgrade(10)

-- [ Wave 17 ] --
TDS:At(0)
TDS:VoteSkip(17)
TDS:At(2.1)
TDS:Upgrade(9)
TDS:At(19.9)
TDS:Upgrade(2)
TDS:At(23.5)
TDS:Upgrade(2)

-- [ Wave 18 ] --
TDS:At(0)
TDS:VoteSkip(18)
TDS:At(3.1)
TDS:Upgrade(7)
TDS:At(18.8)
TDS:Upgrade(13)
TDS:At(19.1)
TDS:Upgrade(13)
TDS:At(19.6)
TDS:Upgrade(13)
TDS:At(22.5)
TDS:Upgrade(13)

-- [ Wave 19 ] --
TDS:At(0)
TDS:VoteSkip(19)
TDS:At(0.4)
TDS:Upgrade(8)
TDS:At(11.4)
TDS:Upgrade(9)
TDS:At(21.8)
TDS:Upgrade(6)
TDS:At(23.9)
TDS:Upgrade(6)

-- [ Wave 20 ] --
TDS:At(0)
TDS:VoteSkip(20)
TDS:At(8.6)
TDS:Place("Scout", -11.9105863571167, 1.4870935678482056, 20.893953323364258)
TDS:At(9.5)
TDS:Upgrade(14)
TDS:At(9.9)
TDS:Upgrade(14)
TDS:At(10.5)
TDS:Upgrade(14)
TDS:At(18.3)
TDS:Upgrade(14)
TDS:At(23.5)
TDS:Place("Scout", -7.451815128326416, 1.4999829530715942, -1.1904845237731934)
TDS:At(24.7)
TDS:Upgrade(15)
TDS:At(25.1)
TDS:Upgrade(15)
TDS:At(34.6)
TDS:Upgrade(15)
TDS:At(48.4)
TDS:Upgrade(15)
TDS:At(52.3)
TDS:Place("Scout", -9.809131622314453, 0.9999935626983643, -3.7984447479248047)
TDS:At(53.4)
TDS:Upgrade(16)
TDS:At(53.6)
TDS:Upgrade(16)
TDS:At(53.7)
TDS:Upgrade(16)
TDS:At(53.9)
TDS:Upgrade(16)
TDS:At(55.8)
TDS:Place("Scout", -4.227814197540283, 1.4999836683273315, -1.4042720794677734)
TDS:At(56.8)
TDS:Upgrade(17)
TDS:At(57)
TDS:Upgrade(17)
TDS:At(57.2)
TDS:Upgrade(17)
TDS:Upgrade(17)
TDS:At(59.6)
TDS:Place("Scout", -7.549176216125488, 4.200000762939453, -4.54210090637207)
TDS:At(60.5)
TDS:Upgrade(18)
TDS:At(60.7)
TDS:Upgrade(18)
TDS:Upgrade(18)
TDS:At(61.1)
TDS:Upgrade(18)
]==],
    ["Summer Castle (easy)"] = [==[
TDS:Loadout("Scout")
TDS:GameInfo("Summer Castle", {})
TDS:Golden("Scout", false)
TDS:Mode("Easy")

TDS:At(15.9)
TDS:Place("Scout", 10.445606231689453, 0.9731841087341309, 27.139732360839844)
TDS:At(16.6)
TDS:Upgrade(1)
TDS:At(16.9)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(4.1)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(4.1)
TDS:VoteSkip(2)
TDS:At(5.8)
TDS:Place("Scout", 10.606557846069336, 0.9758062362670898, 30.180908203125)
TDS:At(6.9)
TDS:Upgrade(2)
TDS:At(12.8)
TDS:Place("Scout", 10.118341445922852, 0.9702880382537842, 24.039344787597656)

-- [ Wave 3 ] --
TDS:At(4.1)
TDS:VoteSkip(3)
TDS:At(14)
TDS:Upgrade(3)
TDS:At(14.2)
TDS:Upgrade(3)

-- [ Wave 4 ] --
TDS:At(4.1)
TDS:VoteSkip(4)
TDS:At(6.7)
TDS:Place("Scout", 13.42391586303711, 0.9759573936462402, 25.505990982055664)
TDS:At(7.7)
TDS:Upgrade(4)
TDS:At(8)
TDS:Upgrade(4)
TDS:At(10.5)
TDS:Place("Scout", 7.289499282836914, 0.9681150913238525, 26.174827575683594)
TDS:At(13.4)
TDS:Upgrade(5)
TDS:At(20.6)
TDS:Place("Scout", 13.423831939697266, 0.9784481525421143, 28.65904998779297)
TDS:At(21.5)
TDS:Upgrade(6)
TDS:At(21.8)
TDS:Upgrade(6)

-- [ Wave 5 ] --
TDS:At(4.2)
TDS:VoteSkip(5)
TDS:At(4.6)
TDS:Place("Scout", 7.484222412109375, 0.9707629680633545, 29.190235137939453)
TDS:At(5.5)
TDS:Upgrade(7)
TDS:At(19.1)
TDS:Upgrade(2)

-- [ Wave 6 ] --
TDS:At(1.9)
TDS:Upgrade(7)
TDS:At(4.1)
TDS:VoteSkip(6)
TDS:At(7.6)
TDS:Place("Scout", 16.599559783935547, 0.9805185794830322, 25.794597625732422)
TDS:At(8.8)
TDS:Upgrade(8)
TDS:At(9.6)
TDS:Upgrade(8)

-- [ Wave 7 ] --
TDS:At(0)
TDS:VoteSkip(7)
TDS:At(0.1)
TDS:Place("Scout", 16.547794342041016, 0.9829423427581787, 28.95203971862793)
TDS:At(1)
TDS:Upgrade(9)
TDS:At(1.4)
TDS:Upgrade(9)
TDS:At(5)
TDS:Place("Scout", 13.373138427734375, 0.9809188842773438, 31.874065399169922)
TDS:At(6)
TDS:Upgrade(10)
TDS:At(6.3)
TDS:Upgrade(10)
TDS:At(14.7)
TDS:Place("Scout", 16.768695831298828, 0.9856178760528564, 31.95709228515625)
TDS:At(20.9)
TDS:Upgrade(11)
TDS:At(21.1)
TDS:Upgrade(11)

-- [ Wave 8 ] --
TDS:At(0)
TDS:VoteSkip(8)
TDS:At(6)
TDS:Place("Scout", 8.319601058959961, 0.9743378162384033, 32.272274017333984)
TDS:At(6.9)
TDS:Upgrade(12)
TDS:At(7.2)
TDS:Upgrade(12)
TDS:At(10.2)
TDS:Place("Scout", 6.687435150146484, 0.9646730422973633, 22.85780143737793)
TDS:At(11.1)
TDS:Upgrade(13)
TDS:At(11.4)
TDS:Upgrade(13)
TDS:At(14.9)
TDS:Place("Scout", 4.87193489074707, 0.9700191020965576, 32.76068878173828)

-- [ Wave 9 ] --
TDS:At(0)
TDS:VoteSkip(9)
TDS:At(0.6)
TDS:Upgrade(11)
TDS:At(3.3)
TDS:Place("Scout", 4.407978057861328, 0.9668300151824951, 29.525283813476562)
TDS:At(4.3)
TDS:Upgrade(15)
TDS:At(7.8)
TDS:Place("Scout", 4.209474563598633, 0.9638168811798096, 26.054157257080078)
TDS:At(8.6)
TDS:Upgrade(16)
TDS:At(15.1)
TDS:Upgrade(16)
TDS:At(19)
TDS:Upgrade(14)
TDS:At(19.3)
TDS:Upgrade(14)

-- [ Wave 10 ] --
TDS:At(0)
TDS:VoteSkip(10)
TDS:At(0.4)
TDS:Upgrade(9)

-- [ Wave 11 ] --
TDS:At(0)
TDS:VoteSkip(11)
TDS:At(0.3)
TDS:Upgrade(11)

-- [ Wave 12 ] --
TDS:At(0)
TDS:VoteSkip(12)
TDS:At(1.3)
TDS:Upgrade(9)
TDS:At(24.7)
TDS:Upgrade(10)

-- [ Wave 13 ] --
TDS:At(0)
TDS:VoteSkip(13)
TDS:At(0.4)
TDS:Upgrade(10)
TDS:At(21.3)
TDS:Upgrade(6)

-- [ Wave 14 ] --
TDS:At(0)
TDS:VoteSkip(14)
TDS:At(5.2)
TDS:Upgrade(4)
TDS:At(20.7)
TDS:Upgrade(2)

-- [ Wave 15 ] --
TDS:At(0)
TDS:VoteSkip(15)
TDS:At(11)
TDS:Upgrade(2)
TDS:At(19.4)
TDS:Upgrade(1)
TDS:At(22.3)
TDS:Upgrade(8)

-- [ Wave 16 ] --
TDS:At(0)
TDS:VoteSkip(16)
TDS:At(2.2)
TDS:Upgrade(14)
TDS:At(9.3)
TDS:Upgrade(7)
TDS:At(22.7)
TDS:Upgrade(15)
TDS:At(23.1)
TDS:Upgrade(15)

-- [ Wave 17 ] --
TDS:At(0)
TDS:VoteSkip(17)
TDS:At(7.7)
TDS:Upgrade(8)
TDS:At(12.1)
TDS:Upgrade(6)
TDS:At(23.6)
TDS:Upgrade(1)

-- [ Wave 18 ] --
TDS:VoteSkip(18)
TDS:At(2)
TDS:Upgrade(3)
TDS:At(6.5)
TDS:Upgrade(12)
TDS:At(19.7)
TDS:Upgrade(7)
TDS:At(24.2)
TDS:Upgrade(5)
TDS:At(24.5)
TDS:Upgrade(5)

-- [ Wave 19 ] --
TDS:VoteSkip(19)
TDS:At(0.6)
TDS:Upgrade(5)
TDS:At(16.5)
TDS:Upgrade(4)
TDS:At(21.4)
TDS:Upgrade(3)

-- [ Wave 20 ] --
TDS:At(0)
TDS:VoteSkip(20)
TDS:At(5.1)
TDS:Upgrade(12)
TDS:At(9.1)
TDS:Upgrade(14)
TDS:At(24)
TDS:Upgrade(15)
TDS:At(36.9)
TDS:Upgrade(16)
TDS:At(37.4)
TDS:Upgrade(16)
TDS:At(39.8)
TDS:Upgrade(13)
TDS:At(40.4)
TDS:Upgrade(13)
TDS:At(43.9)
TDS:Place("Scout", 19.690078735351562, 0.9860134124755859, 27.411788940429688)
TDS:At(45)
TDS:Upgrade(17)
TDS:At(45.3)
TDS:Upgrade(17)
TDS:At(45.7)
TDS:Upgrade(17)
TDS:At(46.1)
TDS:Upgrade(17)
TDS:At(49.4)
TDS:Place("Scout", 9.48651123046875, 0.9670684337615967, 21.055173873901367)
TDS:At(50.4)
TDS:Upgrade(18)
TDS:At(50.7)
TDS:Upgrade(18)
TDS:At(51.1)
TDS:Upgrade(18)
TDS:At(51.7)
TDS:Upgrade(18)
TDS:At(54.1)
TDS:Place("Scout", 4.147268295288086, 0.9598550796508789, 21.146690368652344)
TDS:At(55.2)
TDS:Upgrade(19)
TDS:At(55.4)
TDS:Upgrade(19)
TDS:At(55.5)
TDS:Upgrade(19)
TDS:At(55.7)
TDS:Upgrade(19)
TDS:At(59.3)
TDS:Place("Scout", 22.711101531982422, 0.9882771968841553, 25.1856632232666)
TDS:At(60.2)
TDS:Upgrade(20)
TDS:At(60.4)
TDS:Upgrade(20)
TDS:At(60.6)
TDS:Upgrade(20)
TDS:At(60.8)
TDS:Upgrade(20)
TDS:At(63.8)
TDS:Place("Scout", -2.6047286987304688, 0.9526159763336182, 23.645587921142578)
TDS:At(64.7)
TDS:Upgrade(21)
TDS:At(65)
TDS:Upgrade(21)
TDS:Upgrade(21)
TDS:At(65.2)
TDS:Upgrade(21)
]==],
    -- Auto Progression's fourth farm map (Scouts on Easy, recorded by the user)
    -- Auto Progression's third farm map (Scouts on Easy, recorded by the user)
    -- Auto Progression's second farm map (Scouts on Easy, recorded by the user)
    ["Gem farm (hardcore)"] = [==[
TDS:Loadout("Farm", "Boomerang", "Crook Boss")
TDS:GameInfo("Wretched Front", {})
TDS:Golden("Boomerang", false)
TDS:Mode("Hardcore")

TDS:At(11)
TDS:Place("Farm", 3.571702003479004, 1.4607212543487549, 42.66636276245117)
TDS:At(12.1)
TDS:Upgrade(1)
TDS:At(14.4)
TDS:Place("Farm", 4.05979585647583, 1.4023518562316895, 37.73711395263672)

-- [ Wave 1 ] --
TDS:At(1.2)
TDS:Upgrade(2)
TDS:At(4.1)
TDS:VoteSkip(1)
TDS:At(8.3)
TDS:Place("Farm", 3.3115930557250977, 1.4236961603164673, 34.21681213378906)

-- [ Wave 2 ] --
TDS:At(0.6)
TDS:Upgrade(3)
TDS:At(5.1)
TDS:VoteSkip(2)
TDS:At(6.7)
TDS:Upgrade(3)

-- [ Wave 3 ] --
TDS:At(5)
TDS:VoteSkip(3)
TDS:At(7.2)
TDS:Place("Boomerang", 7.2754974365234375, 1.3301541805267334, 22.542695999145508)
TDS:At(8.5)
TDS:Upgrade(4)

-- [ Wave 4 ] --
TDS:At(6.1)
TDS:VoteSkip(4)
TDS:At(8.1)
TDS:Upgrade(4)

-- [ Wave 5 ] --
TDS:At(0.5)
TDS:Upgrade(2)
TDS:At(6.1)
TDS:VoteSkip(5)
TDS:At(7.7)
TDS:Upgrade(1)

-- [ Wave 6 ] --
TDS:At(0.7)
TDS:Place("Farm", -4.682290554046631, 1.5036782026290894, 32.730560302734375)
TDS:At(2)
TDS:Upgrade(5)
TDS:At(6.2)
TDS:VoteSkip(6)
TDS:At(7.6)
TDS:Upgrade(5)
TDS:At(9.5)
TDS:Place("Farm", -4.880768775939941, 1.4981496334075928, 28.868824005126953)

-- [ Wave 7 ] --
TDS:At(0.6)
TDS:Upgrade(6)
TDS:At(2.7)
TDS:Upgrade(6)
TDS:At(5.2)
TDS:Place("Farm", -0.7835993766784668, 1.466731071472168, 31.860782623291016)
TDS:At(8.1)
TDS:VoteSkip(7)
TDS:At(10)
TDS:Upgrade(7)

-- [ Wave 8 ] --
TDS:At(0.5)
TDS:Upgrade(7)
TDS:At(5.6)
TDS:Place("Farm", 2.6934046745300293, 1.428755760192871, 29.793821334838867)
TDS:At(6.7)
TDS:Upgrade(8)
TDS:At(7.1)
TDS:Upgrade(8)
TDS:At(8.2)
TDS:VoteSkip(8)
TDS:At(11.1)
TDS:Place("Farm", 7.183655738830566, 1.3541123867034912, 35.856964111328125)
TDS:At(12)
TDS:Upgrade(9)

-- [ Wave 9 ] --
TDS:At(8.2)
TDS:VoteSkip(9)
TDS:At(11.6)
TDS:Upgrade(4)

-- [ Wave 10 ] --
TDS:At(0.5)
TDS:Upgrade(9)
TDS:At(3.8)
TDS:Place("Farm", -4.610074043273926, 1.3766820430755615, 40.3141975402832)
TDS:At(4.7)
TDS:Upgrade(10)
TDS:At(5.2)
TDS:Upgrade(10)
TDS:At(6)
TDS:VoteSkip(10)
TDS:At(6.9)
TDS:Place("Farm", -12.422245979309082, 1.3316282033920288, 36.564090728759766)
TDS:At(7.9)
TDS:Upgrade(11)
TDS:At(8.1)
TDS:Upgrade(11)

-- [ Wave 11 ] --
TDS:At(3.7)
TDS:Place("Crook Boss", 6.5100812911987305, 1.3898687362670898, 28.207157135009766)
TDS:At(6)
TDS:VoteSkip(11)
TDS:At(7.9)
TDS:Upgrade(11)

-- [ Wave 12 ] --
TDS:At(1.3)
TDS:Upgrade(12)
TDS:At(5.2)
TDS:Upgrade(5)
TDS:At(6)
TDS:VoteSkip(12)

-- [ Wave 13 ] --
TDS:At(1)
TDS:Upgrade(6)
TDS:At(2.3)
TDS:Upgrade(8)
TDS:At(3.7)
TDS:Upgrade(7)
TDS:At(6.3)
TDS:VoteSkip(13)

-- [ Wave 14 ] --
TDS:At(0.3)
TDS:Upgrade(12)
TDS:At(7.9)
TDS:Place("Crook Boss", 3.928802967071533, 1.3482915163040161, 22.13632583618164)
TDS:At(8.1)
TDS:VoteSkip(14)

-- [ Wave 15 ] --
TDS:At(1.1)
TDS:Upgrade(13)
TDS:At(1.8)
TDS:Upgrade(13)
TDS:At(8.2)
TDS:VoteSkip(15)
TDS:At(9.9)
TDS:Upgrade(2)

-- [ Wave 16 ] --
TDS:At(0.8)
TDS:Upgrade(3)
TDS:At(1.8)
TDS:Upgrade(1)
TDS:At(2.9)
TDS:Upgrade(9)
TDS:At(5.7)
TDS:Upgrade(10)
TDS:At(16.2)
TDS:VoteSkip(16)

-- [ Wave 17 ] --
TDS:At(6.8)
TDS:Upgrade(4)
TDS:At(16.1)
TDS:VoteSkip(17)

-- [ Wave 18 ] --
TDS:At(4.2)
TDS:Place("Crook Boss", 0.914252758026123, 1.378504753112793, 22.04336929321289)
TDS:At(5.5)
TDS:Upgrade(14)
TDS:At(6.1)
TDS:Upgrade(14)
TDS:At(11.1)
TDS:VoteSkip(18)

-- [ Wave 19 ] --
TDS:At(27.6)
TDS:Place("Crook Boss", 10.29399585723877, 1.2693370580673218, 22.38302993774414)
TDS:At(30.1)
TDS:VoteSkip(19)

-- [ Wave 20 ] --
TDS:At(11.2)
TDS:VoteSkip(20)

-- [ Wave 21 ] --
TDS:At(0.4)
TDS:Upgrade(12)
TDS:At(2.5)
TDS:Upgrade(15)
TDS:At(3)
TDS:Upgrade(15)
TDS:At(11.2)
TDS:VoteSkip(21)

-- [ Wave 22 ] --
TDS:At(15.2)
TDS:VoteSkip(22)

-- [ Wave 23 ] --
TDS:At(2.6)
TDS:Upgrade(14)
TDS:At(15.1)
TDS:VoteSkip(23)

-- [ Wave 24 ] --
TDS:At(15.1)
TDS:VoteSkip(24)
TDS:At(18.9)
TDS:Upgrade(13)

-- [ Wave 25 ] --
TDS:At(15.1)
TDS:VoteSkip(25)

-- [ Wave 26 ] --
TDS:At(6.8)
TDS:VoteSkip(26)

-- [ Wave 27 ] --
TDS:At(8.2)
TDS:VoteSkip(27)

-- [ Wave 28 ] --
TDS:At(10.1)
TDS:VoteSkip(28)
]==],
    ["Tower XP (hardcore)"] = [==[
TDS:Loadout("Farm", "Boomerang", "Crook Boss")
TDS:GameInfo("Wretched Front", {})
TDS:Golden("Boomerang", false)
TDS:Mode("Hardcore")

TDS:At(11)
TDS:Place("Farm", 3.571702003479004, 1.4607212543487549, 42.66636276245117)
TDS:At(12.1)
TDS:Upgrade(1)
TDS:At(14.4)
TDS:Place("Farm", 4.05979585647583, 1.4023518562316895, 37.73711395263672)

-- [ Wave 1 ] --
TDS:At(1.2)
TDS:Upgrade(2)
TDS:At(4.1)
TDS:VoteSkip(1)
TDS:At(8.3)
TDS:Place("Farm", 3.3115930557250977, 1.4236961603164673, 34.21681213378906)

-- [ Wave 2 ] --
TDS:At(0.6)
TDS:Upgrade(3)
TDS:At(5.1)
TDS:VoteSkip(2)
TDS:At(6.7)
TDS:Upgrade(3)

-- [ Wave 3 ] --
TDS:At(5)
TDS:VoteSkip(3)
TDS:At(7.2)
TDS:Place("Boomerang", 7.2754974365234375, 1.3301541805267334, 22.542695999145508)
TDS:At(8.5)
TDS:Upgrade(4)

-- [ Wave 4 ] --
TDS:At(6.1)
TDS:VoteSkip(4)
TDS:At(8.1)
TDS:Upgrade(4)

-- [ Wave 5 ] --
TDS:At(0.5)
TDS:Upgrade(2)
TDS:At(6.1)
TDS:VoteSkip(5)
TDS:At(7.7)
TDS:Upgrade(1)

-- [ Wave 6 ] --
TDS:At(0.7)
TDS:Place("Farm", -4.682290554046631, 1.5036782026290894, 32.730560302734375)
TDS:At(2)
TDS:Upgrade(5)
TDS:At(6.2)
TDS:VoteSkip(6)
TDS:At(7.6)
TDS:Upgrade(5)
TDS:At(9.5)
TDS:Place("Farm", -4.880768775939941, 1.4981496334075928, 28.868824005126953)

-- [ Wave 7 ] --
TDS:At(0.6)
TDS:Upgrade(6)
TDS:At(2.7)
TDS:Upgrade(6)
TDS:At(5.2)
TDS:Place("Farm", -0.7835993766784668, 1.466731071472168, 31.860782623291016)
TDS:At(8.1)
TDS:VoteSkip(7)
TDS:At(10)
TDS:Upgrade(7)

-- [ Wave 8 ] --
TDS:At(0.5)
TDS:Upgrade(7)
TDS:At(5.6)
TDS:Place("Farm", 2.6934046745300293, 1.428755760192871, 29.793821334838867)
TDS:At(6.7)
TDS:Upgrade(8)
TDS:At(7.1)
TDS:Upgrade(8)
TDS:At(8.2)
TDS:VoteSkip(8)
TDS:At(11.1)
TDS:Place("Farm", 7.183655738830566, 1.3541123867034912, 35.856964111328125)
TDS:At(12)
TDS:Upgrade(9)

-- [ Wave 9 ] --
TDS:At(8.2)
TDS:VoteSkip(9)
TDS:At(11.6)
TDS:Upgrade(4)

-- [ Wave 10 ] --
TDS:At(0.5)
TDS:Upgrade(9)
TDS:At(3.8)
TDS:Place("Farm", -4.610074043273926, 1.3766820430755615, 40.3141975402832)
TDS:At(4.7)
TDS:Upgrade(10)
TDS:At(5.2)
TDS:Upgrade(10)
TDS:At(6)
TDS:VoteSkip(10)
TDS:At(6.9)
TDS:Place("Farm", -12.422245979309082, 1.3316282033920288, 36.564090728759766)
TDS:At(7.9)
TDS:Upgrade(11)
TDS:At(8.1)
TDS:Upgrade(11)

-- [ Wave 11 ] --
TDS:At(3.7)
TDS:Place("Crook Boss", 6.5100812911987305, 1.3898687362670898, 28.207157135009766)
TDS:At(6)
TDS:VoteSkip(11)
TDS:At(7.9)
TDS:Upgrade(11)

-- [ Wave 12 ] --
TDS:At(1.3)
TDS:Upgrade(12)
TDS:At(5.2)
TDS:Upgrade(5)
TDS:At(6)
TDS:VoteSkip(12)

-- [ Wave 13 ] --
TDS:At(1)
TDS:Upgrade(6)
TDS:At(2.3)
TDS:Upgrade(8)
TDS:At(3.7)
TDS:Upgrade(7)
TDS:At(6.3)
TDS:VoteSkip(13)

-- [ Wave 14 ] --
TDS:At(0.3)
TDS:Upgrade(12)
TDS:At(7.9)
TDS:Place("Crook Boss", 3.928802967071533, 1.3482915163040161, 22.13632583618164)
TDS:At(8.1)
TDS:VoteSkip(14)

-- [ Wave 15 ] --
TDS:At(1.1)
TDS:Upgrade(13)
TDS:At(1.8)
TDS:Upgrade(13)
TDS:At(8.2)
TDS:VoteSkip(15)
TDS:At(9.9)
TDS:Upgrade(2)

-- [ Wave 16 ] --
TDS:At(0.8)
TDS:Upgrade(3)
TDS:At(1.8)
TDS:Upgrade(1)
TDS:At(2.9)
TDS:Upgrade(9)
TDS:At(5.7)
TDS:Upgrade(10)
TDS:At(16.2)
TDS:VoteSkip(16)

-- [ Wave 17 ] --
TDS:At(6.8)
TDS:Upgrade(4)
TDS:At(16.1)
TDS:VoteSkip(17)

-- [ Wave 18 ] --
TDS:At(4.2)
TDS:Place("Crook Boss", 0.914252758026123, 1.378504753112793, 22.04336929321289)
TDS:At(5.5)
TDS:Upgrade(14)
TDS:At(6.1)
TDS:Upgrade(14)
TDS:At(11.1)
TDS:VoteSkip(18)

-- [ Wave 19 ] --
TDS:At(27.6)
TDS:Place("Crook Boss", 10.29399585723877, 1.2693370580673218, 22.38302993774414)
TDS:At(30.1)
TDS:VoteSkip(19)

-- [ Wave 20 ] --
TDS:At(11.2)
TDS:VoteSkip(20)

-- [ Wave 21 ] --
TDS:At(0.4)
TDS:Upgrade(12)
TDS:At(2.5)
TDS:Upgrade(15)
TDS:At(3)
TDS:Upgrade(15)
TDS:At(11.2)
TDS:VoteSkip(21)

-- [ Wave 22 ] --
TDS:At(15.2)
TDS:VoteSkip(22)

-- [ Wave 23 ] --
TDS:At(2.6)
TDS:Upgrade(14)
TDS:At(15.1)
TDS:VoteSkip(23)

-- [ Wave 24 ] --
TDS:At(15.1)
TDS:VoteSkip(24)
TDS:At(18.9)
TDS:Upgrade(13)

-- [ Wave 25 ] --
TDS:At(15.1)
TDS:VoteSkip(25)

-- [ Wave 26 ] --
TDS:At(6.8)
TDS:VoteSkip(26)

-- [ Wave 27 ] --
TDS:At(8.2)
TDS:VoteSkip(27)

-- [ Wave 28 ] --
TDS:At(10.1)
TDS:VoteSkip(28)
]==],
    ["Christmas Incident (arcade)"] = [==[
TDS:Loadout("Pyromancer", "Campfire", "Gatling Gun", "Hacker", "Ranger", "Mercenary Base")
TDS:Golden("Pyromancer", false)
TDS:Golden("Gatling Gun", false)
TDS:Golden("Hacker", false)
TDS:Golden("Mercenary Base", false)
TDS:Mode("Christmas Incident")

-- [ Wave 1 ] --
TDS:At(0.2)
TDS:Place("Pyromancer", -11.062261581420898, 1.5559786558151245, 20.24673080444336)
TDS:At(1.3)
TDS:Upgrade(1)
TDS:At(10.8)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(10)
TDS:VoteSkip(2)
TDS:At(11.6)
TDS:Place("Pyromancer", 14.659421920776367, 1.1240427494049072, 19.58869171142578)

-- [ Wave 3 ] --
TDS:At(1.2)
TDS:Place("Campfire", 1.7704815864562988, 1.3782600164413452, 16.595989227294922)
TDS:At(10)
TDS:VoteSkip(3)
TDS:At(11.4)
TDS:Upgrade(1)

-- [ Wave 4 ] --
TDS:At(10.2)
TDS:VoteSkip(4)

-- [ Wave 5 ] --
TDS:At(10)
TDS:VoteSkip(5)
TDS:At(11.6)
TDS:Upgrade(1)

-- [ Wave 6 ] --
TDS:At(15)
TDS:VoteSkip(6)

-- [ Wave 7 ] --
TDS:At(15.2)
TDS:VoteSkip(7)

-- [ Wave 8 ] --
TDS:At(1.4)
TDS:Sell(1)
TDS:At(3)
TDS:Place("Gatling Gun", 0.9400115013122559, 1.7212629318237305, -43.22663497924805)
TDS:At(15.1)
TDS:VoteSkip(8)
TDS:At(15.4)
TDS:Sell(3)
TDS:At(17.9)
TDS:Sell(2)

-- [ Wave 9 ] --
TDS:At(1.5)
TDS:Upgrade(4)
TDS:At(6.4)
TDS:Place("Campfire", -1.017491340637207, 1.5130103826522827, -26.866188049316406)
TDS:At(15.1)
TDS:VoteSkip(9)

-- [ Wave 10 ] --
TDS:At(8.2)
TDS:Upgrade(4)

-- [ Wave 11 ] --
TDS:At(13.2)
TDS:Upgrade(4)

-- [ Wave 14 ] --
TDS:At(1.7)
TDS:Upgrade(5)
TDS:At(6.7)
TDS:Upgrade(4)

-- [ Wave 15 ] --
TDS:At(37)
TDS:Upgrade(4)
TDS:At(39.9)
TDS:VoteSkip(15)

-- [ Wave 16 ] --
TDS:At(25)
TDS:VoteSkip(16)

-- [ Wave 17 ] --
TDS:At(1.7)
TDS:Upgrade(5)
TDS:At(25.2)
TDS:VoteSkip(17)

-- [ Wave 18 ] --
TDS:At(16.1)
TDS:Upgrade(4)
TDS:At(22.6)
TDS:Place("Hacker", -6.602747917175293, 1.4597489833831787, 20.507492065429688)
TDS:At(23.7)
TDS:Upgrade(6)
TDS:At(24.3)
TDS:Upgrade(6)

-- [ Wave 19 ] --
TDS:At(7.4)
TDS:Upgrade(6)
TDS:At(16.3)
TDS:Place("Campfire", -0.4023876190185547, 1.4093016386032104, 16.331697463989258)

-- [ Wave 20 ] --
TDS:At(2.1)
TDS:Upgrade(6)
TDS:At(15)
TDS:Upgrade(6, 2)
TDS:At(29.8)
TDS:Ability(6, "Hologram Tower")
TDS:At(30.1)
TDS:VoteSkip(20)

-- [ Wave 23 ] --
TDS:At(15.2)
TDS:Upgrade(7)

-- [ Wave 25 ] --
TDS:At(7.4)
TDS:Place("Ranger", -0.1165618896484375, 7.553977012634277, -16.40218734741211)
TDS:At(8.5)
TDS:Upgrade(8)
TDS:At(8.7)
TDS:Upgrade(8)
TDS:At(8.9)
TDS:Upgrade(8)
TDS:Upgrade(8)
TDS:At(13.1)
TDS:Place("Ranger", -3.4218616485595703, 7.511791706085205, -17.305139541625977)
TDS:At(14.4)
TDS:Upgrade(9)
TDS:At(14.6)
TDS:Upgrade(9)
TDS:At(14.8)
TDS:Upgrade(9)
TDS:At(15)
TDS:Upgrade(9)
TDS:At(19.4)
TDS:Place("Ranger", 1.5968756675720215, 7.508767604827881, -19.131898880004883)
TDS:At(20.6)
TDS:Upgrade(10)
TDS:At(20.8)
TDS:Upgrade(10)
TDS:At(21)
TDS:Upgrade(10)
TDS:At(21.2)
TDS:Upgrade(10)
TDS:At(26.1)
TDS:Place("Ranger", -1.6730847358703613, 7.5539774894714355, -19.81011199951172)
TDS:At(27)
TDS:Upgrade(11)
TDS:At(27.2)
TDS:Upgrade(11)
TDS:At(27.4)
TDS:Upgrade(11)
TDS:At(27.6)
TDS:Upgrade(11)
TDS:At(32.7)
TDS:Upgrade(5)
TDS:At(35.8)
TDS:Upgrade(7)

-- [ Wave 26 ] --
TDS:At(3.8)
TDS:Place("Ranger", 4.986863136291504, 6.089272975921631, -30.151809692382812)
TDS:At(4.9)
TDS:Upgrade(12)
TDS:Upgrade(12)
TDS:At(5.3)
TDS:Upgrade(12)
TDS:At(5.7)
TDS:Upgrade(12)
TDS:At(12.2)
TDS:Place("Ranger", 8.15881061553955, 6.087893009185791, -30.136035919189453)
TDS:At(13.4)
TDS:Upgrade(13)
TDS:At(13.6)
TDS:Upgrade(13)
TDS:At(13.8)
TDS:Upgrade(13)
TDS:At(14.8)
TDS:Upgrade(13)
TDS:At(20.8)
TDS:Place("Ranger", 4.99859619140625, 6.362988471984863, -33.28002166748047)
TDS:At(24.2)
TDS:Upgrade(14)
TDS:At(24.5)
TDS:Upgrade(14)
TDS:At(24.7)
TDS:Upgrade(14)
TDS:At(25.3)
TDS:Upgrade(14)
TDS:At(27.9)
TDS:Place("Ranger", 8.28165340423584, 6.351368427276611, -33.147220611572266)

-- [ Wave 27 ] --
TDS:At(0)
TDS:Upgrade(15)
TDS:At(0.2)
TDS:Upgrade(15)
TDS:Upgrade(15)
TDS:At(0.5)
TDS:Upgrade(15)
TDS:At(49.8)
TDS:VoteSkip(27)

-- [ Wave 28 ] --
TDS:At(0.5)
TDS:Upgrade(7)
TDS:At(4.3)
TDS:Upgrade(5)
TDS:At(9.9)
TDS:Place("Mercenary Base", -3.0124197006225586, 1.5541585683822632, -31.44611167907715)
TDS:At(10.9)
TDS:Upgrade(16)
TDS:At(11.1)
TDS:Upgrade(16)
TDS:Upgrade(16)
TDS:At(11.4)
TDS:Upgrade(16)
TDS:At(11.6)
TDS:Upgrade(16)
TDS:At(12.1)
TDS:Upgrade(16)
TDS:At(14.5)
TDS:SetOption(16, "Unit 1", "Riot Guard")
TDS:At(16)
TDS:SetOption(16, "Unit 2", "Riot Guard")
TDS:At(17.4)
TDS:SetOption(16, "Unit 3", "Riot Guard")
TDS:At(21.7)
TDS:Place("Mercenary Base", 3.3245649337768555, 1.231326699256897, -19.53501319885254)
TDS:At(22.7)
TDS:Upgrade(17)
TDS:At(22.8)
TDS:Upgrade(17)
TDS:At(23)
TDS:Upgrade(17)
TDS:At(23.2)
TDS:Upgrade(17)
TDS:At(23.4)
TDS:Upgrade(17)
TDS:At(25.9)
TDS:SetOption(17, "Unit 1", "Riot Guard")
TDS:At(27.7)
TDS:SetOption(17, "Unit 2", "Riot Guard")
TDS:At(29.3)
TDS:SetOption(17, "Unit 3", "Riot Guard")
TDS:At(48.7)
TDS:Upgrade(17)
TDS:At(50)
TDS:VoteSkip(28)
TDS:At(51.2)
TDS:Place("Mercenary Base", 5.78125, 1.5562915802001953, -24.62285804748535)
TDS:At(52.4)
TDS:Upgrade(18)
TDS:At(52.5)
TDS:Upgrade(18)

-- [ Wave 29 ] --
TDS:At(17.2)
TDS:Upgrade(18)
TDS:At(17.7)
TDS:Upgrade(18)
TDS:At(18.9)
TDS:SetOption(18, "Unit 2", "Riot Guard")
TDS:At(20.8)
TDS:SetOption(18, "Unit 1", "Riot Guard")
TDS:At(22.3)
TDS:SetOption(18, "Unit 3", "Riot Guard")
TDS:At(24.6)
TDS:Upgrade(18)
TDS:At(25.1)
TDS:Upgrade(18)
TDS:At(36.9)
TDS:Upgrade(7)
TDS:At(41.2)
TDS:Upgrade(5)

-- [ Wave 30 ] --
TDS:At(7.9)
TDS:Ability(6, "Hologram Tower")
TDS:At(38.9)
TDS:Ability(6, "Hologram Tower", {towerPosition = Vector3.new(6.068384170532227, 1.6769695281982422, -42.643157958984375), towerToClone = 4})
TDS:At(85.6)
TDS:Upgrade(7)
TDS:At(89.5)
TDS:Upgrade(5)
]==],
    ["Krampus (arcade)"] = [==[
TDS:Loadout("Pyromancer", "Gatling Gun", "Mortar", "Mercenary Base", "Rocketeer")
TDS:Golden("Pyromancer", false)
TDS:Golden("Gatling Gun", false)
TDS:Golden("Mercenary Base", false)
TDS:Mode("Krampus")

TDS:At(11.5)
TDS:Place("Pyromancer", -108.59182739257812, 25.200000762939453, -7.664862155914307)
TDS:At(14.8)
TDS:Upgrade(1)

-- [ Wave 1 ] --
TDS:At(6.7)
TDS:Place("Pyromancer", -90.70227813720703, 25.19999885559082, 10.068501472473145)
TDS:At(10.7)
TDS:VoteSkip(1)

-- [ Wave 2 ] --
TDS:At(0.3)
TDS:VoteSkip(2)
TDS:At(14.6)
TDS:Upgrade(1)

-- [ Wave 3 ] --
TDS:At(20)
TDS:VoteSkip(3)
TDS:At(21.9)
TDS:Upgrade(1)

-- [ Wave 5 ] --
TDS:At(12.5)
TDS:Place("Gatling Gun", -98.83784484863281, 25.200000762939453, -3.410515785217285)

-- [ Wave 6 ] --
TDS:At(8.7)
TDS:Upgrade(3)

-- [ Wave 7 ] --
TDS:At(13.3)
TDS:Upgrade(3)

-- [ Wave 10 ] --
TDS:At(17.1)
TDS:Place("Gatling Gun", -98.06014251708984, 33.120750427246094, -22.368696212768555)
TDS:At(18.2)
TDS:Upgrade(4)
TDS:At(18.6)
TDS:Upgrade(4)
TDS:At(19.1)
TDS:Upgrade(4)

-- [ Wave 12 ] --
TDS:At(9.5)
TDS:Upgrade(4)

-- [ Wave 15 ] --
TDS:At(8.8)
TDS:Upgrade(4)

-- [ Wave 16 ] --
TDS:At(20.2)
TDS:VoteSkip(16)

-- [ Wave 18 ] --
TDS:At(29.9)
TDS:Place("Gatling Gun", -46.07368850708008, 33.601932525634766, 4.7035369873046875)
TDS:At(30.8)
TDS:Upgrade(5)
TDS:At(31)
TDS:Upgrade(5)
TDS:At(31.2)
TDS:Upgrade(5)
TDS:At(31.6)
TDS:Upgrade(5)
TDS:At(32.1)
TDS:Upgrade(5)
TDS:At(32.6)
TDS:Upgrade(5)
TDS:At(35.4)
TDS:Place("Mortar", -78.63937377929688, 30.013961791992188, 4.904899597167969)
TDS:At(36.4)
TDS:Upgrade(6)
TDS:At(36.6)
TDS:Upgrade(6)
TDS:At(37.1)
TDS:Upgrade(6)
TDS:At(37.6)
TDS:Upgrade(6)
TDS:At(61.7)
TDS:Upgrade(6)
TDS:At(65.8)
TDS:Place("Mortar", -81.91371154785156, 30.013961791992188, 4.547616004943848)
TDS:At(66.8)
TDS:Upgrade(7)
TDS:At(67)
TDS:Upgrade(7)
TDS:At(67.3)
TDS:Upgrade(7)
TDS:At(67.8)
TDS:Upgrade(7)
TDS:At(68.3)
TDS:Upgrade(7)
TDS:At(73)
TDS:Place("Mortar", -82.59551239013672, 30.013961791992188, 7.622655868530273)
TDS:At(73.7)
TDS:VoteSkip(18)
TDS:At(74.1)
TDS:Upgrade(8)
TDS:At(74.5)
TDS:Upgrade(8)
TDS:At(75.1)
TDS:Upgrade(8)
TDS:At(75.6)
TDS:Upgrade(8)
TDS:At(76.2)
TDS:Upgrade(8)

-- [ Wave 19 ] --
TDS:At(2.8)
TDS:Place("Mortar", -79.55098724365234, 30.013961791992188, 7.808677673339844)
TDS:At(3.8)
TDS:Upgrade(9)
TDS:At(4.4)
TDS:Upgrade(9)
TDS:At(4.6)
TDS:Upgrade(9)
TDS:At(5.2)
TDS:Upgrade(9)
TDS:At(6.4)
TDS:Upgrade(9)
TDS:At(15.5)
TDS:Place("Mercenary Base", -60.588829040527344, 25.503326416015625, 4.181514739990234)
TDS:At(16.5)
TDS:Upgrade(10)
TDS:At(16.8)
TDS:Upgrade(10)
TDS:At(17.4)
TDS:Upgrade(10)
TDS:At(18.8)
TDS:Upgrade(10)
TDS:At(20.2)
TDS:SetOption(10, "Unit 1", "Riot Guard")
TDS:At(21.2)
TDS:SetOption(10, "Unit 1", "Grenadier")
TDS:At(21.9)
TDS:SetOption(10, "Unit 2", "Grenadier")
TDS:At(23.6)
TDS:SetOption(10, "Unit 3", "Grenadier")
TDS:At(28)
TDS:Upgrade(10)
TDS:At(32.8)
TDS:Upgrade(10)
TDS:At(39.9)
TDS:Place("Rocketeer", -78.9919204711914, 25.503143310546875, -9.093851089477539)
TDS:At(41.1)
TDS:Upgrade(11)
TDS:At(41.4)
TDS:Upgrade(11)
TDS:At(41.6)
TDS:Upgrade(11)
TDS:At(41.9)
TDS:Upgrade(11)
TDS:At(48.4)
TDS:Place("Rocketeer", -82.04297637939453, 25.50322723388672, -8.489142417907715)
TDS:At(49.4)
TDS:Upgrade(12)
TDS:At(49.7)
TDS:Upgrade(12)
TDS:At(49.9)
TDS:VoteSkip(19)
TDS:Upgrade(12)
TDS:At(50.1)
TDS:Upgrade(12)

-- [ Wave 20 ] --
TDS:At(2.1)
TDS:Place("Rocketeer", -85.13815307617188, 25.503244400024414, -8.385624885559082)
TDS:At(3)
TDS:Upgrade(13)
TDS:At(3.2)
TDS:Upgrade(13)
TDS:At(3.4)
TDS:Upgrade(13)
TDS:At(3.5)
TDS:Upgrade(13)
TDS:At(6.2)
TDS:Place("Rocketeer", -83.66940307617188, 25.503402709960938, -5.485319137573242)
TDS:At(7.5)
TDS:Upgrade(14)
TDS:At(8)
TDS:Upgrade(14)
TDS:At(8.3)
TDS:Upgrade(14)
TDS:At(8.5)
TDS:Upgrade(14)
TDS:At(47.8)
TDS:Place("Mercenary Base", -65.83611297607422, 25.502769470214844, 3.1167526245117188)
TDS:At(48.9)
TDS:Upgrade(15)
TDS:At(49.1)
TDS:Upgrade(15)
TDS:At(49.5)
TDS:Upgrade(15)
TDS:At(49.7)
TDS:Upgrade(15)
TDS:At(50.1)
TDS:Upgrade(15)
TDS:At(50.7)
TDS:Upgrade(15)
TDS:At(52.6)
TDS:SetOption(15, "Unit 1", "Grenadier")
TDS:At(53.6)
TDS:SetOption(15, "Unit 2", "Grenadier")
TDS:At(54.8)
TDS:SetOption(15, "Unit 3", "Grenadier")
TDS:At(57.4)
TDS:Place("Rocketeer", -75.505859375, 25.503345489501953, -8.802549362182617)
TDS:At(58.5)
TDS:Upgrade(16)
TDS:At(58.8)
TDS:Upgrade(16)
TDS:At(59)
TDS:Upgrade(16)
TDS:At(59.1)
TDS:Upgrade(16)
TDS:At(62.3)
TDS:Place("Rocketeer", -81.27925872802734, 25.50334930419922, -11.614604949951172)
TDS:At(63.3)
TDS:Upgrade(17)
TDS:At(63.5)
TDS:Upgrade(17)
TDS:At(63.6)
TDS:Upgrade(17)
TDS:At(64)
TDS:Upgrade(17)
TDS:At(67.1)
TDS:Place("Rocketeer", -84.7014389038086, 25.50335121154785, -11.840023040771484)
TDS:At(68.7)
TDS:Upgrade(18)
TDS:At(68.9)
TDS:Upgrade(18)
TDS:At(69.2)
TDS:Upgrade(18)
TDS:At(69.4)
TDS:Upgrade(18)
TDS:At(71.9)
TDS:Place("Rocketeer", -78.0400161743164, 25.50339698791504, -12.327493667602539)
TDS:At(73.3)
TDS:Upgrade(19)
TDS:At(73.6)
TDS:Upgrade(19)
TDS:At(73.8)
TDS:Upgrade(19)
TDS:At(73.9)
TDS:Upgrade(19)
TDS:At(94)
TDS:Place("Mercenary Base", -70.71687316894531, 25.503225326538086, 1.1897907257080078)
TDS:At(95.1)
TDS:Upgrade(20)
TDS:At(95.3)
TDS:Upgrade(20)
TDS:At(95.4)
TDS:Upgrade(20)
TDS:At(95.6)
TDS:Upgrade(20)
TDS:At(95.8)
TDS:Upgrade(20)
TDS:At(95.9)
TDS:Upgrade(20)
TDS:At(98.2)
TDS:SetOption(20, "Unit 1", "Grenadier")
TDS:At(99.3)
TDS:SetOption(20, "Unit 2", "Grenadier")
TDS:At(100.4)
TDS:SetOption(20, "Unit 3", "Grenadier")
]==],
    ["Pizza Party (arcade)"] = [==[
TDS:Loadout("Trapper", "DJ Booth", "Gatling Gun", "Rocketeer", "Ranger")
TDS:Mode("Pizza Party")

TDS:Place("Trapper", 7.631210803985596, 1.0368709564208984, -23.841108322143555)
TDS:VoteSkip()

-- [ Wave 2 ] --
TDS:Upgrade(1)

-- [ Wave 3 ] --
TDS:Place("Trapper", 4.45836067199707, 1.0368709564208984, -23.985841751098633)
TDS:Upgrade(2)

-- [ Wave 5 ] --
TDS:Place("Trapper", 8.228699684143066, 1.0368709564208984, -20.63845443725586)
TDS:Upgrade(3)

-- [ Wave 6 ] --
TDS:Place("Trapper", 12.203165054321289, 1.0368709564208984, -18.804798126220703)
TDS:Upgrade(4)
TDS:Place("Trapper", 9.330126762390137, 1.0368709564208984, -17.62419891357422)

-- [ Wave 7 ] --
TDS:Upgrade(5)
TDS:Place("Trapper", 12.143171310424805, 1.0368709564208984, -11.208234786987305)

-- [ Wave 8 ] --
TDS:Upgrade(6)
TDS:Place("Trapper", 9.889723777770996, 1.0368709564208984, -9.181685447692871)
TDS:Upgrade(7)

-- [ Wave 10 ] --
TDS:Place("DJ Booth", 3.7629785537719727, 1.0368709564208984, -15.108301162719727)
TDS:Upgrade(8)
TDS:Upgrade(8)

-- [ Wave 11 ] --
TDS:Upgrade(8)
TDS:SetOption(8, "Track", "Green")

-- [ Wave 12 ] --
TDS:Upgrade(1)
TDS:SetOption(1, "Trap", "Landmine")
TDS:Upgrade(2)
TDS:SetOption(2, "Trap", "Landmine")

-- [ Wave 13 ] --
TDS:Upgrade(3)
TDS:SetOption(3, "Trap", "Landmine")
TDS:VoteSkip(13)
TDS:Upgrade(6)
TDS:SetOption(6, "Trap", "Landmine")

-- [ Wave 14 ] --
TDS:SetOption(8, "Track", "Red")
TDS:Upgrade(5)
TDS:SetOption(5, "Trap", "Landmine")

-- [ Wave 15 ] --
TDS:Upgrade(4)
TDS:SetOption(4, "Trap", "Landmine")
TDS:Upgrade(7)
TDS:SetOption(7, "Trap", "Landmine")
TDS:VoteSkip(15)

-- [ Wave 16 ] --
TDS:Sell(6)
TDS:Sell(7)
TDS:Place("Gatling Gun", 8.347926139831543, 1.0368709564208984, -14.041088104248047)

-- [ Wave 17 ] --
TDS:Place("Rocketeer", -0.26671409606933594, 1.0368709564208984, -15.053556442260742)
TDS:Upgrade(10)
TDS:Upgrade(10)
TDS:Place("Rocketeer", -3.467637062072754, 1.0368709564208984, -15.134108543395996)
TDS:Upgrade(11)
TDS:Upgrade(11)
TDS:SetOption(8, "Track", "Green")

-- [ Wave 18 ] --
TDS:Place("Rocketeer", -0.14713335037231445, 1.0368709564208984, -11.738089561462402)
TDS:Upgrade(12)
TDS:Upgrade(12)
TDS:Place("Rocketeer", -0.35497188568115234, 1.0368709564208984, -18.249876022338867)
TDS:Upgrade(13)
TDS:Upgrade(13)

-- [ Wave 19 ] --
TDS:Place("Rocketeer", -3.2605791091918945, 1.0368709564208984, -11.882686614990234)
TDS:Upgrade(14)
TDS:Place("Rocketeer", -3.449585199356079, 1.0368709564208984, -18.2318058013916)
TDS:Upgrade(15)
TDS:Upgrade(15)
TDS:Upgrade(14)

-- [ Wave 20 ] --
TDS:Place("Rocketeer", -6.035489559173584, 1.0368709564208984, -13.049911499023438)
TDS:Upgrade(16)
TDS:Upgrade(16)
TDS:Place("Rocketeer", -6.31749153137207, 1.0368709564208984, -16.239042282104492)
TDS:Upgrade(17)
TDS:Upgrade(17)

-- [ Wave 21 ] --
TDS:Upgrade(9)
TDS:Place("Ranger", -8.930230140686035, 10.007404327392578, -17.416606903076172)
TDS:Upgrade(18)

-- [ Wave 22 ] --
TDS:Upgrade(18)

-- [ Wave 23 ] --
TDS:Place("Ranger", -9.078091621398926, 10.007404327392578, -14.338232040405273)
TDS:Upgrade(19)
TDS:Upgrade(19)
TDS:Place("Ranger", -8.82358169555664, 10.007404327392578, -11.333316802978516)
TDS:Upgrade(20)
TDS:Upgrade(20)

-- [ Wave 24 ] --
TDS:Place("Ranger", -6.559839725494385, 4.007404327392578, -11.680782318115234)
TDS:Upgrade(21)
TDS:Upgrade(21)

-- [ Wave 25 ] --
TDS:Place("Ranger", -6.122794151306152, 4.007404327392578, -8.601605415344238)
TDS:Upgrade(22)
TDS:SetOption(8, "Track", "Red")

-- [ Wave 26 ] --
TDS:Upgrade(22)
TDS:Upgrade(9)

-- [ Wave 27 ] --
TDS:Place("Ranger", -5.064580917358398, 7.007404327392578, -7.387478351593018)
TDS:Upgrade(23)
TDS:Upgrade(23)
TDS:Place("Ranger", -5.127133369445801, 7.007404327392578, -4.189367294311523)
TDS:Upgrade(24)
TDS:Upgrade(24)
TDS:SetOption(8, "Track", "Green")

-- [ Wave 28 ] --
TDS:Place("Ranger", -8.155173301696777, 7.007404327392578, -7.70145320892334)
TDS:Upgrade(25)
TDS:Upgrade(25)
TDS:Upgrade(8)

-- [ Wave 29 ] --
TDS:Upgrade(8)
TDS:Upgrade(13)
TDS:Upgrade(10)
TDS:Upgrade(12)
TDS:Upgrade(15)
TDS:Upgrade(11)
TDS:Upgrade(14)
TDS:Upgrade(17)

-- [ Wave 30 ] --
TDS:Upgrade(16)
TDS:Upgrade(9)
TDS:SetOption(8, "Track", "Red")
TDS:Upgrade(9)

-- [ Wave 31 ] --
TDS:Upgrade(15)
TDS:Upgrade(12)
TDS:Upgrade(9)

-- [ Wave 32 ] --
TDS:SetOption(8, "Track", "Green")
TDS:Upgrade(11)
TDS:Upgrade(14)
TDS:Upgrade(17)
TDS:SetOption(8, "Track", "Red")
TDS:Upgrade(16)

-- [ Wave 33 ] --
TDS:Upgrade(13)
TDS:Upgrade(10)

-- [ Wave 34 ] --
TDS:Upgrade(18)
TDS:Upgrade(18)
TDS:Upgrade(19)
TDS:Upgrade(19)

-- [ Wave 35 ] --
TDS:Upgrade(20)
TDS:Upgrade(20)
TDS:Upgrade(22)
TDS:Upgrade(23)
TDS:Upgrade(23)

-- [ Wave 36 ] --
TDS:Upgrade(25)
TDS:Upgrade(25)
TDS:Upgrade(24)
TDS:Upgrade(24)

-- [ Wave 37 ] --
TDS:Upgrade(9)
TDS:Upgrade(1)
TDS:Upgrade(1)
TDS:SetOption(1, "Trap", "Bear Traps")
TDS:Upgrade(2)
TDS:Upgrade(2)
TDS:SetOption(2, "Trap", "Bear Traps")
TDS:Upgrade(3)
TDS:Upgrade(3)
TDS:SetOption(3, "Trap", "Bear Traps")
TDS:Upgrade(5)
TDS:Upgrade(5)
TDS:SetOption(5, "Trap", "Bear Traps")
TDS:Upgrade(4)
TDS:Upgrade(4)
TDS:SetOption(4, "Trap", "Bear Traps")

-- [ Wave 38 ] --
TDS:Place("Trapper", 11.979192733764648, 1.0368709564208984, -15.121355056762695)
TDS:Upgrade(26)
TDS:Upgrade(26)
TDS:Upgrade(26)
TDS:Upgrade(26)
TDS:SetOption(26, "Trap", "Bear Traps")
TDS:Place("Trapper", 11.768106460571289, 1.0368709564208984, -11.928579330444336)
TDS:Upgrade(27)
TDS:Upgrade(27)
TDS:Upgrade(27)
TDS:Upgrade(27)
TDS:SetOption(27, "Trap", "Landmine")
TDS:SetOption(27, "Trap", "Bear Traps")
TDS:VoteSkip(38)
]==],
    ["Badlands II (arcade)"] = [==[
TDS:Loadout("Trapper", "Gatling Gun", "DJ Booth", "Mercenary Base", "Hacker")
TDS:Mode("Badlands II")

TDS:VoteSkip()

-- [ Wave 1 ] --
TDS:Place("Trapper", 0.53515625, 1.0000022649765015, 7.253517150878906)
TDS:Upgrade(1)

-- [ Wave 2 ] --
TDS:Place("Trapper", -5.037257194519043, 1.0000022649765015, 6.769510746002197)

-- [ Wave 4 ] --
TDS:Upgrade(1)
TDS:SetOption(1, "Trap", "Landmine")
TDS:Upgrade(2)

-- [ Wave 5 ] --
TDS:Upgrade(2)
TDS:SetOption(2, "Trap", "Landmine")

-- [ Wave 7 ] --
TDS:Place("Trapper", -4.906789779663086, 1.0000022649765015, 12.507339477539062)
TDS:Sell(2)
TDS:Sell(1)
TDS:Place("Gatling Gun", 0.8433628082275391, 1.0000022649765015, 15.816539764404297)

-- [ Wave 8 ] --
TDS:Sell(3)
TDS:Upgrade(4)

-- [ Wave 9 ] --
TDS:Place("DJ Booth", 5.526379585266113, 1.0000022649765015, 16.165342330932617)
TDS:SetOption(5, "Track", "Green")
TDS:Upgrade(5)
TDS:Upgrade(5)

-- [ Wave 10 ] --
TDS:Upgrade(4)

-- [ Wave 11 ] --
TDS:Upgrade(5)

-- [ Wave 13 ] --
TDS:Upgrade(4)

-- [ Wave 14 ] --
TDS:Upgrade(5)

-- [ Wave 16 ] --
TDS:Upgrade(5)

-- [ Wave 17 ] --
TDS:Upgrade(4)

-- [ Wave 20 ] --
TDS:Upgrade(4)

-- [ Wave 22 ] --
TDS:Upgrade(4)
TDS:SetOption(5, "Track", "Red")
TDS:VoteSkip(22)
TDS:Place("Mercenary Base", -6.653352737426758, 1.0000022649765015, 13.86607551574707)
TDS:Upgrade(6)
TDS:Upgrade(6)
TDS:Upgrade(6)
TDS:Upgrade(6)
TDS:Upgrade(6)

-- [ Wave 23 ] --
TDS:Upgrade(6)
TDS:Place("Mercenary Base", -6.41392707824707, 1.0000022649765015, 18.6715087890625)
TDS:Upgrade(7)

-- [ Wave 24 ] --
TDS:Upgrade(7)
TDS:Upgrade(7)
TDS:Upgrade(7)
TDS:Upgrade(7)
TDS:Upgrade(7)
TDS:Place("Mercenary Base", -6.780832290649414, 1.0000022649765015, 23.949634552001953)
TDS:Upgrade(8)
TDS:Upgrade(8)
TDS:Upgrade(8)
TDS:Upgrade(8)
TDS:Upgrade(8)

-- [ Wave 25 ] --
TDS:Upgrade(8)
TDS:Place("Hacker", -22.045808792114258, 0.9999865293502808, -19.03801918029785)
TDS:Upgrade(9)
TDS:Upgrade(9)
TDS:Upgrade(9)
TDS:Upgrade(9)
TDS:Upgrade(9, 2)

-- [ Wave 26 ] --
TDS:Place("Hacker", 6.470121383666992, 1.0000022649765015, -5.350246429443359)
TDS:Upgrade(10)
TDS:Upgrade(10)
TDS:Upgrade(10)
TDS:Upgrade(10)
TDS:Upgrade(10, 2)

-- [ Wave 27 ] --
TDS:Ability(10, "Hologram Tower", {towerPosition = Vector3.new(-11.367271423339844, 1.000003695487976, 14.61473274230957), towerToClone = 4})

-- [ Wave 29 ] --
TDS:Place("Trapper", 0.9415061473846436, 1.0000022649765015, 6.934225082397461)
TDS:Upgrade(11)
TDS:Upgrade(11)
TDS:Upgrade(11)
TDS:Upgrade(11)
TDS:SetOption(11, "Trap", "Bear Traps")
TDS:Place("Trapper", 1.8836551904678345, 1.0000022649765015, 3.6552810668945312)
TDS:Upgrade(12)
TDS:Upgrade(12)
TDS:Upgrade(12)
TDS:Upgrade(12)
TDS:SetOption(12, "Trap", "Bear Traps")
TDS:Place("Trapper", -5.611804008483887, 1.0000022649765015, 6.14047384262085)
TDS:Upgrade(13)
TDS:Upgrade(13)
TDS:Upgrade(13)
TDS:Upgrade(13)
TDS:SetOption(13, "Trap", "Bear Traps")
TDS:Place("Trapper", -8.829923629760742, 1.0000022649765015, 6.846498489379883)
TDS:Upgrade(14)
TDS:Upgrade(14)
TDS:Upgrade(14)
TDS:Upgrade(14)
TDS:SetOption(14, "Trap", "Bear Traps")
TDS:Place("Trapper", 4.13311767578125, 1.0000022649765015, 6.671928405761719)
TDS:Upgrade(15)
TDS:Upgrade(15)
TDS:Upgrade(15)
TDS:Upgrade(15)
TDS:SetOption(15, "Trap", "Bear Traps")

-- [ Wave 30 ] --
TDS:Place("Trapper", 2.0342257022857666, 1.0000022649765015, -0.0679178237915039)
TDS:Upgrade(16)
TDS:Upgrade(16)
TDS:Upgrade(16)
TDS:Upgrade(16)
TDS:SetOption(16, "Trap", "Bear Traps")
TDS:Place("Trapper", -12.58984088897705, 1.0000022649765015, 6.088385581970215)
TDS:Upgrade(17)
TDS:Upgrade(17)
TDS:Upgrade(17)
TDS:Upgrade(17)
TDS:SetOption(17, "Trap", "Bear Traps")
]==],
}


-- ---------------------------------------------------------------------------
-- runner
-- ---------------------------------------------------------------------------
local run = { id = 0, active = false, name = nil, list = {}, index = 0, towers = {} }

local function phase()
    local here = tostring(game.PlaceId)
    if here == tostring(config.places.lobby) then return "lobby" end
    if here == tostring(config.places.match) then return "match" end
    if config.game_id and tostring(game.GameId) == tostring(config.game_id) then return "match" end
    return nil
end

-- pure: the ops of one phase, and which of them have no captured remote call
local function plan(parsed, where)
    local list, missing, order = {}, {}, {}
    for _, op in ipairs(parsed.ops) do
        if (LOBBY_OPS[op.op] and where == "lobby") or (not LOBBY_OPS[op.op] and where == "match") then
            list[#list + 1] = op
            local key = nil
            if not ACTIONS[op.op] then key = op.op end
            if key then
                if not missing[key] then order[#order + 1] = key end
                missing[key] = (missing[key] or 0) + 1
            end
        end
    end
    local parts = {}
    for _, name in ipairs(order) do parts[#parts + 1] = ("%s x%d"):format(name, missing[name]) end
    return list, parts
end

local function stop_run(reason)
    run.id = run.id + 1
    run.active = false
    if reason then state.status = reason end
end

local start_run  -- forward: restarts call it

local function wait_for_new_round(last_wave, id)
    -- a new round shows up as the wave counter going back below where it ended
    while id == run.id and state.enabled and state.restart do
        local w = current_wave()
        if w and last_wave and w < last_wave then return true end
        task.wait(0.1)
    end
    return false
end

-- The step and retry delays are game time: they are divided by the speed the match
-- is running at (misc.ts.speed, read from the game's speed label: 1x, 1.5x, 2x),
-- so a strategy keeps the pace it was recorded at whoever changed the speed.
local function game_wait(t)
    local speed = misc.ts and misc.ts.speed or 1
    if type(speed) ~= "number" or speed < 1 or speed > 4 then speed = 1 end
    task.wait(t / speed)
end
misc.game_wait = game_wait   -- for code above this point (VoteSkip)

-- pure: "$1,250" -> 1250, "$600" -> 600; nil when the text is not an amount.
-- k / m suffixes have not been seen on this label; read as thousands / millions.
function misc.parse_cash(text)
    local t = tostring(text or ""):gsub("[%s%$,]", "")
    local num, suffix = t:match("^(%d+%.?%d*)([kKmM]?)$")
    local n = tonumber(num)
    if not n then return nil end
    if suffix == "k" or suffix == "K" then n = n * 1e3 elseif suffix == "m" or suffix == "M" then n = n * 1e6 end
    return n
end

-- pure: "You need $25 more to place!" -> 25; nil when no amount is given
function misc.shortfall(reason)
    local amount = tostring(reason or ""):match("%$%s*([%d,]+)")
    return amount and tonumber((amount:gsub(",", ""))) or nil
end

-- the player's cash in this match, or nil when the label is not there
function misc.read_cash()
    local lp = Players.LocalPlayer
    local node = lp and lp:FindFirstChildOfClass("PlayerGui")
    for seg in config.cash_label:gmatch("[^%.]+") do node = node and node:FindFirstChild(seg) end
    if not node then return nil end
    local ok, text = pcall(function() return node.Text end)
    return ok and misc.parse_cash(text) or nil
end

-- After a refusal for cash: waits, checking every frame, until the cash is enough
-- (when the refusal said how much was missing) or has gone up (when it did not,
-- as with an Upgrade answered false), so the retry goes out the moment it can work.
-- Without a readable cash label it falls back to the timed retry.
local function wait_for_cash(reason, id)
    local start = misc.read_cash()
    if not start then return game_wait(config.retry_delay) end
    local missing = misc.shortfall(reason)
    local target = missing and (start + missing) or nil
    local give_up = os.clock() + 30          -- re-check the refusal now and then anyway
    while id == run.id and os.clock() < give_up do
        task.wait()
        local now = misc.read_cash()
        if not now then return game_wait(config.retry_delay) end
        if target then
            if now >= target then return end
        elseif now > start then
            return
        elseif now < start then
            start = now                          -- spent elsewhere: wait for it to rise again
        end
    end
end

-- Campfire (Christmas Incident): its fuel runs down and it is relit through its upgrade
-- button (user, 2026-12-25; the recording has 7 upgrades on one of them). A relight
-- done early is wasted, so these upgrades keep their recorded time at any speed, and one
-- the server refuses (fire still full) is given up after a while, not waited on for cash
misc.TIMED_UPGRADES = { Campfire = true }
misc.TIMED_GIVE_UP = 20
function misc.timed_upgrade(op)
    if op.op ~= "Upgrade" then return false end
    local t = run.towers and run.towers[op.args[1]]
    return t ~= nil and misc.TIMED_UPGRADES[t.name] == true
end

local function execute(op, id)
    local action = ACTIONS[op.op]
    local attempts = config.retries_by_op[op.op] or config.retries
    local tries, cash_deadline = 0, nil
    while true do
        if id ~= run.id then return false, "stopped" end
        if misc.timed_upgrade(op) and misc.fire_locked and misc.fire_locked(run.towers[op.args[1]].inst) then
            -- "The Keymaster put this fire out": relit by misc.relight_step once it can be
            misc.relight.owed[op.args[1]] = true
            misc.mlog(("%s %s locked - relit later"):format(op.op, tostring(op.args[1])))
            return true
        end
        local ok, err, kind = action(op, run)
        if ok then
            if cash_deadline then state.status = ("Running %s"):format(tostring(run.name)) end
            return true
        end
        if kind == "cash" and op.op == "Ability" and op.args[2] == "Hologram Tower" and op.args[3] == nil then
            -- recorded without a target (the button pressed, nothing placed): asked once,
            -- a refusal must not hold up the lines after it
            misc.mlog("Hologram without a target refused - left out")
            return true
        end
        if kind == "cash" then
            local timed = misc.timed_upgrade(op)
            cash_deadline = cash_deadline or (os.clock() + (timed and misc.TIMED_GIVE_UP or config.cash_wait))
            if os.clock() > cash_deadline then
                if timed then
                    misc.mlog(("%s %s refused - left out"):format(op.op, tostring(op.args[1])))
                    state.status = ("Running %s"):format(tostring(run.name))
                    return true
                end
                return false, ("still refused after %ds: %s"):format(config.cash_wait, tostring(err))
            end
            state.status = ("Running %s - line %d waiting for cash (%s)"):format(tostring(run.name), op.line, tostring(err))
            wait_for_cash(err, id)
        else
            tries = tries + 1
            if tries >= attempts then return false, err end
            game_wait(config.retry_delay)
        end
    end
end

-- override: a strategy name to play instead of the selected one (Auto Progression);
-- such a run is never restarted by Auto Restart
function start_run(override, force_mode)
    local name = override or state.selected
    if not name then return false, "pick a strategy file first" end
    local where = phase()
    if not where then return false, ("place %s is neither the lobby nor the match"):format(tostring(game.PlaceId)) end
    local text, err
    if override and misc.BUILTIN_STRATS[override] then
        text = misc.BUILTIN_STRATS[override]
    else
        text, err = read_strategy(name)
    end
    if not text then return false, err end
    local parsed = parse_dsl(text)
    if #parsed.errors > 0 then return false, ("%s has %d errors - %s"):format(name, #parsed.errors, parsed.errors[1]) end

    local list, missing = plan(parsed, where)
    if where == "lobby" and #list == 0 and not config.elevators.join then
        return false, "nothing to do in the lobby"
    end
    if #missing > 0 then
        return false, ("cannot run yet - not captured: %s"):format(table.concat(missing, ", "))
    end

    if where == "match" then
        local has_vote = false
        for _, op in ipairs(list) do
            if op.op == "VoteMap" or op.op == "Map" or op.op == "GameInfo" then has_vote = true end
        end
        if not has_vote then
            say(("%s has no TDS:Map line - the game picks the map"):format(name))
        end
    end

    stop_run()
    local id = run.id
    run.active, run.name, run.list, run.index, run.towers = true, name, list, 0, {}
    run.want_mode = nil
    run.due = nil
    run.finished = false
    run.rebuild = nil
    for _, op in ipairs(parsed.ops) do
        local g = op.op == "Mode" and gamemode_by_name(op.args[1])
        if g then run.rebuild = g.rebuild end
    end
    if where == "match" then misc.log_begin(name) end
    run.restarted = misc.restarting == true    -- started by Auto Restart for a new round
    misc.restarting = false
    run.progress = override ~= nil
    run.force_mode = force_mode
    state.status = ("Running %s (%s)"):format(name, where)

    task.spawn(function()
        local last_wave = 0
        local map_ready = (where ~= "match")
        for i, op in ipairs(list) do
            if id ~= run.id then return end
            if state.leaving then
                stop_run("Leaving for the lobby to re-roll the map")
                return
            end
            run.index = i
            -- no vote area while the round is already on (a restart on the same map,
            -- or started late): the map vote and its Ready have nothing to do
            local skip_vote = false
            if INTERMISSION_OPS[op.op] and where == "match"
               and (run.restarted or (current_wave() or 0) >= 1)
               and not misc.resolve_any(config.intermission, config.intermission_alt) then
                skip_vote = true
            end
            -- the vote and Ready belong to the vote area; everything else needs the map
            if not map_ready and not INTERMISSION_OPS[op.op] then
                local deadline = os.clock() + config.map_load_wait
                state.status = ("Running %s - waiting for the map to load"):format(name)
                while id == run.id do
                    if not misc.resolve_any(config.intermission, config.intermission_alt) or current_wave() then break end
                    if os.clock() > deadline then
                        say(("map not detected as loaded after %ds - carrying on"):format(config.map_load_wait))
                        break
                    end
                    task.wait(0.5)
                end
                if id ~= run.id then return end
                map_ready = true
                state.status = ("Running %s (%s)"):format(name, where)
            end
            if op.wave > 0 and not current_wave() then
                state.status = ("Running %s - waiting for the wave counter (wave %d next)"):format(name, op.wave)
            end
            -- sped up, the money left over at the end of a wave is spent on the next
            -- wave's towers and upgrades at once, in the recorded order (log 2026-12-24,
            -- Winter Abyss: $22913 unused as the last wave began). Sells, abilities and
            -- options still wait for their wave, and so does all that comes after them.
            while id == run.id and op.wave > 0 and (current_wave() or 0) < op.wave
                and not (misc.BUY_AHEAD[op.op] and (current_wave() or 0) >= 1 and misc.fast_game()
                    and not misc.timed_upgrade(op)
                    and not misc.rebuild_ahead(run.rebuild, current_wave() or 0, op.wave)) do
                task.wait()
            end
            if id ~= run.id then return end
            state.status = ("Running %s (%s)"):format(name, where)
            local ok, e = true, nil
            if skip_vote then
                print(("[cindral] line %d (TDS:%s) skipped - no vote area, the round is already on")
                    :format(op.line, op.op))
            else
                if where == "match" and not INTERMISSION_OPS[op.op] and op.op ~= "At" and op.op ~= "Place"
                    and (op.op ~= "Upgrade" or misc.timed_upgrade(op)) and op.op ~= "VoteSkip" and misc.fast_game() then
                    misc.wait_due(run.due, id, op.wave)      -- sells, abilities, options
                    if id ~= run.id then return end
                end
                local t0 = os.clock()
                ok, e = execute(op, id)
                if where == "match" and op.op ~= "At" then
                    local due = run.due
                    local at = misc.wave_time(op.wave)
                    local now = current_wave()
                    local ahead = now and now < op.wave and ("  early, in wave %d"):format(now) or ""
                    misc.mlog(("w%d %s %s  planned %s  done %s  took %.2fs%s%s"):format(op.wave, op.op, tostring(op.args[1]),
                        due and due.wave == op.wave and tostring(due.t) or "-", at and ("%.1f"):format(at) or "?",
                        os.clock() - t0, ahead, ok and "" or "  FAILED " .. tostring(e)))
                end
            end
            if id ~= run.id then return end
            if not ok then
                stop_run(("Stopped at line %d (TDS:%s): %s"):format(op.line, op.op, tostring(e)))
                return
            end
            last_wave = math.max(last_wave, op.wave)
            -- the map vote and Ready go out back to back
            if not INTERMISSION_OPS[op.op] then task.wait() end
        end
        if where == "lobby" then
            if not config.elevators.join then
                stop_run(("Lobby part of %s done (joining is off in config)"):format(name))
                return
            end
            local want_mode = run.force_mode or run.want_mode
            if not want_mode then
                stop_run("Not joining: no gamemode - add a TDS:Mode line to the strategy")
                return
            end
            say(("joining %s"):format(tostring(want_mode)))
            local joined, info
            local g = gamemode_by_name(want_mode)
            if config.join_method == "elevator" and g and g.survival then
                joined, info = join_elevator(want_mode, function() return id == run.id end)
            else
                joined, info = join_play(want_mode)
            end
            if id ~= run.id then return end
            if joined then
                stop_run(("Joined %s - waiting for the teleport into the match"):format(info))
            else
                stop_run("Could not join: " .. tostring(info))
            end
            return
        end
        run.active = false
        state.status = ("Finished %s"):format(name)
        run.finished = true      -- every line played, not stopped
        if state.restart and not run.progress and wait_for_new_round(current_wave() or last_wave, id) then
            say("new round - restarting " .. name)
            misc.restarting = true
            local ok, rerr = start_run()
            if not ok then state.status = "Restart failed: " .. tostring(rerr) end
        end
    end)
    return true
end

-- a restart or loss mid-run shows up as the wave counter dropping while the run is
-- going. The highest wave of this run is kept, so a counter that goes blank for a
-- moment during the restart does not hide the drop.
task.spawn(function()
    local top, top_id
    while true do
        task.wait(0.1)
        if top_id ~= run.id then top, top_id = nil, run.id end
        local w = current_wave()
        if run.active and state.restart and not run.progress and top and w and w < top then
            say(("wave went %d -> %d mid-run - restarting %s"):format(top, w, tostring(run.name)))
            top = nil
            misc.restarting = true
            local ok, err = start_run()
            if not ok then stop_run("Restart failed: " .. tostring(err)) end
            top_id = run.id
        elseif w and (not top or w > top) then
            top = w
        end
    end
end)

-- the saved copy of this script: cindral.luau, or else any file in the workspace (or
-- one folder down) that starts with this script's first line
local SELF_MARK = "-- Luau | cindral.luau |"

local function find_self_file()
    if env.isfile then
        local ok, yes = pcall(env.isfile, config.self_file)
        if ok and yes == true then return config.self_file end
    end
    if not (env.listfiles and env.readfile) then return nil end
    local function looks_like_us(path)
        local lower = tostring(path):lower()
        if not (lower:match("%.luau?$") or lower:match("%.txt$")) then return false end
        local ok, text = pcall(env.readfile, path)
        return ok and type(text) == "string" and text:sub(1, #SELF_MARK) == SELF_MARK
    end
    -- executors name the workspace root differently; take the first that lists
    local top
    for _, root in ipairs({ "", ".", "/", "./" }) do
        local ok, list = pcall(env.listfiles, root)
        if ok and type(list) == "table" and #list > 0 then top = list break end
    end
    if not top then return nil, "the workspace could not be listed" end
    local seen = {}
    for i = 1, math.min(#top, 8) do seen[#seen + 1] = tostring(top[i]) end
    local folders = {}
    for _, path in ipairs(top) do
        if looks_like_us(path) then return path end
        if env.isfolder then
            local f_ok, is_dir = pcall(env.isfolder, path)
            if f_ok and is_dir then folders[#folders + 1] = path end
        end
    end
    for _, dir in ipairs(folders) do
        local d_ok, inner = pcall(env.listfiles, dir)
        if d_ok and type(inner) == "table" then
            for _, path in ipairs(inner) do
                if looks_like_us(path) then return path end
            end
        end
    end
    return nil, ("looked at %d item%s in the workspace: %s%s"):format(#top, #top == 1 and "" or "s",
        table.concat(seen, ", "), #top > #seen and ", ..." or "")
end

-- Loading and running markers are separate, including across teleports.
-- the queued copy first reads the saved settings: with Auto Load turned off after
-- it was queued, it does nothing (a queued script cannot be taken back)
local function self_loader_snippet(load_expr)
    local off_check = ('local okf, raw = pcall(readfile, %q) '
        .. 'if okf and type(raw) == "string" and raw:find(\'"auto_load":false\', 1, true) then return end ')
        :format(config.settings_file)
    return ('do if not game:IsLoaded() then game.Loaded:Wait() end '
        .. off_check
        .. 'local g if type(getgenv) == "function" then local ok, value = pcall(getgenv) '
        .. 'if ok and type(value) == "table" then g = value end end '
        .. 'local id = game.JobId if g and (g.cindral_running == id or g.cindral_loading_job == id) then return end '
        .. 'if g then g.cindral_loading_job = id end '
        .. 'local ok, err = pcall(function() %s end) '
        .. 'if g and g.cindral_loading_job == id then g.cindral_loading_job = nil end '
        .. 'if not ok then if g and g.cindral_running == id then g.cindral_running = nil end '
        .. 'warn("nosleep.gg auto load: " .. tostring(err)) end end'):format(load_expr)
end

local function queue_self()
    if state.auto_load == false then return "teleports: auto load is off" end
    if not env.queue_on_teleport then return "teleports: executor has no queue_on_teleport" end
    -- once per server: every queued copy would start in the next server
    if state.self_queued then return "teleports: already set to re-run after teleporting" end
    -- Always use the current GitHub version; a saved workspace copy may be old.
    if type(config.self_url) == "string" and config.self_url ~= "" then
        local ok, result = pcall(env.queue_on_teleport,
            self_loader_snippet(('loadstring(game:HttpGet(%q))()'):format(config.self_url)))
        if not ok or result == false then return "teleports: failed to queue: " .. tostring(result) end
        state.self_queued = true
        return "teleports: will re-run after teleporting (from the web link)"
    end
    local file, why = find_self_file()
    if not file then
        if type(config.self_url) == "string" and config.self_url ~= "" then
            local ok, result = pcall(env.queue_on_teleport, self_loader_snippet(('loadstring(game:HttpGet(%q))()'):format(config.self_url)))
            if not ok or result == false then return "teleports: failed to queue: " .. tostring(result) end
            state.self_queued = true
            return "teleports: will re-run after teleporting (from the web link)"
        end
        return ("teleports: no saved copy found - save this script as %s in the executor's workspace folder (%s)")
            :format(config.self_file, why or "no file access")
    end
    -- skipped if something else (the autoexec loader) already started it in the new server
    local ok, result = pcall(env.queue_on_teleport, self_loader_snippet(('loadstring(readfile(%q))()'):format(file)))
    if not ok or result == false then return "teleports: failed to queue: " .. tostring(result) end
    state.self_queued = true
    return ("teleports: will re-run after teleporting (from %s)"):format(file)
end

local function set_enabled(on)
    state.enabled = on and true or false
    save_settings()
    if not state.enabled then
        stop_run("Idle")
        return true
    end
    local queued = queue_self()
    say((queued:gsub("^teleports:", "Auto load:")))
    local ok, err = start_run()
    if not ok then
        state.enabled = false
        save_settings()
        state.status = "Not started"
        say(err)
        return false, err
    end
    return true
end

-- ---------------------------------------------------------------------------
-- strategy recorder
--
-- Hooks the game's own remote calls (not this script's) and writes strategy
-- lines as they happen, using the same captured call shapes the runner sends:
--   Troops/Place          -> TDS:Place(name, x, y, z)      (tower gets the next number)
--   Troops/Upgrade/Set    -> TDS:Upgrade(n)
--   Troops/Sell           -> TDS:Sell(n)
--   Troops/Target/Set     -> TDS:Priority(n, "Last")
--   Troops/Option/Set     -> TDS:SetOption(n, "Track", "Green")
--   Voting/Skip           -> TDS:VoteSkip(wave)
--   LobbyVoting/Ready     -> TDS:Ready()
--   LobbyVoting/Vote      -> TDS:Map(map)
-- A Loadout line is built from the towers the round places. Abilities are not
-- recorded: every other "Troops" call is ignored, which drops them without
-- relying on an ability call shape that has never been captured. Anything else
-- the game sends (the in-match start, a path upgrade) is written as a comment,
-- so it shows up in the file and can be captured and wired next.
-- ---------------------------------------------------------------------------
-- not strategy actions: Hotbar/Click is picking a hotbar slot before placing, and
-- Streaming/SelectTower loads the tower's skin model (both seen in a user recording,
-- 2026-12-19); the Place that follows is what gets recorded
local NOISE_NAMESPACES = { Session = true, StatePaths = true, Hotbar = true, Streaming = true }
local NOISE_FOLDERS = {
    AssetStreaming = true, Cache = true, Leaderboard = true, LobbyLeaderboard = true,
    OrderedLeaderboards = true, ServerCount = true, Chapters = true, Inventory = true,
}

local rec = {
    active = false, ops = {}, towers = {}, by_inst = setmetatable({}, { __mode = "k" }),
    known = {}, func = nil, event = nil, lines = {}, status = "Idle", last_comment = nil,
    detected_mode = nil,
}
local rec_hook_installed = false
local stop_recording  -- defined with start_recording; used by the round-end stop

-- the elevator entered by hand most recently: kept on disk because the teleport
-- into the match ends this script, and the match recording needs it afterwards
local function note_elevator(elevator, results)
    if results and results[1] == false then return end
    local difficulty, map = attr(elevator, "Difficulty"), attr(elevator, "Map")
    if difficulty == nil and map == nil then return end
    print(("[cindral] entered elevator: mode %s, map %s"):format(tostring(difficulty), tostring(map)))
    if not env.writefile then return end
    local ok, encoded = pcall(function()
        return HttpService:JSONEncode({ mode = difficulty, map = map, at = os.time() })
    end)
    if ok then pcall(env.writefile, config.elevators.last_file, encoded) end
end

local function last_elevator()
    if not (env.readfile and env.isfile) then return nil end
    local ok, yes = pcall(env.isfile, config.elevators.last_file)
    if not ok or yes ~= true then return nil end
    local r_ok, raw = pcall(env.readfile, config.elevators.last_file)
    if not r_ok then return nil end
    local d_ok, data = pcall(function() return HttpService:JSONDecode(raw) end)
    if not d_ok or type(data) ~= "table" or type(data.at) ~= "number" then return nil end
    -- a join belongs to the one match it led to: the first match that reads it puts
    -- its JobId on it, any other match ignores it (2026-12-24: a Krampus match was
    -- taken for the Badlands II match played before it)
    if phase() == "match" and data.job ~= game.JobId then
        if data.job ~= nil or os.time() - data.at > config.elevators.last_max_age then return nil end
        data.job = game.JobId
        local e_ok, encoded = pcall(function() return HttpService:JSONEncode(data) end)
        if e_ok then pcall(env.writefile, config.elevators.last_file, encoded) end
    elseif phase() ~= "match" and os.time() - data.at > config.elevators.last_max_age then
        return nil
    end
    return data
end
misc.last_join = last_elevator

-- the Recorder log: plain sentences, no timestamps
local function rec_log(line)
    local text = tostring(line)
    rec.lines[#rec.lines + 1] = text
    while #rec.lines > 300 do table.remove(rec.lines, 1) end
    if ui.rec_log then pcall(function() ui.rec_log:Append(text) end) end
end

-- pure: the log sentence for a recorded step; towers by name and index
local function describe_rec_op(op, towers)
    if op.comment then return "Note: " .. tostring(op.comment) end
    local a = op.args or {}
    local function tower(n)
        local t = towers[n]
        return ("%s (Index: %s)"):format(t and t.name or "Tower", tostring(n))
    end
    if op.op == "Place" then return ("Placed %s"):format(tower(#towers)) end
    if op.op == "Upgrade" then
        return ("Upgraded %s%s"):format(tower(a[1]), a[2] and (" - path " .. tostring(a[2])) or "")
    end
    if op.op == "Sell" then return ("Sold %s"):format(tower(a[1])) end
    if op.op == "Ability" then return ("Used %s on %s"):format(tostring(a[2]), tower(a[1])) end
    if op.op == "Priority" then return ("Set %s target to %s"):format(tower(a[1]), tostring(a[2])) end
    if op.op == "SetOption" then
        return ("Set %s %s to %s"):format(tower(a[1]), tostring(a[2]), tostring(a[3]))
    end
    if op.op == "VoteSkip" then return a[1] and ("Voted to skip wave %d"):format(a[1]) or "Voted to skip" end
    if op.op == "Ready" then return "Readied up for the match" end
    if op.op == "GameInfo" or op.op == "Map" then return ("Voted for %s"):format(tostring(a[1])) end
    if op.op == "Mode" then return ("Gamemode: %s"):format(tostring(a[1])) end
    return ("%s"):format(tostring(op.op))
end

-- match actions that get an At(seconds-into-the-wave) line in front of them
local TIMED_OPS = { Place = true, Upgrade = true, Sell = true, Ability = true,
    Priority = true, SetOption = true, VoteSkip = true }

local function rec_add(op)
    op.wave = op.wave or current_wave() or 0
    if op.op and TIMED_OPS[op.op] and misc.wave_time then
        local t = misc.wave_time(op.wave)
        if t then
            t = math.floor(t * 10 + 0.5) / 10
            -- one At per moment: actions within 0.1 s of the last At share it
            if rec.at_wave ~= op.wave or not rec.at_time or t - rec.at_time >= 0.1 then
                rec.ops[#rec.ops + 1] = { op = "At", args = { t }, wave = op.wave }
                rec.at_wave, rec.at_time = op.wave, t
            end
        end
    end
    rec.ops[#rec.ops + 1] = op
    rec_log(describe_rec_op(op, rec.towers))
end

-- one VoteSkip per wave in a recording, whoever skipped (the player, Auto Skip,
-- or the game's own VIP auto skip seen through the Skip Wave box)
local function rec_skip(w)
    if not (rec.active and w and w > 0) then return end
    rec.skip_waves = rec.skip_waves or {}
    if rec.skip_waves[w] then return end
    rec.skip_waves[w] = true
    rec_add({ op = "VoteSkip", args = { w }, wave = w })
end

local function rec_comment(text)
    if text == rec.last_comment then return end
    rec.last_comment = text
    rec_add({ comment = text })
end

-- tower number for a live tower: known already, or the nearest placement that has
-- not been matched to a tower yet
local function rec_tower_number(inst)
    if typeof(inst) ~= "Instance" then return nil end
    local n = rec.by_inst[inst]
    if n then return n end
    local pos = tower_position(inst)
    if not pos then return nil end
    local best, best_d = nil, config.bind_radius
    for i, t in ipairs(rec.towers) do
        if not t.inst and not t.sold then
            local d = xz_distance(pos, t.position)
            if d <= best_d then best, best_d = i, d end
        end
    end
    if best then
        rec.towers[best].inst = inst
        rec.by_inst[inst] = best
    end
    return best
end

local function brief_args(packed, from)
    local parts = {}
    for i = from or 1, packed.n do parts[#parts + 1] = brief(packed[i]) end
    return table.concat(parts, ", ")
end

local function rec_place(packed, results, before)
    local spec, name = packed[3], packed[4]
    local position = type(spec) == "table" and spec.Position
    if typeof(position) ~= "Vector3" or type(name) ~= "string" then
        rec_comment("Troops/Place with an unexpected shape: " .. brief_args(packed, 3))
        return
    end
    local why = refusal_of(results[1])
    if why then
        rec_log(("Placing %s was refused (%s) - not recorded"):format(name, why))
        return
    end
    local n = #rec.towers + 1
    rec.towers[n] = { name = name, position = position }
    rec_add({ op = "Place", args = { name, position.X, position.Y, position.Z } })
    -- match the new tower: returned by the server, else the new one at the spot
    local inst = typeof(results[1]) == "Instance" and results[1] or nil
    local deadline = os.clock() + config.bind_wait
    local first = true
    while not inst and (first or os.clock() < deadline) do
        first = false
        local folder_inst = resolve(config.towers_folder)
        if folder_inst then
            local best, best_d = nil, config.bind_radius
            for _, c in ipairs(folder_inst:GetChildren()) do
                if not before[c] and not rec.by_inst[c] and owned_by_me(c) then
                    local p = tower_position(c)
                    if p then
                        local d = xz_distance(p, position)
                        if d <= best_d then best, best_d = c, d end
                    end
                end
            end
            inst = best
        end
        if not inst then task.wait(0.2) end
    end
    if inst and not rec.towers[n].inst then
        rec.towers[n].inst = inst
        rec.by_inst[inst] = n
    end
end

local function rec_troop_op(packed, results, kind)
    local fields = (kind == "Sell") and packed[3] or packed[4]
    local troop = type(fields) == "table" and fields.Troop or nil
    local why = (kind == "Upgrade") and refusal_of(results[1]) or (results[1] == false and "server answered false" or nil)
    if why then
        rec_log(("%s was refused (%s) - not recorded"):format(kind, why))
        return
    end
    local n = rec_tower_number(troop)
    if not n then
        rec_comment(("%s on a tower placed before recording started - not recorded"):format(kind))
        return
    end
    -- fields other than the captured ones (an upgrade path, say) mean a call shape
    -- the runner does not know yet, so it goes in as a comment instead of a line
    local extra = {}
    local path = nil
    if kind == "Upgrade" and type(fields) == "table" and type(fields.Path) == "number" then
        path = fields.Path
    end
    if type(fields) == "table" then
        for k, v in pairs(fields) do
            if k ~= "Troop" and not (kind == "Target" and k == "Target") and not (path and k == "Path")
               and not (kind == "Option" and (k == "Name" or k == "Value")) then
                extra[#extra + 1] = ("%s=%s"):format(tostring(k), brief(v))
            end
        end
    end
    if #extra > 0 then
        rec_comment(("%s on tower %d with extra fields {%s} - send this capture to wire it")
            :format(kind, n, table.concat(extra, ", ")))
        return
    end
    if kind == "Upgrade" then
        rec_add({ op = "Upgrade", args = path and { n, path } or { n } })
    elseif kind == "Sell" then
        rec.towers[n].sold = true
        rec_add({ op = "Sell", args = { n } })
    elseif kind == "Target" then
        rec_add({ op = "Priority", args = { n, tostring(fields.Target) } })
    elseif kind == "Option" then
        if type(fields.Name) ~= "string" or (type(fields.Value) ~= "string" and type(fields.Value) ~= "number"
           and type(fields.Value) ~= "boolean") then
            rec_comment(("Option on tower %d with unexpected Name/Value {%s=%s} - not recorded")
                :format(n, brief(fields.Name), brief(fields.Value)))
            return
        end
        rec_add({ op = "SetOption", args = { n, fields.Name, fields.Value } })
    end
end

-- ---- round end -------------------------------------------------------------
-- on screen: the label and every GuiObject above it Visible, its ScreenGui Enabled
local function gui_shown(inst)
    local node = inst
    while node and not node:IsA("PlayerGui") do
        local ok, shown = pcall(function()
            if node:IsA("GuiObject") then return node.Visible end
            if node:IsA("LayerCollector") then return node.Enabled end
            return true
        end)
        if not ok or shown == false then return false end
        node = node.Parent
    end
    return node ~= nil
end

-- ---------------------------------------------------------------------------
-- The game's "Skip Wave?" box (user screenshot 2026-12-22: title "Skip Wave?",
-- "0/1 Required", a tick and a cross button). Found by its title text, not by a
-- path. Returns shown, votes, needed (votes/needed from the "n/m Required" line).
-- ---------------------------------------------------------------------------
misc.skip_box = { title = nil, scanned_at = 0, seen = false }

-- pure: "0/1 Required" -> 0, 1
function misc.parse_skip_votes(text)
    local a, b = tostring(text or ""):match("(%d+)%s*/%s*(%d+)")
    return tonumber(a), tonumber(b)
end

function misc.skip_prompt()
    local box = misc.skip_box
    local title = box.title
    if not (title and title.Parent) then
        title = nil
        if os.clock() - box.scanned_at < 1 then return false end
        box.scanned_at = os.clock()
        local lp = Players.LocalPlayer
        local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
        if not pg then return false end
        pcall(function()
            for _, d in ipairs(pg:GetDescendants()) do
                if d:IsA("TextLabel") and tostring(d.Text):lower():find("^%s*skip wave") then
                    title = d
                    break
                end
            end
        end)
        box.title = title
        if not title then return false end
    end
    if not gui_shown(title) then return false end
    box.seen = true
    local votes, needed
    pcall(function()
        local holder = title.Parent and title.Parent.Parent or title.Parent
        for _, d in ipairs(holder:GetDescendants()) do
            if d:IsA("TextLabel") and tostring(d.Text):lower():find("required", 1, true) then
                votes, needed = misc.parse_skip_votes(d.Text)
                box.count = d
                break
            end
        end
    end)
    return true, votes, needed
end

-- { the end-of-round frame } while it is on screen, else {}
local function end_screen_labels()
    local found = {}
    local lp = Players.LocalPlayer
    local node = lp and lp:FindFirstChildOfClass("PlayerGui")
    for seg in tostring(config.rec_end.screen or ""):gmatch("[^%.]+") do
        if not node then return found end
        node = node:FindFirstChild(seg)
    end
    if node and gui_shown(node) then found[1] = node end
    return found
end

local function is_end_remote(remote)
    local ok, full = pcall(function() return remote:GetFullName() end)
    if not ok or type(full) ~= "string" then return false end
    for _, path in ipairs(config.rec_end.remotes) do
        if full:sub(-#path) == path then return true end
    end
    return false
end

-- set by the UI so an automatic stop saves under the name box like the button does
rec.on_auto_stop = nil

local function rec_auto_stop(reason)
    if not rec.active then return end
    rec_log("Round over (" .. reason .. ") - saving")
    if rec.on_auto_stop then
        local ok, err = pcall(rec.on_auto_stop, reason)
        if not ok then rec_log("Auto stop failed: " .. tostring(err)) end
    else
        local ok, info = stop_recording("Strat")
        if not ok then rec_log("Auto stop: " .. tostring(info)) end
    end
end

-- leaving the match by teleport (rematch, back to lobby, kicked to the lobby)
do
    local lp = Players.LocalPlayer
    if lp then
        pcall(function()
            lp.OnTeleport:Connect(function(teleport_state)
                if teleport_state == Enum.TeleportState.Started then rec_auto_stop("teleport started") end
            end)
        end)
    end
end

local function is_modifier_remote(remote)
    local ok, full = pcall(function() return remote:GetFullName() end)
    return ok and type(full) == "string" and full:sub(-#"Modifiers.RF:BulkVoteModifiers") == "Modifiers.RF:BulkVoteModifiers"
end

local function rec_call(remote, method, packed, results, before)
    -- the player's speed button; a refused press cannot be told apart (no answer)
    if remote == rec.event and packed[1] == "TicketsManager" and packed[2] == "CycleTimeScale" then
        -- counted from the speed in use before the first press: a match can start at 2x
        -- without a press (log 2026-12-24, Summer Castle)
        if misc.ts.steps == 0 then
            misc.ts.base_step = ({ [1.5] = 1, [2] = 2 })[misc.ts.speed or 1] or 0
        end
        misc.ts.steps = misc.ts.steps + 1
        misc.mlog("speed button pressed")
        misc.ts.hints, misc.ts.hinted = {}, nil      -- the speed changed: old evidence is void
        return
    end
    if rec.active and is_modifier_remote(remote) then
        if results[1] ~= false and type(packed[1]) == "table" then
            local set = {}
            for k, v in pairs(packed[1]) do if type(k) == "string" and v == true then set[k] = true end end
            rec.modifiers = set
            local names = {}
            for k in pairs(set) do names[#names + 1] = k end
            table.sort(names)
            rec_log("Voted modifiers: " .. (#names > 0 and table.concat(names, ", ") or "none"))
        end
        return
    end
    if remote == rec.func and packed[1] == "Multiplayer" and packed[2] == "v2:start"
       and type(packed[3]) == "table" and type(packed[3].mode) == "string" then
        if results[1] ~= false then
            local g = gamemode_by_args(packed[3])
            if not g then
                print(("[cindral] joined through PLAY with an unknown gamemode: %s"):format(brief(packed[3])))
                -- remembered with its arguments: the recording names them, so the mode
                -- can be added, and an older join is not taken for this one
                if env.writefile then
                    local plain = {}
                    for k, v in pairs(packed[3]) do
                        if type(v) == "string" or type(v) == "number" or type(v) == "boolean" then plain[tostring(k)] = v end
                    end
                    local ok, encoded = pcall(function() return HttpService:JSONEncode({ unknown = plain, at = os.time() }) end)
                    if ok then pcall(env.writefile, config.elevators.last_file, encoded) end
                    local pick = state.arcade_on and misc.arcade_mode_of(state.arcade_mode)
                    local entry = pick and gamemode_by_name(pick)
                    if entry and not entry.mode then misc.save_join(entry.name, plain) end
                end
                if rec.active then rec_add({ comment = "not wired yet: Multiplayer v2:start " .. brief(packed[3]) }) end
                return
            end
            local difficulty = g.name
            print(("[cindral] joined through PLAY: %s"):format(difficulty))
            if env.writefile then
                local ok, encoded = pcall(function()
                    return HttpService:JSONEncode({ mode = difficulty, at = os.time() })
                end)
                if ok then pcall(env.writefile, config.elevators.last_file, encoded) end
            end
            if rec.active then rec_add({ op = "Mode", args = { difficulty } }) end
        end
        return
    end
    if remote == rec.enter then
        note_elevator(packed[1], results)
        if rec.active then
            local mode = attr(packed[1], "Difficulty")
            if mode then rec_add({ op = "Mode", args = { tostring(mode) } }) end
        end
        return
    end
    if remote == rec.func and packed[1] == "Troops" and packed[2] == "Place"
       and type(packed[4]) == "string" and typeof(results[1]) == "Instance" then
        tower_types[results[1]] = packed[4]
    end
    -- the map the player voted for, recording or not (to learn its fingerprint)
    if remote == rec.event and packed[1] == "LobbyVoting" and packed[2] == "Vote" and type(packed[3]) == "string" then
        misc.expected_map = packed[3]
    end
    if not rec.active then return end
    if is_end_remote(remote) then
        local ok_n, n = pcall(function() return remote.Name end)
        return rec_auto_stop(("%s pressed"):format(ok_n and n or "round end"))
    end
    local ns, act = packed[1], packed[2]
    if remote == rec.func and ns == "Troops" then
        if act == "Place" then return rec_place(packed, results, before or {}) end
        if act == "Upgrade" and packed[3] == "Set" then return rec_troop_op(packed, results, "Upgrade") end
        if act == "Sell" then return rec_troop_op(packed, results, "Sell") end
        if act == "Target" and packed[3] == "Set" then return rec_troop_op(packed, results, "Target") end
        if act == "Option" and packed[3] == "Set" then return rec_troop_op(packed, results, "Option") end
        if act == "Abilities" and packed[3] == "Activate" then return misc.rec_ability(packed, results) end
        -- any other Troops call (UI lookups) is deliberately not recorded
        return
    end
    if remote == rec.event and ns == "LobbyVoting" then
        if act == "Ready" then
            rec_add({ op = "Ready", args = {} })
            return
        end
        if act == "Vote" and type(packed[3]) == "string" then
            rec_add({ op = "GameInfo", args = { packed[3], { __table = {} }, n = 2 } })
            return
        end
    end
    if remote == rec.func and ns == "Voting" and act == "Skip" then
        local w = current_wave()
        -- before wave 1 this call is the in-match Ready: not recorded, so a played
        -- strategy never readies up early; skips during waves are recorded
        -- skipping a dialogue is the same call: not a wave skip
        if misc.dialogue and os.clock() - (misc.dialogue.shown_at or -100) < 1.5 then return end
        rec_skip(w)
        return
    end

    -- everything else: noise is dropped, the rest is noted for capturing
    local ok_path, full = pcall(function() return remote:GetFullName() end)
    if not ok_path or type(full) ~= "string" or full:sub(1, 18) ~= "ReplicatedStorage." then return end
    local parent_name = ""
    pcall(function() parent_name = remote.Parent.Name end)
    if NOISE_FOLDERS[parent_name] then return end
    if (remote == rec.func or remote == rec.event) and type(ns) == "string" and NOISE_NAMESPACES[ns] then return end
    if remote == rec.event and ns == "Inventory" then
        -- Golden switched while recording: keep the header's Golden line in step
        if packed[3] == "Golden" and type(packed[4]) == "string" and (packed[2] == "Equip" or packed[2] == "Unequip") then
            rec.inventory = type(rec.inventory) == "table" and rec.inventory or {}
            local entry = type(rec.inventory[packed[4]]) == "table" and rec.inventory[packed[4]] or {}
            entry.GoldenPerks = packed[2] == "Equip"
            rec.inventory[packed[4]] = entry
        end
        return
    end
    local short = full:gsub("^ReplicatedStorage%.", "")
    rec_comment(("not wired yet: %s %s(%s)"):format(short,
        method == "InvokeServer" and "invoke" or "fire", brief_args(packed)))
end

-- ---------------------------------------------------------------------------
-- Tower Controls (Misc tab): upgrade or sell several of your towers at once.
-- Calls are the captured Troops/Upgrade/Set and Troops/Sell. While recording they
-- are written to the strategy like the same action done by hand.
-- ---------------------------------------------------------------------------
-- { { inst, label } } for the towers that are yours, in the order first seen.
-- A tower with no Owner value counts as yours (see owned_by_me).
local function my_towers()
    local out = {}
    local folder_inst = resolve(config.towers_folder)
    if not folder_inst then return out end
    for _, c in ipairs(folder_inst:GetChildren()) do
        if owned_by_me(c) then
            if not tower_seen[c] then
                tower_seen_n = tower_seen_n + 1
                tower_seen[c] = tower_seen_n
            end
            out[#out + 1] = c
        end
    end
    table.sort(out, function(a, b) return tower_seen[a] < tower_seen[b] end)
    local count, list = {}, {}
    for _, c in ipairs(out) do
        local kind = tower_types[c] or c.Name
        count[kind] = (count[kind] or 0) + 1
        list[#list + 1] = { inst = c, label = ("%s #%d"):format(kind, count[kind]) }
    end
    return list
end

-- runs `kind` ("Upgrade" | "Sell") on each tower still in the folder; returns a summary
local function tower_action(kind, towers)
    if #towers == 0 then return false, "select towers first" end
    local done, refused, gone = 0, 0, 0
    for _, t in ipairs(towers) do
        if not t.Parent then
            gone = gone + 1
        else
            local packed
            if kind == "Upgrade" then
                packed = table.pack("Troops", "Upgrade", "Set", { Troop = t })
            else
                packed = table.pack("Troops", "Sell", { Troop = t })
            end
            local ok, err, result = invoke("func", table.unpack(packed, 1, packed.n))
            local why = ok and ((kind == "Upgrade") and refusal_of(result) or (result == false and "false" or nil))
            if ok and not why then
                done = done + 1
                if rec.active and rec.func then
                    pcall(rec_call, rec.func, "InvokeServer", packed, table.pack(result))
                end
            else
                refused = refused + 1
                print(("[cindral] %s %s -> %s"):format(kind, t.Name, ok and tostring(why) or ("error: " .. tostring(err))))
            end
        end
    end
    local verb = kind == "Upgrade" and "upgraded" or "sold"
    local msg = ("%s %d of %d"):format(verb, done, #towers)
    if refused > 0 then msg = msg .. (", %d refused%s"):format(refused, kind == "Upgrade" and " (cash or max level?)" or "") end
    if gone > 0 then msg = msg .. (", %d already gone"):format(gone) end
    return done > 0, msg
end


-- ---------------------------------------------------------------------------
-- Anti-Lag (Misc tab). Switches visual effects off by Roblox class, not by game
-- folder (the game's effect folders are not known), and remembers each value it
-- changed so turning it off puts exactly those back. Enemies are made invisible
-- (config.enemies_folder); towers and the remotes the recorder watches are not
-- touched, so it can stay on while recording.
-- ---------------------------------------------------------------------------
misc.LAG_ENABLED = {  -- class -> property set to false
    ParticleEmitter = "Enabled", Trail = "Enabled", Beam = "Enabled",
    Smoke = "Enabled", Fire = "Enabled", Sparkles = "Enabled",
    Explosion = "Visible",
    BloomEffect = "Enabled", BlurEffect = "Enabled", SunRaysEffect = "Enabled",
    DepthOfFieldEffect = "Enabled",
}
local lag = { on = false, saved = {}, conns = {}, shadows = nil,
    hidden = setmetatable({}, { __mode = "k" }) }  -- enemy part -> { prop, value }

-- Anti-Lag also makes enemies invisible: parts, decals and their health bars.
-- Enemies are removed by the game when they die, hence the weak table.
misc.HIDE_PROPS = {
    BasePart = { "Transparency", 1 }, Decal = { "Transparency", 1 }, Texture = { "Transparency", 1 },
    BillboardGui = { "Enabled", false }, SurfaceGui = { "Enabled", false },
    ParticleEmitter = { "Enabled", false }, Trail = { "Enabled", false }, Beam = { "Enabled", false },
}
function misc.lag_hide(inst)
    for cls, pv in pairs(misc.HIDE_PROPS) do
        local ok, is = pcall(function() return inst:IsA(cls) end)
        if ok and is then
            local r_ok, was = pcall(function() return inst[pv[1]] end)
            if r_ok and was ~= pv[2] then
                if lag.hidden[inst] == nil then lag.hidden[inst] = { prop = pv[1], value = was } end
                pcall(function() inst[pv[1]] = pv[2] end)
            end
            return
        end
    end
end

function misc.lag_quiet(inst)
    local ok, cls = pcall(function() return inst.ClassName end)
    local prop = ok and misc.LAG_ENABLED[cls]
    if not prop then return end
    local r_ok, was = pcall(function() return inst[prop] end)
    if not r_ok or was == false then return end
    if lag.saved[inst] == nil then lag.saved[inst] = { prop = prop, value = was } end
    pcall(function() inst[prop] = false end)
end

-- enemies folder: hidden now and as they spawn. The folder may only appear once the
-- round starts, so the watcher below calls this again until it is hooked.
function misc.lag_hook_enemies()
    if lag.enemies and lag.enemies.Parent then return lag.enemies end
    local enemies = config.enemies_folder and resolve(config.enemies_folder)
    if not enemies then return nil end
    lag.enemies = enemies
    local ok, all = pcall(function() return enemies:GetDescendants() end)
    if ok then for _, d in ipairs(all) do misc.lag_hide(d) end end
    local c_ok, conn = pcall(function()
        return enemies.DescendantAdded:Connect(function(d)
            if lag.on then misc.lag_hide(d) end
        end)
    end)
    if c_ok and conn then lag.conns[#lag.conns + 1] = conn end
    return enemies
end

-- keeps the saved setting applied: turns Anti-Lag on once the match is detected
-- and hooks the enemies folder when it appears (no need to toggle it again)
local lag_watching = false
function misc.start_anti_lag_watch()
    if lag_watching then return end
    lag_watching = true
    task.spawn(function()
        while true do
            task.wait(1)
            if state.anti_lag and phase() == "match" then
                if not lag.on then
                    pcall(misc.set_anti_lag, true)
                elseif not (lag.enemies and lag.enemies.Parent) then
                    if pcall(misc.lag_hook_enemies) and lag.enemies then say("anti-lag: enemies hidden") end
                end
            end
        end
    end)
end

-- only in a match; in the lobby the setting is kept and applies on arrival
function misc.set_anti_lag(on)
    on = on and true or false
    if on and phase() ~= "match" then
        say("anti-lag is saved and turns on in the match")
        return
    end
    if on == lag.on then return end
    lag.on = on
    local ws = game:GetService("Workspace")
    local lighting = game:GetService("Lighting")
    if on then
        for _, root in ipairs({ ws, lighting }) do
            local ok, all = pcall(function() return root:GetDescendants() end)
            if ok then for _, d in ipairs(all) do misc.lag_quiet(d) end end
            local c_ok, conn = pcall(function()
                return root.DescendantAdded:Connect(function(d)
                    if lag.on then misc.lag_quiet(d) end
                end)
            end)
            if c_ok and conn then lag.conns[#lag.conns + 1] = conn end
        end
        local enemies = misc.lag_hook_enemies()
        local s_ok, shadows = pcall(function() return lighting.GlobalShadows end)
        if s_ok and shadows then
            lag.shadows = shadows
            pcall(function() lighting.GlobalShadows = false end)
        end
        local n = 0
        for _ in pairs(lag.saved) do n = n + 1 end
        say(("anti-lag on: %d effects off%s"):format(n,
            enemies and ", enemies hidden" or (config.enemies_folder and ", enemies folder not found"
                or ", enemies not hidden (folder not captured yet)")))
    else
        for _, c in ipairs(lag.conns) do pcall(function() c:Disconnect() end) end
        lag.conns = {}
        lag.enemies = nil
        local n = 0
        for inst, v in pairs(lag.saved) do
            if pcall(function() inst[v.prop] = v.value end) then n = n + 1 end
        end
        lag.saved = {}
        for inst, v in pairs(lag.hidden) do pcall(function() inst[v.prop] = v.value end) end
        lag.hidden = setmetatable({}, { __mode = "k" })
        if lag.shadows ~= nil then
            pcall(function() lighting.GlobalShadows = lag.shadows end)
            lag.shadows = nil
        end
        say(("anti-lag off: %d effects back"):format(n))
    end
end

-- ---------------------------------------------------------------------------
-- Utilities (Misc tab): quests, playtime rewards, spins. Lobby only.
-- ---------------------------------------------------------------------------
-- pure: quest ids from a RequestState answer. Each quest entry's own fields were
-- not shown in the capture, so the id is taken from entry.id or entry.quest.id;
-- an entry that says claimed = true or completed = false is skipped.
function misc.quest_ids(answer)
    local ids = {}
    local groups = type(answer) == "table" and answer.groups
    if type(groups) ~= "table" then return ids end
    for _, gname in ipairs(config.utilities.quest_groups) do
        local list = groups[gname]
        if type(list) == "table" then
            for _, entry in pairs(list) do
                if type(entry) == "table" then
                    local id = entry.id
                    if type(id) ~= "string" and type(entry.quest) == "table" then id = entry.quest.id end
                    if type(id) == "string" and id:find(":", 1, true)
                       and entry.claimed ~= true and entry.completed ~= false then
                        ids[#ids + 1] = id
                    end
                end
            end
        end
    end
    table.sort(ids)
    return ids
end

function misc.net_call(path, ...)
    local remote, err = resolve(path)
    if not remote then return false, err end
    local args = table.pack(...)
    local ok, res = pcall(function()
        if remote:IsA("RemoteFunction") then return remote:InvokeServer(table.unpack(args, 1, args.n)) end
        remote:FireServer(table.unpack(args, 1, args.n))
        return true
    end)
    if not ok then return false, tostring(res) end
    return true, nil, res
end

function misc.claim_quests()
    local ok, err, answer = misc.net_call("ReplicatedStorage.Network.Quests.RF:RequestState")
    if not ok then return 0, "quest list: " .. tostring(err) end
    local claimed = 0
    for _, id in ipairs(misc.quest_ids(answer)) do
        local c_ok, _, res = misc.net_call("ReplicatedStorage.Network.Quests.RF:ClaimQuest", id)
        if c_ok and res == true then
            claimed = claimed + 1
            print("[cindral] claimed quest " .. id)
        end
    end
    return claimed
end

function misc.claim_playtime()
    local claimed = 0
    for i = 1, config.utilities.playtime_max do
        local ok, _, res = misc.net_call("ReplicatedStorage.Network.PlaytimeRewards.RF:ClaimReward", i)
        if ok and res == true then
            claimed = claimed + 1
            print(("[cindral] claimed playtime reward %d"):format(i))
        end
    end
    return claimed
end

-- login reward (user capture, lobby, 2026-12-25): the server announces it with
-- Network.DailySpin.RE:OnDailyReward({ claimable = true, day = 10 }), the claim is
-- Network.DailySpin.RF:RedeemReward() -> true, without arguments. The announcement can come
-- before the script is loaded, and right after joining the server can still say no, so it is
-- tried every few seconds at first and every two minutes later on. RF:GetDailyReward (its
-- answer was not captured) is asked first: only a clear claimable = false holds a try back.
misc.daily = { claimable = nil, next_at = 0, tries = 0, watched = false, busy = false }
function misc.watch_daily()
    if misc.daily.watched then return end
    local ev = resolve("ReplicatedStorage.Network.DailySpin.RE:OnDailyReward")
    if not ev then return end
    misc.daily.watched = pcall(function()
        ev.OnClientEvent:Connect(function(info)
            if type(info) ~= "table" or type(info.claimable) ~= "boolean" then return end
            misc.daily.claimable = info.claimable
            if info.claimable then misc.daily.next_at, misc.daily.tries = 0, 0 end
        end)
    end)
end

function misc.claim_daily()
    misc.watch_daily()
    local d = misc.daily
    if d.busy or os.clock() < d.next_at then return 0 end
    d.busy = true
    d.tries = d.tries + 1
    d.next_at = os.clock() + (d.tries <= 12 and 5 or 120)
    local claimed = 0
    pcall(function()
        -- asked on the side: no answer within 4 s must not hold up the claim
        local answered = false
        task.spawn(function()
            local ok, _, info = misc.net_call("ReplicatedStorage.Network.DailySpin.RF:GetDailyReward")
            if ok and type(info) == "table" and type(info.claimable) == "boolean" then d.claimable = info.claimable end
            answered = true
        end)
        local deadline = os.clock() + 4
        while not answered and os.clock() < deadline do task.wait(0.1) end
        if d.claimable == false then
            d.next_at = os.clock() + 120
            return
        end
        local r_ok, _, res = misc.net_call("ReplicatedStorage.Network.DailySpin.RF:RedeemReward")
        if r_ok and res == true then
            d.claimable = nil               -- asked for again, for the next day
            d.next_at, d.tries = os.clock() + 120, 13
            claimed = 1
        end
    end)
    d.busy = false
    return claimed
end

-- on its own, so that nothing else of the round (quests, spins, crates) can hold it up
misc.daily_loop = false
function misc.start_daily()
    if misc.daily_loop then return end
    misc.daily_loop = true
    task.spawn(function()
        while true do
            if state.auto_rewards and phase() == "lobby" then
                local ok, n = pcall(misc.claim_daily)
                if ok and n > 0 then say("claimed login reward") end
            end
            task.wait(1)
        end
    end)
end

-- Christmas advent calendar (user capture, lobby, 2026-12-25), neither call takes
-- arguments:
--   Network.Advent.RF:GetState() -> { days = { [1] = { status = "claimed" }, [4] =
--     { status = "locked" } ... }, nextDay = 4, nextUnlockAt = <unix>, endsAt = <unix> }
--   Network.Advent.RF:Claim()    -> { day = 3, prize = { name, type }, rewards }
-- The status of a day that can be opened was not captured: anything that is neither
-- "claimed" nor "locked" counts, and so does a passed nextUnlockAt.
misc.advent = { next_at = 0 }

-- pure: can a day be opened now?
function misc.advent_open(info, now)
    if type(info) ~= "table" or type(info.days) ~= "table" then return false end
    if type(info.endsAt) == "number" and now >= info.endsAt then return false end
    local left = false
    for _, day in pairs(info.days) do
        local status = type(day) == "table" and day.status
        if status ~= "claimed" then left = true end
        if type(status) == "string" and status ~= "claimed" and status ~= "locked" then return true end
    end
    return left and type(info.nextUnlockAt) == "number" and now >= info.nextUnlockAt
end

function misc.claim_advent()
    local a, claimed = misc.advent, 0
    if os.time() < a.next_at or not resolve("ReplicatedStorage.Network.Advent.RF:Claim") then return 0 end
    for _ = 1, 12 do                    -- days left over from before, if the game keeps them
        a.next_at = os.time() + 600     -- a refused claim or no answer: not every round
        local ok, _, info = misc.net_call("ReplicatedStorage.Network.Advent.RF:GetState")
        if not ok or type(info) ~= "table" then
            a.fails = (a.fails or 0) + 1
            if a.fails <= 6 then a.next_at = os.time() + 10 end      -- the game is still loading
            break
        end
        if not misc.advent_open(info, os.time()) then
            if type(info.nextUnlockAt) == "number" and info.nextUnlockAt > os.time() then a.next_at = info.nextUnlockAt + 2 end
            break
        end
        local c_ok, _, res = misc.net_call("ReplicatedStorage.Network.Advent.RF:Claim")
        if not c_ok or type(res) ~= "table" or res.day == nil then break end
        claimed = claimed + 1
    end
    return claimed
end

function misc.spin_tickets()
    local lp = Players.LocalPlayer
    local v = lp and lp:FindFirstChild("SpinTickets")
    local ok, n = pcall(function() return v and v.Value end)
    return (ok and type(n) == "number") and n or 0
end

function misc.use_spins()
    local spun = 0
    while misc.spin_tickets() > 0 and spun < config.utilities.spin_max do
        misc.net_call("ReplicatedStorage.Network.DailySpin.URE:WheelPromptShow")
        local ok, _, res = misc.net_call("ReplicatedStorage.Network.DailySpin.RF:RedeemSpin")
        if not ok or res ~= true then break end
        spun = spun + 1
        task.wait(config.utilities.spin_gap)
    end
    return spun
end

-- { { title, name } } for every achievement data script. title is read with
-- require (plain data, seen in achievements_dump); name is the script's own name.
function misc.achievement_list()
    local root = resolve(config.utilities.achievements_root)
    local list = {}
    if not root then return list end
    local ok, all = pcall(function() return root:GetDescendants() end)
    if not ok then return list end
    for _, d in ipairs(all) do
        local is_mod = false
        pcall(function() is_mod = d:IsA("ModuleScript") end)
        if is_mod then
            local title
            local r_ok, data = pcall(require, d)
            if r_ok and type(data) == "table" and type(data.title) == "string" then title = data.title end
            list[#list + 1] = { title = title or d.Name, name = d.Name }
        end
    end
    table.sort(list, function(a, b) return a.title < b.title end)
    return list
end

-- claimed ones are not asked again this session; unfinished ones answer false
misc.achievements_done = {}
misc.achievements_at = -math.huge

function misc.claim_achievements(force)
    if not force and os.clock() - misc.achievements_at < config.utilities.achievements_every then return 0 end
    misc.achievements_at = os.clock()
    local claimed = 0
    for _, a in ipairs(misc.achievement_list()) do
        if not misc.achievements_done[a.name] then
            local ok, _, res = misc.net_call("ReplicatedStorage.Network.Achievements.RF:Claim", a.title)
            if not (ok and res == true) and a.name ~= a.title then
                ok, _, res = misc.net_call("ReplicatedStorage.Network.Achievements.RF:Claim", a.name)
            end
            if ok and res == true then
                misc.achievements_done[a.name] = true
                claimed = claimed + 1
                print("[cindral] claimed achievement " .. a.title)
            end
        end
    end
    return claimed
end

-- one round of whatever is switched on; returns a short summary or nil
-- pure: the item names of one Open answer, or nil when it opened nothing
function misc.crate_results(answer)
    if type(answer) ~= "table" or type(answer.results) ~= "table" then return nil end
    local names = {}
    for _, r in pairs(answer.results) do
        if type(r) == "table" and r.name ~= nil then names[#names + 1] = tostring(r.name) end
    end
    if #names == 0 then return nil end
    return names
end

-- { [grade] = crates opened } this round
function misc.open_crates()
    local opened, total = {}, 0
    for _, grade in ipairs(config.utilities.crates) do
        local n = 0
        while n < config.utilities.crate_max do
            local ok, err, answer = invoke("func", "Inventory", "Open", "Crate", grade)
            local names = ok and misc.crate_results(answer)
            if not names then break end
            n = n + 1
            print(("[cindral] opened %s crate: %s"):format(grade, table.concat(names, ", ")))
            task.wait(config.utilities.crate_gap)
        end
        if n > 0 then opened[grade] = n total = total + n end
    end
    return total, opened
end

misc.force_achievements = true   -- the first round (and switching it on) checks at once
function misc.utilities_round()
    if phase() ~= "lobby" then return nil end
    local parts = {}
    if state.auto_quest then
        local n, err = misc.claim_quests()
        if err then parts[#parts + 1] = err elseif n > 0 then parts[#parts + 1] = ("%d quest%s"):format(n, n == 1 and "" or "s") end
    end
    if state.auto_rewards then
        -- before the spins: a login reward can be a spin ticket
        if misc.claim_daily() > 0 then parts[#parts + 1] = "login reward" end
        local ad = misc.claim_advent()
        if ad > 0 then parts[#parts + 1] = ("%d advent day%s"):format(ad, ad == 1 and "" or "s") end
        local p = misc.claim_playtime()
        if p > 0 then parts[#parts + 1] = ("%d playtime reward%s"):format(p, p == 1 and "" or "s") end
        local sp = misc.use_spins()
        if sp > 0 then parts[#parts + 1] = ("%d spin%s"):format(sp, sp == 1 and "" or "s") end
    end
    if state.auto_crates then
        local c = misc.open_crates()
        if c > 0 then parts[#parts + 1] = ("%d crate%s opened"):format(c, c == 1 and "" or "s") end
    end
    if state.auto_achievements then
        local a = misc.claim_achievements(misc.force_achievements)
        misc.force_achievements = false
        if a > 0 then parts[#parts + 1] = ("%d achievement%s"):format(a, a == 1 and "" or "s") end
    end
    if #parts == 0 then return nil end
    return "claimed " .. table.concat(parts, ", ")
end

-- Auto Vote Modifiers: once per match, while the intermission (map vote) is up
misc.modifiers_voted_in = nil   -- the intermission instance already voted in
function misc.auto_vote_modifiers_tick()
    if not state.auto_modifiers or phase() ~= "match" then return nil end
    local inter = misc.resolve_any(config.intermission, config.intermission_alt)
    if not inter or inter == misc.modifiers_voted_in then return nil end
    local set = {}
    for _, k in ipairs(state.modifiers or {}) do set[k] = true end
    if not next(set) then return nil end
    misc.modifiers_voted_in = inter
    local ok, err = vote_modifiers(set)
    return ok and ("voted %d modifier%s"):format(#state.modifiers, #state.modifiers == 1 and "" or "s")
        or ("modifier vote failed: " .. tostring(err))
end

misc.modifiers_started = false
-- ---------------------------------------------------------------------------
-- Auto Skip (Auto tab): votes skip once per wave in any match, with or without a
-- strategy or Auto Progression running. Same call as TDS:VoteSkip. While the
-- Recorder is on, each skip it sends is written as a TDS:VoteSkip line.
-- ---------------------------------------------------------------------------
local skip_started = false
-- while recording: what the Skip Wave box did, in skip_log.txt (last 300 lines), to
-- find out why a skip is missing from a recording
function misc.skip_log(text)
    if not rec.active then return end
    local box = misc.skip_box
    box.log = box.log or {}
    local w = current_wave()
    local t = misc.wave_time and misc.wave_time(w or 0)
    box.log[#box.log + 1] = ("wave %s  %s  %s"):format(tostring(w), t and ("%.2fs"):format(t) or "?", text)
    if #box.log > 300 then table.remove(box.log, 1) end
    misc.log_file("skip_log.txt", table.concat(box.log, "\n"))
end

-- While recording: a wave is counted as skipped when the Skip Wave box shows
-- enough votes (e.g. 1/1), or closes after showing at least one vote. This catches
-- skips nothing in Cindral sees as a call, like the game's VIP auto skip. Each vote
-- counts once: a box still showing the last wave's 1/1 when the next wave begins is
-- not a new skip, the box has to close or go back to 0 votes first. The VIP vote can
-- follow within a frame or two of "0/1", so the box is read every frame, and a text
-- change that ends on enough votes in a later wave also counts as a new vote.
function misc.start_skip_record_watch()
    if misc.skip_box.watching then return end
    misc.skip_box.watching = true
    task.spawn(function()
        local box_wave, counted, voted      -- the wave this box belongs to
        local watched, conn
        local last_look
        local function watch_text(label)
            if label == watched then return end
            if conn then pcall(function() conn:Disconnect() end) end
            watched, conn = label, nil
            if not label then return end
            pcall(function()
                conn = label:GetPropertyChangedSignal("Text"):Connect(function()
                    local votes = misc.parse_skip_votes(label.Text)
                    local w = current_wave()
                    if votes == 0 or (votes and box_wave and w and w ~= box_wave) then
                        box_wave, counted, voted = nil, false, false     -- a new vote
                    end
                end)
            end)
        end
        while true do
            task.wait()
            if rec.active and phase() == "match" then
                local shown, votes, needed = misc.skip_prompt()
                watch_text(misc.skip_box.count)
                local look = shown and ("box %s/%s"):format(tostring(votes), tostring(needed)) or "box hidden"
                if look ~= last_look then
                    last_look = look
                    misc.skip_log(look)
                end
                if shown then
                    if not box_wave or votes == 0 then
                        box_wave, counted, voted = current_wave(), false, false
                    end
                    if votes and votes > 0 then voted = true end
                    if not counted and votes and needed and votes >= needed then
                        counted = true
                        rec_skip(box_wave)
                    end
                else
                    if voted and not counted then rec_skip(box_wave) end
                    box_wave, counted, voted = nil, false, false
                end
            else
                box_wave, counted, voted = nil, false, false
            end
        end
    end)
end

function misc.start_auto_skip()
    misc.start_skip_record_watch()
    if skip_started then return end
    skip_started = true
    task.spawn(function()
        local last_wave, last_sent
        local wave_seen_at = {}
        while true do
            task.wait(0.25)
            if state.auto_skip and phase() == "match" then
                local w = current_wave()
                if w and last_wave and w < last_wave then
                    last_wave, wave_seen_at = nil, {}       -- restarted: a new round
                end
                if w and not wave_seen_at[w] then wave_seen_at[w] = os.clock() end
                local shown, votes = misc.skip_prompt()
                if shown then
                    -- the box is up: vote, and again if it still shows no votes
                    if (votes == nil or votes == 0) and os.clock() - (last_sent or 0) > 0.75 then
                        local ok, err, result = invoke("func", "Voting", "Skip")
                        last_sent = os.clock()
                        misc.skip_log("auto skip voted -> " .. (ok and brief(result) or tostring(err)))
                        if not ok then
                            print("[cindral] auto skip: " .. tostring(err))
                        elseif rec.active and w and w > 0 and w ~= last_wave then
                            -- our own calls are not seen by the recorder's hook, so note it here
                            rec_skip(w)
                        end
                        if w then last_wave = w end
                    end
                elseif not misc.skip_box.seen and not misc.skip_box.title and w and w > 0 and w ~= last_wave
                    and os.clock() - (wave_seen_at[w] or os.clock()) >= 3 then
                    -- the box was never found on screen, 3 s into the wave: once per
                    -- wave, retried while refused
                    local ok, err, result = invoke("func", "Voting", "Skip")
                    if not ok then
                        last_wave = w
                        print("[cindral] auto skip: " .. tostring(err))
                    elseif result ~= false then
                        last_wave = w
                        rec_skip(w)
                    end
                end
            end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Gatling (Auto tab): runs config.gatling_url once per match server while the
-- toggle is on. It cannot be stopped once running; the flag in getgenv keeps a
-- re-loaded Cindral from starting it a second time on the same server.
-- ---------------------------------------------------------------------------
-- A tower's type is known from its placement call, but upgrading replaces the
-- model with a new one at the same spot. kind_of() remembers where each typed
-- tower stands and hands the type on to a new model in that spot.
misc.typed_spots = {}   -- { pos = Vector3, kind = string }
function misc.kind_of(inst)
    local kind = tower_types[inst]
    local ok, pos = pcall(tower_position, inst)
    pos = ok and pos or nil
    if kind then
        if pos then
            local found = false
            for _, e in ipairs(misc.typed_spots) do
                if (e.pos - pos).Magnitude < 1.5 then e.kind, found = kind, true break end
            end
            if not found then misc.typed_spots[#misc.typed_spots + 1] = { pos = pos, kind = kind } end
        end
        return kind
    end
    if pos then
        for _, e in ipairs(misc.typed_spots) do
            if (e.pos - pos).Magnitude < 1.5 then
                tower_types[inst] = e.kind
                return e.kind
            end
        end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Auto Sell Towers (Auto tab): once per match, when the wave counter reaches the
-- chosen wave, sells your Farms or all your towers (same call as Tower Controls).
-- A tower's type comes from its placement call (models are named after their skin),
-- so Farms placed before Cindral was loaded are not recognised.
-- ---------------------------------------------------------------------------
misc.sell = { started = false, done_key = nil }
function misc.sell_now()
    local picked, unknown = {}, 0
    for _, t in ipairs(my_towers()) do
        -- tower models are named after their skin, so only the placement call tells a Farm
        local kind = misc.kind_of(t.inst)
        if state.sell_target == "All Towers" or kind == "Farm" then picked[#picked + 1] = t.inst end
        if kind == nil then unknown = unknown + 1 end
    end
    if #picked == 0 then
        if state.sell_target == "All Towers" then return false, "no towers of yours to sell" end
        return false, unknown > 0
            and ("no Farms found (%d towers were placed before Cindral loaded, type unknown)"):format(unknown)
            or "no Farms of yours to sell"
    end
    return tower_action("Sell", picked)
end

function misc.start_auto_sell()
    if misc.sell.started then return end
    misc.sell.started = true
    task.spawn(function()
        while true do
            task.wait(0.5)
            local target_wave = tonumber(state.sell_wave)
            if state.auto_sell and target_wave and phase() == "match" then
                local key = ("%s@%d"):format(tostring(state.sell_target), target_wave)
                local w = current_wave()
                if w and w >= target_wave and misc.sell.done_key ~= key then
                    misc.sell.done_key = key
                    local ok, info = misc.sell_now()
                    say(("auto sell (wave %d): %s"):format(w, tostring(info)))
                    if ui.notify then ui.notify("Auto Sell", tostring(info)) end
                end
            end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Enable TimeScale (Auto tab), captured 2026-12-20:
--   RemoteFunction:InvokeServer("TicketsManager", "UnlockTimeScale") -> true
--     spends a Timescale Ticket and unlocks the speed button for the match
--   RemoteEvent:FireServer("TicketsManager", "CycleTimeScale")
--     steps the speed once; the user pressed it twice to reach 2x
-- The cycle is 1x -> 1.5x -> 2x -> pause (user, 2026-12-20); a match starts at 1x.
-- The speed reached is read from an on-screen label like "2x" under anything
-- named Timescale; without one, it steps twice like the capture. After that it
-- keeps the speed at 2x for the rest of the match.
-- ---------------------------------------------------------------------------
misc.ts = { started = false, done = false, target = "2x", max_steps = 4, noted = {}, steps = 0, hints = {} }
-- pure: "2x" / "x2" / "2.0x" / "1.5\u{D7}" -> "2x" / "2x" / "2x" / "1.5x"; the pause state -> "pause"
function misc.speed_text(text)
    local t = tostring(text):gsub("<[^>]->", ""):gsub("%s", ""):lower():gsub("\u{D7}", "x")
    local n = tonumber(t:match("^(%d[%d%.]*)x$") or t:match("^x(%d[%d%.]*)$") or "")
    if n and n >= 1 and n <= 4 then return ("%gx"):format(n) end
    if t:find("pause", 1, true) or t == "||" or t == "ii" then return "pause" end
    return nil
end
local function read_speed_text(d) return misc.speed_text(d.Text) end

-- throttled = true (the speed watcher): a full search at most once a second;
-- returns nil, "skipped" when the search was skipped
function misc.timescale_label(throttled)
    -- the label found last time is read directly while it is still there
    local cached = misc.ts.label_inst
    if cached and cached.Parent and gui_shown(cached) then
        local ok, v = pcall(read_speed_text, cached)
        if ok and v then return v end
    end
    misc.ts.label_inst = nil
    if throttled then
        if os.clock() - (misc.ts.scan_at or 0) < 1 then return nil, "skipped" end
        misc.ts.scan_at = os.clock()
    end
    local lp = Players.LocalPlayer
    local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
    if not pg then return nil end
    local found
    pcall(function()
        for _, d in ipairs(pg:GetDescendants()) do
            if d:IsA("TextLabel") or d:IsA("TextButton") then
                local speed = misc.speed_text(d.Text)
                if speed and gui_shown(d) then
                    local full = d:GetFullName()
                    local low = full:lower()
                    if low:find("timescale", 1, true) or low:find("time_scale", 1, true) or low:find("gamespeed", 1, true) then
                        found = speed misc.ts.label_inst = d break
                    elseif speed ~= "pause" and misc.mlog and not misc.ts.noted[full] then
                        misc.ts.noted[full] = true         -- for the match log only
                        misc.mlog("speed-like text " .. tostring(d.Text) .. " at " .. full)
                    end
                end
            end
        end
    end)
    return found
end

function misc.apply_timescale()
    local ok, err, unlocked = invoke("func", "TicketsManager", "UnlockTimeScale")
    if not ok then return false, "unlock failed: " .. tostring(err) end
    if unlocked == false then return false, "no Timescale Tickets left (or the game refused)" end
    task.wait(0.5)
    local label = misc.timescale_label()
    if label then
        local steps = 0
        while label ~= misc.ts.target and steps < misc.ts.max_steps do
            fire("event", "TicketsManager", "CycleTimeScale")
            steps = steps + 1
            task.wait(0.6)
            label = misc.timescale_label()
            if not label then break end
        end
        if label == misc.ts.target then return true, "game speed set to " .. label end
        if not label then return true, ("ticket used, stepped %d times (speed label went away)"):format(steps) end
        return true, ("ticket used, but the speed shows %s after %d steps"):format(tostring(label), steps)
    end
    for _ = 1, 2 do
        fire("event", "TicketsManager", "CycleTimeScale")
        task.wait(0.6)
    end
    return true, "ticket used and speed stepped twice (speed label not found to confirm 2x)"
end

-- after the unlock: puts the speed back to 2x whenever the label shows anything
-- else (the game, a menu or a misclick changed it). Steps only; no ticket spent.
function misc.hold_timescale()
    local label = misc.timescale_label()
    if not label or label == misc.ts.target then return end
    local steps = 0
    while label and label ~= misc.ts.target and steps < misc.ts.max_steps do
        fire("event", "TicketsManager", "CycleTimeScale")
        steps = steps + 1
        task.wait(0.6)
        label = misc.timescale_label()
    end
    if label == misc.ts.target then print("[cindral] timescale: back to 2x") end
end

-- pure: "1.5x" -> 1.5, "2x" -> 2; anything else (pause, nil) -> nil
function misc.speed_of(label)
    local n = type(label) == "string" and tonumber(label:match("^(%d[%d%.]*)x$")) or nil
    if n and n >= 1 and n <= 4 then return n end
    return nil
end

-- keeps misc.ts.speed equal to the game speed the match shows, 4x a second, with or
-- without the Enable TimeScale toggle (the player may change the speed themselves).
-- Pause keeps the last speed: game time stands still, waiting longer does no harm.
-- No label at all (none found on screen) counts as 1x, unless Cindral itself has
-- stepped the speed to 2x.
--
-- Match log 2026-12-24 (Marshlands, 2x set by hand): no label was found, the speed was
-- taken as 1x and everything came twice as late. So, in this order:
--   1. an attribute or value named like timescale / gamespeed in the game's state
--   2. the on-screen label
--   3. the player's own presses of the speed button (CycleTimeScale, seen by the hook)
--   4. 2x when Cindral itself set it
-- and above all of them: waves that keep ending well before their last recorded
-- action (misc.speed_hint), when that says the game is faster than the sources do.
misc.SPEED_CYCLE = { [0] = 1, 1.5, 2, 0 }      -- presses % 4 -> speed; 0 = paused

-- pure: a name that can hold the current speed; not a ticket count, a limit or a price
function misc.is_speed_name(name)
    local low = tostring(name):lower():gsub("[_%s]", "")
    if not (low:find("timescale", 1, true) or low:find("gamespeed", 1, true)) then return false end
    for _, bad in ipairs({ "ticket", "max", "min", "vote", "cost", "price", "count", "amount", "index", "lock", "level", "time$" }) do
        if low:find(bad) then return false end
    end
    return true
end

function misc.speed_value()
    local found, where
    local function look(inst)
        local ok, attrs = pcall(function() return inst:GetAttributes() end)
        for k, v in pairs(ok and type(attrs) == "table" and attrs or {}) do
            if misc.is_speed_name(k) and type(v) == "number" and v >= 0 and v <= 4 then
                found, where = v, inst:GetFullName() .. " @" .. tostring(k)
            end
        end
        if misc.is_speed_name(inst.Name) then
            local v_ok, v = pcall(function() return inst.Value end)
            if v_ok and type(v) == "number" and v >= 0 and v <= 4 then found, where = v, inst:GetFullName() end
        end
    end
    pcall(function()
        local rs = game:GetService("ReplicatedStorage")
        look(rs) look(game:GetService("Workspace"))
        for _, name in ipairs({ "StateReplicators", "State" }) do
            local root = rs:FindFirstChild(name)
            if root then
                look(root)
                for _, d in ipairs(root:GetDescendants()) do look(d) end
            end
        end
    end)
    return found, where
end

-- pure: how fast the game must have been for a wave whose last recorded action is at
-- `planned` game seconds to end after `real` seconds -> 2, 1.5 or nil (no evidence)
function misc.speed_hint(planned, real)
    if not planned or not real or real < 5 or planned < 8 then return nil end
    local ratio = planned / real
    if ratio >= 1.65 then return 2 elseif ratio >= 1.3 then return 1.5 end
    return nil
end

-- a wave of the running strategy ended. The last recorded action is never later than
-- the end of the recorded wave, so the ratio can only be too low, not too high: the
-- best value two waves agree on counts. Extra skips shorten waves too, so nothing is
-- concluded while Auto Skip is on.
function misc.note_wave_length(w, real)
    if not run.active or not run.list or state.auto_skip then return end
    local planned
    for _, op in ipairs(run.list) do
        if op.op == "At" and op.wave == w then planned = math.max(planned or 0, tonumber(op.args[1]) or 0) end
    end
    local hint = misc.speed_hint(planned, real)
    if not hint then return end
    local h = misc.ts.hints
    h[#h + 1] = hint
    table.sort(h, function(a, b) return a > b end)
    misc.ts.hinted = h[2]
end

function misc.start_speed_watch()
    if misc.ts.watching then return end
    misc.ts.watching = true
    misc.ts.speed = 1
    task.spawn(function()
        local value, where, value_at = nil, nil, -100
        while true do
            task.wait(0.25)
            if phase() ~= "match" then
                misc.ts.speed, misc.ts.paused = 1, false
            else
                if os.clock() - value_at > 1 then value_at = os.clock() value, where = misc.speed_value() end
                local label, skipped = misc.timescale_label(true)
                if not skipped then misc.ts.last_label = label else label = misc.ts.last_label end
                local n, source, paused = nil, nil, false
                -- State.TimeScale stayed 1 through whole matches at 2x (logs 2026-12-24):
                -- the value counts only once it has been seen at anything else
                if value and value ~= 1 then misc.ts.value_moves = true end
                if value and misc.ts.value_moves then
                    n, source, paused = value, where, value == 0
                elseif label then
                    n, source, paused = misc.speed_of(label), "label", label == "pause"
                    if misc.ts.label_inst then source = "label " .. misc.ts.label_inst:GetFullName() end
                elseif misc.ts.steps > 0 and not misc.ts.unlocked then
                    n, source = misc.SPEED_CYCLE[((misc.ts.base_step or 0) + misc.ts.steps) % 4], "speed button presses"
                    -- a miscounted pause must not stop the clock for good: the last speed goes on
                    if n == 0 then n = misc.ts.speed or 1 end
                elseif state.timescale and misc.ts.unlocked then
                    n, source = 2, "set by Cindral"
                end
                misc.ts.paused = paused
                if paused then n = nil end                       -- keeps the last speed
                local hinted = misc.ts.hinted
                if hinted and not paused and hinted > (n or 1) then n, source = hinted, "wave lengths" end
                if not paused then
                    misc.ts.speed, misc.ts.source = n or 1, source or "nothing found"
                end
            end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Game clock: game seconds = real seconds x game speed (paused: stands still).
-- wave_start[w] = game clock when wave w began, only for starts actually seen
-- (a wave counter change, or the vote area closing for wave 0), so time into a
-- wave is never guessed after loading mid-wave.
-- ---------------------------------------------------------------------------
misc.clock = { now = 0, started = false, wave_start = {}, last_wave = nil, voting = nil }

function misc.wave_time(w)
    local start = misc.clock.wave_start[w or 0]
    if not start then return nil end
    return misc.clock.now - start
end

-- the match runs faster than 1x: by the speed label, or because Cindral set 2x
misc.BUY_AHEAD = { At = true, Place = true, Upgrade = true, VoteSkip = true }
function misc.fast_game()
    return (misc.ts.speed or 1) > 1 or (state.timescale == true and misc.ts.unlocked == true)
end

-- waits for a noted At time; returns at once when it is not for this wave, when the
-- wave is over, or when its start was not seen
function misc.wait_due(due, id, wave)
    if not due or due.wave ~= wave then return end
    while id == run.id do
        local w = current_wave()
        if w and w > due.wave then return end
        local t = misc.wave_time(due.wave)
        if not t or t >= due.t then return end
        task.wait()
    end
end

-- ---------------------------------------------------------------------------
-- Match log: cindral_match_log.txt, rewritten every match. What the player did and
-- when (recorded time, game clock, real time), the speed it reckons with and where
-- that was read, and the base health at each wave.
-- ---------------------------------------------------------------------------
misc.log = { lines = {}, dirty = false, started = false, real0 = 0 }

function misc.mlog(text)
    local l = misc.log
    if #l.lines >= 1500 then return end
    l.lines[#l.lines + 1] = ("%7.2f  %s"):format(os.clock() - l.real0, text)
    l.dirty = true
end

function misc.log_begin(name)
    -- the match before is kept: the next one starts by itself soon after a loss
    if phase() == "match" and misc.logs_on() and env.readfile and not misc.log.kept then
        misc.log.kept = true
        local ok, old = pcall(env.readfile, "cindral_match_log.txt")
        if ok and type(old) == "string" and old ~= "" then misc.log_file("cindral_match_log_last.txt", old) end
    end
    misc.log.lines, misc.log.real0 = {}, os.clock()
    misc.mlog(("start %s  timescale toggle %s  auto skip %s"):format(tostring(name), tostring(state.timescale), tostring(state.auto_skip)))
end

-- the game's own values that have to do with speed, for the log: "TimeScale=1 ..."
function misc.speed_state_text()
    local parts = {}
    pcall(function()
        local root = game:GetService("ReplicatedStorage"):FindFirstChild("State")
        for _, d in ipairs(root and root:GetDescendants() or {}) do
            local low = d.Name:lower()
            if low:find("time", 1, true) or low:find("speed", 1, true) or low:find("scale", 1, true) then
                local ok, v = pcall(function() return d.Value end)
                -- timers count all the time: only names with speed or scale are watched
                if ok and v ~= nil and (low:find("speed", 1, true) or low:find("scale", 1, true)) then
                    parts[#parts + 1] = d.Name .. "=" .. tostring(v)
                end
            end
            if #parts >= 12 then break end
        end
    end)
    table.sort(parts)
    return table.concat(parts, "  ")
end

function misc.base_text()
    local lp = Players.LocalPlayer
    local node = lp and lp:FindFirstChildOfClass("PlayerGui")
    for seg in config.progress.health:gmatch("[^%.]+") do node = node and node:FindFirstChild(seg) end
    local ok, hp = pcall(function() return node.Text end)
    return ok and tostring(hp) or nil
end

function misc.start_match_log()
    if misc.log.started then return end
    misc.log.started = true
    task.spawn(function()
        local last_wave, last_speed, flushed = nil, nil, 0
        local last_hp, last_state, state_at, over = nil, nil, 0, false
        while true do
            task.wait(0.1)
            if #misc.log.lines > 0 and phase() == "match" then
                local speed = ("%sx%s from %s"):format(tostring(misc.ts.speed), misc.ts.paused and " (paused)" or "", tostring(misc.ts.source))
                if speed ~= last_speed then last_speed = speed misc.mlog("speed " .. speed) end
                local w = current_wave()
                if w ~= last_wave then
                    last_wave, over = w, false
                    last_hp = misc.base_text()
                    misc.mlog(("WAVE %s  base %s  cash %s"):format(tostring(w), last_hp or "?", tostring(misc.read_cash())))
                end
                -- up to the very end, also after the strategy's last action
                local hp = misc.base_text()
                if hp and hp ~= last_hp then
                    last_hp = hp
                    misc.mlog(("BASE %s  w%s at %.1f  cash %s"):format(hp, tostring(w),
                        misc.wave_time(w or 0) or -1, tostring(misc.read_cash())))
                end
                if not over and misc.exact_lobby_button() then
                    over = true
                    misc.mlog(("MATCH OVER  base %s  w%s at %.1f"):format(tostring(last_hp), tostring(w), misc.wave_time(w or 0) or -1))
                end
                if os.clock() - state_at > 1 then
                    state_at = os.clock()
                    local text = misc.speed_state_text()
                    if text ~= last_state then last_state = text misc.mlog("game state: " .. text) end
                end
            end
            if misc.log.dirty and os.clock() - flushed > 1 then
                flushed, misc.log.dirty = os.clock(), false
                misc.log_file("cindral_match_log.txt", table.concat(misc.log.lines, "\n"))
            end
        end
    end)
end

function misc.start_game_clock()
    local c = misc.clock
    if c.started then return end
    c.started = true
    task.spawn(function()
        while true do
            local dt = task.wait()
            dt = tonumber(dt) or 0
            if phase() ~= "match" then
                c.wave_start, c.last_wave, c.voting = {}, nil, nil
            else
                local speed = misc.ts.paused and 0 or (misc.ts.speed or 1)
                c.now = c.now + dt * speed
                local w = current_wave()
                if c.wave_start[0] == nil and (w == nil or w == 0) then
                    local voting = misc.resolve_any(config.intermission, config.intermission_alt) ~= nil
                    if voting and c.voting == false then misc.voting_ready_sent = false end
                    if c.voting == true and not voting then c.wave_start[0] = c.now end
                    c.voting = voting
                end
                if w and w ~= c.last_wave then
                    if c.last_wave ~= nil and w > c.last_wave then
                        if c.real_start and w == c.last_wave + 1 then
                            pcall(misc.note_wave_length, c.last_wave, os.clock() - c.real_start)
                        end
                        c.real_start = os.clock()
                        c.wave_start[w] = c.now
                    elseif c.last_wave ~= nil and w < c.last_wave then
                        -- restarted on the same server: old wave times are void, and
                        -- the new round's pre-wave time starts now
                        c.wave_start, c.real_start = {}, nil
                        misc.ts.hints, misc.ts.hinted = {}, nil
                        if w == 0 then c.wave_start[0] = c.now end
                    end
                    c.last_wave = w
                end
            end
        end
    end)
end

function misc.start_timescale()
    misc.start_speed_watch()
    misc.start_game_clock()
    misc.start_match_log()
    if misc.ts.started then return end
    misc.ts.started = true
    task.spawn(function()
        while true do
            task.wait(misc.ts.done and 2 or 1)
            if state.timescale and phase() == "match" then
                if not misc.ts.done then
                    misc.ts.done = true
                    task.wait(2)  -- let the match screen load
                    local ok, info = misc.apply_timescale()
                    misc.ts.unlocked = ok
                    say("timescale: " .. tostring(info))
                    if ui.notify then ui.notify(ok and "TimeScale On" or "TimeScale", tostring(info)) end
                elseif misc.ts.unlocked then
                    pcall(misc.hold_timescale)
                end
            end
        end
    end)
end

-- recorder: Troops/Abilities/Activate -> TDS:Ability(n, "Name"[, {data}])
function misc.rec_ability(packed, results)
    local fields = packed[4]
    if type(fields) ~= "table" or type(fields.Name) ~= "string" then return end
    if not config.recorded_abilities[fields.Name] then return end
    if results[1] == false then
        rec_log(("%s was not ready - not recorded"):format(fields.Name))
        return
    end
    local n = rec_tower_number(fields.Troop)
    if not n then
        rec_comment(("%s on a tower placed before recording started - not recorded"):format(fields.Name))
        return
    end
    local entries, keys = {}, {}
    if type(fields.Data) == "table" then
        for k in pairs(fields.Data) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _, k in ipairs(keys) do
            local v = fields.Data[k]
            local t = typeof(v)
            if t == "Vector3" then
                v = { __vector3 = { v.X, v.Y, v.Z } }
            elseif t == "Instance" then
                local other = rec_tower_number(v)
                if not other then
                    rec_comment(("%s on tower %d names a tower placed before recording - not recorded")
                        :format(fields.Name, n))
                    return
                end
                if not config.ability_tower_keys[k] then
                    rec_comment(("%s: field %s names a tower but the runner does not know that field yet")
                        :format(fields.Name, tostring(k)))
                end
                v = other
            elseif t ~= "string" and t ~= "number" and t ~= "boolean" then
                rec_comment(("%s on tower %d has a %s field (%s) - not recorded"):format(fields.Name, n, t, tostring(k)))
                return
            end
            entries[#entries + 1] = { key = k, value = v }
        end
    end
    local args = #entries > 0 and { n, fields.Name, { __table = entries } } or { n, fields.Name }
    rec_add({ op = "Ability", args = args })
end

-- ---------------------------------------------------------------------------
-- Auto DJ (Auto tab): uses Drop The Beat on every DJ Booth of yours whenever it is
-- off cooldown. Tower models are named after their skin, so a tower's type is
-- only known from its placement call; towers placed before Cindral loaded are
-- tried a few times and kept as DJ Booths only if the ability goes through.
-- ---------------------------------------------------------------------------
misc.dj = { started = false, probes = setmetatable({}, { __mode = "k" }), not_dj = setmetatable({}, { __mode = "k" }) }
misc.DJ_TYPE, misc.DJ_ABILITY = "DJ Booth", "Drop The Beat"
function misc.drop_the_beat(inst)
    local ok, _, result = invoke("func", "Troops", "Abilities", "Activate",
        { Data = {}, Name = misc.DJ_ABILITY, Troop = inst })
    return ok and result ~= false and result ~= nil
end

function misc.start_auto_dj()
    if misc.dj.started then return end
    misc.dj.started = true
    task.spawn(function()
        while true do
            task.wait(2)
            if (state.auto_dj or misc.win_match()) and phase() == "match" then
                for _, t in ipairs(my_towers()) do
                    local inst = t.inst
                    local kind = misc.kind_of(inst)
                    if kind == misc.DJ_TYPE then
                        pcall(misc.drop_the_beat, inst)
                    elseif kind == nil and not misc.dj.not_dj[inst] then
                        -- unknown type: try every 20 s, up to 4 times
                        local pr = misc.dj.probes[inst] or { tries = 0, at = 0 }
                        misc.dj.probes[inst] = pr
                        if os.clock() >= pr.at then
                            pr.tries, pr.at = pr.tries + 1, os.clock() + 20
                            local ok, hit = pcall(misc.drop_the_beat, inst)
                            if ok and hit then
                                tower_types[inst] = misc.DJ_TYPE
                            elseif pr.tries >= 4 then
                                misc.dj.not_dj[inst] = true
                            end
                        end
                    end
                end
            end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Mercenary (Auto tab): Air-Drop near the enemy spawn on every Mercenary Base
-- whenever it is off cooldown. Captured 2026-12-20 (accepted by the server):
--   Troops/Abilities/Activate { Name = "Air-Drop", Troop = base, Data = {
--     directionCFrame = CFrame(7.0737, 1.125, -36.3595, <rotation below>),
--     dist = 6.2259979248046875, pathName = 1 } }
-- airdrop_probe: the enemy path is Workspace.Map.Paths.1 and its node 1 (the spawn)
-- is at (7.07, 1.12, -41.90), so that drop was 5.54 studs along the path from the
-- spawn. The drop is rebuilt the same way on any map: node 1 of path 1, 5.54 studs
-- towards node 2, with the captured dist and rotation (what dist measures is not
-- known, so it is sent as captured).
-- ---------------------------------------------------------------------------
misc.MERC_TYPE, misc.MERC_ABILITY = "Mercenary Base", "Air-Drop"
misc.MERC_DROP = {
    paths = "Workspace.Map.Paths", path_name = 1, along = 5.54, dist = 6.2259979248046875,
    rotation = { -0.288777232, 0, 0.957396328, 0, 1, 0, -0.957396328, 0, -0.288777232 },
}
misc.merc = { started = false, told = nil,
    probes = setmetatable({}, { __mode = "k" }), not_merc = setmetatable({}, { __mode = "k" }) }

-- the drop Data for the current map, or nil and why
function misc.air_drop_data()
    local cfg = misc.MERC_DROP
    local paths = resolve(cfg.paths)
    local path = paths and paths:FindFirstChild(tostring(cfg.path_name))
    if not path then return nil, ("no %s.%s on this map"):format(cfg.paths, tostring(cfg.path_name)) end
    local nodes = {}
    for _, c in ipairs(path:GetChildren()) do
        local n = tonumber(c.Name)
        if n and c:IsA("BasePart") then nodes[#nodes + 1] = { n = n, pos = c.Position } end
    end
    if #nodes < 2 then return nil, "the enemy path has fewer than 2 nodes" end
    table.sort(nodes, function(a, b) return a.n < b.n end)
    -- walk cfg.along studs from the spawn along the path
    local left, point = cfg.along, nodes[#nodes].pos
    for i = 1, #nodes - 1 do
        local a, b = nodes[i].pos, nodes[i + 1].pos
        local len = (b - a).Magnitude
        if len >= left and len > 0 then point = a + (b - a) * (left / len) break end
        left = left - len
    end
    local r = cfg.rotation
    local cf = CFrame.new(point.X, point.Y, point.Z, r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9])
    return { directionCFrame = cf, dist = cfg.dist, pathName = cfg.path_name }
end

function misc.air_drop(inst)
    local data, why = misc.air_drop_data()
    if not data then return false, why end
    local ok, err, result = invoke("func", "Troops", "Abilities", "Activate",
        { Data = data, Name = misc.MERC_ABILITY, Troop = inst })
    if not ok then return false, err end
    return result ~= false and result ~= nil
end

function misc.start_auto_mercenary()
    if misc.merc.started then return end
    misc.merc.started = true
    task.spawn(function()
        while true do
            task.wait(2)
            if state.auto_mercenary and phase() == "match" then
                local data, why = misc.air_drop_data()
                if not data then
                    if misc.merc.told ~= why then
                        misc.merc.told = why
                        say("auto mercenary: " .. tostring(why))
                    end
                else
                    for _, t in ipairs(my_towers()) do
                        local inst = t.inst
                        local kind = misc.kind_of(inst)
                        if kind == misc.MERC_TYPE then
                            pcall(misc.air_drop, inst)
                        elseif kind == nil and not misc.merc.not_merc[inst] then
                            -- placed before Cindral loaded: try every 20 s, up to 4 times
                            local pr = misc.merc.probes[inst] or { tries = 0, at = 0 }
                            misc.merc.probes[inst] = pr
                            if os.clock() >= pr.at then
                                pr.tries, pr.at = pr.tries + 1, os.clock() + 20
                                local ok, hit = pcall(misc.air_drop, inst)
                                if ok and hit then
                                    tower_types[inst] = misc.MERC_TYPE
                                elseif pr.tries >= 4 then
                                    misc.merc.not_merc[inst] = true
                                end
                            end
                        end
                    end
                end
            end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Chain Commander (Auto tab): keeps Call Of Arms up by firing it on your
-- Commanders in turn. From Content.Tower.Commander.Stats (commander_probe,
-- 2026-12-20): Name "Call Of Arms", Debounce (cooldown) 30 s; TowerInformation:
-- the buff lasts 10 s. So the next Commander fires as the last buff runs out;
-- three Commanders cover the whole cooldown. The activation itself was not
-- captured: it is sent with empty Data like Drop The Beat, and the server's
-- answer is reported.
-- ---------------------------------------------------------------------------
misc.CMD_TYPE, misc.CMD_ABILITY = "Commander", "Call Of Arms"
misc.chain = { started = false, buff = 10, margin = 0.5, cooldown = 30, last_fire = -math.huge, refused = 0,
    used = setmetatable({}, { __mode = "k" }), probes = setmetatable({}, { __mode = "k" }),
    not_cmd = setmetatable({}, { __mode = "k" }) }

function misc.call_of_arms(inst)
    local ok, err, result = invoke("func", "Troops", "Abilities", "Activate",
        { Data = {}, Name = misc.CMD_ABILITY, Troop = inst })
    misc.chain.last_answer = ok and brief(result) or ("error: " .. tostring(err))
    if not ok then return false, err end
    return result ~= false and result ~= nil
end

-- your Commanders, oldest first; towers of unknown type (placed before Cindral
-- loaded) are included until a few Call Of Arms attempts on them have failed
function misc.my_commanders()
    local out = {}
    for _, t in ipairs(my_towers()) do
        local kind = misc.kind_of(t.inst)
        local skip_until = misc.chain.not_cmd[t.inst]
        if kind == misc.CMD_TYPE or (kind == nil and not (skip_until and os.clock() < skip_until)) then
            out[#out + 1] = t.inst
        end
    end
    return out
end

-- the last 80 attempts, also in chain_log.txt (the console is not always reachable)
function misc.chain_log(line)
    local c = misc.chain
    c.lines = c.lines or {}
    c.lines[#c.lines + 1] = line
    if #c.lines > 80 then table.remove(c.lines, 1) end
    print("[cindral] ability: " .. line)
    misc.log_file("chain_log.txt", table.concat(c.lines, "\n"))
end

function misc.chain_step()
    local c = misc.chain
    local now = os.clock()
    if not c.t0 then
        c.t0 = now
        misc.chain_log(("start: %d commanders found among %d of your towers")
            :format(#misc.my_commanders(), #my_towers()))
    end
    if now - c.last_fire < c.buff + c.margin then return end   -- wait until the buff is gone
    for i, inst in ipairs(misc.my_commanders()) do
        local last = c.used[inst]
        if not last or now - last >= c.cooldown then
            local ok, hit = pcall(misc.call_of_arms, inst)
            misc.chain_log(("%.1fs  commander %d (type %s) -> %s"):format(now - (c.t0 or now), i,
                tostring(tower_types[inst] or "unknown"), tostring(c.last_answer)))
            if ok and hit then
                c.used[inst], c.last_fire, c.refused = now, now, 0
                if tower_types[inst] == nil then tower_types[inst] = misc.CMD_TYPE end
                return
            end
            -- refused: buff from the previous one still counted, on cooldown, below
            -- level 2, or not a Commander at all - try this one again in 1 s
            c.used[inst] = now - c.cooldown + 1
            if tower_types[inst] == nil then
                local pr = c.probes[inst] or 0
                c.probes[inst] = pr + 1
                if pr + 1 >= 4 then c.not_cmd[inst], c.probes[inst] = now + 60, 0 end
            elseif tower_types[inst] == misc.CMD_TYPE then
                c.refused = c.refused + 1
                if c.refused == 6 then
                    say("auto chain commander: Call Of Arms keeps being refused (not upgraded to level 2 yet?)")
                end
            end
        end
    end
end

function misc.start_auto_chain()
    if misc.chain.started then return end
    misc.chain.started = true
    task.spawn(function()
        while true do
            task.wait(0.25)
            if state.auto_chain and phase() == "match" then pcall(misc.chain_step) end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Support Caravan (Auto tab): Commander's second ability. From
-- Content.Tower.Commander.Stats (commander_probe, 2026-12-20): Name "Support
-- Caravan", Debounce 60 s, Level 4, Price 2000. Press captured 2026-12-20:
--   Troops/Abilities/Activate { Data = {}, Name = "Support Caravan", Troop } -> true
-- (the Streaming/SelectUnit calls after it are the game's own APC model loading).
-- Each Commander is used again 60 s after its last caravan; a refusal (cash, level,
-- or cooldown) is retried after 3 s.
-- ---------------------------------------------------------------------------
misc.CARAVAN = { name = "Support Caravan", cooldown = 60, retry = 3 }
misc.caravan = { started = false, next_at = setmetatable({}, { __mode = "k" }), refused = 0, told = false }

function misc.caravan_step()
    local cv = misc.caravan
    local now = os.clock()
    for i, t in ipairs(my_towers()) do
        local inst = t.inst
        local kind = misc.kind_of(inst)
        -- known Commanders, and towers of unknown type (placed before Cindral loaded)
        if (kind == misc.CMD_TYPE or kind == nil) and now >= (cv.next_at[inst] or 0) then
            local ok, err, result = invoke("func", "Troops", "Abilities", "Activate",
                { Data = {}, Name = misc.CARAVAN.name, Troop = inst })
            local answer = ok and brief(result) or ("error: " .. tostring(err))
            misc.chain_log(("caravan: tower %d (type %s) -> %s"):format(i, tostring(kind or "unknown"), answer))
            if ok and result ~= false and result ~= nil then
                cv.next_at[inst], cv.refused = now + misc.CARAVAN.cooldown, 0
                if kind == nil then tower_types[inst] = misc.CMD_TYPE end
                say("support caravan sent")
            elseif kind == nil then
                -- maybe not a Commander: check it less often, and rest it after 4 misses
                cv.misses = cv.misses or setmetatable({}, { __mode = "k" })
                cv.misses[inst] = (cv.misses[inst] or 0) + 1
                cv.next_at[inst] = now + ((cv.misses[inst] % 4 == 0) and 60 or 10)
            else
                cv.next_at[inst] = now + misc.CARAVAN.retry
                cv.refused = cv.refused + 1
                if cv.refused >= 40 and not cv.told then
                    cv.told = true
                    say("auto support caravan: keeps being refused - Commander at level 4 and $2000 on hand?")
                end
            end
        end
    end
end

function misc.start_auto_caravan()
    if misc.caravan.started then return end
    misc.caravan.started = true
    task.spawn(function()
        while true do
            task.wait(1)
            if state.auto_caravan and phase() == "match" then pcall(misc.caravan_step) end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Arcade (Events tab): joins the chosen Arcade mode and plays that mode's
-- built-in strategy for one match, then switches itself off and returns to the lobby. The joins
-- are the captured Multiplayer v2:start ones (GAMEMODES); the strategy's own Mode
-- line is overridden by the Arcade pick.
-- ---------------------------------------------------------------------------
misc.ARCADE_MODES = {
    { label = "Pizza Party", mode = "Pizza Party", strategy = "Pizza Party (arcade)",
      requirements = "Trapper, DJ Booth, Gatling Gun, Rocketeer, Ranger" },
    { label = "Badlands/Quickdraw", mode = "Badlands II", strategy = "Badlands II (arcade)",
      requirements = "Trapper, DJ Booth, Gatling Gun, Mercenary Base, Hacker" },
    { label = "Christmas Incident (Hard)", mode = "Christmas Incident", strategy = "Christmas Incident (arcade)",
      requirements = "Pyromancer, Campfire, Gatling Gun, Ranger, Mercenary Base, Hacker" },
    { label = "Krampus (Hard)", mode = "Krampus", strategy = "Krampus (arcade)",
      requirements = "Pyromancer, Gatling Gun, Mortar, Mercenary Base, Rocketeer" },
}
misc.arcade = { started = false, lobby_tried = false, match_tried = false, tries = 0, status = "Idle" }

function misc.arcade_mode_of(label)
    for _, m in ipairs(misc.ARCADE_MODES) do
        if m.label == label then return m.mode, m.strategy, m.requirements end
    end
    return nil
end

-- "Scout, Farm" from the strategy's TDS:Loadout line (built-in or a file)
function misc.strategy_towers(name)
    if type(name) ~= "string" then return nil end
    local text = misc.BUILTIN_STRATS[name] or read_strategy(name)
    if not text then return nil end
    local parsed = parse_dsl(text)
    for _, op in ipairs(parsed.ops) do
        if op.op == "Loadout" then
            local out = {}
            for i = 1, #op.args do out[#out + 1] = tostring(op.args[i]) end
            return table.concat(out, ", ")
        end
    end
    return nil
end

function misc.arcade_say(text)
    misc.arcade.status = text
    print("[cindral] arcade: " .. text)
end

function misc.arcade_step()
    local a = misc.arcade
    if a.returning then
        -- Auto Arcade is already off (saved); keep pressing until the teleport starts
        if phase() == "match" and misc.exact_lobby_button() then
            a.tries = a.tries + 1
            local _, info = misc.press_back_to_lobby(a.tries)
            misc.arcade_say("match over - " .. tostring(info))
        end
        return
    end
    local mode, strat = misc.arcade_mode_of(state.arcade_mode)
    if not mode then return misc.arcade_say("pick an Arcade mode") end
    if not strat then return misc.arcade_say(state.arcade_mode .. " has no built-in strategy yet") end
    local where = phase()
    if where == "lobby" then
        if not a.lobby_tried and not run.active then
            a.lobby_tried = true
            local ok, why = start_run(strat, mode)
            misc.arcade_say(ok and (misc.can_join(mode) and ("joining " .. state.arcade_mode)
                or ("start " .. state.arcade_mode .. " yourself from PLAY - Cindral remembers it"))
                or ("cannot start: " .. tostring(why)))
        end
    elseif where == "match" then
        if not a.match_tried and not run.active then
            a.match_tried = true
            local ok, why = start_run(strat, mode)
            misc.arcade_say(ok and ("playing " .. strat) or ("cannot play: " .. tostring(why)))
        end
        -- end of the match: one match only. Auto Arcade is switched off and saved
        -- first, so the reload in the lobby does not join again; then Return To Lobby.
        if a.match_tried and misc.exact_lobby_button() then
            if run.active and run.progress then stop_run("Idle") end
            state.arcade_on = false
            save_settings()
            if ui.arcade_toggle then pcall(function() ui.arcade_toggle:Set(false, true) end) end
            a.returning = true
            say("auto arcade: match over - returning to the lobby, Auto Arcade off")
            if ui.notify then ui.notify("Auto Arcade", "Match over - back to the lobby, Auto Arcade off") end
            a.tries = a.tries + 1
            local _, info = misc.press_back_to_lobby(a.tries)
            misc.arcade_say("match over - " .. tostring(info))
        end
    end
end

function misc.start_auto_arcade()
    if misc.arcade.started then return end
    misc.arcade.started = true
    task.spawn(function()
        while true do
            task.wait(misc.arcade.tries > 0 and 2 or 0.5)
            if (state.arcade_on or misc.arcade.returning) and not state.leaving then pcall(misc.arcade_step) end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Necromancer (Auto tab): Raise The Dead once a Necromancer's graves are full.
-- necro_probe, 2026-12-20:
--   graves: Workspace.Towers.<model>.TowerReplicator.GraveStone, one attribute per
--     grave: '["SetLevel",n]' while it stands, '["Destroy"]' once it is used
--   Content.Tower.Necromancer.Stats: "Raise The Dead", Debounce 5 s, Price 0;
--     Max_Graves 3 (levels 0-1), 6 (levels 2-3), 9 (level 4)
-- Press captured 2026-12-20: Troops/Abilities/Activate { Data = {}, Name =
-- "Raise The Dead", Troop } -> true. The tower's level is not known for
-- sure: a numeric Upgrade/Level attribute on the tower or its TowerReplicator is
-- used when present; otherwise the graves count as full at 9, or at 3 / 6 once
-- no new grave has come for 6 s (three grave cooldowns).
-- ---------------------------------------------------------------------------
misc.NECRO = { ability = "Raise The Dead", debounce = 5, settle = 6,
    limit_by_level = { [0] = 3, [1] = 3, [2] = 6, [3] = 6, [4] = 9 } }
misc.necro = { started = false, track = setmetatable({}, { __mode = "k" }) }

function misc.grave_folder(inst)
    local rep = inst:FindFirstChild("TowerReplicator")
    return rep and rep:FindFirstChild("GraveStone")
end

function misc.live_graves(folder)
    local n = 0
    local ok, attrs = pcall(function() return folder:GetAttributes() end)
    if not ok then return 0 end
    for _, v in pairs(attrs) do
        if not tostring(v):find("Destroy", 1, true) then n = n + 1 end
    end
    return n
end

function misc.necro_level(inst)
    for _, holder in ipairs({ inst, inst:FindFirstChild("TowerReplicator") }) do
        for _, key in ipairs({ "Upgrade", "Level", "UpgradeLevel" }) do
            local ok, v = pcall(function() return holder:GetAttribute(key) end)
            if ok and type(v) == "number" then return v end
        end
    end
    return nil
end

function misc.necro_step()
    local now = os.clock()
    for _, t in ipairs(my_towers()) do
        local inst = t.inst
        local folder = misc.grave_folder(inst)
        if folder then
            local tr = misc.necro.track[inst] or { count = -1, since = now, next_at = 0 }
            misc.necro.track[inst] = tr
            local count = misc.live_graves(folder)
            if count ~= tr.count then tr.count, tr.since = count, now end
            local level = misc.necro_level(inst)
            local limit = level and misc.NECRO.limit_by_level[math.clamp(level, 0, 4)]
            local full
            if limit then
                full = count >= limit
            else
                full = count >= 9 or ((count == 3 or count == 6) and now - tr.since >= misc.NECRO.settle)
            end
            if full and now >= tr.next_at then
                local ok, err, result = invoke("func", "Troops", "Abilities", "Activate",
                    { Data = {}, Name = misc.NECRO.ability, Troop = inst })
                local answer = ok and brief(result) or ("error: " .. tostring(err))
                misc.chain_log(("necromancer: %d graves%s -> %s"):format(count,
                    limit and (" (limit " .. limit .. ")") or "", answer))
                if ok and result ~= false and result ~= nil then
                    tr.next_at = now + misc.NECRO.debounce
                    tower_types[inst] = "Necromancer"
                else
                    tr.next_at = now + 2
                end
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Auto Skip Dialogue, Auto Unfreeze, campfires. All from the user's incident_probe log
-- (Christmas Incident Hard, 2026-12-25):
--   dialogue: PlayerGui.ReactOverridesVote.Frame.votes.button.text = "HOLD TO SKIP  0/1";
--     holding it sends RemoteFunction("Voting", "Skip") -> true, the wave skip's call.
--     A wave skip shows votes.vote.prompt = "Skip Wave?" instead, so the two are apart
--   frozen (last wave): every click sends Network.Christmas2026Freeze.RE:Tap() until
--     free, 11 taps in 1.4 s. The folder is not there at the start of the match. How the
--     game says "frozen" was not seen: any event from that folder counts, and so does a
--     character that is anchored or cannot walk while the folder is there
--   campfire: TowerReplicator Ammo 90 -> 0 (one a game second), MaxAmmo, and
--     RepeatableUpgrade = {"Locked":false,"Stats":["Refill fuel to 90s", ...]}
-- ---------------------------------------------------------------------------
misc.dialogue = { shown_at = -100, voted_at = -100 }

-- pure: "HOLD TO SKIP  0/1" -> true, 0, 1; anything else (a wave skip too) -> false
function misc.dialogue_text(text)
    local low = tostring(text or ""):lower()
    if not low:find("skip", 1, true) or low:find("wave", 1, true) then return false end
    local votes, needed = misc.parse_skip_votes(low)
    return true, votes, needed
end

function misc.dialogue_prompt()
    local lp = Players.LocalPlayer
    local node = lp and lp:FindFirstChildOfClass("PlayerGui")
    for _, seg in ipairs({ "ReactOverridesVote", "Frame", "votes", "button", "text" }) do node = node and node:FindFirstChild(seg) end
    if not node or not gui_shown(node) then return false end
    local ok, text = pcall(function() return node.Text end)
    if not ok then return false end
    return misc.dialogue_text(text)
end

function misc.dialogue_step()
    local d = misc.dialogue
    local shown, votes = misc.dialogue_prompt()
    if not shown then return end
    d.shown_at = os.clock()
    if state.auto_dialogue == false or votes ~= 0 or os.clock() - d.voted_at < 1.5 then return end
    d.voted_at = os.clock()
    local ok, err, result = invoke("func", "Voting", "Skip")
    misc.mlog("dialogue skip -> " .. (ok and brief(result) or tostring(err)))
end

misc.freeze = { folder = nil, until_at = 0, taps = 0, held_since = nil }

-- the character is held in place by the game
function misc.held_still()
    local lp = Players.LocalPlayer
    local char = lp and lp.Character
    if not char then return false end
    local root, hum = char:FindFirstChild("HumanoidRootPart"), char:FindFirstChildOfClass("Humanoid")
    local ok, held = pcall(function() return (root and root.Anchored) or (hum and hum.WalkSpeed == 0) end)
    return ok and held == true
end

function misc.freeze_step()
    local f = misc.freeze
    local folder = resolve("ReplicatedStorage.Network.Christmas2026Freeze")
    if not folder then f.folder = nil return end
    if f.folder ~= folder then
        f.folder = folder
        misc.mlog("freeze remotes are there")
        for _, r in ipairs(folder:GetChildren()) do
            pcall(function()
                if r:IsA("RemoteFunction") then return end
                r.OnClientEvent:Connect(function(...)
                    f.until_at = os.clock() + 4
                    if (f.logged or 0) < 40 then
                        f.logged = (f.logged or 0) + 1
                        local parts = {}
                        for i = 1, select("#", ...) do parts[i] = brief((select(i, ...))) end
                        misc.mlog("freeze event " .. r.Name .. " " .. table.concat(parts, ", "))
                    end
                end)
            end)
        end
    end
    if state.auto_unfreeze == false then return end
    local now = os.clock()
    if misc.held_still() and now - misc.dialogue.shown_at > 2 then
        f.held_since = f.held_since or now
    else
        f.held_since = nil
    end
    if now < f.until_at or (f.held_since and now - f.held_since < 15) then
        local tap = folder:FindFirstChild("RE:Tap")
        if tap and pcall(function() tap:FireServer() end) then
            f.taps = f.taps + 1
            if f.taps == 1 then misc.mlog("frozen - tapping") end
        end
    end
end

misc.relight = { owed = {}, run_id = nil, next_at = {}, low = 5 }

-- fuel, full tank, locked - nil when the tower is no campfire
function misc.fire_state(inst)
    local rep = inst and inst:FindFirstChild("TowerReplicator")
    if not rep then return nil end
    local ok, name, ammo, max, up = pcall(function()
        return rep:GetAttribute("Name"), rep:GetAttribute("Ammo"), rep:GetAttribute("MaxAmmo"), rep:GetAttribute("RepeatableUpgrade")
    end)
    if not ok or name ~= "Campfire" or type(ammo) ~= "number" then return nil end
    return ammo, tonumber(max) or 90, tostring(up or ""):gsub("%s", ""):find('"Locked":true', 1, true) ~= nil
end
function misc.fire_locked(inst)
    local ammo, _, locked = misc.fire_state(inst)
    return ammo ~= nil and locked
end

function misc.relight_one(inst)
    local r = misc.relight
    if os.clock() < (r.next_at[inst] or 0) then return false end
    r.next_at[inst] = os.clock() + 1.5
    local ok, _, result = invoke("func", "Troops", "Upgrade", "Set", { Troop = inst })
    local lit = ok and result ~= false and result ~= nil
    if lit then misc.mlog("campfire relit") end
    return lit
end

-- a relight the recording asked for while the fire was locked; every fire that runs
-- out once the strategy has nothing left to do (the last wave can outlast it); with
-- Auto Relight Campfire on, every fire of the player at any time
function misc.relight_step()
    local r = misc.relight
    if r.run_id ~= run.id and run.active then r.run_id, r.owed = run.id, {} end
    local done = not run.active and run.finished == true
    for n, t in pairs(run.towers or {}) do
        if t.name == "Campfire" and t.inst and not t.sold then
            local ammo, max, locked = misc.fire_state(t.inst)
            if ammo and not locked and ((r.owed[n] and ammo < max * 0.5) or (done and ammo <= r.low)) then
                if misc.relight_one(t.inst) then r.owed[n] = nil end
            end
        end
    end
    if state.auto_relight then
        for _, t in ipairs(my_towers()) do
            local ammo, _, locked = misc.fire_state(t.inst)
            if ammo and not locked and ammo <= r.low then misc.relight_one(t.inst) end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Auto Collect Pickups (Misc tab): Logbooks and event currency lying on the map, by
-- walking there (Pathfinding) or by moving the character onto them and back (Instant).
-- Place confirmed by the user's log (2026-12-25): Workspace.Pickups holds "Ornament"
-- [MeshPart], the Christmas currency, and a Highlight. Pickups are pooled (_PoolUID): a
-- collected one stays in the folder, 1000000 studs up, until it is used again, so
-- anything outside the map is not there. They were collected from 4 to 5 studs away.
-- ---------------------------------------------------------------------------
misc.PICKUPS = {
    folder = "Workspace.Pickups",
    tries = 2, rest = 12,          -- after so many misses a pickup is left alone for so long (s)
    reach = 3, walk_timeout = 30,
    out_of_map = 5000,             -- further than this from the origin: in the pool
    stuck = 0.8,                   -- s without getting closer: jump, then a new route
}
misc.pickup = { started = false, tried = setmetatable({}, { __mode = "k" }), missed_at = setmetatable({}, { __mode = "k" }), seen = {}, lines = {}, busy = false, no_folder_at = nil }

function misc.pickup_log(text)
    local l = misc.pickup.lines
    if #l >= 300 then return end
    l[#l + 1] = ("wave %s  %s"):format(tostring(current_wave()), text)
    misc.log_file("cindral_pickup_log.txt", table.concat(l, "\n"))
end

function misc.pickup_position(item)
    local ok, p = pcall(function()
        if item:IsA("BasePart") then return item.Position end
        if item:IsA("Model") then return item:GetPivot().Position end
        local part = item:FindFirstChildWhichIsA("BasePart", true)
        return part and part.Position
    end)
    if not ok or not p then return nil end
    local max = misc.PICKUPS.out_of_map
    if math.abs(p.X) > max or math.abs(p.Y) > max or math.abs(p.Z) > max then return nil end
    return p
end

-- root part and humanoid of the living, free character
function misc.pickup_body()
    local lp = Players.LocalPlayer
    local char = lp and lp.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not root or not hum or hum.Health <= 0 or root.Anchored then return nil end
    return root, hum
end

-- false when nothing of it can be seen: collected, but still in the folder
function misc.pickup_visible(item)
    local function shows(d)
        if d:IsA("BasePart") or d:IsA("Decal") then return d.Transparency < 0.98 end
        if d:IsA("ParticleEmitter") or d:IsA("BillboardGui") or d:IsA("Beam") then return d.Enabled end
        return false
    end
    local ok, seen = pcall(function()
        if shows(item) then return true end
        for _, d in ipairs(item:GetDescendants()) do if shows(d) then return true end end
        return false
    end)
    return not ok or seen
end

-- what the log says about a kind of pickup the first time it is seen
function misc.pickup_describe(item)
    local parts = {}
    pcall(function()
        for k, v in pairs(item:GetAttributes()) do parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
        for i, d in ipairs(item:GetChildren()) do if i <= 12 then parts[#parts + 1] = d.Name .. "[" .. d.ClassName .. "]" end end
    end)
    local pos = misc.pickup_position(item)
    return ("seen %s [%s] at %s%s  %s"):format(item.Name, item.ClassName,
        pos and ("(%.0f, %.0f, %.0f)"):format(pos.X, pos.Y, pos.Z) or "?",
        misc.pickup_visible(item) and "" or " (invisible)", table.concat(parts, " "))
end

-- the pickups still worth going to, nearest first
function misc.find_pickups()
    local p = misc.pickup
    local folder = resolve(misc.PICKUPS.folder)
    if not folder then
        -- once per match, a while after the start
        if not p.no_folder_at and (current_wave() or 0) >= 2 then
            p.no_folder_at = os.clock()
            local names = {}
            for _, c in ipairs(game:GetService("Workspace"):GetChildren()) do names[#names + 1] = c.Name .. " [" .. c.ClassName .. "]" end
            misc.pickup_log("no " .. misc.PICKUPS.folder .. " - Workspace has: " .. table.concat(names, ", "))
        end
        return {}
    end
    if p.folder ~= folder then
        p.folder = folder
        -- whoever takes one: how far the character was, for working out what counts
        pcall(function()
            folder.ChildRemoved:Connect(function(item)
                if not state.auto_pickups then return end
                local body, pos = misc.pickup_body(), misc.pickup_position(item)
                local far = body and pos and (pos - body.Position).Magnitude
                misc.pickup_log(("gone %s, you were %s away%s"):format(item.Name,
                    far and ("%.1f"):format(far) or "?", p.busy and "" or " (not by Cindral)"))
            end)
        end)
    end
    local root = misc.pickup_body()
    local list = {}
    for _, item in ipairs(folder:GetChildren()) do
        if not p.seen[item.Name] then
            p.seen[item.Name] = true
            misc.pickup_log(misc.pickup_describe(item))
        end
        local pos = misc.pickup_position(item)
        -- missed too often: left alone for a while, then it gets new tries
        if (p.tried[item] or 0) >= misc.PICKUPS.tries and os.clock() - (p.missed_at[item] or 0) > misc.PICKUPS.rest then
            p.tried[item] = 0
        end
        if pos and root and (p.tried[item] or 0) < misc.PICKUPS.tries and misc.pickup_visible(item) then
            list[#list + 1] = { item = item, pos = pos, far = (pos - root.Position).Magnitude }
        end
    end
    table.sort(list, function(a, b) return a.far < b.far end)
    return list
end

function misc.pickup_gone(item)
    if item.Parent == nil then return true end
    local pos = misc.pickup_position(item)
    if not pos then return true end                          -- back in the pool
    local p = misc.pickup
    if p.target == item and p.from and (pos - p.from).Magnitude > 30 then return true end   -- used again elsewhere
    return not misc.pickup_visible(item)
end

-- touches every part of it without waiting for the physics, where the executor can
function misc.pickup_touch(item, root)
    if misc.touch_api == nil then misc.touch_api = lookup("firetouchinterest") or false end
    if type(misc.touch_api) ~= "function" then return end
    pcall(function()
        local parts = item:IsA("BasePart") and { item } or {}
        for _, d in ipairs(item:GetDescendants()) do if d:IsA("BasePart") then parts[#parts + 1] = d end end
        for i, part in ipairs(parts) do
            if i > 6 then break end
            misc.touch_api(root, part, 0)
            misc.touch_api(root, part, 1)
        end
    end)
end

function misc.pickup_instant(item, pos)
    local root = misc.pickup_body()
    if not root then return end
    local back = root.CFrame
    local t, n = os.clock(), 0
    -- held on it, moving a little: a body that stands still may not count as touching
    while not misc.pickup_gone(item) and os.clock() - t < 1.5 do
        if misc.pickup_body() ~= root then return end
        pos = misc.pickup_position(item) or pos
        n = n + 1
        root.CFrame = CFrame.new(pos.X + (n % 2 == 0 and 0.6 or -0.6), pos.Y + 1, pos.Z)
        pcall(function() root.AssemblyLinearVelocity = Vector3.new(0, 0, 0) end)
        misc.pickup_touch(item, root)
        task.wait(0.1)
    end
    if misc.pickup_body() == root then
        root.CFrame = back
        pcall(function() root.AssemblyLinearVelocity = Vector3.new(0, 0, 0) end)
    end
end

-- walks to it; a route that stops working is planned again from where it stands
function misc.pickup_walk(item, pos)
    local cfg = misc.PICKUPS
    local root, hum = misc.pickup_body()
    if not root then return end
    local stop_at = os.clock() + cfg.walk_timeout
    local function active()
        return state.auto_pickups and not misc.pickup_gone(item) and os.clock() < stop_at and misc.pickup_body() == root
    end
    local function flat(target)
        local d = target - root.Position
        return Vector3.new(d.X, 0, d.Z).Magnitude
    end
    -- true when there, false when stuck or not active any more
    local function go(target, reach)
        local best, best_at, sent_at, jumped = flat(target), os.clock(), -1, false
        while active() do
            local far = flat(target)
            if far < reach then return true end
            if far < best - 0.4 then best, best_at = far, os.clock() end
            if os.clock() - best_at > cfg.stuck then
                if jumped then return false end
                jumped, best_at = true, os.clock()
                hum.Jump = true
            end
            -- asked for again now and then: the game's own controls can cancel it
            if os.clock() - sent_at > 0.25 then sent_at = os.clock() hum:MoveTo(target) end
            task.wait()
        end
        return false
    end
    local plans = 0
    while active() and plans < 5 do
        plans = plans + 1
        pos = misc.pickup_position(item) or pos
        local ok, points = pcall(function()
            local path = game:GetService("PathfindingService"):CreatePath({
                AgentRadius = plans % 2 == 1 and 2 or 1, AgentHeight = 5, AgentCanJump = true })
            path:ComputeAsync(root.Position, pos)
            return tostring(path.Status):find("Success") and path:GetWaypoints() or {}
        end)
        points = ok and points or {}
        local fine = true
        for k, wp in ipairs(points) do
            if k > 1 or flat(wp.Position) > cfg.reach then
                if tostring(wp.Action):find("Jump") then hum.Jump = true end
                if not go(wp.Position, cfg.reach) then fine = false break end
            end
        end
        if fine and active() then
            -- the last bit, or straight there when there is no route
            local there = go(misc.pickup_position(item) or pos, 1)
            local t = os.clock()
            while there and active() and os.clock() - t < 0.6 do
                misc.pickup_touch(item, root)
                if os.clock() - t > 0.3 then hum.Jump = true end      -- it can hang above the ground
                task.wait(0.1)
            end
        end
    end
    if not misc.pickup_gone(item) then
        misc.pickup_log(("  %d routes, still %.0f away, %.0f up"):format(plans, flat(pos), pos.Y - root.Position.Y))
    end
    pcall(function() hum:MoveTo(root.Position) end)      -- stands still again
end

function misc.pickup_step()
    local p = misc.pickup
    if p.busy or not state.auto_pickups or phase() ~= "match" or (current_wave() or 0) < 1 then return end
    if os.clock() - misc.dialogue.shown_at < 2 then return end
    local first = misc.find_pickups()[1]
    if not first then return end
    p.busy, p.reached, p.target, p.from = true, nil, first.item, first.pos
    -- the closest the character got, measured while it tries
    task.spawn(function()
        while p.busy do
            local body, pos = misc.pickup_body(), misc.pickup_position(first.item)
            local far = body and pos and (pos - body.Position).Magnitude
            if far and (not p.reached or far < p.reached) then p.reached = far end
            task.wait()
        end
    end)
    p.tried[first.item] = (p.tried[first.item] or 0) + 1
    local name = first.item.Name
    local ok, err = pcall(state.pickup_method == "Instant" and misc.pickup_instant or misc.pickup_walk, first.item, first.pos)
    p.busy = false
    local got = misc.pickup_gone(first.item)
    p.target = nil
    if got then
        p.tried[first.item] = 0
    else
        p.missed_at[first.item] = os.clock()
        local pos = misc.pickup_position(first.item)
        if pos and p.reached then misc.pickup_log(("  closest %.1f away, it moved %.1f"):format(p.reached, (pos - first.pos).Magnitude)) end
    end
    misc.pickup_log(("%s %s by %s%s"):format(got and "collected" or "not collected", name, tostring(state.pickup_method or "Pathfinding"),
        ok and "" or (" - " .. tostring(err))))
end

function misc.start_pickups()
    if misc.pickup.started then return end
    misc.pickup.started = true
    task.spawn(function()
        while true do
            task.wait(state.auto_pickups and 0.3 or 1)
            pcall(misc.pickup_step)
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Username Spoof: shows another name in place of the player's username and display
-- name, on this screen only (for videos and screenshots). Only texts are changed, never
-- the player itself, and every text gets its own back when it is switched off.
-- ---------------------------------------------------------------------------
misc.SPOOF_DEFAULT = "nosleepuser"
misc.spoof = { was = setmetatable({}, { __mode = "k" }), wrote = setmetatable({}, { __mode = "k" }), conns = {}, active = false }

-- pure: text with every name in `names` replaced; a name made of plain letters only as
-- a whole word, so "Leo" leaves "Leopard" alone
function misc.spoof_text(text, names, new)
    local out = text
    for _, name in ipairs(names) do
        if type(name) == "string" and #name > 0 and name ~= new then
            local pat = name:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
            if name:find("^[%w_]+$") then pat = "%f[%w_]" .. pat .. "%f[^%w_]" end
            out = out:gsub(pat, function() return new end)
        end
    end
    return out
end

function misc.spoof_names()
    local lp = Players.LocalPlayer
    local list = { lp and lp.Name, lp and lp.DisplayName }
    table.sort(list, function(a, b) return #a > #b end)     -- the longer one first
    return list
end

function misc.spoof_label(d)
    local ok, is_text = pcall(function() return d:IsA("TextLabel") or d:IsA("TextButton") end)
    if not ok or not is_text then return end
    local s = misc.spoof
    local t_ok, text = pcall(function() return d.Text end)
    if not t_ok or type(text) ~= "string" or text == "" or text == s.wrote[d] then return end
    local new = misc.spoof_text(text, misc.spoof_names(), state.spoof_name or misc.SPOOF_DEFAULT)
    if new == text then return end
    local first = s.was[d] == nil
    s.was[d], s.wrote[d] = text, new
    pcall(function() d.Text = new end)
    if first then
        -- the game writes the real name again when it redraws the text
        pcall(function()
            s.conns[#s.conns + 1] = d:GetPropertyChangedSignal("Text"):Connect(function()
                if s.active then misc.spoof_label(d) end
            end)
        end)
    end
end

-- where names are shown: the game's screens, the player list, Cindral itself, and the
-- signs over the own character
function misc.spoof_roots()
    local roots = {}
    local lp = Players.LocalPlayer
    local function add(get)
        local ok, r = pcall(get)
        if ok and r then roots[#roots + 1] = r end
    end
    add(function() return lp:FindFirstChildOfClass("PlayerGui") end)
    add(function() return lp.Character end)
    add(function() return game:GetService("CoreGui"):FindFirstChild("PlayerList") end)
    add(function() return ui.window and ui.window.Root and ui.window:Root() end)
    return roots
end

function misc.spoof_scan()
    for _, root in ipairs(misc.spoof_roots()) do
        local ok, all = pcall(function() return root:GetDescendants() end)
        for i, d in ipairs(ok and all or {}) do
            misc.spoof_label(d)
            if i % 1500 == 0 then task.wait() end
            if not misc.spoof.active then return end
        end
    end
    -- Roblox's own name tag
    pcall(function()
        local hum = Players.LocalPlayer.Character:FindFirstChildOfClass("Humanoid")
        local new = state.spoof_name or misc.SPOOF_DEFAULT
        if hum and hum.DisplayName ~= new then
            if misc.spoof.was[hum] == nil then misc.spoof.was[hum] = hum.DisplayName end
            hum.DisplayName = new
        end
    end)
end

function misc.spoof_restore()
    local s = misc.spoof
    for _, c in ipairs(s.conns) do pcall(function() c:Disconnect() end) end
    s.conns = {}
    for d, text in pairs(s.was) do
        pcall(function()
            if d:IsA("Humanoid") then d.DisplayName = text
            elseif d.Text == s.wrote[d] then d.Text = text end
        end)
    end
    s.was, s.wrote = setmetatable({}, { __mode = "k" }), setmetatable({}, { __mode = "k" })
end

-- applies the toggle and the name; called when either changes
function misc.set_spoof()
    local s = misc.spoof
    if s.active then s.active = false misc.spoof_restore() end
    if not state.spoof_on then return end
    s.active = true
    s.run = (s.run or 0) + 1
    local run_no = s.run
    pcall(function()
        s.conns[#s.conns + 1] = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui").DescendantAdded:Connect(function(d)
            task.defer(function() if s.active and s.run == run_no then misc.spoof_label(d) end end)
        end)
    end)
    task.spawn(function()
        while s.active and s.run == run_no do
            pcall(misc.spoof_scan)
            task.wait(2)
        end
    end)
end

misc.event_helpers_started = false
function misc.start_event_helpers()
    if misc.event_helpers_started then return end
    misc.event_helpers_started = true
    task.spawn(function()
        while true do
            task.wait(phase() == "match" and 0.2 or 2)
            if phase() == "match" then
                pcall(misc.dialogue_step)
                pcall(misc.relight_step)
            end
        end
    end)
    task.spawn(function()
        while true do
            task.wait(phase() == "match" and (0.11 + math.random() * 0.05) or 2)
            if phase() == "match" then pcall(misc.freeze_step) end
        end
    end)
end

function misc.start_auto_necro()
    if misc.necro.started then return end
    misc.necro.started = true
    task.spawn(function()
        while true do
            task.wait(0.5)
            if state.auto_necro and phase() == "match" then pcall(misc.necro_step) end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Bliss of Finality (Auto tab): Mecha Base's ability, used whenever it is
-- ready, from the chosen wave on (blank = any wave). Captured 2026-12-20:
--   Troops/Abilities/Activate { Data = {}, Name = "Bliss of Finality", Troop } -> true
--   (the tower is placed as "EvolvedMechaBase")
-- A refusal is taken as the cooldown and retried every 2 s. Towers of unknown type
-- (placed before Cindral loaded) are tried every 20 s and rested after 4 misses.
-- ---------------------------------------------------------------------------
misc.BLISS = { ability = "Bliss of Finality", types = { EvolvedMechaBase = true, ["Mecha Base"] = true } }
misc.bliss = { started = false, next_at = setmetatable({}, { __mode = "k" }),
    misses = setmetatable({}, { __mode = "k" }) }

function misc.bliss_step()
    local b = misc.bliss
    local start = tonumber(state.bliss_wave)
    if start then
        local w = current_wave()
        if not w or w < start then return end
    end
    local now = os.clock()
    for _, t in ipairs(my_towers()) do
        local inst = t.inst
        local kind = misc.kind_of(inst)
        if (kind == nil or misc.BLISS.types[kind]) and now >= (b.next_at[inst] or 0) then
            local ok, err, result = invoke("func", "Troops", "Abilities", "Activate",
                { Data = {}, Name = misc.BLISS.ability, Troop = inst })
            local hit = ok and result ~= false and result ~= nil
            if hit then
                b.next_at[inst], b.misses[inst] = now + 2, 0
                if kind == nil then tower_types[inst] = "EvolvedMechaBase" end
                misc.chain_log("bliss of finality -> " .. brief(result))
            elseif kind == nil then
                b.misses[inst] = (b.misses[inst] or 0) + 1
                b.next_at[inst] = now + ((b.misses[inst] % 4 == 0) and 60 or 20)
            else
                b.next_at[inst] = now + 2
            end
        end
    end
end

function misc.start_auto_bliss()
    if misc.bliss.started then return end
    misc.bliss.started = true
    task.spawn(function()
        while true do
            task.wait(0.5)
            if state.auto_bliss and phase() == "match" then pcall(misc.bliss_step) end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Emergency Order (Auto tab): Mecha Base's second ability, aimed near the end
-- of the enemy path. Captured 2026-12-20:
--   Troops/Abilities/Activate { Data = { pathDistance = 160.0407540084176,
--     pathName = "1" }, Name = "Emergency Order", Troop } -> true
-- airdrop_probe measured Workspace.Map.Paths.1 at 168.9 studs on that map, so the
-- capture aimed 8.9 studs before the end; the same offset is used on every map.
-- A refusal is taken as the cooldown and retried every 2 s.
-- ---------------------------------------------------------------------------
misc.EMERGENCY = { ability = "Emergency Order", path_name = "1", from_end = 8.9 }
misc.emergency = { started = false, next_at = setmetatable({}, { __mode = "k" }),
    misses = setmetatable({}, { __mode = "k" }), told = nil }

-- length of an enemy path (Workspace.Map.Paths.<name>), node to node
function misc.path_length(name)
    local paths = resolve(misc.MERC_DROP.paths)
    local path = paths and paths:FindFirstChild(tostring(name))
    if not path then return nil, ("no %s.%s on this map"):format(misc.MERC_DROP.paths, tostring(name)) end
    local nodes = {}
    for _, c in ipairs(path:GetChildren()) do
        local n = tonumber(c.Name)
        if n and c:IsA("BasePart") then nodes[#nodes + 1] = { n = n, pos = c.Position } end
    end
    if #nodes < 2 then return nil, "the enemy path has fewer than 2 nodes" end
    table.sort(nodes, function(a, b) return a.n < b.n end)
    local total = 0
    for i = 1, #nodes - 1 do total = total + (nodes[i + 1].pos - nodes[i].pos).Magnitude end
    return total
end

function misc.emergency_step()
    local e = misc.emergency
    local len, why = misc.path_length(misc.EMERGENCY.path_name)
    if not len then
        if e.told ~= why then e.told = why say("auto emergency order: " .. tostring(why)) end
        return
    end
    local data = { pathDistance = math.max(len - misc.EMERGENCY.from_end, 0), pathName = misc.EMERGENCY.path_name }
    local now = os.clock()
    for _, t in ipairs(my_towers()) do
        local inst = t.inst
        local kind = misc.kind_of(inst)
        if (kind == nil or misc.BLISS.types[kind]) and now >= (e.next_at[inst] or 0) then
            local ok, err, result = invoke("func", "Troops", "Abilities", "Activate",
                { Data = { pathDistance = data.pathDistance, pathName = data.pathName },
                  Name = misc.EMERGENCY.ability, Troop = inst })
            local hit = ok and result ~= false and result ~= nil
            if hit then
                e.next_at[inst], e.misses[inst] = now + 2, 0
                if kind == nil then tower_types[inst] = "EvolvedMechaBase" end
                misc.chain_log(("emergency order at %.1f of %.1f -> %s"):format(data.pathDistance, len, brief(result)))
            elseif kind == nil then
                e.misses[inst] = (e.misses[inst] or 0) + 1
                e.next_at[inst] = now + ((e.misses[inst] % 4 == 0) and 60 or 20)
            else
                e.next_at[inst] = now + 2
            end
        end
    end
end

function misc.start_auto_emergency()
    if misc.emergency.started then return end
    misc.emergency.started = true
    task.spawn(function()
        while true do
            task.wait(0.5)
            if state.auto_emergency and phase() == "match" then pcall(misc.emergency_step) end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Tower XP tab. The farm itself waits for the user's XP strategy; the picker lists
-- your towers that have tower XP (Properties.Progression in Content.Tower; owned
-- ones from Inventory.Troops when it answers) by their in-game names, tagged
-- Normal / Evolved.
-- ---------------------------------------------------------------------------
-- ---------------------------------------------------------------------------
-- What a farm match earned, for the webhook: coins and gems at its start against its end.
-- One post per match, whether it is restarted or left for the lobby.
-- ---------------------------------------------------------------------------
misc.earn = { from = nil, posted = false }

-- pure: what was gained between two readings, never below 0; nil when not known
function misc.earn_diff(from, now)
    if not from or not now then return nil end
    local out = { coins = 0, gems = 0 }
    for _, key in ipairs({ "coins", "gems" }) do
        local a, b = tonumber(from[key]), tonumber(now[key])
        if a and b and b > a then out[key] = b - a end
    end
    return out
end

-- pure: the lines of the post
function misc.earn_text(head, got, total)
    local function line(name, e)
        return ("\n%s - %s coins and %s gems"):format(name, format_count(e.coins), format_count(e.gems))
    end
    return head .. (got and line("This match", got) or "") .. (total and line("Total earned", total) or "")
end

-- the total since the farm was switched on, per account; kept in the settings, since every
-- match and lobby is a fresh start of the script
function misc.earn_total()
    local t, lp = state.earn_total, Players.LocalPlayer
    if type(t) ~= "table" or not lp or t.id ~= lp.UserId then return { coins = 0, gems = 0 } end
    return { coins = tonumber(t.coins) or 0, gems = tonumber(t.gems) or 0 }
end

-- base + got: set, not added up, so a match that is counted twice (by the match and then
-- by the lobby) still counts once
function misc.earn_set_total(base, got)
    local lp = Players.LocalPlayer
    if got and lp then
        state.earn_total = { id = lp.UserId, coins = base.coins + got.coins, gems = base.gems + got.gems }
        save_settings()
        if misc.enforce_currency_limit then misc.enforce_currency_limit() end
    end
    return misc.earn_total()
end

function misc.earn_reset()
    state.earn_total, state.earn_pending = nil, nil
    misc.earn.from, misc.earn.posted = nil, false
end

function misc.earn_now()
    local p = read_profile(Players.LocalPlayer)
    return (p.coins or p.gems) and { coins = p.coins, gems = p.gems } or nil
end

-- called while a farm match runs: remembers what the player had when it began
function misc.earn_mark()
    if not misc.earn.from then misc.earn.from = misc.earn_now() end
end

function misc.farm_match_over(restarted)
    local e = misc.earn
    if e.posted then return end
    e.posted = true
    local base, from = misc.earn_total(), e.from
    local function post()
        local now = misc.earn_now()
        local got = misc.earn_diff(from, now)
        local total = misc.earn_set_total(base, got)
        if misc.webhook_event then
            misc.webhook_event(misc.earn_text(restarted and "Farm match over, restarted" or "Farm match over", got, total))
        end
        return now
    end
    if restarted then
        e.from = post()              -- the next round starts from here
        e.posted = false
    else
        -- the teleport can come before the post is out: kept until it is, else the lobby
        -- sends it (misc.earn_lobby)
        local lp = Players.LocalPlayer
        if from and lp then
            state.earn_pending = { id = lp.UserId, coins = from.coins, gems = from.gems, base = base, at = os.time() }
            save_settings()
        end
        task.spawn(function()
            task.wait(1.5)           -- the rewards are counted first
            post()
        end)
    end
end

function misc.earn_clear()
    if state.earn_pending == nil then return end
    state.earn_pending = nil
    save_settings()
end

-- lobby, before anything is bought: posts the last match when the match could not.
-- -> true when there is nothing left to do
function misc.earn_lobby()
    local e, lp = state.earn_pending, Players.LocalPlayer
    if type(e) ~= "table" then return true end
    if phase() ~= "lobby" or not lp then return false end
    if e.id ~= lp.UserId or type(e.base) ~= "table" or os.time() - (tonumber(e.at) or 0) > 600 then
        misc.earn_clear()
        return true
    end
    local now = misc.earn_now()
    if not now then return false end
    local got = misc.earn_diff(e, now)
    misc.earn_clear()
    local base = { coins = tonumber(e.base.coins) or 0, gems = tonumber(e.base.gems) or 0 }
    misc.webhook_event(misc.earn_text("Farm match over", got, misc.earn_set_total(base, got)))
    return true
end

function misc.start_earn_lobby()
    if phase() ~= "lobby" then return end
    task.spawn(function()
        for _ = 1, 60 do
            local ok, done = pcall(misc.earn_lobby)
            if ok and done then return end
            task.wait(0.5)
        end
    end)
end

misc.xp = { status = "Idle", lobby_tried = false, match_tried = false, tries = 0, started = false }

-- the farm: the user's Hardcore strategy, with the picked towers added to the
-- loadout and, once spots are set, placed at the given wave
misc.XP_FARM = {
    base = "Tower XP (hardcore)", name = "Tower XP farm", mode = "Hardcore",
    required = "Farm, Boomerang, Crook Boss",
    -- after the strategy's last upgrade, the two newest Farms are sold and the picked
    -- towers go on their spots (known-good spots; the sale pays for the picks)
    reuse_newest = "Farm",
}

-- pure: after the last line that does something to a tower, sell the newest towers of
-- one kind (one per pick) and place the picks on their spots. Only skips can come
-- after it, so no tower number moves.
function misc.append_picks(text, picks, kind)
    local places = {}
    for name, x, y, z in text:gmatch('TDS:Place%("([^"]+)",%s*([%-%d%.e]+),%s*([%-%d%.e]+),%s*([%-%d%.e]+)%)') do
        places[#places + 1] = { name = name, x = x, y = y, z = z }
    end
    local reuse = {}
    for i = #places, 1, -1 do
        if places[i].name == kind and #reuse < #picks then reuse[#reuse + 1] = i end
    end
    if #reuse == 0 then return text end
    local lines, last = {}, 0
    for line in (text:gsub("%s+$", "") .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = line
        local op = line:match("^%s*TDS:(%a+)")
        if op and op ~= "VoteSkip" and op ~= "At" then last = #lines end
    end
    local out = { table.concat(lines, "\n", 1, last) }
    for _, n in ipairs(reuse) do out[#out + 1] = ("TDS:Sell(%d)"):format(n) end
    for i, n in ipairs(reuse) do
        local p = places[n]
        out[#out + 1] = ('TDS:Place("%s", %s, %s, %s)'):format(picks[i], p.x, p.y, p.z)
    end
    if last < #lines then out[#out + 1] = table.concat(lines, "\n", last + 1) end
    return table.concat(out, "\n") .. "\n"
end

-- the strategy text for this run, with the picked towers in it
function misc.xp_strategy_text(picked)
    local cfg = misc.XP_FARM
    local text = misc.BUILTIN_STRATS[cfg.base]
    local extra = {}
    local have = {}
    for name in text:match('^TDS:Loadout%((.-)%)'):gmatch('"(.-)"') do have[name] = true end
    for _, n in ipairs(picked or {}) do
        if not have[n] and #extra < 2 then extra[#extra + 1] = n have[n] = true end
    end
    if #extra > 0 then
        local quoted = {}
        for _, n in ipairs(extra) do quoted[#quoted + 1] = ('"%s"'):format(n) end
        text = text:gsub('^(TDS:Loadout%(.-)%)', function(head) return head .. ", " .. table.concat(quoted, ", ") .. ")" end, 1)
        text = misc.append_picks(text, extra, cfg.reuse_newest)
    end
    return text
end

function misc.xp_say(text)
    misc.xp.status = text
    print("[cindral] tower xp: " .. text)
end

-- lobby: join Hardcore with the farm; match: play it; end screen: Restart Match, or
-- Return To Lobby when that is off or fails, and go again (the farm loops until it is turned off)
function misc.xp_step()
    local x = misc.xp
    local cfg = misc.XP_FARM
    local where = phase()
    if where == "lobby" then
        if not x.lobby_tried and not run.active then
            x.lobby_tried = true
            misc.BUILTIN_STRATS[cfg.name] = misc.xp_strategy_text(state.xp_towers)
            local ok, why = start_run(cfg.name, cfg.mode)
            misc.xp_say(ok and "joining Hardcore" or ("cannot start: " .. tostring(why)))
        end
    elseif where == "match" then
        misc.earn_mark()
        if not x.match_tried and not run.active then
            x.match_tried = true
            misc.BUILTIN_STRATS[cfg.name] = misc.xp_strategy_text(state.xp_towers)
            local ok, why = start_run(cfg.name, cfg.mode)
            misc.xp_say(ok and "farming tower XP" or ("cannot play: " .. tostring(why)))
        end
        if x.match_tried and misc.exact_lobby_button() then
            if misc.restart_hardcore(x, cfg.name, cfg.mode, function() return state.xp_on == true end, nil, function()
                misc.BUILTIN_STRATS[cfg.name] = misc.xp_strategy_text(state.xp_towers)    -- the picks may have changed
            end) then
                misc.xp_say("farming tower XP")
                return
            end
            if not state.xp_on then return end
            if run.active and run.progress then stop_run("Idle") end
            x.tries = x.tries + 1
            misc.farm_match_over(false)
            local _, info = misc.press_back_to_lobby(x.tries)
            misc.xp_say("match over - " .. tostring(info))
        end
    end
end

function misc.start_xp_farm()
    if misc.xp.started then return end
    misc.xp.started = true
    task.spawn(function()
        while true do
            task.wait(misc.xp.tries > 0 and 2 or 0.5)
            if state.xp_on and not state.leaving then pcall(misc.xp_step) end
        end
    end)
end

-- "EvolvedMechaBase" -> "Mecha Base" when the tower data has no DisplayName
function misc.tower_display(name, info)
    if info and info.display then return info.display end
    local base = tostring(name):gsub("^Evolved", "")
    base = base:gsub("(%l)(%u)", "%1 %2"):gsub("(%d)(%u)", "%1 %2")
    return base
end

function misc.xp_items()
    local cat = misc.tower_catalog()
    local owned = misc.session_search("Inventory.Troops")
    local names = {}
    if type(owned) == "table" and next(owned) then
        for n in pairs(owned) do names[#names + 1] = tostring(n) end
    else
        for n in pairs(cat) do names[#names + 1] = n end
    end
    local items = {}
    for _, n in ipairs(names) do
        local info = cat[n]
        -- only towers that have tower XP (a Progression block in their data)
        if info and info.max_level then
            local evolved = info.evolved or n:find("^Evolved") ~= nil
            items[#items + 1] = { id = n, label = misc.tower_display(n, info), tag = evolved and "Evolved" or "Normal" }
        end
    end
    table.sort(items, function(a, b)
        if a.tag ~= b.tag then return a.tag == "Normal" end
        return a.label < b.label
    end)
    return items
end

-- ---------------------------------------------------------------------------
-- Currency farm (Auto coin/gem tab). Gems: plays the user's farm strategy on
-- Hardcore (Wretched Front, assumed from its spots matching the XP strategy),
-- Return To Lobby at the end, again. Coins: the user's Molten strategies for
-- Soldier (PROGRESS_MAPS_2), picked and played like Auto Progress
-- does (Easy with Scout until Molten is unlocked), but nothing is bought.
-- ---------------------------------------------------------------------------
misc.CURRENCY = { gems = { strategy = "Gem farm (hardcore)", mode = "Hardcore",
    map = "Wretched Front", required = "Farm, Boomerang, Crook Boss" },
    coins = { required = "Scout, Soldier (Must be lvl 15)" },
    premium_coins = { required = "Trapper, Gatling Gun, DJ Booth, Mercenary Base, Hacker" } }
misc.cur = { started = false, status = "Idle", lobby_tried = false, match_tried = false, tries = 0 }

function misc.cur_say(text)
    misc.cur.status = text
    print("[cindral] currency: " .. text)
end

function misc.enforce_currency_limit()
    if not state.cur_on then return false end
    local limit = state.cur_limits and state.cur_limits[state.cur_kind]
    if not limit or limit <= 0 then return false end
    local total = misc.earn_total()
    local earned = state.cur_kind == "Gems" and total.gems or total.coins
    if earned < limit then return false end
    state.cur_on = false
    if run.active and run.progress then stop_run("Idle") end
    if ui.cur_toggle then pcall(function() ui.cur_toggle:Set(false, true) end) end
    misc.cur_say(("target reached: %d / %d"):format(earned, limit))
    save_settings()
    return true
end

-- the coin farm is what is running (it shares the match part of Auto Progress)
function misc.premium_coins_on()
    return state.cur_on == true and state.cur_kind == "Premium Coins" and not state.progress_on
end

function misc.coins_on()
    return state.cur_on == true and (state.cur_kind == "Coins" or state.cur_kind == "Premium Coins") and not state.progress_on
end

-- returns true to be called again at once (vote boards still loading)
function misc.coin_step()
    local c = misc.cur
    if phase() == "match" then
        local again = misc.progress_match_step()
        c.status = misc.progress.status
        return again
    end
    if phase() ~= "lobby" or run.active then return end
    if misc.stage2_was_refused() then
        state.status = "Molten is not unlocked yet"
        c.coin_retry_at = nil
    end
    if os.clock() < (c.coin_retry_at or 0) then return end
    local owned = misc.session_search("Inventory.Troops")
    if type(owned) ~= "table" or not next(owned) then
        c.status = "reading your towers"
        return
    end
    if misc.premium_coins_on() then
        local missing = {}
        for _, name in ipairs({ "Trapper", "Gatling Gun", "DJ Booth", "Mercenary Base", "Hacker" }) do
            if not owned[name] then missing[#missing + 1] = name end
        end
        if #missing > 0 then
            c.status = "missing towers: " .. table.concat(missing, ", ")
            return
        end
    end
    local values = misc.session_search("Values")
    if type(values) ~= "table" then
        c.status = "reading your level"
        return
    end
    -- refused last time: the Easy maps, at once
    misc.update_progress_stage(owned, values.Level)
    local ok, why = start_run(misc.progress_strategy())
    c.coin_retry_at = os.clock() + 60          -- joins again if no match took us by then
    local mode = misc.premium_coins_on() and "Fallen" or (state.progress_stage2 and "Molten" or "Easy")
    misc.cur_say(ok and ("joining %s to farm coins"):format(mode)
        or ("cannot start: " .. tostring(why)))
end

-- match part of the gem farm, for Auto Currency (c = misc.cur) and for the gem stage of
-- Auto Progression
function misc.gem_match_step(c, say_it)
    misc.earn_mark()
    local cfg = misc.CURRENCY.gems
    local function wanted() return state.cur_on == true or (state.progress_on == true and state.progress_stage3 == true) end
    if not c.match_tried and not run.active then
        c.match_tried = true
        local ok, why = start_run(cfg.strategy, cfg.mode)
        say_it(ok and "farming gems" or ("cannot play: " .. tostring(why)))
    end
    -- the strategy has no Ready line: once our map vote has gone through, ready up
    -- straight away instead of waiting out the vote timer
    if c.match_tried and not c.ready_sent and misc.expected_map == cfg.map
       and misc.resolve_any(config.intermission, config.intermission_alt) then
        c.ready_sent = true
        misc.ready_vote()
        say_it("voted " .. cfg.map .. " - readied up")
    end
    if c.match_tried and misc.exact_lobby_button() then
        if misc.restart_hardcore(c, cfg.strategy, cfg.mode, wanted, function()
            return state.progress_on == true and misc.gem_lobby_needed(c.restarts or 0)
        end) then
            say_it("farming gems")
            return
        end
        if not wanted() then return end
        if run.active and run.progress then stop_run("Idle") end
        c.tries = c.tries + 1
        misc.farm_match_over(false)
        local _, info = misc.press_back_to_lobby(c.tries)
        say_it("match over - " .. tostring(info))
    end
end

function misc.cur_step()
    local c = misc.cur
    if state.cur_kind == "Coins" or state.cur_kind == "Premium Coins" then return misc.coin_step() end
    local cfg = misc.CURRENCY.gems
    local where = phase()
    if where == "lobby" then
        if not c.lobby_tried and not run.active then
            c.lobby_tried = true
            local ok, why = start_run(cfg.strategy, cfg.mode)
            misc.cur_say(ok and ("joining " .. cfg.mode .. " to farm gems") or ("cannot start: " .. tostring(why)))
        end
    elseif where == "match" then
        misc.gem_match_step(c, misc.cur_say)
    end
end

function misc.start_currency()
    if misc.cur.started then return end
    misc.cur.started = true
    task.spawn(function()
        while true do
            if misc.cur.again then task.wait() else task.wait(misc.cur.tries > 0 and 2 or 0.5) end
            misc.cur.again = false
            if state.cur_on and (not state.leaving or misc.coins_on()) then
                if not misc.enforce_currency_limit() and not (phase() == "lobby" and state.earn_pending) then
                    local ok, again = pcall(misc.cur_step)
                    misc.cur.again = ok and again == true
                end
            end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Map fingerprints: the game keeps no map name on the loaded map, but each map's
-- enemy path differs. Fingerprint = path 1's node count + its first node rounded
-- to 0.5 studs. Known ones are kept in cindral_maps.json and learned whenever the
-- map of a match is known (the player's or Cindral's own vote). Seeded:
--   Wretched Front - whichmap_probe 2026-12-21: 25 nodes, first (-1.71, 1.43, -57.69)
-- ---------------------------------------------------------------------------
misc.MAPS_FILE = "cindral_maps.json"
-- Additional fingerprints from the user's saved map list; game updates can change them.
misc.map_prints = {
    ["25@-1.5,1.5,-57.5"] = "Wretched Front",
    ["29@7,1,-42"] = "Grass Isle",
    ["30@11,1,47.5"] = "Fungi Island",
    ["26@-8.5,4,58"] = "Portland",
    ["12@21.5,0,-4.5"] = "Retro Lighthouse",
}
misc.map_prints_loaded = false

function misc.map_print()
    local paths = resolve(misc.MERC_DROP.paths)
    local path = paths and paths:FindFirstChild("1")
    if not path then return nil end
    local nodes = {}
    for _, c in ipairs(path:GetChildren()) do
        local n = tonumber(c.Name)
        if n and c:IsA("BasePart") then nodes[#nodes + 1] = { n = n, pos = c.Position } end
    end
    if #nodes < 2 then return nil end
    table.sort(nodes, function(a, b) return a.n < b.n end)
    local p = nodes[1].pos
    local function r(v) return math.floor(v * 2 + 0.5) / 2 end
    return ("%d@%s,%s,%s"):format(#nodes, tostring(r(p.X)), tostring(r(p.Y)), tostring(r(p.Z)))
end

function misc.load_map_prints()
    if misc.map_prints_loaded then return end
    misc.map_prints_loaded = true
    if not (env.isfile and env.readfile) then return end
    local ok, exists = pcall(env.isfile, misc.MAPS_FILE)
    if not ok or not exists then return end
    local r_ok, raw = pcall(env.readfile, misc.MAPS_FILE)
    if not r_ok then return end
    local d_ok, data = pcall(function() return HttpService:JSONDecode(raw) end)
    if d_ok and type(data) == "table" then
        for k, v in pairs(data) do
            if type(k) == "string" and type(v) == "string" then misc.map_prints[k] = v end
        end
    end
end

function misc.identify_map()
    misc.load_map_prints()
    local fp = misc.map_print()
    return fp and misc.map_prints[fp] or nil, fp
end

function misc.learn_map(name)
    local fp = misc.map_print()
    if not fp or type(name) ~= "string" then return end
    misc.load_map_prints()
    if misc.map_prints[fp] == name then return end
    misc.map_prints[fp] = name
    if env.writefile then
        local ok, encoded = pcall(function() return HttpService:JSONEncode(misc.map_prints) end)
        if ok then pcall(env.writefile, misc.MAPS_FILE, encoded) end
    end
    print(("[cindral] learned map %s (%s)"):format(name, fp))
end

-- in a match: once the map's path has loaded and the voted map is known, learn it
function misc.start_map_learning()
    if misc.map_learning then return end
    misc.map_learning = true
    task.spawn(function()
        while true do
            task.wait(3)
            if phase() == "match" and misc.expected_map
               and not misc.resolve_any(config.intermission, config.intermission_alt) and current_wave() then
                pcall(misc.learn_map, misc.expected_map)
                misc.expected_map = nil
            end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Ready (Auto tab): presses the match's Ready once, when the match has started
-- (vote area gone) and wave 1 has not begun. Captured 2026-12-21: that Ready is
-- RemoteFunction:InvokeServer("Voting", "Skip") -> true, the same call as a skip.
-- Retried every second until it is accepted or wave 1 starts.
-- ---------------------------------------------------------------------------
misc.ready = { started = false, done = false }
function misc.start_auto_ready()
    if misc.ready.started then return end
    misc.ready.started = true
    task.spawn(function()
        local last_w
        while true do
            task.wait(0.1)
            -- a restart on the same server: the wave counter goes back down, so the
            -- new round gets its Ready too
            local now_w = phase() == "match" and current_wave() or nil
            if now_w and last_w and now_w < last_w then
                misc.ready.done = false
                print("[cindral] auto ready: new round")
            end
            if now_w then last_w = now_w end
            if state.auto_ready and not misc.ready.done and phase() == "match"
               and not misc.resolve_any(config.intermission, config.intermission_alt) then
                local w = current_wave()
                if w and w >= 1 then
                    misc.ready.done = true          -- the round is already running
                else
                    local ok, err, result = invoke("func", "Voting", "Skip")
                    if ok and result ~= false then
                        misc.ready.done = true
                        print("[cindral] auto ready: readied up")
                    end
                end
            end
        end
    end)
end

local gatling_started = false
function misc.run_gatling()
    local g = exec_genv()
    if g and g.cindral_gatling == game.JobId then return false, "already running on this server" end
    local load = api("loadstring") or loadstring
    if not load then return false, "executor has no loadstring" end
    -- claimed before the download, so another copy of Cindral cannot start it too
    if g then g.cindral_gatling = game.JobId end
    local ok, body = pcall(function() return game:HttpGet(config.gatling_url) end)
    if not ok or type(body) ~= "string" or #body == 0 then
        if g then g.cindral_gatling = nil end
        return false, "download failed: " .. tostring(body)
    end
    local fn, cerr = load(body)
    if not fn then
        if g then g.cindral_gatling = nil end
        return false, "script did not compile: " .. tostring(cerr)
    end
    task.spawn(function()
        local r_ok, rerr = pcall(fn)
        if not r_ok then say("auto gatling script error: " .. tostring(rerr)) end
    end)
    return true
end

function misc.start_auto_gatling()
    if gatling_started then return end
    gatling_started = true
    task.spawn(function()
        local done = false
        while not done do
            task.wait(1)
            -- the match place also holds the map vote: wait until the vote area is
            -- gone and the wave counter shows a wave
            if (state.auto_gatling or misc.win_match()) and phase() == "match"
               and not misc.resolve_any(config.intermission, config.intermission_alt)
               and current_wave() then
                done = true
                local ok, why = misc.run_gatling()
                say(ok and "auto gatling started" or ("auto gatling: " .. tostring(why)))
            end
        end
    end)
end

function misc.start_auto_modifiers()
    if misc.modifiers_started then return end
    misc.modifiers_started = true
    task.spawn(function()
        while true do
            local ok, msg = pcall(misc.auto_vote_modifiers_tick)
            if ok and msg then say(msg) elseif not ok then print("[cindral] modifiers: " .. tostring(msg)) end
            -- 10 checks a second while it can vote (instant, like the map vote); idle otherwise
            task.wait((state.auto_modifiers and phase() == "match") and 0.1 or 1)
        end
    end)
end

misc.utilities_started = false
function misc.start_utilities()
    if misc.utilities_started then return end
    misc.utilities_started = true
    misc.start_daily()
    task.spawn(function()
        while true do
            local ok, msg = pcall(misc.utilities_round)
            if ok and msg then say(msg) elseif not ok then print("[cindral] utilities: " .. tostring(msg)) end
            task.wait(config.utilities.every)
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Auto Progression: buy every coin tower (or just the Gatling Gun), farming coins
-- by losing Easy matches fast in between. Never spends gems, never buys Evolved
-- or event towers.
-- ---------------------------------------------------------------------------
misc.progress = { catalog = nil, status = "Idle", match_ready = false, last_skip_wave = nil, lost_at = nil }


-- pure: level needed from a Properties table (Level, or "REACH LEVEL 175" text)
function misc.level_needed(props)
    local need = tonumber(props and props.Level) or 0
    local text = props and type(props.Price) == "table" and props.Price.PreviewText
    local n = type(text) == "string" and tonumber(text:match("LEVEL%s+(%d+)"))
    if n and n > need then need = n end
    return need
end

-- { [tower] = { price, ptype, level, category, evolved } } from Content.Tower.*.Stats
function misc.tower_catalog()
    if misc.progress.catalog then return misc.progress.catalog end
    local root = resolve("ReplicatedStorage.Content.Tower")
    local cat = {}
    if not root then return cat end
    for _, folder in ipairs(root:GetChildren()) do
        local stats = folder:FindFirstChild("Stats")
        if stats then
            local ok, data = pcall(require, stats)
            local props = ok and type(data) == "table" and data.Properties
            if type(props) == "table" then
                local price = type(props.Price) == "table" and props.Price or {}
                cat[folder.Name] = {
                    price = tonumber(price.Value),
                    ptype = price.Type ~= nil and tostring(price.Type) or nil,
                    level = misc.level_needed(props),
                    category = props.Category ~= nil and tostring(props.Category) or nil,
                    evolved = props.EvolvesFrom ~= nil,
                    display = type(props.DisplayName) == "string" and props.DisplayName or nil,
                    -- towers with tower XP carry Properties.Progression { MaxLevel, BaseExp }
                    -- (towerxp_probe, 2026-12-20)
                    max_level = type(props.Progression) == "table" and tonumber(props.Progression.MaxLevel) or nil,
                }
            end
        end
    end
    misc.progress.catalog = cat
    return cat
end

function misc.session_search(path)
    local ok, err, res = invoke("func", "Session", "Search", path)
    if not ok then return nil, err end
    return res
end

-- pure: what to do next. mode = one of config.progress.mode_names.
-- -> { action = "buy", tower, price } | { action = "farm", tower, price, need } | { action = "done", why }
function misc.next_purchase(catalog, owned, values, mode, refused)
    local coins = tonumber(values and values.Coins) or 0
    local level = tonumber(values and values.Level) or 0
    local cfg = config.progress
    local function buyable(name, t)
        return not owned[name] and not (refused and refused[name]) and t.ptype == cfg.coin_type and t.price and t.price > 0
            and not t.evolved and not cfg.skip_categories[t.category or ""] and not cfg.skip_towers[name]
    end
    -- the first ones on the list that are not owned yet: nothing else is bought until
    -- they are, in either mode (once Gatling Gun is owned that mode is simply done)
    if not (mode == cfg.mode_names[3] and owned[cfg.gatling]) then
        for _, name in ipairs(cfg.buy_first) do
            local t = catalog[name]
            if t and buyable(name, t) then
                if level < t.level then
                    return { action = "farm", tower = name, price = t.price, need = ("level %d"):format(t.level) }
                elseif coins < t.price then
                    return { action = "farm", tower = name, price = t.price, need = ("%d coins"):format(t.price - coins) }
                end
                return { action = "buy", tower = name, price = t.price }
            end
        end
    end
    if mode == cfg.mode_names[3] then
        local t = catalog[cfg.gatling]
        if owned[cfg.gatling] then return { action = "done", why = cfg.gatling .. " owned" } end
        if not t or not buyable(cfg.gatling, t) then return { action = "done", why = cfg.gatling .. " cannot be bought with coins" } end
        if level < t.level then return { action = "farm", tower = cfg.gatling, price = t.price, need = ("level %d"):format(t.level) } end
        if coins >= t.price then return { action = "buy", tower = cfg.gatling, price = t.price } end
        return { action = "farm", tower = cfg.gatling, price = t.price, need = ("%d coins"):format(t.price - coins) }
    end
    -- all towers: cheapest affordable first; otherwise farm toward the cheapest one left
    local best_now, best_later
    for name, t in pairs(catalog) do
        if buyable(name, t) then
            if level >= t.level and coins >= t.price then
                if not best_now or t.price < best_now.price or (t.price == best_now.price and name < best_now.tower) then
                    best_now = { action = "buy", tower = name, price = t.price }
                end
            else
                -- a tower that only lacks coins comes before one that lacks the level
                local locked = level < t.level
                local b = best_later
                local first = b == nil
                if b and locked ~= b.locked then first = not locked
                elseif b then first = t.price < b.price or (t.price == b.price and name < b.tower) end
                if first then
                    local need = locked and ("level %d"):format(t.level) or ("%d coins"):format(t.price - coins)
                    best_later = { action = "farm", tower = name, price = t.price, need = need, locked = locked }
                end
            end
        end
    end
    return best_now or best_later or { action = "done", why = "every coin tower is owned" }
end

function misc.buy_tower(name)
    local ok, err, res = invoke("func", "Shop", "Purchase", "Tower", name)
    if not ok then return false, err end
    if res ~= true then return false, "the shop said no (" .. tostring(res) .. ")" end
    return true
end

-- pure: "0 / 155" -> lost
function misc.health_lost(text)
    if type(text) ~= "string" then return false end
    local cur = tonumber(text:match("^%s*(%-?[%d%.]+)%s*/%s*[%d%.]+%s*$") or "")
    return cur ~= nil and cur <= 0
end

local function progress_say(text)
    misc.progress.status = text
    if misc.coins_on() then return misc.cur_say(text) end
    say("auto progress: " .. text)
end

-- lobby: buy what can be bought, then join a farm match (or stop when done)
function misc.progress_lobby_step()
    pcall(misc.earn_lobby)           -- counted before the money is spent
    local owned_raw, err = misc.session_search("Inventory.Troops")
    if type(owned_raw) ~= "table" then return progress_say("cannot read your towers: " .. tostring(err)) end
    local values = misc.session_search("Values")
    if type(values) ~= "table" then return progress_say("cannot read your coins") end
    local owned = {}
    for name in pairs(owned_raw) do owned[name] = true end
    misc.road_set_owned(owned)
    misc.update_progress_stage(owned, values.Level)
    -- everything affordable is bought back to back, one shop call after the other:
    -- the coins left are worked out here instead of being read again each time
    local wallet = { Coins = tonumber(values.Coins) or 0, Gems = tonumber(values.Gems) or 0, Level = values.Level }
    local bought = {}
    local plan = misc.next_plan(owned, wallet)
    while plan.action == "buy" and state.progress_on do
        local ok, why = misc.buy_tower(plan.tower)
        if not ok then
            -- refused three times: left out until the script is loaded again, so one tower
            -- the shop will not sell cannot hold up the farming
            local p = misc.progress
            p.buy_fails = p.buy_fails or {}
            p.buy_fails[plan.tower] = (p.buy_fails[plan.tower] or 0) + 1
            if p.buy_fails[plan.tower] >= 3 then
                p.gem_refused = p.gem_refused or {}
                p.gem_refused[plan.tower] = true
            end
            progress_say(("could not buy %s: %s"):format(plan.tower, tostring(why)))
            break
        end
        owned[plan.tower] = true
        local unit = plan.unit or "coins"
        if unit == "gems" then wallet.Gems = wallet.Gems - plan.price else wallet.Coins = wallet.Coins - plan.price end
        bought[#bought + 1] = plan.tower
        misc.progress.catalog_owned_changed = true
        progress_say(("bought %s for %d %s"):format(plan.tower, plan.price, unit))
        if misc.webhook_event then misc.webhook_event(("Bought %s for %s %s"):format(plan.tower, format_count(plan.price), unit)) end
        plan = misc.next_plan(owned, wallet)
    end
    if #bought > 0 then
        -- a purchase can finish a collection achievement: claimed in the background,
        -- once, so it holds up neither the next purchase nor the next match
        if state.auto_achievements then
            task.spawn(function()
                local ok, got = pcall(misc.claim_achievements, true)
                if ok and got > 0 then say(("claimed %d achievement%s"):format(got, got == 1 and "" or "s")) end
            end)
        end
        return true          -- go on right away (no 2 s wait)
    end
    if plan.action == "buy" then return end     -- the shop refused or it was switched off
    local skills, skill_text
    if misc.skill_turn(owned, misc.progress_mode_now()) then
        skills, skill_text = misc.spend_skills(values.Level)
        if not state.progress_on then return end
    end
    -- "All Towers": the gem towers come after the last coin tower
    if plan.action == "farm" and plan.what == "gems" then
        return misc.gem_farm_join(plan) == "again"
    elseif plan.action == "done" and plan.gems_next then
        local what, info = misc.gem_lobby_step(owned, wallet)
        if what == "again" then return true end
        if what == "waiting" then return end
        if what == "level" then
            local goal = math.max(config.progress.hardcore_level, info.what == "level" and info.level or 0)
            plan = { action = "farm", tower = info.tower, price = info.price, unit = "gems", need = ("level %d"):format(goal) }
        else
            plan = { action = "done", why = info }
        end
    else
        misc.set_stage3(false)
    end
    -- every tower wanted is owned but the skill tree is not finished: on with the farming
    if plan.action == "done" and skills and skills ~= "maxed" then plan = { action = "farm", skills = skill_text } end
    if plan.action == "done" then
        state.progress_on = false
        save_settings()
        progress_say("finished - " .. plan.why)
        if misc.webhook_event then misc.webhook_event("Finished - " .. plan.why) end
        return
    end
    local strat = misc.progress_strategy()
    if strat then
        -- the strategy's own lobby part equips its Loadout and joins its Mode
        progress_say(plan.skills and ("farming for the skill tree - %s; playing %s"):format(plan.skills, strat)
            or ("farming for %s (%d %s) - need %s; playing %s")
                :format(plan.tower, plan.price, plan.unit or "coins", plan.need, strat))
        local ok, why = start_run(strat)
        if not ok then
            return progress_say(("cannot play %s: %s"):format(strat, tostring(why)))
        end
        local deadline = os.clock() + 60
        while run.active and os.clock() < deadline do task.wait(1) end
        if misc.stage2_was_refused() then
            return progress_say(misc.progress.stage2_refused and "Molten is not unlocked yet - playing Easy"
                or "Fallen is not unlocked yet - playing Molten")
        end
        if state.status:find("^Could not join") or state.status:find("^Not joining") then
            progress_say(state.status)
        end
        task.wait(10)  -- the teleport takes over from here
        return
    end
    -- no farm strategy: stay in the lobby (never join a match with nothing to play)
    misc.progress_say_new("no farm strategies added yet")
end

-- pure: the same for gem towers, once every coin tower is owned. refused = towers the
-- shop would not sell this session. A tower that only lacks the level comes last.
-- -> buy | farm (what = "gems" or "level") | done
function misc.next_gem_purchase(catalog, owned, values, refused)
    local cfg = config.progress
    local gem = catalog[cfg.gem_tower]
    local gem_type = gem and gem.ptype
    if not gem_type or gem_type == cfg.coin_type then return { action = "done", why = "every coin tower is owned" } end
    local gems, level = tonumber(values and values.Gems) or 0, tonumber(values and values.Level) or 0
    local best, locked, left
    for name, t in pairs(catalog) do
        if not owned[name] and t.ptype == gem_type and t.price and t.price > 0
            and not t.evolved and not cfg.skip_categories[t.category or ""] and not cfg.skip_towers[name] then
            left = true
            if not (refused and refused[name]) then
                local open = level >= (t.level or 0)
                local old = open and best or (not open and locked) or nil
                if not old or t.price < old.price or (t.price == old.price and name < old.tower) then
                    local plan = { tower = name, price = t.price, level = t.level or 0 }
                    if open then best = plan else locked = plan end
                end
            end
        end
    end
    if best then
        if gems >= best.price then best.action = "buy" return best end
        best.action, best.what, best.need = "farm", "gems", ("%d gems"):format(best.price - gems)
        return best
    end
    if locked then
        locked.action, locked.what, locked.need = "farm", "level", ("level %d"):format(locked.level)
        return locked
    end
    return { action = "done", why = left and "the gem towers left cannot be bought" or "every coin and gem tower is owned" }
end

-- pure: the towers still to come, in buying order (found by playing the purchases through
-- with unlimited money). -> { { tower, price, unit = "coins"|"gems", level } }
function misc.progress_roadmap(catalog, owned, level, mode, refused)
    local cfg, out, have = config.progress, {}, {}
    if mode ~= cfg.mode_names[2] and mode ~= cfg.mode_names[3] then return out end
    for name in pairs(owned) do have[name] = true end
    local rich = { Coins = math.huge, Gems = math.huge, Level = level }
    local unit = "coins"
    for _ = 1, 200 do
        local plan
        if unit == "coins" then plan = misc.next_purchase(catalog, have, rich, mode, refused)
        else plan = misc.next_gem_purchase(catalog, have, rich, refused) end
        if plan.action == "done" then
            if unit == "gems" or mode ~= cfg.mode_names[2] then break end
            unit = "gems"
        else
            have[plan.tower] = true
            out[#out + 1] = { tower = plan.tower, price = plan.price, unit = unit,
                level = catalog[plan.tower].level or 0 }
        end
    end
    return out
end

-- pure: what the roadmap shows. -> { { title, text, fill = 0..1 or nil } }, how many more
function misc.road_rows(list, p, catalog, max)
    local rows = {}
    local level = tonumber(p.level) or 0
    for i = 1, math.min(#list, max) do
        local t = list[i]
        local have = tonumber(t.unit == "gems" and p.gems or p.coins) or 0
        local text
        if i == 1 then text = ("%s / %s %s"):format(format_count(math.min(have, t.price)), format_count(t.price), t.unit)
        else text = ("%s %s"):format(format_count(t.price), t.unit) end
        if level < t.level then text = text .. (" - needs level %d"):format(t.level) end
        rows[i] = { title = misc.tower_display(t.tower, catalog[t.tower]), text = text,
            fill = i == 1 and math.min(have / t.price, 1) or nil }
    end
    return rows, #list - #rows
end

-- pure: can this tower be bought at all, and with what. -> "coins" | "gems" | nil
function misc.sold_for(catalog, name, refused)
    local cfg, t = config.progress, catalog[name]
    if not t or not t.price or t.price <= 0 or t.evolved or (refused and refused[name])
        or cfg.skip_categories[t.category or ""] or cfg.skip_towers[name] then return nil end
    local gem = catalog[cfg.gem_tower]
    if t.ptype == cfg.coin_type then return "coins" end
    if gem and gem.ptype and t.ptype == gem.ptype then return "gems" end
    return nil
end

-- ---------------------------------------------------------------------------
-- Tower Order (Auto Progression tab): the towers picked by the player, bought in exactly
-- that order; a tower that was not picked is skipped. Nothing picked = the usual order.
-- For Auto Farm All Towers and Auto Max's tower options; "Until Gatling Gun" has its own goal.
-- ---------------------------------------------------------------------------
function misc.custom_order(mode)
    if not config.premium then return nil end        -- picks saved by Premium do nothing in Standard
    if type(state.buy_order) ~= "table" or #state.buy_order == 0 then return nil end
    local cfg = config.progress
    local all = state.progress_max and misc.max_towers(mode) or (not state.progress_max and mode == cfg.mode_names[2])
    return all and state.buy_order or nil
end

-- pure: the picks still to buy, in order. A gem tower brings the coin towers the gem farm
-- plays with along, right before it: without them there are no gems to buy it with
function misc.order_steps(catalog, owned, order, refused)
    local out, seen = {}, {}
    local function add(name, only)
        local unit = not owned[name] and not seen[name] and misc.sold_for(catalog, name, refused)
        if not unit or (only and unit ~= only) then return end
        if unit == "gems" then
            for need in misc.CURRENCY.gems.required:gmatch("[^,]+") do
                add(need:match("^%s*(.-)%s*$"), "coins")
            end
        end
        seen[name] = true
        out[#out + 1] = { tower = name, price = catalog[name].price, unit = unit, level = catalog[name].level or 0 }
    end
    for _, name in ipairs(order) do add(name) end
    return out
end

-- pure: what to do for the first one on the list. gem_block = what the gem farm still
-- waits for. -> buy | farm (what = "gems": play the gem farm) | done
function misc.next_picked(catalog, owned, values, order, refused, gem_block)
    local plan = misc.order_steps(catalog, owned, order, refused)[1]
    if not plan then return { action = "done", why = "every picked tower is owned" } end
    local have = tonumber(plan.unit == "gems" and values.Gems or values.Coins) or 0
    plan.action = "farm"
    if (tonumber(values.Level) or 0) < plan.level then plan.need = ("level %d"):format(plan.level)
    elseif have >= plan.price then plan.action = "buy"
    elseif plan.unit == "gems" and gem_block then plan.need = gem_block
    else
        plan.need = ("%d %s"):format(plan.price - have, plan.unit)
        if plan.unit == "gems" then plan.what = "gems" end
    end
    return plan
end

-- the picker's towers: everything that can be bought and is not owned, in the usual order,
-- and the picks. nil until the towers are loaded
function misc.order_items()
    local catalog = misc.tower_catalog()
    if not next(catalog) then return nil end
    local owned = misc.road_owned_now() or {}
    local picked = {}
    for _, name in ipairs(state.buy_order or {}) do picked[name] = true end
    local items = {}
    for name, t in pairs(catalog) do
        local unit = misc.sold_for(catalog, name)
        if unit and (not owned[name] or picked[name]) then
            items[#items + 1] = { id = name, label = misc.tower_display(name, t), unit = unit, price = t.price,
                tag = owned[name] and "Owned" or ("%s %s"):format(format_count(t.price), unit) }
        end
    end
    table.sort(items, function(a, b)
        if a.unit ~= b.unit then return a.unit == "coins" end
        if a.price ~= b.price then return a.price < b.price end
        return a.id < b.id
    end)
    return items
end

-- pure: Auto Max until Hacker and Gatling Gun are owned. all = also buy other coin towers
-- with coins Gatling Gun does not need. gem_block = what the gem farm still waits for.
-- -> buy | farm (what = "gems": play the gem farm) | done
function misc.next_max_purchase(catalog, owned, values, all, refused, gem_block)
    local cfg = config.progress
    local coins, gems, level = tonumber(values.Coins) or 0, tonumber(values.Gems) or 0, tonumber(values.Level) or 0
    local function step(name)
        local unit = not owned[name] and misc.sold_for(catalog, name, refused)
        if not unit then return nil end
        local t = catalog[name]
        local plan = { action = "buy", tower = name, price = t.price, unit = unit }
        local have = unit == "gems" and gems or coins
        if level < (t.level or 0) then plan.action, plan.need = "farm", ("level %d"):format(t.level)
        elseif have < t.price then plan.action, plan.need = "farm", ("%d %s"):format(t.price - have, unit) end
        return plan
    end
    local hacker, gatling = step(cfg.max_goal), step(cfg.gatling)
    if hacker and hacker.action == "buy" then return hacker end
    if not hacker and not gatling then
        -- then the other towers Win Mode plays with
        for _, name in ipairs(all and misc.win_towers() or {}) do
            local plan = step(name)
            if plan and plan.unit == "coins" then return plan end
        end
        return { action = "done", why = "Hacker and Gatling Gun are done" }
    end
    for _, name in ipairs(cfg.max_first) do
        local plan = step(name)
        if plan then return plan end
    end
    if gatling and gatling.action == "buy" then return gatling end
    if all then
        local spare, best = coins - (gatling and gatling.price or 0), nil
        for name, t in pairs(catalog) do
            if not owned[name] and name ~= cfg.gatling and misc.sold_for(catalog, name, refused) == "coins"
                and level >= (t.level or 0) and t.price <= spare
                and (not best or t.price < best.price or (t.price == best.price and name < best.tower)) then
                best = { action = "buy", tower = name, price = t.price, unit = "coins" }
            end
        end
        if best then return best end
    end
    if hacker then
        if gem_block then hacker.need = gem_block
        elseif level >= (catalog[cfg.max_goal].level or 0) then hacker.what = "gems" end
        return hacker
    end
    return gatling
end

-- pure: does this Auto Max option buy every tower
function misc.max_towers(mode)
    return mode == config.progress.max_names[3] or mode == config.progress.max_names[4]
end

-- pure: does this Auto Max option buy the skill tree
function misc.max_skills(mode)
    return mode == config.progress.max_names[2] or mode == config.progress.max_names[4]
end

function misc.skill_module(path)
    local m = resolve(path)
    local ok, data = pcall(function() return m and require(m) end)
    return ok and type(data) == "table" and data or nil
end

-- { [id] = number } of one value of the lobby's own skill tree ("Level",
-- "SkillPriceNumber"), or nil. Only used to leave out maxed skills, to save up and for the
-- display: what can be bought is the server's decision.
function misc.skill_values(key)
    local tree = misc.skill_module(config.progress.skill_tree)
    if not tree or type(tree.Trees) ~= "table" then return nil end
    local out = {}
    for _, t in pairs(tree.Trees) do
        for _, column in pairs(type(t) == "table" and type(t.TileMap) == "table" and t.TileMap or {}) do
            for _, tile in pairs(type(column) == "table" and column or {}) do
                if type(tile) == "table" and tile.SkillEnum ~= nil and type(tile.Atoms) == "table" then
                    local ok, v = pcall(function() return tile.Atoms[key]() end)
                    if ok and type(v) == "number" and v >= 0 then out[tostring(tile.SkillEnum)] = v end
                end
            end
        end
    end
    return next(out) and out or nil
end
function misc.skill_levels() return misc.skill_values("Level") end

-- pure: levels owned and levels there are; have = nil when one of the skills is not known
function misc.skill_total(nodes, levels)
    local have, cap = 0, 0
    for id, node in pairs(nodes) do
        local max = tonumber(node.skillLevelCap) or 0
        cap = cap + max
        local level = levels and levels[tostring(id)]
        if not level then have = nil end
        if have then have = have + math.min(level, max) end
    end
    return have, cap
end

-- pure: brings every skill to level 5, then every skill to 10, 15 and so on.
-- buy(id) -> true when the server sold it. A refused skill (locked, maxed or too
-- expensive) is only asked for again after a level of the skill before it was bought.
-- too_expensive(id) -> true when its price is known and above the money left: the money is
-- then saved for it instead of going into the next step of the cheaper skills.
-- levels is kept up to date. -> how many levels were bought
function misc.buy_skills(nodes, levels, buy, keep_going, too_expensive)
    local ids, refused, bought, count, top = {}, {}, {}, 0, 0
    local function node_of(id) return nodes[id] or nodes[tonumber(id)] end
    local function cap_of(id) return tonumber(node_of(id).skillLevelCap) or 0 end
    for id in pairs(nodes) do
        ids[#ids + 1] = tostring(id)
        top = math.max(top, cap_of(tostring(id)))
    end
    table.sort(ids, function(a, b) return (tonumber(a) or 0) < (tonumber(b) or 0) end)
    -- unknown levels count from what is bought here
    local function level_of(id) return levels[id] or bought[id] or 0 end
    local function locked(id)
        local before = node_of(id).previousNode
        return before ~= nil and level_of(tostring(before)) < (tonumber(node_of(id).previousNodeLevel) or 0)
    end
    local step = config.progress.skill_step
    for target = step, top + step - 1, step do
        local any = true
        while any do                 -- again when a skill was unlocked on the way
            any = false
            for _, id in ipairs(ids) do
                while not refused[id] and level_of(id) < math.min(target, cap_of(id)) do
                    if not keep_going() then return count end
                    if buy(id) then
                        any, count = true, count + 1
                        bought[id] = (bought[id] or 0) + 1
                        if levels[id] then levels[id] = levels[id] + 1 end
                        for _, other in ipairs(ids) do
                            if tostring(node_of(other).previousNode) == id then refused[other] = nil end
                        end
                    else
                        refused[id] = true
                    end
                end
            end
        end
        for _, id in ipairs(ids) do
            if refused[id] and level_of(id) < math.min(target, cap_of(id)) and not locked(id)
                and too_expensive and too_expensive(id) then return count end
        end
    end
    return count
end

-- the count shown in matches, where the levels cannot be read
function misc.keep_skill_total(have, cap)
    local lp = Players.LocalPlayer
    if not have or not lp then return end
    local old = state.skill_total
    if old and old.id == lp.UserId and old.have == have and old.cap == cap then return end
    state.skill_total = { id = lp.UserId, have = have, cap = cap }
    save_settings()
end

-- lobby: spends the skill credits and coins on the skill tree. -> "maxed" | "more" |
-- "level" (the tree is still locked), text
function misc.spend_skills(level)
    local data = misc.skill_module(config.progress.skill_data)
    if not data or type(data.nodes) ~= "table" or not next(data.nodes) then return "more", "cannot read the skill tree" end
    local need = tonumber(data.level) or 0
    if (tonumber(level) or 0) < need then return "level", ("level %d"):format(need) end
    local levels = misc.skill_levels() or {}
    local have, cap = misc.skill_total(data.nodes, levels)
    if have ~= cap then
        local count = misc.buy_skills(data.nodes, levels, function(id)
            local ok, _, res = misc.net_call(config.progress.skill_buy, id)
            task.wait(0.1)
            if ok and res == true then
                misc.progress_say_new("buying skills")
                return true
            end
            return false
        end, function() return state.progress_on == true and state.progress_max == true end, function(id)
            local prices = misc.skill_values("SkillPriceNumber")
            local v = misc.session_search("Values")
            if not prices or not prices[id] or type(v) ~= "table" then return false end
            return prices[id] > (tonumber(v.Coins) or 0) + (tonumber(v.SkillCredits) or 0)
        end)
        have = misc.skill_total(data.nodes, levels)
        if count > 0 then
            progress_say(("bought %d skill level%s"):format(count, count == 1 and "" or "s"))
            if misc.webhook_event then misc.webhook_event(("Bought %d skill levels"):format(count)) end
        end
    end
    misc.keep_skill_total(have, cap)
    if have and have >= cap then return "maxed" end
    return "more", have and ("%d / %d skill levels"):format(have, cap) or "more skill levels"
end

-- the roadmap's line for the skill tree: read in the lobby, else the last lobby visit's count
function misc.skill_row()
    local t, lp = state.skill_total, Players.LocalPlayer
    if phase() == "lobby" and lp then
        local data = misc.skill_module(config.progress.skill_data)
        if data and type(data.nodes) == "table" then
            local have, cap = misc.skill_total(data.nodes, misc.skill_levels())
            if have then            -- kept as well: the tree may have been reset by hand
                misc.keep_skill_total(have, cap)
                t = state.skill_total
            end
        end
    end
    if type(t) == "table" and lp and t.id == lp.UserId and tonumber(t.have) and (tonumber(t.cap) or 0) > 0 then
        return { title = "Skill Tree", text = ("%s / %s levels"):format(format_count(t.have), format_count(t.cap)), fill = t.have / t.cap }
    end
    return { title = "Skill Tree", text = "Levels show after the first upgrades", fill = 0 }
end

-- are the coins free for skills: Soldier (the farm plays it) and, with Both, every coin
-- tower come first
function misc.skill_turn(owned, mode)
    if not state.progress_max or not misc.max_skills(mode) then return false end
    local cfg, catalog, refused = config.progress, misc.tower_catalog(), misc.progress.gem_refused
    if not next(catalog) then return false end
    if mode == cfg.max_names[2] then
        for _, name in ipairs(cfg.buy_first) do
            if not owned[name] and misc.sold_for(catalog, name, refused) == "coins" then return false end
        end
        return true
    end
    local picks = misc.custom_order(mode)
    if picks then
        for _, t in ipairs(misc.order_steps(catalog, owned, picks, refused)) do
            if t.unit == "coins" then return false end
        end
        return true
    end
    return misc.next_purchase(catalog, owned, { Coins = 0, Level = 0 }, cfg.mode_names[2], refused).action == "done"
end

-- pure: Auto Max's towers still to come, in order
function misc.max_roadmap(catalog, owned, level, mode, refused)
    local cfg, out, have = config.progress, {}, {}
    for name in pairs(owned) do have[name] = true end
    local function add(name)
        local unit = not have[name] and misc.sold_for(catalog, name, refused)
        if not unit then return end
        have[name] = true
        out[#out + 1] = { tower = name, price = catalog[name].price, unit = unit, level = catalog[name].level or 0 }
    end
    if misc.sold_for(catalog, cfg.max_goal, refused) and not have[cfg.max_goal]
        or misc.sold_for(catalog, cfg.gatling, refused) and not have[cfg.gatling] then
        for _, name in ipairs(cfg.max_first) do add(name) end
        add(cfg.max_goal)
        add(cfg.gatling)
    end
    if misc.max_towers(mode) then
        for _, name in ipairs(misc.win_towers()) do
            if misc.sold_for(catalog, name, refused) == "coins" then add(name) end
        end
        for _, t in ipairs(misc.progress_roadmap(catalog, have, level, cfg.mode_names[2], refused)) do out[#out + 1] = t end
    end
    return out
end

-- the mode picked for the one that runs (or was picked last): Auto Progress or Auto Max
function misc.progress_mode_now()
    local mode, names
    if state.progress_max then mode, names = state.max_mode, config.progress.max_names
    else mode, names = state.progress_mode, config.progress.mode_names end
    return (mode == names[2] or mode == names[3] or (names[4] and mode == names[4])) and mode or "None"
end

function misc.progress_title()
    if not state.progress_max then return "Running Auto Progress" end
    return "Running Auto Max - " .. (state.progress_win and "Win Mode" or "Lose Mode")
end

-- why the gem farm cannot be played yet; nil when it can
function misc.gem_farm_block(owned, level)
    if (tonumber(level) or 0) < config.progress.hardcore_level then return ("level %d"):format(config.progress.hardcore_level) end
    if misc.progress.hardcore_refused then return "Hardcore unlocked" end
    for name in tostring(misc.CURRENCY.gems.required):gmatch("[^,]+") do
        name = name:gsub("^%s+", ""):gsub("%s+$", "")
        if not owned[name] then return name end
    end
    return nil
end

-- the next purchase of what is running. gems_next: the gem towers come after it
function misc.next_plan(owned, wallet)
    local cfg, catalog, refused = config.progress, misc.tower_catalog(), misc.progress.gem_refused
    local mode = misc.progress_mode_now()
    if state.progress_max then
        if mode == cfg.max_names[2] then       -- skills only: just the tower the farm plays with
            local win = misc.win_ready(owned)
            if (state.progress_win == true) ~= win then
                state.progress_win = win
                save_settings()
            end
            for _, name in ipairs(cfg.buy_first) do
                if not owned[name] and misc.sold_for(catalog, name, refused) == "coins" then
                    local t = catalog[name]
                    local level, coins = tonumber(wallet.Level) or 0, tonumber(wallet.Coins) or 0
                    local plan = { action = "buy", tower = name, price = t.price, unit = "coins" }
                    if level < (t.level or 0) then plan.action, plan.need = "farm", ("level %d"):format(t.level)
                    elseif coins < t.price then plan.action, plan.need = "farm", ("%d coins"):format(t.price - coins) end
                    return plan
                end
            end
            return { action = "done", why = "the skill tree is maxed" }
        end
        local picks = misc.custom_order(mode)
        local plan = picks and misc.next_picked(catalog, owned, wallet, picks, refused, misc.gem_farm_block(owned, wallet.Level))
            or misc.next_max_purchase(catalog, owned, wallet, misc.max_towers(mode), refused,
                misc.gem_farm_block(owned, wallet.Level))
        local win = misc.win_ready(owned)
        if (state.progress_win == true) ~= win then
            state.progress_win = win
            save_settings()
        end
        if picks or plan.action ~= "done" or not misc.max_towers(mode) then return plan end
        mode = cfg.mode_names[2]
    end
    local picks = misc.custom_order(mode)
    if picks and not state.progress_max then
        return misc.next_picked(catalog, owned, wallet, picks, refused, misc.gem_farm_block(owned, wallet.Level))
    end
    local plan = misc.next_purchase(catalog, owned, wallet, mode, refused)
    plan.gems_next = plan.action == "done" and mode == cfg.mode_names[2]
    return plan
end

-- the owned towers can only be read in the lobby, so they are kept for the match (per
-- account: two accounts can share one executor folder)
misc.road = { owned = nil, read_at = nil }
function misc.road_set_owned(owned)
    misc.road.owned, misc.road.read_at = owned, os.clock()
    local names = {}
    for name in pairs(owned) do names[#names + 1] = tostring(name) end
    table.sort(names)
    local lp = Players.LocalPlayer
    local id = lp and lp.UserId
    local old = state.road_owned
    if old and old.id == id and type(old.names) == "table" and table.concat(old.names, ",") == table.concat(names, ",") then return end
    state.road_owned = { id = id, names = names }
    save_settings()
end

function misc.road_owned_now()
    local r = misc.road
    if phase() == "lobby" and (not r.read_at or os.clock() - r.read_at > 20) then
        r.read_at = os.clock()
        local raw = misc.session_search("Inventory.Troops")
        if type(raw) == "table" and next(raw) then
            local owned = {}
            for name in pairs(raw) do owned[name] = true end
            misc.road_set_owned(owned)
        end
    end
    local saved, lp = state.road_owned, Players.LocalPlayer
    if not r.owned and saved and lp and saved.id == lp.UserId and type(saved.names) == "table" then
        r.owned = {}
        for _, name in ipairs(saved.names) do r.owned[name] = true end
    end
    return r.owned
end

-- -> rows, note under them
function misc.road_view(max)
    local mode = misc.progress_mode_now()
    if mode == "None" then
        return {}, config.premium and "Pick an Auto Max option to see the next towers." or "Pick an Auto Progress Mode to see the next towers."
    end
    local skill_row = misc.max_skills(mode) and state.progress_max and misc.skill_row() or nil
    if state.progress_max and mode == config.progress.max_names[2] then
        return { skill_row }, "Upgrades are bought in the lobby, between matches."
    end
    local owned = misc.road_owned_now()
    if not owned then return {}, "Go to the lobby once to load your towers." end
    local catalog = misc.tower_catalog()
    if not next(catalog) then return {}, "Loading towers..." end
    local p = read_profile(Players.LocalPlayer)
    if not p.level then return {}, "Loading your profile..." end
    local picks = misc.custom_order(mode)
    local list = picks and misc.order_steps(catalog, owned, picks, misc.progress.gem_refused)
        or (state.progress_max and misc.max_roadmap or misc.progress_roadmap)(catalog, owned, p.level, mode, misc.progress.gem_refused)
    local rows, more = misc.road_rows(list, p, catalog, max)
    if #rows == 0 and skill_row then return { skill_row }, "All towers are done." end
    if #rows == 0 then return rows, "Nothing left to buy." end
    if skill_row and more == 0 then return rows, "Then the skill tree." end
    return rows, more > 0 and ("+%d more after that"):format(more) or "That is everything."
end

function misc.start_road(widget)
    task.spawn(function()
        while misc.road.widget == widget do
            local ok, rows, note = pcall(misc.road_view, widget.max)
            if ok then widget:Set(rows, note) end
            task.wait(2)
        end
    end)
end

function misc.set_stage3(on)
    if (state.progress_stage3 == true) ~= on then
        state.progress_stage3 = on
        save_settings()
    end
end

-- lobby, every coin tower owned: buys gem towers and farms gems with the Auto Currency
-- strategy. -> "again" | "level" (keep playing the usual maps for levels) | "waiting" |
-- "done", why
function misc.gem_lobby_step(owned, wallet)
    local p, cfg = misc.progress, misc.CURRENCY.gems
    p.gem_refused = p.gem_refused or {}
    local plan = misc.next_gem_purchase(misc.tower_catalog(), owned, wallet, p.gem_refused)
    if plan.action == "done" then
        misc.set_stage3(false)
        return "done", plan.why
    end
    if plan.action == "buy" then
        local ok, why = misc.buy_tower(plan.tower)
        if ok then
            owned[plan.tower] = true
            p.catalog_owned_changed = true
            progress_say(("bought %s for %d gems"):format(plan.tower, plan.price))
            if misc.webhook_event then misc.webhook_event(("Bought %s for %s gems"):format(plan.tower, format_count(plan.price))) end
        else
            p.gem_refused[plan.tower] = true
            progress_say(("could not buy %s: %s"):format(plan.tower, tostring(why)))
        end
        return "again"
    end
    local level = tonumber(wallet.Level) or 0
    if plan.what == "level" or level < config.progress.hardcore_level or p.hardcore_refused then
        misc.set_stage3(false)
        return "level", plan
    end
    -- the farm strategy's own towers: Crook Boss is a level reward, not a purchase
    local missing = {}
    for name in tostring(cfg.required):gmatch("[^,]+") do
        name = name:gsub("^%s+", ""):gsub("%s+$", "")
        if not owned[name] then missing[#missing + 1] = name end
    end
    if #missing > 0 then
        misc.set_stage3(false)
        misc.progress_say_new("the gem farm needs " .. table.concat(missing, " and "))
        return "waiting"
    end
    return misc.gem_farm_join(plan)
end

-- joins the gem farm for plan = { tower, price, need }. -> "again" | "waiting"
function misc.gem_farm_join(plan)
    local p, cfg = misc.progress, misc.CURRENCY.gems
    misc.set_stage3(true)
    progress_say(("farming gems for %s (%d gems) - need %s"):format(plan.tower, plan.price, plan.need))
    local ok, why = start_run(cfg.strategy, cfg.mode)
    if not ok then
        progress_say(("cannot play %s: %s"):format(cfg.strategy, tostring(why)))
        return "waiting"
    end
    local deadline = os.clock() + 60
    while run.active and os.clock() < deadline do task.wait(1) end
    if tostring(state.status):find("^Could not join: the server refused") then
        p.hardcore_refused = true
        misc.set_stage3(false)
        return "again"
    end
    if state.status:find("^Could not join") or state.status:find("^Not joining") then progress_say(state.status) end
    task.wait(10)       -- the teleport takes over from here
    return "waiting"
end

-- the strategy whose lobby part (Loadout, Mode) Auto Progression uses; nil while
-- PROGRESS_MAPS is empty
function misc.progress_strategy()
    local first = misc.progress_maps()[1]
    return first and first.strategy or nil
end

-- the farm maps in use: stage 2 once every tower in buy_first is owned and the level
-- unlocks its mode. Decided in the lobby and saved, so the match (a fresh load) knows
-- it too. Shared by Auto Progression and the coin farm.
function misc.progress_maps()
    if misc.premium_coins_on() and #misc.WIN_MAPS > 0 then return misc.WIN_MAPS end
    if state.progress_on and state.progress_max and state.progress_win and #misc.WIN_MAPS > 0 then return misc.WIN_MAPS end
    if state.progress_stage2 and #misc.PROGRESS_MAPS_2 > 0 then return misc.PROGRESS_MAPS_2 end
    return misc.PROGRESS_MAPS
end

function misc.update_progress_stage(owned, level)
    -- a refused join also means "not unlocked", until the script is loaded again
    local all = (tonumber(level) or 0) >= config.progress.stage2_level and not misc.progress.stage2_refused
    for _, name in ipairs(config.progress.buy_first) do
        if not owned[name] then all = false end
    end
    if state.progress_stage2 ~= all then
        state.progress_stage2 = all
        save_settings()
    end
end

-- after a lobby run: the server refused stage 2's mode -> true, the Easy maps are next
function misc.stage2_was_refused()
    -- Win Mode's mode refused: the Soldier maps go on
    if misc.WIN_MAPS[1] and misc.progress_maps() == misc.WIN_MAPS then
        if not tostring(state.status):find("^Could not join: the server refused") then return false end
        misc.progress.win_refused = true
        state.progress_win = false
        save_settings()
        return true
    end
    if state.progress_stage2 and tostring(state.status):find("^Could not join: the server refused") then
        misc.progress.stage2_refused = true
        return true
    end
    return false
end

-- progress_say, but only when the text changes (the steps repeat every tick)
function misc.progress_say_new(text)
    if misc.progress.status ~= text then progress_say(text) end
end

-- Auto Progression farms on the first of these maps that is on the vote boards
-- (see PROGRESS_MAPS, fastest first); with none offered it vetoes once,
-- then leaves to re-roll.
-- fastest first; the first one is also the VIP override. Emptied 2026-12-22 for the
-- user's new strategies: { map = "Toyboard", strategy = "Toyboard (easy)" }
-- Auto Max, Win Mode (Hacker and Gatling Gun owned): winning strategies in the same form as
-- PROGRESS_MAPS (Premium only). They start once every tower of their loadout is owned.
misc.WIN_MAPS = {
    -- [premium-win]
    { map = "Sacred Mountains", strategy = "Sacred Mountains (fallen)" },
    -- [/premium-win]
}
-- the towers of the winning strategies' loadout, in its order
function misc.win_towers()
    local first = misc.WIN_MAPS[1]
    if not first then return {} end
    local kept = misc.win_kept
    if kept and kept.strategy == first.strategy then return kept.towers end
    local out = {}
    for name in tostring(misc.strategy_towers(first.strategy) or ""):gmatch("[^,]+") do
        out[#out + 1] = name:match("^%s*(.-)%s*$")
    end
    misc.win_kept = { strategy = first.strategy, towers = out }
    return out
end
-- can Win Mode be played with these towers
function misc.win_ready(owned)
    local cfg = config.progress
    if misc.progress.win_refused or not (owned[cfg.max_goal] and owned[cfg.gatling]) then return false end
    for _, name in ipairs(misc.win_towers()) do if not owned[name] then return false end end
    return true
end
-- is a winning strategy played in this match: Auto Gatling and Auto DJ are on for it (the gun
-- only shoots when it is controlled; Auto DJ was on when the user recorded it, 2026-12-26)
function misc.win_match()
    if not state.progress_on and not misc.premium_coins_on() then return false end
    for _, entry in ipairs(misc.WIN_MAPS) do if misc.progress.farm_strat == entry.strategy then return true end end
    return false
end
misc.PROGRESS_MAPS = {
    { map = "Portland", strategy = "Portland (easy)" },
    { map = "Marshlands", strategy = "Marshlands (easy)" },
    { map = "Night Station", strategy = "Night Station (easy)" },
    { map = "Toyboard", strategy = "Toyboard (easy)" },
    { map = "Grass Isle", strategy = "Grass Isle (easy)" },
    { map = "Four Seasons", strategy = "Four Seasons (easy)" },
    { map = "Sugar Rush", strategy = "Sugar Rush (easy)" },
    { map = "Summer Castle", strategy = "Summer Castle (easy)" },
    { map = "Tropical Isles", strategy = "Tropical Isles (easy)" },
    { map = "Harbor", strategy = "Harbor (easy)" },
    { map = "The Heights", strategy = "The Heights (easy)" },
    { map = "Rocket Arena", strategy = "Rocket Arena (easy)" },
}
-- stage 2 (Soldier owned): the user's Molten strategies of 2026-12-24: same rules, its own loadout and mode
misc.PROGRESS_MAPS_2 = {
    { map = "Portland", strategy = "Portland (molten)" },
    { map = "Toyboard", strategy = "Toyboard (molten)" },
    { map = "Sky Islands", strategy = "Sky Islands (molten)" },
    { map = "Necropolis", strategy = "Necropolis (molten)" },
    { map = "Harbor", strategy = "Harbor (molten)" },
    { map = "Grass Isle", strategy = "Grass Isle (molten)" },
    { map = "Retro Stained Temple", strategy = "Retro Stained Temple (molten)" },
    { map = "Wrecked Battlefield II", strategy = "Wrecked Battlefield II (molten)" },
    { map = "Simplicity", strategy = "Simplicity (molten)" },
    { map = "Fungi Island", strategy = "Fungi Island (molten)" },
    { map = "Retro Crossroads", strategy = "Retro Crossroads (molten)" },
    { map = "Medieval Times", strategy = "Medieval Times (molten)" },
    -- [premium-maps]
    { map = "Sugar Rush", strategy = "Sugar Rush (molten)" },
    { map = "Retro Lighthouse", strategy = "Retro Lighthouse (molten)" },
    -- [/premium-maps]
}
function misc.progress_pick(p)
    local maps = misc.progress_maps()
    if #maps == 0 then return nil end
    if misc.resolve_any(config.intermission, config.intermission_alt) then
        p.saw_vote, p.no_map_at = true, nil
        local list, _, complete = offered_maps()
        if not list or not complete then                   -- boards still loading
            misc.progress_say_new("waiting for the vote boards")
            p.boards_loading = true                        -- looked at again next frame
            return nil
        end
        p.boards_loading = false
        for _, entry in ipairs(maps) do
            for _, e in ipairs(list) do
                if misc.same_map(e.map, entry.map) then return entry.strategy, entry.map end
            end
        end
        -- none offered: with VIP, the map override sets the first farm map directly
        if not p.override_tried then
            p.override_tried = true
            local first = maps[1]
            local ok, accepted = pcall(try_override, first.map)
            if ok and accepted then
                progress_say("VIP override: " .. first.map)
                return first.strategy, first.map
            end
        end
        if not p.vetoed then
            p.vetoed, p.veto_at, p.veto_text = true, os.clock(), offered_text(list)
            fire("event", "LobbyVoting", "Veto")
            progress_say("no farm map offered (" .. offered_text(list) .. ") - vetoing")
        elseif config.reroll.leave and not p.left then
            -- the new maps can come in one board at a time: they count once they have
            -- stayed the same for veto_settle seconds; no change at all = veto refused
            local text, now = offered_text(list), os.clock()
            if text ~= p.last_text then p.last_text, p.last_text_at = text, now end
            local settled = text ~= p.veto_text and now - p.last_text_at > config.reroll.veto_settle
            if not settled and now - p.veto_at <= config.reroll.veto_wait then return nil end
            p.left = true
            progress_say("no farm map offered after the veto - going back to the lobby")
            config.reroll.leave()
        end
        return nil
    end
    -- the round has started (e.g. Cindral reloaded mid-match): go by the map's path
    local ok, known = pcall(misc.identify_map)
    for _, entry in ipairs(maps) do
        if ok and known == entry.map then return entry.strategy, entry.map end
    end
    -- a map without a strategy (the vote ended first): nothing to do here, so leave.
    -- Longer patience when the vote was not seen: the map may still be loading.
    misc.progress_say_new("no farm strategy for this map")
    p.no_map_at = p.no_map_at or os.clock()
    if config.reroll.leave and os.clock() - p.no_map_at > (p.saw_vote and 3 or 20) then
        config.reroll.leave()
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Auto Restart Match (always on, no switch since 2026-12-26): votes Restart Match on the end screen instead of
-- going back to the lobby. For the Soldier (Molten), gem and tower XP farms and for Auto
-- Strategy's own runs.
-- ---------------------------------------------------------------------------
-- the button's text while it is on screen ("restart match (0/1)"), else nil
function misc.restart_text(want)
    local lp = Players.LocalPlayer
    local node = lp and lp:FindFirstChildOfClass("PlayerGui")
    for seg in config.progress.restart_button:gmatch("[^%.]+") do node = node and node:FindFirstChild(seg) end
    if not node or not gui_shown(node) then return nil end
    local text = misc.button_text(node)
    return text:lower():find(want or "restart match", 1, true) and text or nil
end

-- votes and waits for the new round. -> true once the end screen is gone and the wave
-- counter has gone back
function misc.restart_vote()
    local before = current_wave() or 0
    for _ = 1, 3 do
        local text = misc.restart_text()
        if not text then return false end
        -- a vote that is already in is not sent again: that might take it back
        if text:find("(0/", 1, true) or not text:find("(", 1, true) then invoke("func", "Voting", "Skip") end
        local deadline = os.clock() + 8
        while os.clock() < deadline do
            task.wait(0.1)
            local w = current_wave()
            if #end_screen_labels() == 0 and w and (w == 0 or w < before) then
                task.wait(0.3)       -- the game clock starts the new round's time first
                return true
            end
        end
    end
    return false
end

-- is there something to do in the lobby: a tower to buy, the gem farm to join, the next
-- strategies, skill levels to buy
function misc.lobby_needed()
    if misc.coins_on() then return false end          -- the coin farm buys nothing
    local owned = misc.road_owned_now()
    local p = read_profile(Players.LocalPlayer)
    local catalog = misc.tower_catalog()
    if not owned or not p.level or not next(catalog) then return true end
    local wallet = { Coins = p.coins or 0, Gems = p.gems or 0, Level = p.level }
    local plan = misc.next_plan(owned, wallet)
    if plan.action == "buy" or plan.what == "gems" then return true end
    local skills = misc.skill_turn(owned, misc.progress_mode_now())
    if skills and (misc.progress.restarts or 0) >= 5 then return true end    -- upgrades every few rounds
    if plan.action == "done" and plan.gems_next then
        plan = misc.next_gem_purchase(catalog, owned, wallet, misc.progress.gem_refused)
        if plan.action == "farm" then
            return plan.what == "gems" and misc.gem_farm_block(owned, p.level) ~= ("level %d"):format(config.progress.hardcore_level)
        end
        if plan.action == "buy" then return true end
    end
    return plan.action == "done" and not skills
end

-- the same for Auto Progress' gem stage, which plays the gem farm already
function misc.gem_lobby_needed(restarts)
    local owned = misc.road_owned_now()
    local p = read_profile(Players.LocalPlayer)
    local catalog = misc.tower_catalog()
    if not owned or not p.level or not next(catalog) then return true end
    local wallet = { Coins = p.coins or 0, Gems = p.gems or 0, Level = p.level }
    local plan = misc.next_plan(owned, wallet)
    if plan.action == "done" and plan.gems_next then
        plan = misc.next_gem_purchase(catalog, owned, wallet, misc.progress.gem_refused)
    end
    if plan.action ~= "farm" or plan.what ~= "gems" then return true end
    return misc.skill_turn(owned, misc.progress_mode_now()) and restarts >= 5
end

-- end screen of a Hardcore farm (gems, tower XP): restarts the match and plays the strategy
-- again. c = the farm's own table; wanted() = still switched on; lobby_first() = there is
-- something to do in the lobby. -> false when it should go back to the lobby instead
function misc.restart_hardcore(c, strategy, mode, wanted, lobby_first, before_start)
    -- a restart keeps the map, so only when the farm's own map was played
    if not state.restart_match or c.restart_failed or run.name ~= strategy then return false end
    local map = misc.identify_map()
    if map and not misc.same_map(map, misc.CURRENCY.gems.map) then return false end
    task.wait(1)                     -- the rewards of the match are counted first
    if not wanted() or not misc.restart_text() or (lobby_first and lobby_first()) then return false end
    if run.active then stop_run("Idle") end
    if not misc.restart_vote() then c.restart_failed = true return false end
    c.restarts = (c.restarts or 0) + 1
    misc.farm_match_over(true)
    if not wanted() then return true end
    if before_start then before_start() end
    misc.restarting = true
    c.match_tried = start_run(strategy, mode) == true
    return true
end

-- the farms that restart: the Soldier maps and Win Mode's
function misc.is_soldier_farm(name)
    for _, entry in ipairs(misc.WIN_MAPS) do
        if entry.strategy == name then return true end
    end
    for _, entry in ipairs(misc.PROGRESS_MAPS_2) do
        if entry.strategy == name then return true end
    end
    return false
end

-- the farm match is over: restarts it and plays the same strategy again. -> false when it
-- should go back to the lobby instead
-- a won match: Play Again. -> true when it was pressed; what follows is dealt with here
function misc.rematch()
    local p, e = misc.progress, misc.earn
    if run.active and run.progress then stop_run("Idle") end
    progress_say("match won - playing again")
    misc.farm_match_over(false)
    task.wait(2.5)                   -- its webhook post goes out before a teleport can stop it
    if not (state.progress_on or misc.coins_on()) or not misc.restart_text("play again") then return false end
    local before = current_wave() or 0
    if not misc.net_call(config.progress.rematch) then return false end
    local deadline = os.clock() + config.progress.rematch_wait
    while os.clock() < deadline do
        task.wait(0.25)
        local vote = misc.resolve_any(config.intermission, config.intermission_alt)
        local w = current_wave()
        if #end_screen_labels() == 0 and (vote or (w and w < before)) then
            -- still this server: a new vote picks the map again, else the map stayed
            e.from, e.posted = misc.earn_now(), false
            p.lost_at, p.lobby_retry_at, p.lobby_tries, p.watch_tries = nil, nil, nil, nil
            p.health_stale = true
            if vote then
                p.run_started, p.saw_vote, p.vetoed, p.left, p.override_tried = false, nil, nil, nil, nil
                p.last_text, p.last_text_at, p.no_map_at = nil, nil, nil
            else
                task.wait(0.3)       -- the game clock starts the new round's time first
                p.run_started, misc.restarting = true, true
                local ok, why = start_run(p.farm_strat)
                progress_say(ok and (misc.coins_on() and "Running Coin farm" or misc.progress_title())
                    or ("cannot play %s: %s"):format(tostring(p.farm_strat), tostring(why)))
            end
            return true
        end
    end
    -- neither: the end screen and its lobby button are gone, so leave the other way
    progress_say("play again did nothing - going back to the lobby")
    if config.reroll.leave then config.reroll.leave() end
    return true
end

function misc.restart_farm()
    local p = misc.progress
    if not state.restart_match or p.restart_failed or not misc.is_soldier_farm(p.farm_strat) then return false end
    p.restarting = true
    task.wait(1)                     -- the rewards of the match are counted first
    local ok, done = pcall(function()
        if misc.lobby_needed() then return false end
        if misc.restart_text("play again") then return misc.rematch() and "again" or false end
        if not misc.restart_text() then return false end
        if run.active and run.progress then stop_run("Idle") end
        progress_say("restarting the match")
        if not misc.restart_vote() then p.restart_failed = true return false end
        return true
    end)
    if ok and done == "again" then
        p.restarts = (p.restarts or 0) + 1
    elseif ok and done then
        p.restarts = (p.restarts or 0) + 1
        misc.farm_match_over(true)
        p.lost_at, p.lobby_retry_at, p.lobby_tries, p.watch_tries = nil, nil, nil, nil
        p.health_stale = true        -- it still reads 0 until the new round begins
        p.run_started = true
        if state.progress_on or misc.coins_on() then
            misc.restarting = true
            local s_ok, why = start_run(p.farm_strat)
            progress_say(s_ok and (misc.coins_on() and "Running Coin farm" or misc.progress_title())
                or ("cannot play %s: %s"):format(tostring(p.farm_strat), tostring(why)))
        end
    end
    p.restarting = false
    return ok and done
end

-- Auto Strategy's own runs, at the end screen. "Auto Strategy" (repeat) off: that was the one
-- match, so it switches itself off. On: Restart Match after a loss, Play Again after a win;
-- the new round is then started by the repeat itself, or by the next server after a teleport
function misc.restart_own_step()
    if not state.enabled or phase() ~= "match" or not run.name or run.progress
        or state.progress_on or state.cur_on or state.arcade_on or state.xp_on then return end
    if #end_screen_labels() == 0 then misc.own_from_end = nil return end
    -- Start pressed on the end screen itself: it is about the next match
    local again = state.restart or misc.own_from_end
    if not again then
        state.enabled = false
        save_settings()
        stop_run(("Finished %s"):format(tostring(run.name)))
        return
    end
    if misc.own_restart_failed or not (misc.restart_text() or misc.restart_text("play again")) then return end
    task.wait(1)
    if not state.enabled then return end
    if misc.restart_text("play again") then
        misc.own_restart_failed = true         -- pressed once on this server
        local before, deadline = current_wave() or 0, os.clock() + config.progress.rematch_wait
        if not misc.net_call(config.progress.rematch) then return end
        while state.enabled and os.clock() < deadline do
            task.wait(0.25)
            local w = current_wave()
            local vote = misc.resolve_any(config.intermission, config.intermission_alt)
            if #end_screen_labels() == 0 and (vote or (w and w < before)) then
                misc.own_restart_failed, misc.own_from_end = nil, nil
                -- the same map again: the repeat sees the wave go back by itself
                if vote or not state.restart then
                    misc.restarting = not vote
                    local ok, why = start_run()
                    if not ok then state.status = "Restart failed: " .. tostring(why) end
                end
                return
            end
        end
        if state.enabled and config.reroll.leave then config.reroll.leave() end      -- the lobby starts it again
        return
    end
    if not misc.restart_text() then return end
    if run.active and not state.restart then stop_run("Restarting the match") end
    if not misc.restart_vote() then misc.own_restart_failed = true return end
    misc.own_from_end = nil
    if state.enabled and not state.restart then
        misc.restarting = true
        local ok, why = start_run()
        if not ok then state.status = "Restart failed: " .. tostring(why) end
    end
end

function misc.start_restart_watch()
    if misc.restart_watch then return end
    misc.restart_watch = true
    task.spawn(function()
        while true do
            task.wait(0.5)
            pcall(misc.restart_own_step)
        end
    end)
end

-- match: play the farm strategy for this map, then restart it or go back to the lobby
function misc.progress_match_step()
    local p = misc.progress
    if state.leaving then
        local n = misc.leave_tries or 1
        return misc.progress_say_new("map not offered - going back to the lobby" .. (n > 1 and (" (try %d)"):format(n) or ""))
    end
    if state.progress_stage3 and state.progress_on then
        p.gem = p.gem or { tries = 0 }
        return misc.gem_match_step(p.gem, function(text)
            misc.progress_say_new(text:find("^farming gems") and misc.progress_title() or text)
        end)
    end
    if not misc.progress_strategy() then return misc.progress_say_new("no farm strategies added yet") end
    misc.earn_mark()
    -- Return To Lobby the moment the end screen shows it: watched every 0.1 s instead
    -- of the 2 s tick, pressed again every 2 s until the teleport starts
    if not p.lobby_watch then
        p.lobby_watch = true
        task.spawn(function()
            while (state.progress_on or misc.coins_on()) and not state.leaving do
                local ok, btn = pcall(misc.exact_lobby_button)
                if ok and btn and not p.watch_tries and misc.restart_farm() then
                    task.wait(0.1)
                elseif ok and btn and (state.progress_on or misc.coins_on()) then
                    p.watch_tries = (p.watch_tries or 0) + 1
                    misc.farm_match_over(false)
                    local pressed, info = misc.press_back_to_lobby(p.watch_tries)
                    progress_say(pressed and ("match over - " .. info) or ("match over - " .. tostring(info)))
                    task.wait(2)
                else
                    task.wait(0.1)
                end
            end
            p.lobby_watch = false        -- switched off: watched again when switched back on
        end)
    end
    local strat = misc.progress_strategy()
    if strat then
        -- play the farm strategy once per match; it readies and skips by itself
        if not p.run_started and not p.lost_at then
            if os.clock() < (p.run_retry_at or 0) then return end
            local chosen, map = misc.progress_pick(p)
            if not chosen then return p.boards_loading == true end    -- still choosing a map
            strat = chosen
            p.farm_map, p.farm_strat = map, chosen
            local ok, why = start_run(strat)
            if ok then
                p.run_started = true
                p.run_retry_at = nil
                progress_say(misc.coins_on() and "Running Coin farm" or misc.progress_title())
            else
                p.run_retry_at = os.clock() + 3
                progress_say(("cannot play %s: %s"):format(strat, tostring(why)))
            end
        end
    end
    local lp = Players.LocalPlayer
    local node = lp and lp:FindFirstChildOfClass("PlayerGui")
    for seg in config.progress.health:gmatch("[^%.]+") do node = node and node:FindFirstChild(seg) end
    local ok, text = pcall(function() return node and node.Text end)
    local lost = ok and misc.health_lost(text)
    if p.restarting then return end
    if p.health_stale then
        if not ok or type(text) ~= "string" or lost then lost = false else p.health_stale = nil end
    end
    -- a won strategy match ends on the end-of-round screen instead
    local ended = lost or (strat ~= nil and #end_screen_labels() > 0)
    if ended then
        if not p.lost_at then
            p.lost_at = os.clock()
            if run.active and run.progress then stop_run("Idle") end
            progress_say(lost and "match lost - coins collected" or "match won - coins collected")
        end
        -- give the end screen a few seconds, then press Back to lobby until the teleport
        -- fallback when the button is not at its known path (the watcher above handles it)
        if not p.watch_tries and os.clock() - p.lost_at > 3 and os.clock() >= (p.lobby_retry_at or 0) then
            p.lobby_retry_at = os.clock() + 8
            p.lobby_tries = (p.lobby_tries or 0) + 1
            misc.farm_match_over(false)
            if config.progress.back_to_lobby then
                local path, args = config.progress.back_to_lobby.path, config.progress.back_to_lobby.args or {}
                local remote = resolve(path)
                if remote then pcall(function() remote:FireServer(table.unpack(args)) end) end
                progress_say("match over - going back to the lobby")
            else
                local ok, info = misc.press_back_to_lobby(p.lobby_tries)
                progress_say(ok and ("match over - " .. info)
                    or ("match over - press Back to lobby yourself (" .. info .. ")"))
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Progression Webhook (Misc tab): posts progress to the user's own Discord webhook
-- through the executor's HTTP request function. Sent on farm events (a
-- tower bought, a farm match over, finished) and by Send Now. At most one post
-- every 5 seconds; later events in that window are merged into the next post.
-- ---------------------------------------------------------------------------
misc.webhook = { last_sent = -math.huge, pending = nil }

-- pure: only real Discord webhook links are accepted
function misc.webhook_url_ok(url)
    if type(url) ~= "string" then return false end
    return url:match("^https://discord%.com/api/webhooks/%d+/[%w_%-]+$") ~= nil
        or url:match("^https://discordapp%.com/api/webhooks/%d+/[%w_%-]+$") ~= nil
        or url:match("^https://ptb%.discord%.com/api/webhooks/%d+/[%w_%-]+$") ~= nil
        or url:match("^https://canary%.discord%.com/api/webhooks/%d+/[%w_%-]+$") ~= nil
end

function misc.http_request_fn()
    local f = lookup("request") or lookup("http_request")
    if type(f) == "function" then return f end
    local syn = lookup("syn")
    if type(syn) == "table" and type(syn.request) == "function" then return syn.request end
    local http = lookup("http")
    if type(http) == "table" and type(http.request) == "function" then return http.request end
    return nil
end

-- pure: the Discord message body for one update
function misc.webhook_payload(info, event)
    local function n(v) return format_count(v) end
    local kind = info.kind or "Auto Max"
    local fields = {
        { name = "Player", value = ("%s (@%s)"):format(tostring(info.display or "?"), tostring(info.user or "?")), inline = false },
        { name = "Level", value = n(info.level), inline = true },
        { name = "Coins", value = n(info.coins), inline = true },
        { name = "Gems", value = n(info.gems), inline = true },
        { name = "Wins / Losses", value = ("%s / %s"):format(n(info.wins), n(info.losses)), inline = true },
        { name = "Towers owned", value = info.towers and tostring(info.towers) or "-", inline = true },
        { name = kind, value = tostring(info.status or "Idle"), inline = false },
    }
    return {
        username = "Cindral",
        embeds = { {
            title = "Cindral - " .. kind,
            description = event and tostring(event) or "Progress update",
            color = 0xF5F5F5,
            fields = fields,
            footer = { text = os.date("!%Y-%m-%d %H:%M UTC") },
        } },
    }
end

-- what the post shows, read now
function misc.webhook_info()
    local lp = Players.LocalPlayer
    local p = read_profile(lp)
    local info = {
        display = lp and lp.DisplayName, user = lp and lp.Name,
        level = p.level, coins = p.coins, gems = p.gems, wins = p.wins, losses = p.losses,
        status = state.progress_on and misc.progress.status or "Idle",
    }
    if not state.progress_on then
        if state.cur_on then info.kind, info.status = state.cur_kind ~= "Gems" and "Coin farm" or "Gem farm", misc.cur.status
        elseif state.xp_on then info.kind, info.status = "Tower XP farm", misc.xp.status end
    end
    if phase() == "lobby" then
        local owned = misc.session_search("Inventory.Troops")
        if type(owned) == "table" then
            local c = 0
            for _ in pairs(owned) do c = c + 1 end
            info.towers = c
        end
        local values = misc.session_search("Values")
        if type(values) == "table" then
            info.coins = tonumber(values.Coins) or info.coins
            info.gems = tonumber(values.Gems) or info.gems
            info.level = tonumber(values.Level) or info.level
        end
    end
    return info
end

function misc.webhook_send(event)
    local url = state.webhook_url
    if not misc.webhook_url_ok(url) then return false, "paste a Discord webhook URL first" end
    local req = misc.http_request_fn()
    if not req then return false, "this executor has no HTTP request function" end
    local body = HttpService:JSONEncode(misc.webhook_payload(misc.webhook_info(), event))
    local ok, res = pcall(req, { Url = url, Method = "POST", Headers = { ["Content-Type"] = "application/json" }, Body = body })
    if not ok then return false, tostring(res) end
    local code = type(res) == "table" and tonumber(res.StatusCode) or nil
    if code and (code < 200 or code >= 300) then return false, ("Discord answered %d"):format(code) end
    misc.webhook.last_sent = os.clock()
    return true
end

-- an Auto Progress event: sent when the webhook is on, merged if posts come too fast
function misc.webhook_event(text)
    if not state.webhook_on or not misc.webhook_url_ok(state.webhook_url) then return end
    local w = misc.webhook
    w.pending = w.pending and (w.pending .. "\n" .. text) or text
    if w.flushing then return end
    w.flushing = true
    task.spawn(function()
        local wait_for = 5 - (os.clock() - w.last_sent)
        if wait_for > 0 then task.wait(wait_for) end
        local msg = w.pending
        w.pending, w.flushing = nil, false
        local ok, err = misc.webhook_send(msg)
        if ok and phase() == "match" and msg:find("Farm match over", 1, true) then misc.earn_clear() end
        if not ok then print("[cindral] webhook: " .. tostring(err)) end
    end)
end

local progress_started = false
function misc.start_progress()
    if progress_started then return end
    progress_started = true
    task.spawn(function()
        while true do
            local again = false      -- true after buying: straight on to the next step
            if state.progress_on and misc.progress_mode_now() ~= "None" then
                local ph = phase()
                local ok, err = pcall(ph == "lobby" and misc.progress_lobby_step or misc.progress_match_step)
                again = ok and err == true
                if not ok then print("[cindral] auto progress: " .. tostring(err)) end
            end
            if again then task.wait() else task.wait(config.progress.tick) end
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Anti-AFK (always on). Roblox raises LocalPlayer.Idled after ~20 minutes with no
-- input and then disconnects; a virtual right click through VirtualUser counts as
-- input. Other listeners on Idled (an AFK kick of the game's own) are disabled
-- when the executor offers getconnections; ours is connected afterwards.
-- ---------------------------------------------------------------------------
local anti_afk = { on = false, disabled = 0, nudges = 0 }

function misc.afk_nudge()
    local ok = pcall(function()
        local vu = game:GetService("VirtualUser")
        vu:CaptureController()
        vu:ClickButton2(Vector2.new(0, 0))
    end)
    if ok then anti_afk.nudges = anti_afk.nudges + 1 end
    return ok
end

function misc.start_anti_afk()
    if anti_afk.on then return end
    local lp = Players.LocalPlayer
    if not lp then return end
    local idled
    pcall(function() idled = lp.Idled end)
    if not idled then return end
    local getconnections = lookup("getconnections")
    if type(getconnections) == "function" then
        local ok, conns = pcall(getconnections, idled)
        if ok and type(conns) == "table" then
            for _, c in ipairs(conns) do
                if pcall(function() c:Disable() end) then anti_afk.disabled = anti_afk.disabled + 1 end
            end
        end
    end
    local ok = pcall(function()
        idled:Connect(function()
            if misc.afk_nudge() then print("[cindral] anti-afk: idle detected, nudged") end
        end)
    end)
    anti_afk.on = ok
    if ok then
        print(("[cindral] anti-afk on%s"):format(anti_afk.disabled > 0
            and (" (%d idle listener%s off)"):format(anti_afk.disabled, anti_afk.disabled == 1 and "" or "s") or ""))
    end
end

local function install_rec_hook()
    if rec_hook_installed then return true end
    if not (env.hookmetamethod and env.getnamecallmethod) then
        return false, "executor has no hookmetamethod/getnamecallmethod"
    end
    local function wrap(fn)
        if env.newcclosure then
            local ok, c = pcall(env.newcclosure, fn)
            if ok and c then return c end
        end
        return fn
    end
    local old
    old = env.hookmetamethod(game, "__namecall", wrap(function(self, ...)
        if not rec.active and self ~= rec.enter and self ~= rec.func and self ~= rec.event then return old(self, ...) end
        local ok, method = pcall(env.getnamecallmethod)
        if not ok or (method ~= "FireServer" and method ~= "InvokeServer") then return old(self, ...) end
        if env.checkcaller and env.checkcaller() == true then return old(self, ...) end
        -- Nothing here may make a namecall before old(): it would replace the pending
        -- method name. The tower snapshot is a plain table copy for that reason.
        local packed = table.pack(...)
        local before
        if self == rec.func and packed[1] == "Troops" and packed[2] == "Place" then
            before = {}
            for inst in pairs(rec.known) do before[inst] = true end
        end
        local results = table.pack(old(self, ...))
        task.spawn(function()
            local r_ok, r_err = pcall(rec_call, self, method, packed, results, before)
            if not r_ok then rec_log("Recorder error: " .. tostring(r_err)) end
        end)
        return table.unpack(results, 1, results.n)
    end))
    rec_hook_installed = true
    return true
end

-- keeps rec.known (towers already in the folder) current, outside the hook
task.spawn(function()
    while true do
        task.wait(0.3)
        if rec.active then
            local folder_inst = resolve(config.towers_folder)
            if folder_inst then
                for _, c in ipairs(folder_inst:GetChildren()) do rec.known[c] = true end
            end
        end
    end
end)

-- installed at load so entering an elevator by hand is remembered even when not
-- recording; outside a recording the hook only looks at RF:Enter
local function watch_elevators()
    rec.enter = resolve(config.elevators.remote)
    rec.func  = resolve(config.channels.func.path)
    rec.event = resolve(config.channels.event.path)
    if rec.enter or rec.func then install_rec_hook() end
end

-- file order: Loadout, Mode/Map, then the round as it happened
-- Gamemode for a recording made only in the match. The names are the elevator
-- Difficulty values from the user's lobby dump. Where the match stores its
-- difficulty has not been seen, so this looks for one of those names in the
-- usual places and reports where it found it; the dropdown overrides it.
-- Only names are matched (not the internal mode keys like "badlands"), so a
-- stray value such as a map name is less likely to be taken for a gamemode.
local function mode_name(v)
    if type(v) ~= "string" then return nil end
    local g = gamemode_by_name(v)
    -- Krampus and Christmas Incident matches were both guessed as "Badlands II"
    -- (user recordings 2026-12-24 / 25): some value in every match says so. Event modes
    -- are only taken from the join, never guessed
    if not g or not (g.survival or g.mode == "hardcore") then return nil end
    return g.name
end

-- pure: the arguments of an unknown join -> "count=1 difficulty=Hard mode=krampus"
function misc.join_text(args)
    local parts = {}
    for k, v in pairs(type(args) == "table" and args or {}) do parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
    table.sort(parts)
    return table.concat(parts, " ")
end

local function detect_match_mode()
    local function check_attrs(inst, label)
        local ok, attrs = pcall(function() return inst:GetAttributes() end)
        if ok and type(attrs) == "table" then
            for k, v in pairs(attrs) do
                local m = mode_name(v)
                if m then return m, ("%s attribute %s"):format(label, tostring(k)) end
            end
        end
        return nil
    end
    local function check_value(inst)
        local ok, v = pcall(function() return inst:IsA("ValueBase") and inst.Value end)
        local m = ok and mode_name(v)
        if m then return m, inst:GetFullName() end
        return nil
    end

    local rs = game:GetService("ReplicatedStorage")
    local roots = { { game:GetService("Workspace"), "Workspace" }, { rs, "ReplicatedStorage" } }
    if Players.LocalPlayer then roots[#roots + 1] = { Players.LocalPlayer, "LocalPlayer" } end
    for _, r in ipairs(roots) do
        local m, where = check_attrs(r[1], r[2])
        if m then return m, where end
        for _, c in ipairs(r[1]:GetChildren()) do
            m, where = check_value(c)
            if m then return m, where end
        end
    end
    -- game state folders replicated to the client
    local state = rs:FindFirstChild("StateReplicators")
    if state then
        local ok, list = pcall(function() return state:GetDescendants() end)
        if ok then
            for i = 1, math.min(#list, 3000) do
                local d = list[i]
                local m, where = check_attrs(d, d:GetFullName())
                if m then return m, where end
                m, where = check_value(d)
                if m then return m, where end
            end
        end
    end
    return nil
end

local function rec_document()
    local names, seen = {}, {}
    for _, t in ipairs(rec.towers) do
        if not seen[t.name] then seen[t.name] = true; names[#names + 1] = t.name end
    end
    local ops = {}
    if #names > 0 then ops[#ops + 1] = { op = "Loadout", args = names, wave = 0 } end
    -- Golden on/off for each loadout tower that has a Golden version (its
    -- Inventory.Troops entry carries GoldenPerks), read when recording started
    local inv = rec.inventory
    if type(inv) == "table" then
        for _, n in ipairs(names) do
            local entry = inv[n]
            if type(entry) == "table" and type(entry.GoldenPerks) == "boolean" then
                ops[#ops + 1] = { op = "Golden", args = { n, entry.GoldenPerks }, wave = 0 }
            end
        end
    end

    local mode_ops = {}
    for _, op in ipairs(rec.ops) do
        if op.op == "Mode" then
            op.wave = 0
            mode_ops[#mode_ops + 1] = op
        end
    end
    if #mode_ops == 0 then
        local mode = rec.detected_mode
        if rec.unknown_join and mode then
            mode_ops[1] = { op = "Mode", args = { mode }, wave = 0 }
            mode_ops[2] = { comment = "joined with: " .. rec.unknown_join, wave = 0, header = true }
        elseif rec.unknown_join then
            mode_ops[1] = { comment = "gamemode not supported yet, joined with: " .. rec.unknown_join, wave = 0, header = true }
        elseif mode then
            mode_ops[1] = { op = "Mode", args = { mode }, wave = 0 }
        else
            mode_ops[1] = { comment = "gamemode not found - start the match from PLAY with this script loaded, or add TDS:Mode(...) here", wave = 0, header = true }
        end
    end
    for _, op in ipairs(mode_ops) do ops[#ops + 1] = op end

    -- the map vote belongs to the header (it happens before the round); if the
    -- vote was cast more than once, the last one is the one that counted
    local map_op
    for _, op in ipairs(rec.ops) do
        if op.op == "GameInfo" or op.op == "Map" then map_op = op end
    end
    if map_op then
        map_op.wave = 0
        if map_op.op == "GameInfo" and rec.modifiers and next(rec.modifiers) then
            map_op.args[2] = modifiers_to_dsl(rec.modifiers)
        end
        ops[#ops + 1] = map_op
    else
        -- no vote was seen while recording: name the map from its path fingerprint
        local ok_id, known = pcall(misc.identify_map)
        if ok_id and known then
            local mods = {}
            if rec.modifiers then
                local names = {}
                for k in pairs(rec.modifiers) do names[#names + 1] = k end
                table.sort(names)
                for _, k in ipairs(names) do mods[#mods + 1] = { key = k, value = true } end
            end
            ops[#ops + 1] = { op = "GameInfo", args = { known, { __table = mods }, n = 2 }, wave = 0 }
            rec_log("Map recognised from its path: " .. known)
        else
            -- without a map line the game picks one
            ops[#ops + 1] = { comment = 'no map vote recorded - add TDS:Map("Map Name") here or the game picks a random map', wave = 0, header = true }
            rec_log("No map vote recorded - start recording before voting, or add the map by hand")
        end
    end

    for _, op in ipairs(rec.ops) do
        if op.op ~= "Mode" and op.op ~= "GameInfo" and op.op ~= "Map" then ops[#ops + 1] = op end
    end
    return write_dsl(ops)
end

local function start_recording()
    if rec.active then return false, "already recording" end
    local ok, err = install_rec_hook()
    if not ok then return false, err end
    rec.func  = resolve(config.channels.func.path)
    rec.event = resolve(config.channels.event.path)
    rec.enter = resolve(config.elevators.remote)
    if not rec.func then return false, "ReplicatedStorage.RemoteFunction not found" end
    rec.ops, rec.towers = {}, {}
    rec.inventory = nil
    task.spawn(function()
        -- which towers have Golden on, for the header's TDS:Golden lines
        local ok_inv, inv = pcall(misc.session_search, "Inventory.Troops")
        if ok_inv and type(inv) == "table" then rec.inventory = inv end
    end)
    rec.by_inst = setmetatable({}, { __mode = "k" })
    rec.known, rec.last_comment = {}, nil
    rec.modifiers = nil
    local folder_inst = resolve(config.towers_folder)
    if folder_inst then
        for _, c in ipairs(folder_inst:GetChildren()) do rec.known[c] = true end
    end
    -- what this match was joined with is certain; values found in the match are a guess
    local last = last_elevator()
    local m, where = nil, nil
    rec.unknown_join = last and last.unknown and misc.join_text(last.unknown) or nil
    if last and last.mode then
        m = tostring(last.mode)
    else
        m, where = detect_match_mode()
        -- joined with unknown arguments: only a mode without known ones can be it
        if m and rec.unknown_join and gamemode_by_name(m).mode then m, where = nil, nil end
    end
    rec.detected_mode = m
    rec_log("Recorder started")
    if rec.unknown_join then
        rec_log(("Gamemode: %s (%s)"):format(m or "not supported yet", rec.unknown_join))
    elseif m then
        rec_log(("Gamemode: %s%s"):format(m, where and (" - guessed from " .. where) or ""))
    else
        rec_log("Gamemode not found - add TDS:Mode(...) to the file by hand")
    end
    -- end-screen labels already showing (a leftover from the last round) are ignored
    local already = {}
    for _, l in ipairs(end_screen_labels()) do already[l] = true end
    rec.session = (rec.session or 0) + 1
    local session = rec.session
    rec.at_wave, rec.at_time = nil, nil
    rec.skip_waves = {}
    misc.skip_box.log = {}
    rec.active = true
    rec.status = "Recording"
    task.spawn(function()
        while rec.active and rec.session == session do
            task.wait(config.rec_end.scan_every)
            if not (rec.active and rec.session == session) then break end
            local shown_now = end_screen_labels()
            -- one that was up when Record was pressed counts again once it has gone
            if #shown_now == 0 then already = {} end
            for _, l in ipairs(shown_now) do
                if not already[l] then
                    rec_auto_stop("end screen " .. l:GetFullName())
                    break
                end
            end
        end
    end)
    if phase() ~= "match" then rec_log("Not in a match - only match actions are recorded") end
    if current_wave() then
        rec_log(("Recording from wave %d."):format(current_wave()))
    else
        -- before the round (map vote) the counter is not on screen yet: wait for it
        rec_log("Recording while match settings load.")
        task.spawn(function()
            local deadline = os.clock() + 180
            while rec.active and rec.session == session and os.clock() < deadline do
                local w = current_wave()
                if w then
                    rec_log(("Round started - recording waves (wave %d)"):format(w))
                    return
                end
                task.wait(1)
            end
            if rec.active and rec.session == session then
                rec_log("No wave counter found - steps will not have wave numbers")
            end
        end)
    end
    return true
end

-- stopping saves straight into the strategy folder
function stop_recording(name)
    if not rec.active then return false, "not recording" end
    rec.active = false
    if #rec.ops == 0 then
        rec.status = "Idle"
        rec_log("Stopped - nothing was recorded, nothing saved")
        return false, "nothing recorded"
    end
    local text = rec_document()
    local parsed = parse_dsl(text)
    if #parsed.errors > 0 then
        rec.status = "Save failed"
        rec_log("Could not save, the recording does not parse: " .. parsed.errors[1])
        return false, parsed.errors[1]
    end
    if not env.writefile then return false, "executor has no writefile" end
    local final = unique_name(name)
    local ok, err = pcall(env.writefile, file_of(final), text)
    if not ok then return false, tostring(err) end
    rec.status = "Saved " .. final
    rec_log(("Saved %s.txt"):format(final))
    return true, final
end

-- captured: Network.Inventory["URE:OpenInventory"]:FireServer() with no arguments
-- Open Inventory presses the game's own HUD button by running its click handlers.
-- From the user's inventory_diff (lobby, 2026-12-18): the inventory is the React
-- window PlayerGui.ReactUniversalInventoryView, opened from the lobby HUD; the
-- left HUD buttons are book, store, party, quests, items, skills. "items" is the
-- inventory button: click_probe (user, 2026-12-18) shows a hand click on it, and it
-- holds a frame named "SpotLight:Inventory". It has no Activated / MouseButton1Click
-- handlers, so the game reacts to raw input on it (or on a child).
-- URE:OpenInventory had 0 client listeners there, so firing it does nothing, and
-- sending it to the server opened nothing either.
local INVENTORY_BUTTONS = {
    "ReactLobbyHud.Frame.leftElements.buttons.items",   -- lobby
}

local function from_playergui(path)
    local lp = Players.LocalPlayer
    local node = lp and lp:FindFirstChildOfClass("PlayerGui")
    for seg in tostring(path):gmatch("[^%.]+") do
        if not node then return nil end
        node = node:FindFirstChild(seg)
    end
    return node
end

-- the inventory window's frame; visible once the inventory is open (inventory_diff)
local INVENTORY_OPEN_FLAG = "ReactUniversalInventoryView.Holder"

local function inventory_open()
    local f = from_playergui(INVENTORY_OPEN_FLAG)
    local ok, v = pcall(function() return f and f.Visible end)
    return ok and v == true
end

local function wait_inventory_open(seconds)
    local deadline = os.clock() + seconds
    repeat
        if inventory_open() then return true end
        task.wait(0.1)
    until os.clock() > deadline
    return inventory_open()
end

-- a stand-in for the InputObject a real left click hands to InputBegan / InputEnded
local function fake_click_input(state, at)
    return {
        UserInputType = Enum.UserInputType.MouseButton1,
        UserInputState = state,
        KeyCode = Enum.KeyCode.Unknown,
        Position = at,
        Delta = Vector3.new(0, 0, 0),
    }
end

-- 1) run the button's own handlers (and those of the gui objects inside it), in the
-- order a click raises them. Returns how many ran and a per-signal count for the log.
local CLICK_SIGNALS = { "MouseEnter", "InputBegan", "MouseButton1Down", "InputEnded",
                        "MouseButton1Up", "MouseButton1Click", "Activated" }
local function fire_handlers(btn)
    local getconnections = lookup("getconnections")
    if type(getconnections) ~= "function" then return 0, "no getconnections" end
    local targets = { btn }
    pcall(function()
        for _, d in ipairs(btn:GetDescendants()) do
            if d:IsA("GuiObject") then targets[#targets + 1] = d end
        end
    end)
    local at = Vector3.new(0, 0, 0)
    pcall(function()
        at = Vector3.new(btn.AbsolutePosition.X + btn.AbsoluteSize.X / 2, btn.AbsolutePosition.Y + btn.AbsoluteSize.Y / 2, 0)
    end)
    local fired, seen = 0, {}
    for _, sig_name in ipairs(CLICK_SIGNALS) do
        for _, t in ipairs(targets) do
            local s_ok, sig = pcall(function() return t[sig_name] end)
            if s_ok and sig then
                local c_ok, conns = pcall(getconnections, sig)
                if c_ok and type(conns) == "table" and #conns > 0 then
                    seen[sig_name] = (seen[sig_name] or 0) + #conns
                    local arg
                    pcall(function()
                        if sig_name == "InputBegan" then arg = fake_click_input(Enum.UserInputState.Begin, at)
                        elseif sig_name == "InputEnded" then arg = fake_click_input(Enum.UserInputState.End, at) end
                    end)
                    for _, c in ipairs(conns) do
                        if pcall(function()
                            if c.Fire then c:Fire(arg) elseif c.Function then c.Function(arg) end
                        end) then fired = fired + 1 end
                    end
                end
            end
        end
    end
    local parts = {}
    for _, sig_name in ipairs(CLICK_SIGNALS) do
        if seen[sig_name] then parts[#parts + 1] = ("%s %d"):format(sig_name, seen[sig_name]) end
    end
    return fired, #parts > 0 and table.concat(parts, ", ") or "no handlers on any signal"
end

-- our own window, hidden for the moment of a virtual click so it cannot catch it
local function our_screen_gui()
    local found
    local gethui = lookup("gethui")
    if type(gethui) == "function" then
        local ok, root = pcall(gethui)
        if ok and root then found = root:FindFirstChild("nosleep_gg") end
    end
    if not found then pcall(function() found = game:GetService("CoreGui"):FindFirstChild("nosleep_gg") end) end
    return found
end

-- ---------------------------------------------------------------------------
-- Loading screen: an intro card shown in the middle
-- of the screen while the menu is built. Black card with a thin white outline, the
-- Cindral logo fades and grows in with a soft glow behind it, a thin outlined bar
-- fills step by step, then everything fades out. The game stays visible around it.
-- The menu is kept hidden while it plays and shown once it has faded out. Lasts at least LOADING.min_time seconds.
-- ---------------------------------------------------------------------------
-- card size and corner match the PlunderUI window (WINDOW_W/H 660x470, corner 10),
-- so the card covers exactly where the menu appears
-- pure: how much smaller the menu (660 x 470) is drawn on this screen. Phones: 82 % of the
-- screen's height at most (screenshot 2026-12-26: a phone about 406 high cut it off).
-- Computers: as designed, unless it would not fit
function misc.menu_scale_for(w, h, touch)
    if not w or not h or w < 100 or h < 100 then return 1 end
    local part = touch and 0.82 or 0.96
    return math.clamp(math.min(h * part / 600, w * part / 860), 0.5, 1)
end

function misc.menu_scale()
    local ok, scale = pcall(function()
        local size = workspace.CurrentCamera.ViewportSize
        local uis = game:GetService("UserInputService")
        return misc.menu_scale_for(size.X, size.Y, uis.TouchEnabled and not uis.KeyboardEnabled)
    end)
    return ok and scale or 1
end

local LOADING = { min_time = 4.0, fade = 0.45, step_time = 0.7, w = 860, h = 600, corner = 14, logo_scale = 1.6 }

function misc.splash_open()
    local ts_ok, TweenService = pcall(function() return game:GetService("TweenService") end)
    if not ts_ok or not TweenService then return nil end
    local handle = { gui = nil, started = os.clock(), done = false }
    local parent
    local gethui = lookup("gethui")
    if type(gethui) == "function" then
        local ok, root = pcall(gethui)
        if ok and root then parent = root end
    end
    if not parent then pcall(function() parent = game:GetService("CoreGui") end) end
    if not parent then
        local lp = Players.LocalPlayer
        parent = lp and lp:FindFirstChildOfClass("PlayerGui")
    end
    if not parent then return nil end
    local old = parent:FindFirstChild("nosleepLoading")
    if old then old:Destroy() end

    local function tween(obj, t, props, style)
        local tw = TweenService:Create(obj, TweenInfo.new(t, style or Enum.EasingStyle.Quint, Enum.EasingDirection.Out), props)
        tw:Play()
        return tw
    end

    local ok = pcall(function()
        local sg = Instance.new("ScreenGui")
        sg.Name = "nosleepLoading"
        sg.IgnoreGuiInset = true
        sg.ResetOnSpawn = false
        sg.DisplayOrder = 10000
        sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

        local bg = Instance.new("Frame")
        bg.Name = "Card"
        bg.AnchorPoint = Vector2.new(0.5, 0.5)
        bg.Position = UDim2.fromScale(0.5, 0.5)
        bg.Size = UDim2.fromOffset(LOADING.w, LOADING.h)
        bg.BackgroundColor3 = Color3.fromRGB(10, 11, 18)
        bg.BorderSizePixel = 0
        bg.BackgroundTransparency = 1
        bg.Parent = sg
        local corner = Instance.new("UICorner")
        corner.CornerRadius = UDim.new(0, LOADING.corner)
        corner.Parent = bg
        local edge = Instance.new("UIStroke")
        edge.Color = Color3.fromRGB(58, 76, 127)
        edge.Thickness = 1
        edge.Transparency = 1
        edge.Parent = bg
        local scale = Instance.new("UIScale")
        local fit = misc.menu_scale()      -- the same size as the menu
        scale.Scale = 0.94 * fit
        scale.Parent = bg

        local center = Instance.new("Frame")
        center.Name = "Center"
        center.AnchorPoint = Vector2.new(0.5, 0.5)
        center.Position = UDim2.fromScale(0.5, 0.5)
        center.Size = UDim2.fromOffset(LOADING.w - 40, 360)
        center.BackgroundTransparency = 1
        center.Parent = bg

        local glow = nil
        local logo = Instance.new("TextLabel")
        logo.Text = "nosleep.gg"
        logo.Font = Enum.Font.GothamBlack
        logo.TextSize = 64
        logo.TextColor3 = Color3.fromRGB(235, 239, 255)
        logo.TextTransparency = 1
        logo.Size = UDim2.fromOffset(600, 132)
        logo.Name = "Logo"
        logo.AnchorPoint = Vector2.new(0.5, 0.5)
        logo.Position = UDim2.new(0.5, 0, 0, 110)
        logo.BackgroundTransparency = 1
        logo.Parent = center

        local sub = Instance.new("TextLabel")
        sub.Name = "Subtitle"
        sub.AnchorPoint = Vector2.new(0.5, 0)
        sub.Position = UDim2.new(0.5, 0, 0, 228)
        sub.Size = UDim2.fromOffset(LOADING.w - 40, 20)
        sub.BackgroundTransparency = 1
        sub.Font = Enum.Font.GothamMedium
        sub.TextSize = 15
        sub.TextColor3 = Color3.fromRGB(160, 160, 166)
        sub.TextTransparency = 1
        sub.Text = "TOWER DEFENSE SIMULATOR"
        sub.Parent = center

        local track = Instance.new("Frame")
        track.Name = "Bar"
        track.AnchorPoint = Vector2.new(0.5, 0)
        track.Position = UDim2.new(0.5, 0, 0, 282)
        track.Size = UDim2.fromOffset(420, 8)
        track.BackgroundColor3 = Color3.fromRGB(29, 32, 48)
        track.BackgroundTransparency = 1
        track.BorderSizePixel = 0
        track.Parent = center
        local stroke = Instance.new("UIStroke")
        stroke.Color = Color3.fromRGB(58, 76, 127)
        stroke.Thickness = 1
        stroke.Transparency = 1
        stroke.Parent = track

        local fill = Instance.new("Frame")
        fill.Name = "Fill"
        fill.Position = UDim2.fromOffset(1, 1)
        fill.Size = UDim2.new(0, 0, 1, -2)
        fill.BackgroundColor3 = Color3.fromRGB(88, 125, 255)
        fill.BorderSizePixel = 0
        fill.Parent = track

        local status = Instance.new("TextLabel")
        status.Name = "Status"
        status.AnchorPoint = Vector2.new(0.5, 0)
        status.Position = UDim2.new(0.5, 0, 0, 302)
        status.Size = UDim2.fromOffset(420, 18)
        status.TextXAlignment = Enum.TextXAlignment.Left
        status.BackgroundTransparency = 1
        status.Font = Enum.Font.Gotham
        status.TextSize = 14
        status.TextColor3 = Color3.fromRGB(120, 120, 126)
        status.TextTransparency = 1
        status.Text = "Starting..."
        status.Parent = center

        local percent = Instance.new("TextLabel")
        percent.Name = "Percent"
        percent.AnchorPoint = Vector2.new(0.5, 0)
        percent.Position = UDim2.new(0.5, 0, 0, 302)
        percent.Size = UDim2.fromOffset(420, 18)
        percent.BackgroundTransparency = 1
        percent.TextXAlignment = Enum.TextXAlignment.Right
        percent.Font = Enum.Font.GothamBold
        percent.TextSize = 14
        percent.TextColor3 = Color3.fromRGB(255, 255, 255)
        percent.TextTransparency = 1
        percent.Text = "0%"
        percent.Parent = center

        -- one value drives both the bar and the percentage, so they always agree
        local progress = Instance.new("NumberValue")
        progress.Name = "Progress"
        progress.Value = 0
        progress.Parent = sg
        progress.Changed:Connect(function(v)
            v = math.clamp(v, 0, 1)
            fill.Size = UDim2.new(v, v > 0 and -2 or 0, 1, -2)
            percent.Text = ("%d%%"):format(math.floor(v * 100 + 0.5))
        end)

        sg.Parent = parent
        handle.gui, handle.bg, handle.logo, handle.glow = sg, bg, logo, glow
        handle.sub, handle.stroke, handle.fill, handle.status = sub, stroke, fill, status
        handle.percent, handle.progress = percent, progress
        handle.tween = tween

        -- intro: the card pops in, then the logo grows in, then the text and the bar
        tween(bg, 0.35, { BackgroundTransparency = 0 })
        tween(edge, 0.35, { Transparency = 0.6 })
        tween(scale, 0.45, { Scale = misc.menu_scale() }, Enum.EasingStyle.Back)
        task.delay(0.15, function()
            if handle.done then return end
            local full = UDim2.fromOffset(ICON_SIZE.w * LOADING.logo_scale, ICON_SIZE.h * LOADING.logo_scale)
            if logo:IsA("ImageLabel") then
                tween(logo, 0.9, { ImageTransparency = 0, Size = full }, Enum.EasingStyle.Back)
            else
                tween(logo, 0.9, { TextTransparency = 0, Size = full }, Enum.EasingStyle.Back)
            end
        end)
        task.delay(0.6, function()
            if handle.done then return end
            tween(sub, 0.5, { TextTransparency = 0 })
            tween(stroke, 0.5, { Transparency = 0.45 })
            tween(status, 0.5, { TextTransparency = 0 })
            tween(percent, 0.5, { TextTransparency = 0 })
        end)
        -- the glow breathes until the screen closes
        if glow then
            task.spawn(function()
                task.wait(0.8)
                local up = true
                while not handle.done and glow.Parent do
                    tween(glow, 0.9, { ImageTransparency = up and 0.82 or 0.95 }, Enum.EasingStyle.Sine)
                    up = not up
                    task.wait(0.9)
                end
            end)
        end
    end)
    if not ok or not handle.gui then return nil end
    return handle
end

-- moves the bar to `frac` (0..1) and shows `text` under it
function misc.splash_step(handle, frac, text)
    if not handle or handle.done or not handle.gui then return end
    frac = math.clamp(tonumber(frac) or 0, 0, 1)
    pcall(function()
        if frac > handle.progress.Value then
            handle.tween(handle.progress, LOADING.step_time, { Value = frac }, Enum.EasingStyle.Sine)
        end
        if text then handle.status.Text = text end
    end)
end

-- fills the bar, waits out the minimum time, fades out and removes the screen,
-- then calls on_done (used to show the menu only once the intro is over)
function misc.splash_close(handle, on_done)
    if not handle or handle.done or not handle.gui then
        if on_done then pcall(on_done) end
        return
    end
    task.spawn(function()
        local left = LOADING.min_time - (os.clock() - handle.started)
        local fill_time = math.max(left - 0.5, LOADING.step_time)
        pcall(function()
            handle.status.Text = "Starting features..."
            handle.tween(handle.progress, fill_time, { Value = 1 }, Enum.EasingStyle.Sine)
        end)
        task.wait(fill_time)
        pcall(function() handle.status.Text = "Ready" end)
        task.wait(0.5)
        handle.done = true
        pcall(function()
            local t = LOADING.fade
            for _, d in ipairs(handle.gui:GetDescendants()) do
                if d:IsA("ImageLabel") then
                    handle.tween(d, t, { ImageTransparency = 1 })
                elseif d:IsA("TextLabel") then
                    handle.tween(d, t, { TextTransparency = 1 })
                elseif d:IsA("UIStroke") then
                    handle.tween(d, t, { Transparency = 1 })
                end
                if d:IsA("GuiObject") and d.BackgroundTransparency < 1 then
                    handle.tween(d, t, { BackgroundTransparency = 1 })
                end
            end
            handle.tween(handle.bg, t, { BackgroundTransparency = 1 })
        end)
        task.wait(LOADING.fade + 0.05)
        pcall(function() handle.gui:Destroy() end)
        handle.gui = nil
        if on_done then pcall(on_done) end
    end)
end

-- ---------------------------------------------------------------------------
-- Black Screen (Misc tab): stops 3D rendering (the real GPU saving) and covers the
-- screen in black. The cover sits just under our own window (DisplayOrder 9999),
-- so the menu stays usable. Off puts rendering back and removes the cover.
-- ---------------------------------------------------------------------------
local black = { on = false, gui = nil }

function misc.set_black_screen(on)
    on = on and true or false
    if on == black.on then return end
    black.on = on
    pcall(function() game:GetService("RunService"):Set3dRenderingEnabled(not on) end)
    if on then
        local parent
        local own = our_screen_gui()
        if own then parent = own.Parent end
        if not parent then
            local lp = Players.LocalPlayer
            parent = lp and lp:FindFirstChildOfClass("PlayerGui")
        end
        local ok, g = pcall(function()
            local sg = Instance.new("ScreenGui")
            sg.Name = "CindralBlack"
            sg.IgnoreGuiInset = true
            sg.ResetOnSpawn = false
            sg.DisplayOrder = 9998
            local f = Instance.new("Frame")
            f.Size = UDim2.fromScale(1, 1)
            f.BackgroundColor3 = Color3.new(0, 0, 0)
            f.BorderSizePixel = 0
            f.Parent = sg
            local t = Instance.new("TextLabel")
            t.BackgroundTransparency = 1
            t.AnchorPoint = Vector2.new(0.5, 0.5)
            t.Position = UDim2.fromScale(0.5, 0.5)
            t.Size = UDim2.fromOffset(420, 24)
            t.Font = Enum.Font.GothamMedium
            t.TextSize = 14
            t.TextColor3 = Color3.fromRGB(110, 110, 110)
            t.Text = "Black Screen is on - turn it off in Misc > Performance"
            t.Parent = f
            sg.Parent = parent
            return sg
        end)
        if ok then black.gui = g end
        say("black screen on")
    else
        if black.gui then pcall(function() black.gui:Destroy() end) end
        black.gui = nil
        say("black screen off")
    end
end

-- 2) a real click at the button's centre through VirtualInputManager
local function virtual_click(btn)
    local vim
    pcall(function() vim = game:GetService("VirtualInputManager") end)
    if not vim then return false, "no VirtualInputManager" end
    local ok, x, y = pcall(function()
        local inset = game:GetService("GuiService"):GetGuiInset()
        local p, sz = btn.AbsolutePosition, btn.AbsoluteSize
        return p.X + sz.X / 2 + inset.X, p.Y + sz.Y / 2 + inset.Y
    end)
    if not ok then return false, "button position unreadable" end
    local own = our_screen_gui()
    local was = own and own.Enabled
    if own then pcall(function() own.Enabled = false end) end
    -- move onto it first (hover), then press and release like a hand click
    local c_ok, err = pcall(function()
        pcall(function() vim:SendMouseMoveEvent(x, y, game) end)
        task.wait(0.1)
        vim:SendMouseButtonEvent(x, y, 0, true, game, 0)
        task.wait(0.1)
        vim:SendMouseButtonEvent(x, y, 0, false, game, 0)
    end)
    task.wait(0.05)
    if own then pcall(function() own.Enabled = was end) end
    if not c_ok then return false, "virtual click failed: " .. tostring(err) end
    return true
end

-- Back to lobby on the end-of-match screen: found by its text, since the remote call
-- behind it has not been captured. Odd tries fire the button's own handlers, even
-- tries click it for real.
local function button_text(btn)
    local parts = {}
    pcall(function() if btn:IsA("TextButton") then parts[#parts + 1] = btn.Text end end)
    pcall(function()
        for _, d in ipairs(btn:GetDescendants()) do
            if d:IsA("TextLabel") or d:IsA("TextButton") then parts[#parts + 1] = d.Text end
        end
    end)
    return table.concat(parts, " "):lower()
end
misc.button_text = button_text   -- for code above this point

-- the Return To Lobby button at its known path, only while it is on screen
function misc.exact_lobby_button()
    local lp = Players.LocalPlayer
    local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
    local exact = pg
    for seg in tostring(config.progress.lobby_button or ""):gmatch("[^%.]+") do
        exact = exact and exact:FindFirstChild(seg)
    end
    if exact and exact ~= pg and exact:IsA("GuiButton") and gui_shown(exact) then return exact end
    return nil
end

function misc.find_lobby_button()
    local lp = Players.LocalPlayer
    local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
    local exact = misc.exact_lobby_button()
    if exact then return exact end
    local root = end_screen_labels()[1] or pg
    if not root then return nil end
    local own = our_screen_gui()
    local found
    pcall(function()
        for _, d in ipairs(root:GetDescendants()) do
            if d:IsA("GuiButton") and not (own and d:IsDescendantOf(own)) and gui_shown(d) then
                if button_text(d):find("lobby", 1, true) then found = d break end
            end
        end
    end)
    return found
end

function misc.press_back_to_lobby(try)
    local btn = misc.find_lobby_button()
    if not btn then return false, "no Back to lobby button on screen yet" end
    if try % 2 == 1 then
        local fired, found = fire_handlers(btn)
        if fired > 0 then return true, ("pressed Back to lobby (%s)"):format(tostring(found)) end
    end
    local ok, why = virtual_click(btn)
    if ok then return true, "clicked Back to lobby" end
    return false, why
end

local function open_inventory()
    if inventory_open() then return true, "inventory already open" end
    local notes = {}
    for _, path in ipairs(INVENTORY_BUTTONS) do
        local btn = from_playergui(path)
        if btn then
            local fired, found = fire_handlers(btn)
            if fired > 0 and wait_inventory_open(1.5) then
                return true, ("inventory opened (%s: %s)"):format(btn.Name, found)
            end
            local v_ok, why = virtual_click(btn)
            if v_ok and wait_inventory_open(3) then
                return true, ("inventory opened (clicked %s)"):format(btn.Name)
            end
            notes[#notes + 1] = ("%s: %s [handlers: %s]"):format(btn.Name,
                v_ok and "clicked but the inventory did not open" or why, found)
        end
    end
    if #notes == 0 then
        return false, "no inventory button on screen here (lobby button only so far)"
    end
    return false, table.concat(notes, "; ")
end

-- ---------------------------------------------------------------------------
-- UI: one tab, laid out like the Auto Strategy page the user shared
-- ---------------------------------------------------------------------------
local FILE_ACTIONS = { "None", "Delete", "Rename", "Export" }

local function refresh_files()
    if ui.file then pcall(function() ui.file:Refresh(list_strategies(), true) end) end
end

-- File Action only chooses which row shows under it; the row's button does the work
local function show_action_row(action)
    if ui.act_rename then ui.act_rename:SetVisible(action == "Rename") end
    if ui.act_delete then ui.act_delete:SetVisible(action == "Delete") end
    if ui.act_export then ui.act_export:SetVisible(action == "Export") end
    state.pending_delete = nil
    if ui.act_delete then ui.act_delete:SetButton("Delete") end
end

-- a notification card (bottom-right) through the UI library, once the window is built
function ui.notify(title, text)
    if ui.lib and ui.lib.MakeNotification then
        pcall(function() ui.lib:MakeNotification({ Name = title, Content = text, Time = 4 }) end)
    end
end

local function selected_or_say()
    if not state.selected then say("pick a strategy file first") end
    return state.selected
end

local function do_rename(new_name)
    local name = selected_or_say()
    if not name then return end
    new_name = tostring(new_name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if new_name == "" then say("type the new name first") return end
    local text, err = read_strategy(name)
    if not text then say(err) return end
    local final = unique_name(new_name)
    local ok, werr = pcall(env.writefile, file_of(final), text)
    if not ok then say("rename failed: " .. tostring(werr)) return end
    delete_strategy(name)
    if run.active and run.name == name then run.name = final end
    state.selected = final
    save_settings()
    refresh_files()
    if ui.file then ui.file:Set(final, true) end
    if ui.act_rename then ui.act_rename:Set("", true) end
    say(("renamed %s to %s"):format(name, final))
    ui.notify("Strategy Renamed", ("%s is now %s"):format(name, final))
end

-- cannot be undone: the button turns into Confirm, a second press within 6 s deletes
local function do_delete()
    local name = selected_or_say()
    if not name then return end
    if state.pending_delete == name and os.clock() - state.pending_at < 6 then
        state.pending_delete = nil
        ui.act_delete:SetButton("Delete")
        if run.active and run.name == name then stop_run("Idle") end
        local ok, err = delete_strategy(name)
        say(ok and ("deleted " .. name .. ".txt") or ("delete failed: " .. tostring(err)))
        ui.notify(ok and "Strategy Deleted" or "Delete Failed",
            ok and (name .. ".txt was removed") or tostring(err))
        if ok then
            state.selected = nil
            save_settings()
            refresh_files()
        end
    else
        state.pending_delete, state.pending_at = name, os.clock()
        ui.act_delete:SetButton("Confirm")
        say(("press Confirm within 6 seconds to delete %s.txt - this cannot be undone"):format(name))
        task.delay(6, function()
            if state.pending_delete == name and os.clock() - state.pending_at >= 6 then
                state.pending_delete = nil
                if ui.act_delete then ui.act_delete:SetButton("Delete") end
            end
        end)
    end
end

local function do_export()
    local name = selected_or_say()
    if not name then return end
    local text, err = read_strategy(name)
    if not text then say(err) return end
    if not env.setclipboard then say("executor has no setclipboard") return end
    -- exported in the current format; a file that does not parse goes out as it is
    local tidy = tidy_strategy(text)
    if tidy then text = tidy end
    pcall(env.setclipboard, text)
    say(("copied %s to the clipboard (%d characters)"):format(name, #text))
    ui.notify("Strategy Exported", name .. " was copied to your clipboard")
end

local function build_ui(UI)
    local window = UI:MakeWindow({
        Name = "nosleep.gg", GuiName = "nosleep_gg", Badge = "TDS",
        BadgeColors = { text = Color3.fromRGB(160, 181, 255), fill = Color3.fromRGB(27, 35, 63), outline = Color3.fromRGB(58, 76, 127) },
    })
    ui.window = window
    ui.lib = UI

    -- ---- Profile ----
    local ptab = window:MakeTab({ Name = "Profile" })
    local prof = ptab:AddSection({ Name = "Profile" })
    ui.profile_status = prof:AddLabel("\u{25CF} Idle")
    local lp = Players.LocalPlayer
    local WHITE = UI.Theme.text   -- the library's white, for outlines and text
    local INK = UI.Theme.ink       -- dark text on the white button
    ui.profile_header = prof:AddProfileHeader({ UserId = lp and lp.UserId, Name = lp and lp.DisplayName or "?", Handle = lp and lp.Name })
    ui.profile_filled = lp ~= nil
    local server_ok, private_id, owner_id = pcall(function()
        return game.PrivateServerId, game.PrivateServerOwnerId
    end)
    local server_label = "Server: unknown"
    if server_ok and type(private_id) == "string" and type(owner_id) == "number" then
        if private_id == "" then
            server_label = "Server: public"
        elseif owner_id == 0 then
            server_label = "Server: reserved server"
        elseif lp and owner_id == lp.UserId then
            server_label = "Server: your private server"
        else
            server_label = "Server: another player's private server"
        end
    end
    prof:AddLabel(server_label)
    ui.profile = {
        wins   = prof:AddStat({ Name = "Wins", Icon = load_stat_icon("wins") }),
        losses = prof:AddStat({ Name = "Losses", Icon = load_stat_icon("losses") }),
        ratio  = prof:AddStat({ Name = "Win Ratio", Icon = load_stat_icon("ratio") }),
        level  = prof:AddStat({ Name = "Level", Icon = load_stat_icon("level") }),
        coins  = prof:AddStat({ Name = "Coins", Icon = load_stat_icon("coins") }),
        gems   = prof:AddStat({ Name = "Gems", Icon = load_stat_icon("gems") }),
    }
    if #config.profile.groups > 0 then
        local groups = ptab:AddSection({ Name = "Socials" })
        for _, g in ipairs(config.profile.groups) do
            groups:AddLinkCard({
                Title = g.title or "Link", Subtitle = g.link or "", Button = g.button or "Copy Link", Color = WHITE, TextColor = INK,
                Icon = g.icon and load_stat_icon(g.icon) or nil,
                Callback = function()
                    if env.setclipboard and g.link then
                        pcall(env.setclipboard, g.link)
                        say("copied " .. tostring(g.title or g.link))
                        ui.notify("Link Copied", tostring(g.title or "Link") .. " link copied to your clipboard")
                    else
                        say("no clipboard on this executor")
                    end
                end,
            })
        end
    end

    local feats = ptab:AddSection({ Name = "Features" })
    for _, f in ipairs({
        { "Auto Progression", "Farms coins, then gems, and buys towers for you." },
        { "Auto", "Skips waves, readies up and uses tower abilities for you." },
        { "Events", "Plays Pizza Party and Badlands for you." },
        { "Auto coin/gem", "Farms coins on Easy or Molten, or gems on Hardcore, match after match." },
        { "Tower XP", "Levels up the towers you pick." },
        { "Auto Strategy", "Plays any saved strategy from start to finish." },
        { "Strategy Recorder", "Records your match so Cindral can play it again." },
    }) do
        feats:AddInfoCard({ Title = f[1], Text = f[2] })
    end

    -- ---- Auto Progression ----
    local atab = window:MakeTab({ Name = "Auto Progression" })
    -- Auto Progress and Auto Max share one engine: state.progress_max says which one it is.
    -- The refresh keeps both switches right (see progress_toggle / max_toggle there)
    local function start_progress(v, max)
        if not v and state.progress_max ~= max then return end
        state.progress_on, state.progress_max = v, max
        if v then misc.earn_reset() end      -- Total earned counts from here
        if v and state.enabled then set_enabled(false) end   -- one autopilot at a time
        if v and state.arcade_on then
            state.arcade_on = false
            if ui.arcade_toggle then ui.arcade_toggle:Set(false, true) end
        end
        if v and state.xp_on then
            state.xp_on = false
            if ui.xp_toggle then ui.xp_toggle:Set(false, true) end
        end
        if v and state.cur_on then
            state.cur_on = false
            if ui.cur_toggle then ui.cur_toggle:Set(false, true) end
        end
        if v and misc.progress_mode_now() == "None" then
            misc.progress.status = max and "Pick an Auto Max option first" or "Pick an Auto Progress Mode first"
        end
        save_settings()
        if v then queue_self() end
    end
    state.progress_max = state.progress_max == true


    -- [premium] the build leaves this part out of Standard
    if config.premium then
        local mx = atab:AddSection({ Name = "Premium Version" })
        ui.max_status = mx:AddLabel("\u{25CF} Idle")
        ui.max_options = mx:AddDropdown({
            Name = "Auto Max Options", Options = config.progress.max_names,
            Default = state.max_mode or "None",
            Description = "Choose what Auto Max should complete.",
            Callback = function(v)
                state.max_mode = v
                if not state.progress_on then state.progress_max = true end
                save_settings()
            end,
        })
        ui.max_toggle = mx:AddToggle({
            Name = "Start Auto Max Account", Default = state.progress_on == true and state.progress_max,
            Description = "Automatically progresses and maxes your account.",
            Callback = function(v) start_progress(v, true) end,
        })
    end
    -- [/premium]

    -- [premium-order] Tower Order is only in Premium
    local order = atab:AddSection({ Name = "Tower Order" })
    ui.order_pick = order:AddMultiSelect({
        Name = "Towers to Buy", Description = "Tap towers in the order to buy them. Not picked = skipped.",
        Placeholder = "All (default order)", SearchText = "Search towers...",
        EmptyText = "Loading towers...", Ordered = true, MaxVisible = 7,
        Callback = function(ids)
            state.buy_order = ids
            save_settings()
        end,
    })
    task.spawn(function()
        for _ = 1, 60 do
            local ok, items = pcall(misc.order_items)
            if ok and items then
                -- the saved picks go in first: a list without them would drop them
                local saved = {}
                for i, name in ipairs(state.buy_order or {}) do saved[i] = name end
                ui.order_pick:SetItems(items)
                ui.order_pick:SetSelected(saved, true)
                return
            end
            task.wait(1)
        end
    end)

    -- [/premium-order]

    local road = atab:AddSection({ Name = "Next Towers" })
    misc.road.widget = road:AddRoadmap({ Max = 5 })
    misc.start_road(misc.road.widget)

    -- ---- Auto ----
    local autotab = window:MakeTab({ Name = "Auto" })
    local au = autotab:AddSection({ Name = "Auto" })
    au:AddToggle({
        Name = "Auto Ready", Default = state.auto_ready == true,
        Description = "Presses Ready when a match starts, before wave 1.",
        Callback = function(v)
            state.auto_ready = v
            save_settings()
        end,
    })
    au:AddToggle({
        Name = "Auto Skip", Default = state.auto_skip == true,
        Description = "Votes to skip every wave, even while farming.",
        Callback = function(v)
            state.auto_skip = v
            save_settings()
        end,
    })
    au:AddToggle({
        Name = "Auto Gatling", Default = state.auto_gatling == true,
        Description = "Needs a Gatling Gun. Starts by itself; rejoin to stop it.",
        Callback = function(v)
            state.auto_gatling = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Enable TimeScale", Default = state.timescale == true,
        Description = "Uses a Timescale Ticket each match for 2x speed.",
        Callback = function(v)
            state.timescale = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Auto DJ", Default = state.auto_dj == true,
        Description = "Uses Drop The Beat on your DJ Booths when it's ready.",
        Callback = function(v)
            state.auto_dj = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Auto Mercenary", Default = state.auto_mercenary == true,
        Description = "Air-Drops near the enemy spawn each time it's ready.",
        Callback = function(v)
            state.auto_mercenary = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Auto Chain Commander", Default = state.auto_chain == true,
        Description = "Takes turns with Call Of Arms so the buff never drops.",
        Callback = function(v)
            state.auto_chain = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Auto Support Caravan", Default = state.auto_caravan == true,
        Description = "Sends Support Caravan from level 4 Commanders.",
        Callback = function(v)
            state.auto_caravan = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Auto Necromancer", Default = state.auto_necro == true,
        Description = "Uses Raise The Dead once the graves are full.",
        Callback = function(v)
            state.auto_necro = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Auto Skip Dialogue", Default = state.auto_dialogue ~= false,
        Description = "Skips story dialogue as soon as the skip button shows.",
        Callback = function(v)
            state.auto_dialogue = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Auto Unfreeze", Default = state.auto_unfreeze ~= false,
        Description = "Taps you free when the Christmas Incident boss freezes you.",
        Callback = function(v)
            state.auto_unfreeze = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Auto Relight Campfire", Default = state.auto_relight == true,
        Description = "Refills your Campfires when the fuel runs out.",
        Callback = function(v)
            state.auto_relight = v
            save_settings()
        end,
    })

    au:AddToggle({
        Name = "Auto Bliss of Finality", Default = state.auto_bliss == true,
        Description = "Uses Bliss of Finality on your Mecha Bases when ready.",
        Callback = function(v)
            state.auto_bliss = v
            save_settings()
        end,
    })
    au:AddTextbox({
        Name = "Bliss of Finality Start Wave", Placeholder = "Blank = any wave",
        Description = "Waits for this wave before using it.",
        Default = state.bliss_wave and tostring(state.bliss_wave) or nil,
        Callback = function(text)
            local clean = tostring(text or ""):gsub("%s", "")
            local n = tonumber(clean)
            state.bliss_wave = (n and n >= 1) and math.floor(n) or nil
            save_settings()
            if clean ~= "" and not state.bliss_wave then say("start wave must be a number like 10, or blank") end
        end,
    })

    au:AddToggle({
        Name = "Auto Emergency Order", Default = state.auto_emergency == true,
        Description = "Fires Emergency Order near the end of the path.",
        Callback = function(v)
            state.auto_emergency = v
            save_settings()
        end,
    })

    local sellsec = autotab:AddSection({ Name = "Auto Sell Towers" })
    sellsec:AddDropdown({
        Name = "Towers to Sell", Options = { "Farms", "All Towers" },
        Default = state.sell_target or "Farms",
        Callback = function(v)
            state.sell_target = v
            save_settings()
        end,
    })
    ui.sell_wave = sellsec:AddTextbox({
        Name = "Wave to Sell", Placeholder = "Enter a wave number",
        Default = state.sell_wave and tostring(state.sell_wave) or nil,
        Callback = function(text)
            local n = tonumber((tostring(text or ""):gsub("%s", "")))
            state.sell_wave = (n and n >= 1) and math.floor(n) or nil
            save_settings()
            if text ~= "" and not state.sell_wave then say("wave to sell must be a number like 10") end
        end,
    })
    sellsec:AddToggle({
        Name = "Auto Sell Towers", Default = state.auto_sell == true,
        Description = "Sells the picked towers one time, when the set wave begins.",
        Callback = function(v)
            if v and ui.sell_wave then
                local n = tonumber((tostring(ui.sell_wave:Get() or ""):gsub("%s", "")))
                if n and n >= 1 then state.sell_wave = math.floor(n) end
            end
            state.auto_sell = v
            save_settings()
            if v and not state.sell_wave then say("auto sell: enter a wave number first") end
        end,
    })

    -- ---- Events ----
    local evtab = window:MakeTab({ Name = "Events" })
    local arc = evtab:AddSection({ Name = "Arcade" })
    ui.arcade_status = arc:AddLabel("\u{25CF} Idle")
    local arcade_labels = {}
    for _, m in ipairs(misc.ARCADE_MODES) do arcade_labels[#arcade_labels + 1] = m.label end
    local function show_requirements()
        if not ui.arcade_req then return end
        local _, strat, req = misc.arcade_mode_of(state.arcade_mode)
        local towers = req or (strat and misc.strategy_towers(strat))
        ui.arcade_req:SetDescription(towers
            or (state.arcade_mode and "No strategy for this mode yet." or "Pick a mode above."))
    end
    arc:AddDropdown({
        Name = "Arcade", Options = arcade_labels, Default = state.arcade_mode,
        Description = "Which Arcade mode to play.",
        Callback = function(v)
            state.arcade_mode = v
            save_settings()
            show_requirements()
        end,
    })
    -- created with a description so the text line exists; show_requirements fills it
    ui.arcade_req = arc:AddActionRow({ Name = "Requirements (Tower)", Description = "-", Buttons = {} })
    show_requirements()
    ui.arcade_toggle = arc:AddToggle({
        Name = "Auto Arcade", Default = state.arcade_on == true,
        Description = "Plays one match of the picked mode, then back to lobby.",
        Callback = function(v)
            state.arcade_on = v
            if v then
                -- one autopilot at a time
                if state.enabled then set_enabled(false) end
                if state.progress_on then
                    state.progress_on = false
                    if ui.progress_toggle then ui.progress_toggle:Set(false, true) end
                end
                if state.xp_on then
                    state.xp_on = false
                    if ui.xp_toggle then ui.xp_toggle:Set(false, true) end
                end
                if state.cur_on then
                    state.cur_on = false
                    if ui.cur_toggle then ui.cur_toggle:Set(false, true) end
                end
                misc.arcade.lobby_tried, misc.arcade.match_tried = false, false
                misc.arcade.returning, misc.arcade.tries = false, 0
                if not state.arcade_mode then say("pick an Arcade mode first") end
                queue_self()
            else
                if run.active and run.progress then stop_run("Idle") end
            end
            save_settings()
        end,
    })

    -- ---- Auto coin/gem ----
    local curtab = window:MakeTab({ Name = "Auto coin/gem" })
    local cur = curtab:AddSection({ Name = "Currency" })
    ui.cur_status = cur:AddLabel("\u{25CF} Idle")
    cur:AddDropdown({
        Name = "Currency", Options = { "Coins", "Premium Coins", "Gems" }, Default = state.cur_kind or "Gems",
        Description = "Select what to farm.",
        Callback = function(v)
            state.cur_kind = v
            save_settings()
            if ui.cur_req then
                local key = v == "Premium Coins" and "premium_coins" or (v == "Coins" and "coins" or "gems")
                pcall(function() ui.cur_req:SetDescription(misc.CURRENCY[key].required) end)
            end
            if ui.cur_limit then ui.cur_limit:Set((state.cur_limits or {})[v] or "", true) end
            -- switched while farming: the lobby starts over with the new pick
            if state.cur_on and phase() == "lobby" then
                if run.active and run.progress then stop_run("Idle") end
                misc.cur.lobby_tried, misc.cur.coin_retry_at = false, nil
            end
        end,
    })
    ui.cur_req = cur:AddActionRow({ Name = "Requirements (Tower)", Buttons = {},
        Description = misc.CURRENCY[state.cur_kind == "Premium Coins" and "premium_coins" or (state.cur_kind == "Coins" and "coins" or "gems")].required })
    ui.cur_limit = cur:AddTextbox({
        Name = "Amount to Farm", Placeholder = "No limit",
        Description = "Stops after earning this amount; leave blank for no limit.",
        Default = (state.cur_limits or {})[state.cur_kind] or "",
        Callback = function(value)
            local text = tostring(value):match("^%s*(.-)%s*$")
            local number = tonumber(text)
            state.cur_limits = state.cur_limits or {}
            if text == "" then
                state.cur_limits[state.cur_kind] = nil
            elseif number and number >= 1 and number < math.huge and number == math.floor(number) then
                state.cur_limits[state.cur_kind] = number
            else
                ui.cur_limit:Set(state.cur_limits[state.cur_kind] or "", true)
                misc.cur_say("enter a positive whole number, or leave the limit blank")
                return
            end
            save_settings()
            misc.enforce_currency_limit()
        end,
    })
    ui.cur_toggle = cur:AddToggle({
        Name = "Start Currency Farm", Default = state.cur_on == true,
        Description = "Farms the picked currency, match after match.",
        Callback = function(v)
            state.cur_on = v
            if v then misc.earn_reset() end      -- Total earned counts from here
            if v then
                if state.enabled then set_enabled(false) end
                for _, key in ipairs({ "progress_on", "arcade_on", "xp_on" }) do
                    if state[key] then
                        state[key] = false
                        local t = ({ progress_on = ui.progress_toggle, arcade_on = ui.arcade_toggle, xp_on = ui.xp_toggle })[key]
                        if t then pcall(function() t:Set(false, true) end) end
                    end
                end
                misc.cur.lobby_tried, misc.cur.match_tried, misc.cur.tries = false, false, 0
                misc.cur.coin_retry_at = nil
            else
                if run.active and run.progress then stop_run("Idle") end
                misc.cur_say("Idle")
            end
            save_settings()
            if v then say((queue_self():gsub("^teleports:", "Auto load:"))) end
        end,
    })

    -- ---- Tower XP ----
    local xptab = window:MakeTab({ Name = "Tower XP" })
    local xp = xptab:AddSection({ Name = "Tower XP Farm" })
    ui.xp_status = xp:AddLabel("\u{25CF} Idle")
    ui.xp_pick = xp:AddMultiSelect({
        Name = "Select Towers to Farm XP", Placeholder = "Select", SearchText = "Search towers...",
        Tabs = { "All", "Normal", "Evolved" }, MaxSelected = 2, MaxVisible = 6,
        EmptyText = "Loading towers...",
        Callback = function(ids)
            state.xp_towers = ids
            save_settings()
        end,
    })
    task.spawn(function()
        local ok, items = pcall(misc.xp_items)
        if ok and ui.xp_pick then
            ui.xp_pick:SetItems(items)
            ui.xp_pick:SetSelected(state.xp_towers or {}, true)
        end
    end)
    xp:AddActionRow({ Name = "Requirements (Tower)", Buttons = {},
        Description = misc.XP_FARM.required .. " + your picks" })
    ui.xp_toggle = xp:AddToggle({
        Name = "Start Auto Farm Tower XP", Default = state.xp_on == true,
        Description = "Plays Hardcore with your picked towers, over and over.",
        Callback = function(v)
            state.xp_on = v
            if v then misc.earn_reset() end      -- Total earned counts from here
            if v then
                -- one autopilot at a time
                if state.enabled then set_enabled(false) end
                if state.progress_on then
                    state.progress_on = false
                    if ui.progress_toggle then ui.progress_toggle:Set(false, true) end
                end
                if state.arcade_on then
                    state.arcade_on = false
                    if ui.arcade_toggle then ui.arcade_toggle:Set(false, true) end
                end
                if state.cur_on then
                    state.cur_on = false
                    if ui.cur_toggle then ui.cur_toggle:Set(false, true) end
                end
                misc.xp.lobby_tried, misc.xp.match_tried, misc.xp.tries = false, false, 0
                if #(state.xp_towers or {}) == 0 then say("tower xp: pick 1 or 2 towers to farm first") end
                queue_self()
            else
                if run.active and run.progress then stop_run("Idle") end
                misc.xp_say("Idle")
            end
            save_settings()
        end,
    })

    local tab = window:MakeTab({ Name = "Auto Strategy" })

    local main = tab:AddSection({ Name = "Auto Strategy" })
    ui.status = main:AddLabel("\u{25CF} Idle")
    ui.file = main:AddDropdown({
        Name = "Strategy File",
        Description = "Your saved strategies, kept in Workspace/" .. config.folder,
        Options = list_strategies(),
        Default = state.selected,
        Callback = function(v)
            state.selected = v
            save_settings()
        end,
    })
    ui.action = main:AddDropdown({
        Name = "File Action", Options = FILE_ACTIONS, Default = "None",
        Callback = show_action_row,
    })
    ui.act_rename = main:AddTextbox({
        Name = "New Strategy Name", Placeholder = "New name - press Enter",
        Callback = function(text, enter) if enter then do_rename(text) end end,
    })
    ui.act_delete = main:AddActionRow({
        Name = "Delete Selected Strategy", Description = "Removes this file for good. Press again to confirm.",
        Button = "Delete", Callback = do_delete,
    })
    ui.act_export = main:AddActionRow({ Name = "Export Strategy", Button = "Copy Strategy", Callback = do_export })
    show_action_row("None")
    ui.restart = main:AddToggle({
        Name = "Auto Strategy", Default = state.restart,
        Description = "Repeat your strategy.",
        Callback = function(v)
            state.restart = v
            save_settings()
        end,
    })
    ui.start_row = main:AddActionRow({
        Name = "Start Auto Strategy", Description = "Run your strategy.",
        Button = state.enabled and "Stop" or "Start",
        Callback = function()
            misc.own_from_end = not state.enabled and #end_screen_labels() > 0 or nil
            misc.own_restart_failed = nil
            set_enabled(not state.enabled)
            ui.start_row:SetButton(state.enabled and "Stop" or "Start")
        end,
    })

    local imp = tab:AddSection({ Name = "Import Strategy" })
    ui.code = imp:AddTextbox({
        Name = "Strategy Code", MultiLine = true, Height = 170,
        Placeholder = "Paste strategy here...",
    })
    ui.name = imp:AddTextbox({
        Name = "Strategy Name", Placeholder = "My Strategy",
        Description = "File name without the .txt extension.",
    })
    local save_row
    save_row = imp:AddActionRow({
        Name = "Save Strategy", Description = "Adds it to your strategy list right away.",
        Button = "Save", Callback = function()
        local name = ui.name:Get()
        local ok, info, parsed = save_strategy(ui.code:Get(), name ~= "" and name or "My Strategy")
        local function show(text)
            pcall(function() save_row:SetDescription(text) end)
        end
        if ok then
            say(("saved %s/%s.txt - %s"):format(config.folder, info, summarize(parsed)))
            if #parsed.errors > 0 then
                show(("Saved as %s.txt, but %d line%s can't run - %s"):format(info, #parsed.errors,
                    #parsed.errors == 1 and "" or "s", parsed.errors[1]))
            else
                show(("Saved as %s.txt"):format(info))
            end
            state.editing = nil
            state.selected = info
            save_settings()
            refresh_files()
            ui.file:Set(info, true)
            ui.code:Set("", true)
            ui.name:Set("", true)
        else
            say("not saved: " .. tostring(info))
            show("Not saved: " .. tostring(info))
        end
    end })

    -- ---- Strategy Recorder ----
    local rtab = window:MakeTab({ Name = "Strategy Recorder" })
    local r = rtab:AddSection({ Name = "Strategy Recorder" })
    r:AddLabel("Recorder needs hookmetamethod/getnamecallmethod. Solara does not support recording here. Potassium is an example of an executor to try.", true)
    ui.rec_status = r:AddLabel("\u{25CF} Idle")
    ui.rec_log = r:AddLog({ Name = "Recorder log", Height = 190, Mono = false, Default = "Press Record to start recording" })
    for _, line in ipairs(rec.lines) do ui.rec_log:Append(line) end
    ui.rec_name = r:AddTextbox({ Name = "Strategy name", Default = "Strat", Placeholder = "Strat" })
    local function stop_and_save()
        local text = ui.rec_name:Get()
        local ok, info = stop_recording(text ~= "" and text or "Strat")
        if ok then
            refresh_files()
            ui.rec_name:Set(info, true)
            say("recorded strategy saved as " .. info)
        end
        return ok, info
    end
    rec.on_auto_stop = stop_and_save
    ui.rec_button = r:AddActionRow({
        Name = "Recorder", Description = "Records actions in the match and saves them as a strategy.",
        Button = "Record", Callback = function()
            if rec.active then
                stop_and_save()
            else
                local ok, err = start_recording()
                if not ok then rec_log("Cannot record: " .. tostring(err)) end
            end
        end,
    })
    r:AddActionRow({
        Name = "Open Inventory", Description = "Pops up the tower inventory mid-recording.",
        Button = "Open", Callback = function()
            local ok, info = open_inventory()
            rec_log(ok and "Opened the inventory" or ("Could not open the inventory: " .. tostring(info)))
        end,
    })

    -- ---- Misc ----
    local mtab = window:MakeTab({ Name = "Misc" })
    local tc = mtab:AddSection({ Name = "Tower Controls" })
    ui.tower_pick = tc:AddMultiSelect({
        Name = "Select Towers", Placeholder = "Select towers", SearchText = "Search towers...",
        EmptyText = "No matching towers",
    })
    local function act(kind)
        local picked = ui.tower_pick:GetSelected()
        local ok, msg = tower_action(kind, picked)
        say(msg)
        if ui.tower_row then ui.tower_row:SetDescription(msg) end
        return ok
    end
    ui.tower_row = tc:AddActionRow({
        Name = "Selected Tower Actions", Description = "Pick towers above, then upgrade or sell them together.",
        Buttons = {
            { Text = "Upgrade", Callback = function() act("Upgrade") end },
            -- selling cannot be undone: the button turns into Confirm for 4 s
            { Text = "Sell", Callback = function()
                local n = #ui.tower_pick:GetSelected()
                if n == 0 then act("Sell") return end
                if state.sell_armed and os.clock() - state.sell_armed < 4 then
                    state.sell_armed = nil
                    ui.tower_row:SetButton("Sell", 2)
                    act("Sell")
                else
                    state.sell_armed = os.clock()
                    ui.tower_row:SetButton("Confirm", 2)
                    ui.tower_row:SetDescription(("Press Confirm to sell %d tower%s."):format(n, n == 1 and "" or "s"))
                    task.delay(4, function()
                        if state.sell_armed and os.clock() - state.sell_armed >= 4 then
                            state.sell_armed = nil
                            ui.tower_row:SetButton("Sell", 2)
                            ui.tower_row:SetDescription("Pick towers above, then upgrade or sell them together.")
                        end
                    end)
                end
            end },
        },
    })

    local perf = mtab:AddSection({ Name = "Performance" })
    perf:AddToggle({
        Name = "Anti-Lag", Default = state.anti_lag == true,
        Description = "Hides enemies, particles, blur and shadows in matches.",
        Callback = function(v)
            state.anti_lag = v
            misc.set_anti_lag(v)
            save_settings()
        end,
    })

    perf:AddToggle({
        Name = "Black Screen", Default = state.black_screen == true,
        Description = "Pauses rendering behind a black screen to save your GPU.",
        Callback = function(v)
            state.black_screen = v
            misc.set_black_screen(v)
            save_settings()
        end,
    })

    local modsec = mtab:AddSection({ Name = "Modifiers" })
    ui.mod_pick = modsec:AddMultiSelect({
        Name = "Select Modifiers", Placeholder = "Select modifiers", SearchText = "Search modifiers...",
        EmptyText = "No matching modifiers", CountTotal = config.modifiers.total,
        Callback = function(ids)
            state.modifiers = ids
            save_settings()
        end,
    })
    do
        local items = {}
        for _, m in ipairs(config.modifiers.list) do items[#items + 1] = { id = m.key, label = m.label } end
        ui.mod_pick:SetItems(items)
        ui.mod_pick:SetSelected(state.modifiers or {}, true)
    end
    modsec:AddToggle({
        Name = "Auto Vote Modifiers", Default = state.auto_modifiers == true,
        Description = "Votes your picked modifiers the moment the map vote opens.",
        Callback = function(v)
            state.auto_modifiers = v
            save_settings()
        end,
    })

    local util = mtab:AddSection({ Name = "Utilities" })
    local function util_toggle(key, name, desc)
        util:AddToggle({
            Name = name, Default = state[key] == true, Description = desc,
            Callback = function(v)
                state[key] = v
                save_settings()
                if v and key == "auto_achievements" then misc.force_achievements = true end
                if v and phase() == "lobby" then
                    task.spawn(function()
                        local ok, msg = pcall(misc.utilities_round)
                        if ok and msg then say(msg) end
                    end)
                end
            end,
        })
    end
    util_toggle("auto_quest", "Auto Claim Quest", "Collects rewards from finished daily, weekly and mission quests.")
    util_toggle("auto_rewards", "Claim Rewards", "Grabs login and playtime rewards, uses spin tickets.")
    util_toggle("auto_crates", "Auto Open Consumable Crates", "Opens every High, Mid and Low Grade crate you own.")
    util_toggle("auto_achievements", "Auto Claim Achievements", "Collects achievement rewards as soon as they are done.")
    util:AddDropdown({
        Name = "Pickup Method", Options = { "Pathfinding", "Instant" }, Default = state.pickup_method or "Pathfinding",
        Description = "Choose how pickups are collected.",
        Callback = function(v)
            state.pickup_method = v
            save_settings()
        end,
    })
    util:AddToggle({
        Name = "Auto Collect Pickups", Default = state.auto_pickups == true,
        Description = "Collects Logbooks and event currency.",
        Callback = function(v)
            state.auto_pickups = v
            save_settings()
        end,
    })
    util:AddToggle({
        Name = "Username Spoof", Default = state.spoof_on == true,
        Description = "Hides your name on your own screen, nametag included.",
        Callback = function(v)
            state.spoof_on = v
            save_settings()
            misc.set_spoof()
        end,
    })
    util:AddTextbox({
        Name = "Custom Username", Placeholder = misc.SPOOF_DEFAULT,
        Description = "Name shown when Username Spoof is on.",
        Default = state.spoof_name,
        Callback = function(text)
            local new = misc.clean_spoof(text)
            if new == state.spoof_name then return end
            state.spoof_name = new
            save_settings()
            if state.spoof_on then misc.set_spoof() end
        end,
    })

    local wh = mtab:AddSection({ Name = "Progression Webhook" })
    wh:AddToggle({
        Name = "Progression Webhook", Default = state.webhook_on == true,
        Description = "Posts Auto Max updates to your Discord channel.",
        Callback = function(v)
            state.webhook_on = v
            save_settings()
            if v and not misc.webhook_url_ok(state.webhook_url) then say("paste a Discord webhook URL below") end
        end,
    })
    ui.webhook_url = wh:AddTextbox({
        Name = "Webhook URL", Placeholder = "Paste Discord webhook...",
        Callback = function(text)
            text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
            if text == "" then return end
            if misc.webhook_url_ok(text) then
                state.webhook_url = text
                save_settings()
                say("webhook saved")
            else
                say("that is not a Discord webhook URL (https://discord.com/api/webhooks/...)")
            end
        end,
    })
    if misc.webhook_url_ok(state.webhook_url) then ui.webhook_url:Set(state.webhook_url, true) end
    wh:AddActionRow({
        Name = "Send Webhook", Button = "Send Now",
        Callback = function()
            task.spawn(function()
                local ok, err = misc.webhook_send("Manual update")
                say(ok and "webhook sent" or ("webhook not sent: " .. tostring(err)))
            end)
        end,
    })

    local scr = mtab:AddSection({ Name = "Script" })
    scr:AddToggle({
        Name = "Auto Load", Default = state.auto_load ~= false,
        Description = "Starts nosleep.gg again by itself after every teleport.",
        Callback = function(v)
            state.auto_load = v
            save_settings()
            if v then
                say(queue_self())
            else
                say("auto load off - Cindral will not start after the next teleport")
            end
        end,
    })

    -- Display language is separate from strategy and game values. All callbacks
    -- continue receiving their original values, regardless of the visible text.
    local guiTab = window:MakeTab({ Name = "GUI Settings" })
    local guiSection = guiTab:AddSection({ Name = "Interface" })
    guiSection:AddDropdown({
        Name = "Language", Options = { "English", "Russian" },
        Default = state.ui_language == "ru" and "Russian" or "English",
        Description = "Choose the interface language.",
        Callback = function(v)
            state.ui_language = v == "Russian" and "ru" or "en"
            save_settings()
            UI:SetLanguage(state.ui_language)
        end,
    })


    game:GetService("UserInputService").InputBegan:Connect(function(input, processed)
        if processed then return end
        if input.KeyCode == config.menu_key and ui.window then ui.window:Toggle() end
    end)

end

-- the window's outline: red while recording, green while a strategy or a farm is on
-- (a farm stays green between its matches, with no strategy playing), else the default
function misc.outline_state()
    if rec.active then return "recording" end
    if run.active or state.progress_on or state.cur_on or state.xp_on or state.arcade_on then return "running" end
    return "idle"
end
misc.OUTLINE = { recording = { 239, 68, 68 }, running = { 34, 197, 94 } }   -- RGB

local function tick()
    if ui.window and ui.window.SetOutline then
        local now = misc.outline_state()
        if ui.outline ~= now then
            ui.outline = now
            local c = misc.OUTLINE[now]
            ui.window:SetOutline(c and Color3.fromRGB(c[1], c[2], c[3]) or nil)
        end
    end
    if ui.status then
        -- only "Running <strategy>" while one plays; step details and messages go
        -- to the console
        local line = run.active and ("Running " .. tostring(run.name)) or state.status
        ui.status:Set("\u{25CF} " .. line)
    end
    if ui.rec_status then
        ui.rec_status:Set("\u{25CF} " .. (rec.active and "Recording" or rec.status))
        if ui.rec_status.SetColor then
            ui.rec_status:SetColor(rec.active and Color3.fromRGB(239, 68, 68) or nil)
        end
    end
    if ui.rec_button then ui.rec_button:SetButton(rec.active and "Stop" or "Record") end
    if ui.profile_status then
        ui.profile_status:Set("\u{25CF} " .. (rec.active and "Recording" or (run.active and "Running " .. tostring(run.name) or "Idle")))
    end
    if ui.tower_pick and os.clock() - (ui.tower_refresh_at or 0) >= 1 then
        ui.tower_refresh_at = os.clock()
        local items = {}
        for _, t in ipairs(my_towers()) do items[#items + 1] = { id = t.inst, label = t.label } end
        ui.tower_pick:SetItems(items)
    end
    -- the player may not exist yet when the window is built (very early after a teleport)
    if ui.profile_header and not ui.profile_filled and Players.LocalPlayer then
        local lp = Players.LocalPlayer
        ui.profile_header:SetPlayer(lp.UserId, lp.DisplayName, lp.Name)
        ui.profile_filled = true
    end
    if ui.cur_status then
        ui.cur_status:Set("\u{25CF} " .. (state.cur_on and misc.cur.status or "Idle"))
    end
    if ui.xp_status then
        ui.xp_status:Set("\u{25CF} " .. (state.xp_on and misc.xp.status or "Idle"))
    end
    if ui.arcade_status then
        ui.arcade_status:Set("\u{25CF} " .. (state.arcade_on and misc.arcade.status or "Idle"))
    end
    if ui.progress_status then
        ui.progress_status:Set("\u{25CF} " .. (state.progress_on and not state.progress_max and misc.progress.status or "Idle"))
    end
    if ui.max_status then
        ui.max_status:Set("\u{25CF} " .. (state.progress_on and state.progress_max and misc.progress.status or "Idle"))
    end
    for _, t in ipairs({ { ui.progress_toggle, false }, { ui.max_toggle, true } }) do
        local on = state.progress_on == true and state.progress_max == t[2]
        if t[1] and t[1]:Get() ~= on then t[1]:Set(on, true) end
    end
    if ui.profile then
        local p = read_profile(Players.LocalPlayer)
        ui.profile.wins:Set(format_count(p.wins))
        ui.profile.losses:Set(format_count(p.losses))
        ui.profile.ratio:Set(win_ratio(p.wins, p.losses))
        ui.profile.level:Set(format_count(p.level))
        ui.profile.coins:Set(format_count(p.coins))
        ui.profile.gems:Set(format_count(p.gems))
    end
    if ui.start_row then ui.start_row:SetButton(state.enabled and "Stop" or "Start") end
end

load_settings()
local splash = misc.splash_open()
misc.splash_step(splash, 0.08, "Loading settings...")
watch_elevators()
if phase() == "match" then pcall(misc.last_join) end   -- ties the join to this match
if state.selected and not exists(state.selected) then state.selected = nil end

misc.splash_step(splash, 0.2, "Building interface...")
local built_ok, UI = pcall(create_plunder_ui, misc.menu_scale())
if built_ok and type(UI) == "table" then
    build_ui(UI)
    -- keep the menu hidden until the loading screen is over
    if splash then
        local own = our_screen_gui()
        if own and own:IsA("ScreenGui") then
            own.Enabled = false
            splash.menu_gui = own
        end
    end
    misc.splash_step(splash, 0.35, "Loading strategies...")
    local refresh_counter = 0
    task.spawn(function()
        while ui.window do
            task.wait(0.25)
            pcall(tick)
            refresh_counter = refresh_counter + 1
            if refresh_counter % 20 == 0 then refresh_files() end
        end
    end)
else
    warn("[cindral] UI failed to build: " .. tostring(UI))
end

say(("ready in place %s (%s). INSERT toggles the window.")
    :format(tostring(game.PlaceId), phase() or "unknown place"))

-- Queue before any automation can leave this server.
say((queue_self():gsub("^teleports:", "Auto load:")))
misc.start_anti_afk()
misc.start_utilities()
misc.start_auto_modifiers()
misc.start_auto_skip()
misc.start_auto_ready()
misc.start_auto_gatling()
misc.start_auto_sell()
misc.start_timescale()
misc.start_auto_dj()
misc.start_auto_mercenary()
misc.start_auto_chain()
misc.start_auto_caravan()
misc.start_auto_arcade()
misc.start_auto_necro()
misc.start_event_helpers()
misc.start_pickups()
if state.spoof_on then misc.set_spoof() end
misc.start_auto_bliss()
misc.start_auto_emergency()
misc.start_xp_farm()
misc.start_currency()
misc.start_restart_watch()
misc.start_map_learning()
misc.start_earn_lobby()
misc.start_progress()
misc.splash_close(splash, function()
    if splash and splash.menu_gui then splash.menu_gui.Enabled = true end
end)

-- the toggle does not fire for its saved default, so a saved Anti-Lag is applied here
if state.anti_lag then pcall(misc.set_anti_lag, true) end
misc.start_anti_lag_watch()
if state.black_screen then misc.set_black_screen(true) end

if state.enabled then
    task.delay(phase() == "match" and 0 or config.start_delay, function()
        local ok, err = set_enabled(true)
        if not ok then say("saved auto run not started: " .. tostring(err)) end
    end)
end

-- console API in the executor's environment only; without getgenv it is not published
do
    local genv = exec_genv()
    if genv then
        genv.cindral = {
            start  = function() return set_enabled(true) end,
            stop   = function() return set_enabled(false) end,
            check  = function(text) local p = parse_dsl(text) print(summarize(p)) return p end,
            list   = list_strategies,
            record = start_recording,
            stop_recording = function(name) return stop_recording(name or "Strat") end,
        }
    end
end

