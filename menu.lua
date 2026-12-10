print('[MODMENU] v45 start')
local TRACE_PATH = "/sdcard/Android/data/com.yottagames.hdfy/files/trace.log"
local traceF = nil
local function traceRaw(line)
  if not traceF then
    traceF = io.open(TRACE_PATH, "w")
    if not traceF then return end
  end
  traceF:write(line .. "\n")
  pcall(function() traceF:flush() end)
end
local log = function(s)
  local line = tostring(s)
  print('[MODMENU] ' .. line)
  traceRaw(line)
end

local buttons = {}
local saveStatus
local criminalRemain
local miningBlocked = false
local cam = nil
local panelGo = nil
local statusLabel = nil
local autoOn = false
local attackUseFormation = false
local attackUseDefault = false
local criminalCycle = false
local criminalFormation = 0
local criminalSentCount = 0
local criminalPending = nil
local criminalWaiting = false
local formationWaitAt = nil
local criminalLastSentAt = nil
local findPending = nil
local sendCriminalMarch
local gatherNextAt = nil
local miningSentCount = 0
local miningPrevOn = nil

-- сколько свободных линий марша
local function freeMarchLines()
  local used, limit = 0, 0
  pcall(function()
    local mm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
    local all = mm:getMarchAllInfos()
    for _ in pairs(all or {}) do used = used + 1 end
  end)
  pcall(function()
    limit = tonumber(xyd.tables.buff:calcBuffValueByType(xyd.BuffEffectType.March_Queue_Limit)) or 0
  end)
  if not limit or limit <= 0 then limit = 5 end
  return limit - used, used, limit
end

local function stopMining(reason, isError)
  log('STOPMINING CALLED: ' .. tostring(reason))
  miningBlocked = true
  if miningSentCount > 0 then
    saveStatus('mining', true,
      string.format('выполнено: отправлено %d · причина остановки: %s', miningSentCount, reason),
      'success')
  elseif isError then
    saveStatus('mining', false, reason, 'error')
  else
    saveStatus('mining', true, 'выполнено: ' .. reason, 'success')
  end
  log('MINING: stop (' .. tostring(reason) .. ') blocked=' .. tostring(miningBlocked))
end
local miningPrevType = nil
local miningPrevLevel = nil
local RES_NAMES = { [0] = "Карго", [1] = "Металл", [2] = "Аммуниция", [3] = "Денежный центр", [10] = "Золото" }
local function resName(tp) return RES_NAMES[tonumber(tp)] or ("тип " .. tostring(tp)) end
local pickGatherArmyGame
local gatherAwaitPoint = nil
local gatherWinAt = nil
local gatherWinPos = nil
local sendGatherMarch

local BOT_FLAG = "/sdcard/Android/data/com.yottagames.hdfy/files/bot_on"
local lastBotCheck = 0
local botFlagState = nil

local function botFlagExists()
  local f = io.open(BOT_FLAG, "rb")
  if f then
    f:close()
    return true
  end
  return false
end

-- ID текущего игрока (для привязки статусов к аккаунту)
local function currentPlayerId()
  local m = nil
  pcall(function()
    m = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_PLAYER)
  end)
  if not m then return "" end
  local pid = nil
  pcall(function() pid = m:getPlayerID() end)
  if not pid then pcall(function() pid = m:getID() end) end
  if pid then
    local n = tonumber(pid)
    if n and n > 0 then return tostring(n) end
  end
  return ""
end

local SETTINGS_FLAG = "/sdcard/Android/data/com.yottagames.hdfy/files/mod_settings.json"
local settingsState = nil

-- ==== ТРИАЛ: 30 дней с первого запуска ====
TRIAL = { file = "/sdcard/Android/data/com.yottagames.hdfy/files/trial.dat",
          days = 30, expired = false, checked = false }

function checkTrial()
  if TRIAL.checked then return end
  TRIAL.checked = true
  local now = os.time()
  local created = nil
  pcall(function()
    local f = io.open(TRIAL.file, "rb")
    if f then
      local txt = f:read("*a")
      f:close()
      created = tonumber(txt)
    end
  end)
  if not created or created <= 0 then
    created = now
    pcall(function()
      local w = io.open(TRIAL.file, "wb")
      if w then w:write(tostring(now)); w:close() end
    end)
  end
  -- ЖЁСТКИЙ СРОК: после 31.01.2027 23:59:59 MSK бот не работает
  -- время берём у игрового сервера (если доступно), иначе системное
  local srvNow = nil
  pcall(function() srvNow = tonumber(xyd.getServerTime()) end)
  if srvNow and srvNow > 0 then now = srvNow end
  if now > 1801429199 then
    TRIAL.expired = true
  end
  log('TRIAL: created=' .. tostring(created) .. ' srv=' .. tostring(srvNow) .. ' expired=' .. tostring(TRIAL.expired))
end

checkTrial()

local function readSettings()
  local f = io.open(SETTINGS_FLAG, "rb")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  if not text or #text == 0 then return nil end
  local function pick(key)
    local v = text:match('"' .. key .. '"%s*:%s*([%a]+)')
    if v == "true" then return true end
    if v == "false" then return false end
    return nil
  end
  local mode = text:match('"criminal_mode"%s*:%s*"(%a+)"')
  local lvl = tonumber(text:match('"criminal_level"%s*:%s*(%d+)')) or 1
  local mercType = tonumber(text:match('"criminal_merc_type"%s*:%s*(%d+)')) or 0
  local formation = tonumber(text:match('"criminal_formation"%s*:%s*(%d+)')) or 0
  local attackLimit = tonumber(text:match('"criminal_attack_limit"%s*:%s*(%d+)')) or 0
  local useEnergy = pick("criminal_use_energy_items")
  local miningType = tonumber(text:match('"mining_type"%s*:%s*(%d+)'))
  local miningLevel = tonumber(text:match('"mining_level"%s*:%s*(%d+)'))
  return { resources = pick("resources"), attack = pick("attack"),
           criminal = pick("criminal"), criminal_mode = mode, criminal_level = lvl,
           criminal_merc_type = mercType, criminal_formation = formation,
           criminal_attack_limit = attackLimit,
           criminal_use_energy_items = useEnergy,
           mining = pick("mining"), mining_type = miningType, mining_level = miningLevel,
           buffs = pick("buffs"),
           clan = pick("clan"),
           clan_invest = pick("clan_invest"), clan_gold = pick("clan_gold"),
           clan_assist = pick("clan_assist"),
           clan_help = pick("clan_help"), clan_gifts = pick("clan_gifts"),
           clan_assist_gold = pick("clan_assist_gold"),
           vip = pick("vip"),
           vip_auto_renew = pick("vip_auto_renew"), vip_daily_sign = pick("vip_daily_sign"),
           boost_cargo = pick("boost_cargo"), boost_cash = pick("boost_cash"),
           boost_ammo = pick("boost_ammo"), boost_metal = pick("boost_metal"),
           boost_chips = pick("boost_chips"), boost_civi = pick("boost_civi") }
end

local STATUS_FLAG = "/sdcard/Android/data/com.yottagames.hdfy/files/mod_status.json"
-- ПРАВИЛО: любая функция мода выполняется ТОЛЬКО при наличии файла bot_on.
local criminalMarchAt = nil
local statusTable = {}
local statusUid = nil

saveStatus = function(key, ok, text, state)
  local st = state or (ok and "success" or "error")
  local pid = currentPlayerId()
  if statusUid ~= pid then
    statusUid = pid
    statusTable = {}
    log('STATUS: uid=' .. tostring(pid) .. ' -> clear old statuses')
  end
  statusTable[key] = { ok = ok and true or false, text = tostring(text or ""),
                       ts = os.time(), state = tostring(st), uid = pid }
  if key == 'criminal' and criminalRemain then
    local r = 0
    pcall(function() r = criminalRemain() end)
    statusTable[key].remain = math.floor(r)
  end
  local parts = {}
  for k, v in pairs(statusTable) do
    table.insert(parts, string.format('"%s":{"ok":%s,"text":"%s","ts":%d,"state":"%s","uid":"%s"}',
      k, v.ok and "true" or "false", v.text, v.ts, tostring(v.state or "idle"),
      tostring(v.uid or "")))
  end
  local fh = io.open(STATUS_FLAG, "wb")
  if fh then
    fh:write("{" .. table.concat(parts, ",") .. "}")
    fh:close()
  end
end

local AUTO_INTERVAL = 20
local lastCollect = 0
local lastAutoDbg = 0
local RES_KEYS = { 'wood', 'food', 'iron', 'mithril' }

local playerModel, status

-- ===== ??????? ???????? =====
local guideQueue = nil
local guideIdx = 1
local guideTotal = 0
local guideNextAt = 0
local guideAutoDone = false

-- ===== ???? ??????? ?? ????? (??????? ???????) =====
local DUMP_FLAG = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_players"
local DUMP_OUT = "/sdcard/Android/data/com.yottagames.hdfy/files/players.txt"
local dump = nil

local function fileExists(path)
  local f = io.open(path, "rb")
  if f then f:close() return true end
  return false
end

local function dumpStart()
  local radius = 300
  local ff = io.open(DUMP_FLAG, "rb")
  if ff then
    local line = ff:read("*l")
    ff:close()
    local r = tonumber(line)
    if r then radius = r end
    os.remove(DUMP_FLAG)
  end
  local cx, cy = 600, 600
  if radius < 600 then
    pcall(function()
      local c = playerModel():getCastlePos()
      cx = math.floor(c.x / 30) * 30 + 15
      cy = math.floor(c.y / 30) * 30 + 15
    end)
  end
  local f = io.open(DUMP_OUT, "wb")
  if f then f:write("x;y;player_id;name\n") f:close() end
  local x0 = math.max(15, math.min(1185, cx - radius))
  local x1 = math.max(15, math.min(1185, cx + radius))
  local y0 = math.max(15, math.min(1185, cy - radius))
  local y1 = math.max(15, math.min(1185, cy + radius))
  dump = { x0 = x0, x1 = x1, y0 = y0, y1 = y1,
           cx = x0, cy = y0, step = 30, seen = {}, count = 0,
           waiting = false, sentAt = 0, nextAt = 0, blocks = 0 }
  log('dump: started center=' .. cx .. ',' .. cy .. ' radius=' .. radius)
end

local function dumpRequest()
  if not dump then return end
  pcall(function()
    local msg = messages_pb.get_surfase_info_around_point_req()
    msg.x = dump.cx
    msg.y = dump.cy
    msg.kingdom_id = xyd.Global.kingdomID
    msg.map_id = xyd.Global.kingdomID
    msg.map_type = 0
    xyd.Backend.get():request(xyd.mid.GET_SURFACE_INFO_AROUND_POINT, msg)
  end)
  dump.waiting = true
  dump.sentAt = Time.time
end

local function dumpNext()
  if not dump then return end
  dump.cx = dump.cx + dump.step
  if dump.cx > dump.x1 then
    dump.cx = dump.x0
    dump.cy = dump.cy + dump.step
    if dump.cy > dump.y1 then
      log('dump: done, players=' .. dump.count .. ', blocks=' .. dump.blocks)
      dump = nil
      return
    end
  end
  dump.waiting = false
  dump.nextAt = Time.time + 0.35
end

local function dumpHandle(event)
  if not dump then return end
  local params = event and event.params
  local points = params and params.points
  if points then
    local f = io.open(DUMP_OUT, "ab")
    if f then
      for _, p in ipairs(points) do
        if p.point_type == 5 then
          local pid = p.occ_player_id or 0
          if pid ~= 0 and not dump.seen[pid] then
            dump.seen[pid] = true
            dump.count = dump.count + 1
            f:write(string.format("%d;%d;%d;%s\n", p.x, p.y, pid, tostring(p.player_name or p.occ_player_name or "")))
          end
        end
      end
      f:close()
    end
  end
  dump.blocks = dump.blocks + 1
  if dump.blocks <= 5 then log('dump: resp block=' .. dump.blocks .. ' pts=' .. tostring(points and #points or -1)) end
  if dump.blocks % 20 == 0 then
    log('dump: blocks=' .. dump.blocks .. ' players=' .. dump.count)
  end
  dumpNext()
end

local function startSkipGuides()
  local q = {}
  pcall(function()
    for _, v in pairs(xyd.GuideType or {}) do
      if type(v) == 'number' then table.insert(q, v) end
    end
  end)
  table.sort(q)
  guideQueue = q
  guideIdx = 1
  guideTotal = #q
  guideNextAt = 0
  log('skip guides: queued ' .. guideTotal)
end

local function pumpSkipGuides()
  if not guideQueue or guideIdx > guideTotal then return end
  if Time.time < guideNextAt then return end
  guideNextAt = Time.time + 0.3
  local okp, pm = pcall(playerModel)
  local sent = 0
  while guideIdx <= guideTotal and sent < 10 do
    local gt = guideQueue[guideIdx]
    guideIdx = guideIdx + 1
    local val = gt >= 100000 and 102000 or 99999
    if okp and pm then pcall(function() pm:setGuideValue(gt, val) end) end
    pcall(function() xyd.saveGuideProgress(gt, val) end)
    sent = sent + 1
  end
  if guideIdx > guideTotal then
    log('skip guides: done ' .. guideTotal)
    status('guides: done')
    guideQueue = nil
  else
    status('guides: ' .. guideIdx .. '/' .. guideTotal)
  end
end

local POINT_RESOURCE = 13
local MAP_TYPE_KINGDOM = 0

local function collect(root, cls, limit)
  local out = {}
  local stack = {root}
  while #stack > 0 do
    local t = table.remove(stack)
    local ok, c = pcall(function() return t:GetComponent(cls) end)
    if ok and c and not tolua.isnull(c) then table.insert(out, t) end
    if #out >= (limit or 50) then break end
    local n = 0; pcall(function() n = t.childCount end)
    for i = 0, n - 1 do pcall(function() table.insert(stack, t:GetChild(i)) end) end
  end
  return out
end

playerModel = function()
  return xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_PLAYER)
end


status = function(txt)
  if statusLabel and not tolua.isnull(statusLabel) then statusLabel.text = txt end
  log(txt)
end

-- section
local CIVI_BANK = 408
local CIVI_TOWER = 417
local CHIP_FACTORY = 407
local SENIOR_CHIP_FACTORY = 412

-- игра загружена? (город и замок доступны)
-- игра считается загруженной через GAME_READY.delay секунд после
-- появления виллы (чтобы UI успел догрузиться)
GAME_READY = { at = nil, delay = 15 }

-- тихий старт: до появления виллы не пишем шумные логи
QUIET_START = true

local function gameReady()
  local ok = false
  pcall(function()
    if xyd.Global and (tonumber(xyd.Global.kingdomID) or 0) > 0 then
      ok = true
    end
  end)
  if not ok then GAME_READY.at = nil; return false end
  local pos = nil
  pcall(function() pos = playerModel():getCastlePos() end)
  if pos == nil then GAME_READY.at = nil; return false end
  if not GAME_READY.at then
    GAME_READY.at = Time.time
    QUIET_START = false
    log('GAME: ready base, wait ' .. tostring(GAME_READY.delay) .. 's')
  end
  return (Time.time - GAME_READY.at) >= GAME_READY.delay
end

local function doCollect(tag)
  if not gameReady() then return end
  local ok, err = pcall(function()
    local bm = xyd.ModelManager.get():loadModel(xyd.ModelType.BUILDING)
    local cm = xyd.CityMap.get()
    local all = bm:getAllInfosByCategory()
    local resIds, civiIds, legacyIds, techIds = {}, {}, {}, {}
    local cats = {}
    for cat, list in pairs(all) do
      for _, info in ipairs(list) do
        -- АВТОСБОР ПО ВСЕМ РЕСУРСАМ: без проверки готовности
        local ready = true
        local cb = nil
        pcall(function() cb = cm:getBuildingByID(info:getID()) end)
        if ready then
          local id = info:getID()
          if cat == CIVI_BANK then
            table.insert(civiIds, id)
          elseif cat == CIVI_TOWER then
            table.insert(legacyIds, id)
          elseif cat == CHIP_FACTORY or cat == SENIOR_CHIP_FACTORY then
            table.insert(techIds, id)
          else
            table.insert(resIds, id)
          end
          cats[tostring(cat)] = (cats[tostring(cat)] or 0) + 1
        end
      end
    end

    local parts = {}
    for k, v in pairs(cats) do table.insert(parts, k .. '=' .. v) end
    log('collect[' .. tostring(tag) .. ']: ready cats{' .. table.concat(parts, ',') .. '}')
    -- ДИАГНОСТИКА: что видим и что считаем готовым
    pcall(function()
      local seen, readyCnt = 0, 0
      local notReady = {}
      for cat, list in pairs(all) do
        for _, info in ipairs(list) do
          seen = seen + 1
          local isReady = false
          local cb = nil
          pcall(function() cb = cm:getBuildingByID(info:getID()) end)
          if cb and cb.checkResourceCollectable then
            pcall(function() isReady = cb:checkResourceCollectable() end)
          end
          if not isReady then
            pcall(function() isReady = (info:getResNum() or 0) > 0 end)
          end
          if isReady then readyCnt = readyCnt + 1
          else
            table.insert(notReady, tostring(info:getID()) .. '(' .. tostring(cat) .. ')')
          end
        end
      end
      log('DIAG collect: всего зданий=' .. seen .. ' готовых=' .. readyCnt
          .. ' не-' .. #resIds .. 'res/' .. #techIds .. 'tech')
      if #notReady > 0 and #notReady <= 40 then
        log('DIAG не готовы: ' .. table.concat(notReady, ','))
      end
    end)

    local total = 0
    if #resIds > 0 then
      local msg = messages_pb.get_buildings_resource_req()
      for _, id in ipairs(resIds) do table.insert(msg.building_ids, id) end
      xyd.Backend.get():request(xyd.mid.GET_BUILDINGS_RESOURCE, msg)
      total = total + #resIds
    end
    if #techIds > 0 then
      local msg = messages_pb.get_buildings_tech_stones_req()
      for _, id in ipairs(techIds) do table.insert(msg.building_ids, id) end
      xyd.Backend.get():request(xyd.mid.GET_BUILDING_TECH_STONES, msg)
      total = total + #techIds
    end
    for _, id in ipairs(civiIds) do
      local msg = messages_pb.get_building_civi_coin_req()
      msg.building_id = id
      xyd.Backend.get():request(xyd.mid.GET_BUILDING_CIVI_COIN, msg)
      total = total + 1
    end
    for _, id in ipairs(legacyIds) do
      local msg = messages_pb.get_building_legacy_coin_req()
      msg.building_id = id
      xyd.Backend.get():request(xyd.mid.GET_BUILDING_LEGACY_COIN, msg)
      total = total + 1
    end

    -- монеты: завоевание (фракция) и формирование (тактическая база)
    local coinCount = 0
    pcall(function()
      local ct = xyd.ModelManager.get():loadModel(xyd.ModelType.CONQUER_TECH)
      if ct and ct.getConquerTechInfo and ct:getConquerTechInfo()
          and ct.getLastSettleTs(ct) < xyd.getServerTime() - 3600
          and xyd.showConquerEnter()
          and xyd.tables.buff:calcBuffValueByType(xyd.BuffEffectType.Conquer_Coin_Product) > 0 then
        xyd.Backend.get():request(xyd.mid.GET_CONQUER_GOLD_FROM_CHAMBER, messages_pb.empty_req())
        coinCount = coinCount + 1
      end
    end)
    pcall(function()
      if not xyd.canShowSeasonHeroFormationSystem() then return end
      local ft = xyd.ModelManager.get():loadModel(xyd.ModelType.SEASON_HERO_FORMATION)
      if ft and ft:getFormationTechInfo() and ft.getLastSettleTs(ft) < xyd.getServerTime() - 3600
          and xyd.tables.buff:calcBuffValueByType(xyd.BuffEffectType.SEASON_FORMATION_TECH_COIN) > 0 then
        xyd.Backend.get():request(xyd.mid.GAIN_SEASON_HERO_FORMATION_COIN, messages_pb.empty_req())
        coinCount = coinCount + 1
      end
    end)
    total = total + coinCount

    if total == 0 then
      log('collect[' .. tostring(tag) .. ']: nothing ready')
      saveStatus('resources', true, 'нечего собирать', 'success')
      return
    end
    log('collect[' .. tostring(tag) .. ']: sent res=' .. #resIds .. ' tech=' .. #techIds
        .. ' civi=' .. #civiIds .. ' legacy=' .. #legacyIds .. ' coins=' .. coinCount)
      local parts2 = {}
      if #resIds > 0 then table.insert(parts2, 'ресурсы ' .. tostring(#resIds)) end
      if #techIds > 0 then table.insert(parts2, 'чипы ' .. tostring(#techIds)) end
      if #civiIds > 0 then table.insert(parts2, 'Civi ' .. tostring(#civiIds)) end
      if #legacyIds > 0 then table.insert(parts2, 'Legacy ' .. tostring(#legacyIds)) end
      if coinCount > 0 then table.insert(parts2, 'монеты ' .. tostring(coinCount)) end
      saveStatus('resources', true,
        'собираю: ' .. tostring(total) .. ' зданий (' .. table.concat(parts2, ', ') .. ')',
        'running')
  end)
  if not ok then log('collect error: ' .. tostring(err)) end
end

-- section
local gatherState = 'idle'
local gatherUsed = {}
local gatherBusy = {}
local gatherDir = 0
local GATHER_DIRS = { {30,0}, {0,30}, {-30,0}, {0,-30}, {30,30}, {-30,30}, {30,-30}, {-30,-30}, {60,0}, {0,60}, {60,60}, {-60,60} }
local pendingMarchCheck = nil
local logAllUntil = 0
local gatherStartedAt = 0

-- сколько ресурсов уносит один юнит этого типа
local function unitLoad(id)
  local v = nil
  pcall(function() v = xyd.tables.army:getLoad(id) end)
  if not v or v <= 0 then v = 1 end
  return v
end

-- подобрать войска так, чтобы их суммарная грузоподъёмность покрыла needLoad
local function pickTroops(needLoad)
  local list = {}
  local am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY)
  local infos = nil
  pcall(function() infos = am:getAllArmyInfos() end)
  if infos then
    for _, info in pairs(infos) do
      local num, id = 0, nil
      pcall(function() num = info:getNumber() end)
      pcall(function() id = info:getID() end)
      if id and num and num > 0 then
        table.insert(list, { id = id, num = num, load = unitLoad(id) })
      end
    end
  end
  table.sort(list, function(a, b) return a.load > b.load end)

  local out = {}
  local remaining = needLoad
  for _, it in ipairs(list) do
    if remaining <= 0 then break end
    local need = math.ceil(remaining / it.load)
    local take = math.min(it.num, need)
    if take > 0 then
      table.insert(out, { id = it.id, num = take })
      remaining = remaining - take * it.load
    end
  end
  return out, remaining
end

local function sendMarchTo(x, y, resID, resNum)
  local ok, err = pcall(function()
    local weight = 1
    pcall(function() weight = xyd.tables.misc:getResourceWeight(resID) end)
    if not weight or weight <= 0 then weight = 1 end
    local needLoad = math.ceil((resNum or 0) * weight)

    local troops, remaining = pickTroops(needLoad)
    if #troops == 0 then
      status('GATHER: no troops')
      return
    end

    local msg = messages_pb.march_to_resource_req()
    msg.to_x = x
    msg.to_y = y
    for _, t in ipairs(troops) do
      local ai = messages_pb.army_info()
      ai.table_id = t.id
      ai.army_num = t.num
      table.insert(msg.army_list, ai)
    end

    log('march: need=' .. needLoad .. ' (res=' .. tostring(resNum) .. ' w=' .. tostring(weight) .. ')'
        .. ' types=' .. #troops .. ' left=' .. remaining)
    xyd.Backend.get():request(xyd.mid.MARCH_TO_RESOURCE, msg)

    gatherUsed[tostring(x) .. ':' .. tostring(y)] = true
    pendingMarchCheck = { x = x, y = y, t = Time.time }
    logAllUntil = Time.time + 12
    status('GATHER: sent march')
  end)
  if not ok then log('march error: ' .. tostring(err)) end
end

local attackState = 'idle'
local attackStartedAt = 0
local attackIDs = {}
local attackLevel = 1
local attackTarget = nil

-- собрать id монстров для уровня (обычные, не активити), максимум N штук
local function gangIDsForLevel(level)
  local out, levels = {}, {}
  pcall(function()
    local all = xyd.tables.monster:getAllIDs()
    for _, id in ipairs(all) do
      local ok, lv = pcall(function() return xyd.tables.monster:getLevel(id) end)
      if ok and lv then
        levels[lv] = true
        if lv == level then
          local act = nil
          pcall(function() act = xyd.tables.monster:getActivityID(id) end)
          if not act or act == 0 then
            table.insert(out, id)
          end
        end
      end
      if #out >= 3 then break end
    end
  end)
  return out, levels
end

local function sendAttackTo(x, y)
  local ok, err = pcall(function()
    local limit = 0
    pcall(function() limit = xyd.getMarchSoldierNumLimit() end)
    if not limit or limit <= 0 then limit = 200000 end

    local msg = messages_pb.march_to_monster_req()
    msg.to_x = x
    msg.to_y = y

    local totalUnits, types = 0, 0
    local am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY)
    local infos = nil
    pcall(function() infos = am:getAllArmyInfos() end)
    if infos then
      for _, info in pairs(infos) do
        local num, id = 0, nil
        pcall(function() num = info:getNumber() end)
        pcall(function() id = info:getID() end)
        if id and num and num > 0 and totalUnits < limit then
          local take = math.min(num, limit - totalUnits)
          if take > 0 then
            local ai = messages_pb.army_info()
            ai.table_id = id
            ai.army_num = take
            table.insert(msg.army_list, ai)
            totalUnits = totalUnits + take
            types = types + 1
          end
        end
      end
    end

    if types == 0 then
      status('ATTACK: no troops')
      return
    end

    log('attack: march to ' .. tostring(x) .. ',' .. tostring(y)
        .. ' types=' .. types .. ' units=' .. totalUnits .. ' limit=' .. tostring(limit))
    xyd.Backend.get():request(xyd.mid.MARCH_TO_MONSTER, msg)
    pendingMarchCheck = { x = x, y = y, t = Time.time }
    status('ATTACK: sent')
  end)
  if not ok then log('attack error: ' .. tostring(err)) end
end

local function doAttack()
  local ok, err = pcall(function()
    local lv = 1
    pcall(function() lv = playerModel():getMonsterLevel() or 1 end)

    -- ищем наибольший уровень <= lv, для которого реально есть монстр 9400..9439
    local mid = nil
    local chosenLv = lv
    for l = lv, math.max(1, lv - 30), -1 do
      local id = nil
      pcall(function() id = xyd.tables.monster:getNormalMonsterIDByLevel(l) end)
      if id and id >= 9400 and id <= 9439 then
        local lid = nil
        pcall(function() lid = xyd.tables.monster:getLevel(id) end)
        if lid == l then
          mid = id
          chosenLv = l
          break
        end
      end
    end
    lv = chosenLv
    log('attack: level=' .. tostring(lv) .. ' monsterID=' .. tostring(mid))
    if not mid then
      status('ATTACK: no monster id')
      return
    end

    attackIDs = mid
    attackLevel = lv

    local mt = nil
    pcall(function() mt = xyd.MainScene.get():getMapType() end)
    if mt ~= xyd.MapType.KINGDOM then
      local pressed = false
      pcall(function()
        local mw = xyd.WindowManager.get():getWindow("main_window")
        if mw and mw.onClickBtnMap then
          mw:onClickBtnMap()
          pressed = true
        end
      end)
      log('attack: onClickBtnMap pressed=' .. tostring(pressed))
      attackState = pressed and 'switching' or 'idle'
      attackStartedAt = Time.time
      status(pressed and 'ATTACK: to world map...' or 'ATTACK: need world map')
      return
    end

    xyd.WindowManager.get():openWindow("search_mon_res_window")
    attackState = 'opening'
    attackStartedAt = Time.time
    status('ATTACK: opening search...')
  end)
  if not ok then log('attack error: ' .. tostring(err)) end
end

local function onFindMonster(event)
  -- цель для цикла криминала
  if findPending then
    local p = event and event.params
    if findPending.kind == 'gather' then
      local has = p and p.has_result
      local x, y = nil, nil
      pcall(function() x = p.x end)
      pcall(function() y = p.y end)
      findPending = nil
      log('GATHER find result: has=' .. tostring(has) .. ' x=' .. tostring(x) .. ' y=' .. tostring(y))
      if has and x and y then
        gatherAwaitPoint = { x = x, y = y, at = Time.time }
        pcall(function()
          local msg = messages_pb.get_single_point_info_req()
          msg.x = x
          msg.y = y
          msg.map_id = xyd.Global.kingdomID
          msg.kingdom_id = xyd.Global.kingdomID
          msg.map_type = 0
          xyd.Backend.get():request(xyd.mid.GET_SINGLE_POINT_INFO, msg)
        end)
        log('GATHER: await point ' .. tostring(x) .. ',' .. tostring(y))
      else
        log('GATHER: has=false -> stop')
        stopMining('свободных точек нет', true)
      end
      return
    end
    local has = p and p.has_result
    local x, y = nil, nil
    pcall(function() x = p.x end)
    pcall(function() y = p.y end)
    local mid = p and p.extra_id
    log('FIND result: has=' .. tostring(has) .. ' x=' .. tostring(x) .. ' y=' .. tostring(y))
    findPending = nil
    if has and x and y then
      sendCriminalMarch(x, y, mid or attackTargetID)
      return
    end
    -- цели нет
    if criminalSentCount > 0 then
      saveStatus('criminal', true,
        string.format('выполнено: отправлено %d · причина остановки: цели закончились',
            criminalSentCount),
        'success')
    else
      saveStatus('criminal', false, 'нет целей', 'error')
    end
    log('CRIMINAL: stop, no target from search (sent=' .. tostring(criminalSentCount) .. ')')
    criminalSentCount = 0
    criminalCycle = false
    criminalDone = true
    return
  end

  if attackState ~= 'searching' then return end
  local ok, err = pcall(function()
    local p = event and event.params
    local has = p and p.has_result
    log('attack: result=' .. tostring(has) .. ' x=' .. tostring(p and p.x) .. ' y=' .. tostring(p and p.y))
    if not (has and p.x and p.y) then
      attackState = 'idle'
      status('ATTACK: not found')
      return
    end
    attackTarget = { x = p.x, y = p.y, monsterID = p.extra_id }
    attackState = 'waitMonster'
    attackStartedAt = Time.time
    status('ATTACK: gang found')
  end)
  if not ok then
    attackState = 'idle'
    log('attack result err: ' .. tostring(err))
  end
end

-- ===== подробный трейс (для разбора цепочки атаки) =====
local midNames = nil
local function midName(mid)
  if not midNames then
    midNames = {}
    pcall(function()
      for k, v in pairs(xyd.mid) do
        if type(v) == 'number' and not midNames[v] then midNames[v] = k end
      end
    end)
  end
  return midNames[mid] or tostring(mid)
end

local function dumpMsg(msg)
  if not msg then return '' end
  local parts = {}
  local keys = { 'x', 'y', 'to_x', 'to_y', 'point_type', 'extra_id', 'ignore_num',
                 'building_id', 'monster_id', 'monsterID', 'march_type', 'army_num', 'table_id',
                 'has_result', 'point_id', 'to_map_id', 'map_id', 'map_type', 'level' }
  for _, k in ipairs(keys) do
    local ok, v = pcall(function() return msg[k] end)
    if ok and v ~= nil then table.insert(parts, k .. '=' .. tostring(v)) end
  end
  pcall(function() if #msg.army_list > 0 then
    local n, ids = 0, {}
    for _, a in ipairs(msg.army_list) do
      n = n + (tonumber(a.army_num) or 0)
      if #ids < 3 then table.insert(ids, tostring(a.table_id) .. 'x' .. tostring(a.army_num)) end
    end
    table.insert(parts, 'army=' .. #msg.army_list .. ' types[' .. table.concat(ids, ',') .. '] units=' .. n)
  end end)
  return table.concat(parts, ' ')
end

local DO_ATTACK_DIRECT = true

local attackScanState = 'idle'
local attackScanAt = 0
local attackDir = 0
local ATK_MONSTER_LEVEL = nil   -- nil = любой уровень; иначе конкретный (1..40)
local attackTargetID = nil
RANDOM_MERC_IDS = nil   -- глобальная (LuaJIT: лимит 200 локальных)
local attackPendingPoint = nil
           -- ждём ответ FIND_MONSTER_OR_RESOURCE
local attackUsed = {}
local ATTACK_DIRS = {
  {0,0},
  {14,0}, {0,14}, {-14,0}, {0,-14},
  {14,14}, {-14,14}, {14,-14}, {-14,-14},
  {28,0}, {0,28}, {-28,0}, {0,-28},
  {28,28}, {-28,28}, {28,-28}, {-28,-28}
}
local ATK_MAX_DIST = 45   -- не брать цели дальше этого расстояния от замка
local POINT_MONSTER = 2

local attackRetryLeft = 2
local lastRetryDone = false
local attackFraction = 1.0
local lastAttackAt = 0
local lastAttackPoint = nil

-- ????????? ?????? ?????? ??????: ??????????/???????/???????/??????? (1201-1204) ? ??????? (1211-1212)
local ARMY_ALLOWED = { ['1201'] = true, ['1202'] = true, ['1203'] = true, ['1204'] = true, ['1211'] = true, ['1212'] = true }
local function isCombatArmy(id)
  local p4 = string.sub(tostring(id), 1, 4)
  return ARMY_ALLOWED[p4] == true
end

local function sendAttackDirect(x, y, monsterID)
  -- отправка строго по эталону: to_x, to_y, army_list{table_id, army_num}
  -- количество = (свободные войска) / (свободные линии марша),
  -- чтобы отрядов хватало на все линии и состав был одинаковым
  local ok, err = pcall(function()
    -- energy check: notify if not enough
    local tili, need = 0, 0
    pcall(function() tili = playerModel():getTili() end)
    pcall(function() need = xyd.tables.monster:getUsedPower(monsterID or 0) end)
    log('atk: energy tili=' .. tostring(tili) .. ' need=' .. tostring(need))
    if need and need > 0 and tili < need then
      status('ATK: low energy ' .. tili .. '/' .. need)
      pcall(function()
        xyd.WindowManager.get():openWindow("common_msg_window", {
          msg = 'Не хватает энергии для атаки: нужно ' .. need .. ', у вас ' .. tili
        })
      end)
      return
    end

    -- свободные линии маршей
    local qLimit, qUsed = 0, 0
    pcall(function()
      qLimit = xyd.tables.buff:calcBuffValueByType(xyd.BuffEffectType.March_Queue_Limit)
    end)
    if not qLimit or qLimit <= 0 then qLimit = 5 end
    pcall(function()
      local mm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
      local all = nil
      pcall(function() all = mm:getMarchAllInfos() end)
      if all then
        for _, info in pairs(all) do
          local tx = nil
          pcall(function() tx = info:getToX() end)
          if tx ~= nil then qUsed = qUsed + 1 end
        end
      end
    end)
    local freeQ = math.max(1, qLimit - qUsed)

    local marchLimit = 0
    pcall(function() marchLimit = xyd.getMarchSoldierNumLimit() end)
    if not marchLimit or marchLimit <= 0 then marchLimit = 200000 end

    -- все свободные войска в городе
    local am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY)
    local infos = nil
    pcall(function() infos = am:getAllArmyInfos() end)
    local avail = {}
    local availTotal = 0
    if infos then
      for _, info in pairs(infos) do
        local num, id = 0, nil
        pcall(function() num = info:getNumber() end)
        pcall(function() id = info:getID() end)
        if id and num and num > 0 and isCombatArmy(id) then
          avail[#avail + 1] = { id = id, num = num }
          availTotal = availTotal + num
        end
      end
    end

    -- доля на одну линию
    local perMarch = math.floor(availTotal / freeQ)
    local cap = math.min(perMarch, marchLimit)
    if cap < 1 then cap = math.min(availTotal, marchLimit) end

    log('TROOPS avail=' .. availTotal .. ' queues used=' .. qUsed .. '/' .. qLimit
        .. ' free=' .. freeQ .. ' per_march=' .. perMarch .. ' cap=' .. cap)

    if availTotal <= 0 then
      status('ATK: no troops')
      return
    end

    local msg = messages_pb.march_to_monster_req()
    msg.to_x = x
    msg.to_y = y

    local total, types = 0, 0
    for _, it in ipairs(avail) do
      if total >= cap then break end
      local take = math.min(it.num, cap - total)
      if take > 0 then
        local a = messages_pb.army_info()
        a.table_id = it.id
        a.army_num = take
        table.insert(msg.army_list, a)
        total = total + take
        types = types + 1
      end
    end

    if types == 0 then
      status('ATK: no troops')
      return
    end

    local ids = {}
    for _, a in ipairs(msg.army_list) do table.insert(ids, tostring(a.table_id)) end
    log('atk: send x=' .. tostring(x) .. ' y=' .. tostring(y)
        .. ' units=' .. total .. ' types=' .. types .. ' (per line ' .. cap .. ')'
        .. ' ids=' .. table.concat(ids, ','))
    xyd.Backend.get():request(xyd.mid.MARCH_TO_MONSTER, msg)
    saveStatus('criminal', true, 'марш отправлен', 'running')
    criminalMarchAt = Time.time
    log('STATUS: criminal march sent')
  end)
  if not ok then log('atk send error: ' .. tostring(err)) end
end

-- СОСТАВ ИЗ ФОРМИРОВАНИЯ: min(в формации, свободно), без защитных (cat 205)
local function buildFormationArmy(fid)
  local result, total = {}, 0
  local limit = 0
  pcall(function() limit = xyd.getMarchSoldierNumLimit() end)
  if not limit or limit <= 0 then limit = 200000 end
  local list = {}
  pcall(function()
    local fm = xyd.ModelManager.get():loadModel(xyd.ModelType.FORMATION)
    local info = fm:getInfoByID(fid)
    if info then
      for aid, a in pairs(info:getArmyList()) do
        local need = 0
        pcall(function() need = tonumber(a:getNumber()) or 0 end)
        if need > 0 then table.insert(list, { id = aid, need = need }) end
      end
    end
  end)
  local am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY)
  local freeMap = {}
  pcall(function()
    for id, info in pairs(am:getAllArmyInfos()) do
      local n = 0
      pcall(function() n = tonumber(info:getNumber()) or 0 end)
      freeMap[id] = n
    end
  end)
  -- сначала крупные отряды, чтобы влезть в лимит марша
  table.sort(list, function(a, b) return a.need > b.need end)
  for _, it in ipairs(list) do
    if total >= limit then break end
    local cat = 0
    pcall(function() cat = xyd.tables.army:getCategory(it.id) end)
    if isCombatArmy(it.id) and tonumber(cat) ~= 205 then
      local free = freeMap[it.id] or 0
      local take = math.min(it.need, free, limit - total)
      if take > 0 then
        table.insert(result, { id = it.id, num = take })
        total = total + take
      end
    end
  end
  return result, total
end

-- СОСТАВ ПО УМОЛЧАНИЮ: как игра (все свободные боевые, по уровню, до лимита)
local function buildDefaultArmy()
  local am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY)
  local list = {}
  pcall(function()
    for id, info in pairs(am:getAllArmyInfos()) do
      local n = 0
      pcall(function() n = tonumber(info:getNumber()) or 0 end)
      if n > 0 and isCombatArmy(id) then
        table.insert(list, { id = id, num = n })
      end
    end
  end)
  local armyConf = xyd.tables.army
  table.sort(list, function(a, b)
    local res = 0
    pcall(function() res = armyConf:compareLevel(a.id, b.id) end)
    if res > 0 then return true end
    if res < 0 then return false end
    local aa, bb = 0, 0
    pcall(function() aa = armyConf:getArm(a.id) or 0 end)
    pcall(function() bb = armyConf:getArm(b.id) or 0 end)
    if aa ~= bb then return aa < bb end
    return a.id < b.id
  end)
  local limit = 0
  pcall(function() limit = xyd.getMarchSoldierNumLimit() end)
  if not limit or limit <= 0 then limit = 200000 end
  local result, total = {}, 0
  for _, it in ipairs(list) do
    if total >= limit then break end
    local take = math.min(it.num, limit - total)
    if take > 0 then
      table.insert(result, { id = it.id, num = take })
      total = total + take
    end
  end
  return result, total
end

local function sendDefaultAttack(x, y, monsterID)
  local ok, err = pcall(function()
    local tili, need = 0, 0
    pcall(function() tili = playerModel():getTili() end)
    pcall(function() need = xyd.tables.monster:getUsedPower(monsterID or 0) end)
    if need and need > 0 and tili < need then
      saveStatus('criminal', false, 'нет энергии ' .. tostring(tili) .. '/' .. tostring(need), 'error')
      log('ATK-DEF: low energy ' .. tostring(tili) .. '/' .. tostring(need))
      return
    end

    local army, total = buildDefaultArmy()
    if #army == 0 then
      status('ATK-DEF: no troops')
      log('ATK-DEF: свободных войск нет')
      saveStatus('criminal', false, 'нет свободных войск', 'error')
      return
    end

    local msg = messages_pb.march_to_monster_req()
    msg.to_x = x
    msg.to_y = y
    local ids = {}
    for _, it in ipairs(army) do
      local a = messages_pb.army_info()
      a.table_id = it.id
      a.army_num = it.num
      table.insert(msg.army_list, a)
      table.insert(ids, tostring(it.id) .. 'x' .. tostring(it.num))
    end
    log('ATK-DEF: x=' .. tostring(x) .. ' y=' .. tostring(y) .. ' total=' .. tostring(total)
        .. ' [' .. table.concat(ids, ',') .. ']')
    xyd.Backend.get():request(xyd.mid.MARCH_TO_MONSTER, msg)
    local energy_after = math.max(0, tili - (need or 0))
    criminalPending = { x = x, y = y, energy = energy_after, at = Time.time }
    criminalLastSentAt = Time.time
    saveStatus('criminal', true,
      string.format('отправка x=%s y=%s · энергия %s', tostring(x), tostring(y), tostring(energy_after)),
      'running')
    criminalMarchAt = Time.time
    attackUseFormation = false
    attackUseDefault = false
    criminalDone = false
    log('STATUS: criminal march sent (default army)')
  end)
  if not ok then log('ATK-DEF error: ' .. tostring(err)) end
end

local function sendFormationAttack(x, y, monsterID, fid)
  local ok, err = pcall(function()
    local tili, need = 0, 0
    pcall(function() tili = playerModel():getTili() end)
    pcall(function() need = xyd.tables.monster:getUsedPower(monsterID or 0) end)
    if need and need > 0 and tili < need then
      saveStatus('criminal', false, 'нет энергии ' .. tostring(tili) .. '/' .. tostring(need), 'error')
      log('ATK-F1: low energy ' .. tostring(tili) .. '/' .. tostring(need))
      return
    end

    local army, total = buildFormationArmy(fid or 1)
    if #army == 0 then
      status('ATK-F1: no troops')
      log('ATK-F1: пусто — свободных войск из формирования 1 нет')
      saveStatus('criminal', false, 'нет свободных войск (формирование 1)', 'error')
      return
    end

    local msg = messages_pb.march_to_monster_req()
    msg.to_x = x
    msg.to_y = y
    local ids = {}
    for _, it in ipairs(army) do
      local a = messages_pb.army_info()
      a.table_id = it.id
      a.army_num = it.num
      table.insert(msg.army_list, a)
      table.insert(ids, tostring(it.id) .. 'x' .. tostring(it.num))
    end
    log('ATK-F1: x=' .. tostring(x) .. ' y=' .. tostring(y) .. ' total=' .. tostring(total)
        .. ' [' .. table.concat(ids, ',') .. ']')
    xyd.Backend.get():request(xyd.mid.MARCH_TO_MONSTER, msg)
    local energy_after = math.max(0, tili - (need or 0))
    criminalPending = { x = x, y = y, energy = energy_after, at = Time.time }
    criminalLastSentAt = Time.time
    saveStatus('criminal', true,
      string.format('отправка x=%s y=%s · энергия %s', tostring(x), tostring(y), tostring(energy_after)),
      'running')
    criminalMarchAt = Time.time
    attackUseFormation = false
    criminalDone = false
    log('STATUS: criminal march sent (formation 1)')
  end)
  if not ok then log('ATK-F1 error: ' .. tostring(err)) end
end

local ATTACK_SCAN_AREAS = {
  {0,0},
  {28,0}, {0,28}, {-28,0}, {0,-28},
  {28,28}, {-28,28}, {28,-28}, {-28,-28}
}
local attackCandidates = {}
local attackAreaIdx = 0

local function scanNextArea()
  attackAreaIdx = attackAreaIdx + 1
  if attackAreaIdx > #ATTACK_SCAN_AREAS then
    return false
  end
  local castle = playerModel():getCastlePos()
  local area = ATTACK_SCAN_AREAS[attackAreaIdx]
  local sx = math.max(20, math.min(1180, castle.x + area[1]))
  local sy = math.max(20, math.min(1180, castle.y + area[2]))
  local msg = messages_pb.get_surfase_info_around_point_req()
  msg.x = sx
  msg.y = sy
  msg.kingdom_id = xyd.Global.kingdomID
  msg.map_id = xyd.Global.kingdomID
  msg.map_type = MAP_TYPE_KINGDOM
  xyd.Backend.get():request(xyd.mid.GET_SURFACE_INFO_AROUND_POINT, msg)
  attackScanState = 'scanning'
  attackScanAt = Time.time
  log('atk: scan area ' .. attackAreaIdx .. ' ' .. sx .. ',' .. sy)
  return true
end

local function doAttackDirect()
  lastRetryDone = false
  if attackScanState == 'scanning' and Time.time - attackScanAt < 10 then
    status('ATK: wait...')
    return
  end
  attackCandidates = {}
  attackAreaIdx = 0
  pcall(function()
    attackTargetID = nil
    if ATK_MONSTER_LEVEL then
      pcall(function()
        attackTargetID = xyd.tables.monster:getNormalMonsterIDByLevel(ATK_MONSTER_LEVEL)
      end)
      log('atk: target level=' .. tostring(ATK_MONSTER_LEVEL) .. ' monsterID=' .. tostring(attackTargetID))
    end
  end)
  status('ATK: scanning...')
  local ok, err = pcall(scanNextArea)
  if not ok then log('atk scan error: ' .. tostring(err)) end
end

local doGather

-- ЛОГ РЕСУРСНЫХ ТОЧЕК: x, y, resource_id, resource_num, level
local function logResPoints(points, tag)
  pcall(function()
    local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/resource_points.txt", "a")
    if not f then return end
    for _, pt in ipairs(points or {}) do
      if tonumber(pt.point_type) == 13 then
        f:write(string.format("%s %s x=%s y=%s res=%s num=%s lvl=%s\n",
          os.date("%H:%M:%S"), tostring(tag),
          tostring(pt.x), tostring(pt.y),
          tostring(pt.resource_id), tostring(pt.resource_num), tostring(pt.level)))
      end
    end
    f:close()
  end)
end

local function onSurfaceInfo(event)
  pcall(function()
    local pr = event and event.params
    local pts = pr and pr.points
    if pts then logResPoints(pts, "surface") end
  end)
  if dump and dump.waiting then
    dumpHandle(event)
    return
  end
  if attackScanState == 'scanning' then
    attackScanState = 'idle'
    local okA, errA = pcall(function()
      local params = event and event.params
      local points = params and params.points
      local castle = playerModel():getCastlePos()
      local total = 0
      if points then
        for _, p in ipairs(points) do
          if p.point_type == POINT_MONSTER then
            total = total + 1
            local occ = p.occ_player_id or 0
            local mid = tonumber(p.monster_id) or 0
            local isNormal = (mid >= 9400 and mid <= 9439)
            if attackTargetID then
              isNormal = (mid == attackTargetID)
            end
            local key = tostring(p.x) .. ':' .. tostring(p.y)
            if occ == 0 and isNormal and not attackUsed[key] then
              local d = math.abs(p.x - castle.x) + math.abs(p.y - castle.y)
              if d <= ATK_MAX_DIST then
                table.insert(attackCandidates, { x = p.x, y = p.y, monsterID = p.monster_id, dist = d, key = key })
              end
            end
          end
        end
      end
      log('atk area ' .. tostring(attackAreaIdx) .. ': monsters=' .. total .. ' candidates=' .. #attackCandidates)
      if scanNextArea() then
        return
      end
      local best = nil
      for _, c in ipairs(attackCandidates) do
        if not best or c.dist < best.dist then
          best = c
        end
      end
      if best then
        log('atk: nearest ' .. tostring(best.x) .. ',' .. tostring(best.y)
            .. ' monster=' .. tostring(best.monsterID) .. ' dist=' .. tostring(best.dist))
        attackPendingPoint = { x = best.x, y = best.y, monsterID = best.monsterID }
        attackUsed[best.key] = true
        local mp = messages_pb.get_single_point_info_req()
        mp.x = best.x
        mp.y = best.y
        mp.kingdom_id = xyd.Global.kingdomID
        mp.map_id = xyd.Global.kingdomID
        mp.map_type = MAP_TYPE_KINGDOM
        xyd.Backend.get():request(xyd.mid.GET_SINGLE_POINT_INFO, mp)
        log('atk: point info requested')
      else
        status('ATK: no gangs of this level nearby')
        if criminalCycle then
          if criminalSentCount > 0 then
            saveStatus('criminal', true,
              string.format('выполнено: отправлено %d · причина остановки: цели закончились',
            criminalSentCount),
              'success')
          else
            saveStatus('criminal', false, 'нет целей', 'error')
          end
          log('CRIMINAL: stop, no target (sent=' .. tostring(criminalSentCount) .. ')')
          criminalSentCount = 0
          criminalCycle = false
          criminalDone = true
        end
      end
    end)
    if not okA then log('atk scan err: ' .. tostring(errA)) end
    return
  end
  if gatherState ~= 'scanning' then return end
  gatherState = 'idle'
  local ok, err = pcall(function()
    local params = event and event.params
    local points = params and params.points
    if not points then
      status('GATHER: no points')
      return
    end
    local castle = playerModel():getCastlePos()
    local cx, cy = castle.x, castle.y
    local best, bestDist = nil, nil
    local counts = {}
    for _, p in ipairs(points) do
      local pt = p.point_type
      counts[pt] = (counts[pt] or 0) + 1
      if pt == POINT_RESOURCE then
        local occ = p.occ_player_id or 0
        local num = p.resource_num or 0
        local key = tostring(p.x) .. ':' .. tostring(p.y)
        if occ == 0 and num > 0 and not gatherUsed[key] and not gatherBusy[key] then
          local d = math.abs(p.x - cx) + math.abs(p.y - cy)
          if not bestDist or d < bestDist then
            best, bestDist = p, d
          end
        end
      end
    end
    local parts = {}
    for k, v in pairs(counts) do table.insert(parts, tostring(k) .. '=' .. v) end
    log('scan: points=' .. #points .. ' types{' .. table.concat(parts, ',') .. '}')
    if best then
      log('scan: pick ' .. tostring(best.x) .. ',' .. tostring(best.y)
          .. ' res=' .. tostring(best.resource_id) .. ' num=' .. tostring(best.resource_num)
          .. ' dist=' .. tostring(bestDist))
      sendMarchTo(best.x, best.y, best.resource_id, best.resource_num)
    else
      gatherDir = gatherDir + 1
      if gatherDir > #GATHER_DIRS * 3 then
        gatherDir = 0
        status('GATHER: no free resource')
      else
        status('GATHER: next area ' .. gatherDir)
        gatherState = 'idle'
        doGather()
      end
    end
  end)
  if not ok then log('scan error: ' .. tostring(err)) end
end

doGather = function()
  if gatherState == 'scanning' and Time.time - gatherStartedAt < 10 then
    status('GATHER: wait...')
    return
  end
  local ok, err = pcall(function()
    local pm = playerModel()
    local castle = pm:getCastlePos()
    local dir = GATHER_DIRS[(gatherDir % #GATHER_DIRS) + 1]
    local sx = castle.x + dir[1]
    local sy = castle.y + dir[2]
    if sx < 20 then sx = 20 end
    if sy < 20 then sy = 20 end
    if sx > 1180 then sx = 1180 end
    if sy > 1180 then sy = 1180 end
    log('gather: castle=' .. tostring(castle.x) .. ',' .. tostring(castle.y)
        .. ' scan=' .. sx .. ',' .. sy .. ' dir=' .. tostring(gatherDir))
    local msg = messages_pb.get_surfase_info_around_point_req()
    msg.x = sx
    msg.y = sy
    msg.kingdom_id = xyd.Global.kingdomID
    msg.map_id = xyd.Global.kingdomID
    msg.map_type = MAP_TYPE_KINGDOM
    xyd.Backend.get():request(xyd.mid.GET_SURFACE_INFO_AROUND_POINT, msg)
    gatherState = 'scanning'
    gatherStartedAt = Time.time
    status('GATHER: scanning...')
  end)
  if not ok then log('gather error: ' .. tostring(err)) end
end

-- ЛОГ МАРШЕЙ: что игра отправляет и сколько войск свободно на базе
local function logMarch(name, msg)
  pcall(function()
    local FILES = "/sdcard/Android/data/com.yottagames.hdfy/files"
    local sent, sent_total = {}, 0
    for _, a in ipairs(msg.army_list or {}) do
      local n = tonumber(a.army_num) or 0
      sent_total = sent_total + n
      table.insert(sent, tostring(a.table_id) .. "x" .. tostring(n))
    end
    local free, free_total = {}, 0
    local am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY)
    for _, info in ipairs(am:getAllArmyInfos()) do
      local id, num = 0, 0
      pcall(function() id = info:getID() end)
      pcall(function() num = info:getNumber() end)
      free_total = free_total + (tonumber(num) or 0)
      table.insert(free, tostring(id) .. "x" .. tostring(num))
    end
    local f = io.open(FILES .. "/march_log.txt", "a")
    if f then
      f:write("[MARCH] " .. os.date("%H:%M:%S") .. " " .. tostring(name) .. "\n")
      f:write("  MONSTER/POINT: monster_id=" .. tostring(msg.monster_id)
              .. " table_id=" .. tostring(msg.table_id)
              .. " x=" .. tostring(msg.x) .. " y=" .. tostring(msg.y) .. "\n")
      f:write("  SENT total=" .. sent_total .. " [" .. table.concat(sent, ",") .. "]\n")
      f:write("  FREE total=" .. free_total .. " [" .. table.concat(free, ",") .. "]\n")
      f:close()
    end
    log("MARCHLOG " .. tostring(name) .. " sent=" .. sent_total .. " free=" .. free_total)
  end)
end

-- ПОЛНЫЙ ДАМП сетевого сообщения (для разбора логики игры)
local function dumpFull(v, depth, seen)
  depth = depth or 1
  seen = seen or {}
  if depth > 3 then return "..." end
  local tv = type(v)
  if tv ~= "table" then
    if tv == "string" then
      local s2 = v:gsub("[\r\n\t]", " ")
      if #s2 > 80 then s2 = s2:sub(1, 80) .. "..." end
      return string.format("%q", s2)
    end
    return tostring(v)
  end
  if seen[v] then return "<loop>" end
  seen[v] = true
  local parts = {}
  local n = 0
  for k, val in pairs(v) do
    n = n + 1
    if n > 40 then
      table.insert(parts, "...")
      break
    end
    table.insert(parts, tostring(k) .. "=" .. dumpFull(val, depth + 1, seen))
  end
  seen[v] = nil
  return "{" .. table.concat(parts, ",") .. "}"
end

-- сериализация protobuf-сообщения игры: {имя_поля=значение}
local function dumpProto(v, depth)
  depth = depth or 1
  if depth > 4 then return "..." end
  local tv = type(v)
  if tv ~= "table" then
    if tv == "string" then
      local s2 = v:gsub("[\r\n\t]", " ")
      if #s2 > 60 then s2 = s2:sub(1, 60) .. "..." end
      return string.format("%q", s2)
    end
    return tostring(v)
  end
  local parts = {}
  if v._fields ~= nil then
    -- protobuf message
    local n = 0
    for fd, val in pairs(v._fields) do
      n = n + 1
      if n > 30 then table.insert(parts, "...") break end
      local name = (type(fd) == "table" and fd.name) or tostring(fd)
      table.insert(parts, tostring(name) .. "=" .. dumpProto(val, depth + 1))
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  -- обычная таблица/массив
  local n = 0
  for k, val in pairs(v) do
    if type(k) ~= "table" then
      n = n + 1
      if n > 30 then table.insert(parts, "...") break end
      table.insert(parts, tostring(k) .. "=" .. dumpProto(val, depth + 1))
    end
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

local function netLog(kind, name, value)
  pcall(function()
    local line = os.date("%H:%M:%S") .. " " .. kind .. " " .. tostring(name)
                 .. " " .. dumpProto(value)
    if #line > 4000 then line = line:sub(1, 4000) .. "..." end
    local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/network_log.txt", "a")
    if f then
      f:write(line .. "\n")
      f:close()
    end
  end)
end

-- ДАМП ВИДОВ МОНСТРОВ: уличные + наёмники (элитные)
local function dumpMonsters()
  local ok, err = pcall(function()
    local mt = xyd.tables.monster
    local FILES = "/sdcard/Android/data/com.yottagames.hdfy/files"
    local parts = {}

    -- уличные банды: 9400..9439
    local street = {}
    for id = 9400, 9439 do
      local lv, nm = 0, ""
      pcall(function() lv = mt:getLevel(id) end)
      pcall(function() nm = mt:getName(id) end)
      if lv and tonumber(lv) and tonumber(lv) > 0 then
        local tr = _G.__ or _G._
        if type(tr) == "function" then pcall(function() nm = tr(nm) end) end
        table.insert(street, string.format('{"id":%s,"level":%s,"name":"%s"}',
          tostring(id), tostring(lv), tostring(nm):gsub('"', "'")))
      end
    end
    table.insert(parts, '"street":[' .. table.concat(street, ",") .. ']')

    -- наёмники (элитные): OutstandMonsterType
    local mercs = {}
    if xyd.OutstandMonsterConf then
      for tname, conf in pairs(xyd.OutstandMonsterConf) do
        if conf.monsterIDs then
          local items = {}
          for _, mid in ipairs(conf.monsterIDs) do
            local lv, nm = 0, ""
            pcall(function() lv = mt:getLevel(mid) end)
            pcall(function() nm = mt:getName(mid) end)
            local tr = _G.__ or _G._
            if type(tr) == "function" then pcall(function() nm = tr(nm) end) end
            table.insert(items, string.format('{"id":%s,"level":%s,"name":"%s"}',
              tostring(mid), tostring(lv), tostring(nm):gsub('"', "'")))
          end
          local tn = tostring(conf.name or tname)
          local tr = _G.__ or _G._
          if type(tr) == "function" then pcall(function() tn = tr(tn) end) end
          table.insert(mercs, string.format('{"type":%s,"name":"%s","monsters":[%s]}',
            tostring(tname), tostring(tn):gsub('"', "'"), table.concat(items, ",")))
        end
      end
    end
    table.insert(parts, '"mercenaries":[' .. table.concat(mercs, ",") .. ']')

    -- максимальный уровень монстров в королевстве
    local maxLv = 0
    pcall(function()
      local km = xyd.ModelManager.get():loadModel(xyd.ModelType.KINGDOM)
      local maxId = km:getMaxMonsterID()
      maxLv = mt:getLevel(maxId) or 0
    end)
    table.insert(parts, '"kingdom_max_level":' .. tostring(maxLv))

    local out = "{" .. table.concat(parts, ",") .. "}"
    local f = io.open(FILES .. "/monsters_dump.json", "wb")
    if f then f:write(out); f:close() end
    log("MONSTERS DUMP OK len=" .. #out)
  end)
  if not ok then log("monsters dump err: " .. tostring(err)) end
end

-- ЛОГ УВЕДОМЛЕНИЙ: окна и их тексты
local UILOG = "/sdcard/Android/data/com.yottagames.hdfy/files/uilog.txt"

local function uilog(kind, name, texts, extra)
  if QUIET_START and kind ~= "READY" then return end
  pcall(function()
    local line = os.date("%H:%M:%S") .. " " .. kind .. " " .. tostring(name)
    if texts and #texts > 0 then
      line = line .. " | texts: [" .. table.concat(texts, " | ") .. "]"
    end
    if extra and extra ~= "" then line = line .. " | " .. tostring(extra) end
    local f = io.open(UILOG, "a")
    if f then
      f:write(line .. "\n")
      f:close()
    end
    log("UILOG " .. line)
  end)
end

local function isNotifyWindow(nm)
  local n = string.lower(tostring(nm or ""))
  local list = {
    "common_tip_window", "common_msg_window", "loading_window",
    "login_window", "reconnect", "kick", "ban", "network",
    "disconnect", "error",
  }
  for _, w in ipairs(list) do
    if n == w or n:find(w, 1, true) then return true end
  end
  return false
end

local function dumpWindowTexts(nm)
  local texts = {}
  pcall(function()
    local w = xyd.WindowManager.get():getWindow(nm)
    if not w then return end
    local go = nil
    pcall(function() go = w.gameObject end)
    if not go then return end
    local labels = collect(go.transform, typeof(UILabel), 80)
    for _, l in ipairs(labels) do
      local txt = nil
      pcall(function() txt = l.text end)
      if txt and tostring(txt) ~= "" then
        table.insert(texts, tostring(txt))
      end
    end
  end)
  return texts
end

-- ДАМП ТАБЛИЦ: список xyd.tables + примеры id
local function dumpTables()
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/tables_dump.txt", "w")
  if not f then
    log('dumpTables: cannot open file')
    return
  end
  local names = {}
  pcall(function()
    for k in pairs(xyd.tables) do
      table.insert(names, tostring(k))
    end
  end)
  table.sort(names)
  f:write("TABLES=" .. tostring(#names) .. "\n")
  for _, name in ipairs(names) do
    local line = "TABLE " .. name
    local tb = nil
    pcall(function() tb = xyd.tables[name] end)
    if tb then
      local ids = nil
      pcall(function()
        if tb.getIDs then ids = tb:getIDs() end
      end)
      if ids and type(ids) == "table" then
        line = line .. " ids=" .. tostring(#ids)
        local samples = {}
        for i = 1, math.min(#ids, 6) do
          local id = ids[i]
          local nm, lv = nil, nil
          pcall(function() if tb.getName then nm = tb:getName(id) end end)
          pcall(function() if tb.getLevel then lv = tb:getLevel(id) end end)
          table.insert(samples, tostring(id) .. ":" .. tostring(nm) .. "@" .. tostring(lv))
        end
        line = line .. " sample=[" .. table.concat(samples, ",") .. "]"
      end
    else
      line = line .. " (nil)"
    end
    f:write(line .. "\n")
  end
  f:close()
  log('dumpTables: ok, tables=' .. tostring(#names))
end

-- ДАМП: строка id=1006 во всех таблицах (поля)
local function dumpRow1006()
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/row1006_dump.txt", "w")
  if not f then return end
  local names = {}
  pcall(function()
    for k in pairs(xyd.tables) do table.insert(names, tostring(k)) end
  end)
  table.sort(names)
  for _, name in ipairs(names) do
    local tb = nil
    pcall(function() tb = xyd.tables[name] end)
    if tb then
      local ids = nil
      pcall(function() if tb.getIDs then ids = tb:getIDs() end end)
      if ids and type(ids) == "table" then
        local has = false
        for _, id in ipairs(ids) do
          if tostring(id) == "1006" then has = true break end
        end
        if has then
          f:write("== TABLE " .. name .. "\n")
          local keys = nil
          pcall(function() keys = tb.data_ and tb.data_.keys end)
          if keys then
            for key, idx in pairs(keys) do
              local val = nil
              pcall(function() val = tb:getRawData(1006, key) end)
              f:write("  " .. tostring(key) .. " = " .. tostring(val) .. "\n")
            end
          else
            f:write("  (no keys)\n")
          end
        end
      end
    end
  end
  f:close()
  log('dumpRow1006: ok')
end

-- ДАМП ИНВЕНТАРЯ: все предметы (id, кол-во, тип, имя)
function dumpEnergyItems()   -- глобальная (лимит локальных)
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/energy_items.json", "w")
  if not f then return end
  local parts = {}
  pcall(function()
    local it = xyd.tables.item
    for id = 21000000, 21000999 do
      local nm = ""
      pcall(function() nm = it:getName(id) end)
      local tr = _G.__ or _G._
      if type(tr) == "function" then pcall(function() nm = tr(nm) end) end
      local low = tostring(nm or ""):lower()
      if low:find("энерг") or low:find("energy") then
        nm = tostring(nm):gsub('"', "'")
        table.insert(parts, string.format('{"id":%s,"name":"%s"}', tostring(id), nm))
      end
    end
  end)
  f:write('{"energy_items":[' .. table.concat(parts, ",") .. ']}')
  f:close()
  log('dumpEnergyItems: ' .. tostring(#parts))
end

local function dumpInventory()
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/inventory_dump.json", "w")
  if not f then log('dumpInventory: cannot open') return end
  local parts = {}
  pcall(function()
    local bp = playerModel():getBackpack()
    for _, v in ipairs(bp.items_ or {}) do
      local id = tonumber(v.itemID) or 0
      local num = tonumber(v.itemNum) or 0
      local nm, tp = "", 0
      pcall(function()
        nm = xyd.tables.item:getName(id)
        local okTr, tr = pcall(function() return __(nm) end)
        if okTr and tr and tr ~= "" then nm = tr end
      end)
      pcall(function() tp = xyd.tables.item:getType(id) end)
      nm = tostring(nm or ""):gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', ' ')
      table.insert(parts, string.format('{"id":%d,"num":%d,"type":%s,"name":"%s"}',
        id, num, tostring(tp or 0), nm))
    end
  end)
  f:write('{"items":[' .. table.concat(parts, ",") .. ']}')
  f:close()
  log('dumpInventory: items=' .. tostring(#parts))
end

-- ДАМП УСИЛЕНИЙ: по категориям - здания и остаток удвоения
local function dumpDoubles()
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/double_dump.json", "w")
  if not f then log('dumpDoubles: cannot open') return end
  local parts = {}
  local conf = {
    { item = 21000001, cat = xyd.CityBuildingType.LOGGING_FIELD, name = "Карго" },
    { item = 21000002, cat = xyd.CityBuildingType.FARM_LAND, name = "Наличные" },
    { item = 21000003, cat = xyd.CityBuildingType.IRON_ORE_FIELD, name = "Амуниция" },
    { item = 21000004, cat = xyd.CityBuildingType.MITHRIL_FIELD, name = "Металл" },
    { item = 21057228, cat = xyd.CityBuildingType.CHIP_FACTORY, name = "Чипы" },
    { item = 21060448, cat = xyd.CityBuildingType.CIVI_BANK, name = "Civi банк 1" },
    { item = 21060879, cat = xyd.CityBuildingType.CIVI_BANK, name = "Civi банк 2" },
  }
  pcall(function()
    local bm = xyd.ModelManager.get():loadModel(xyd.ModelType.BUILDING)
    local now = xyd.getServerTime()
    for _, d in ipairs(conf) do
      local items, cnt = {}, 0
      pcall(function()
        local infos = bm:getBuildingInfosByCategory(d.cat) or {}
        for _, info in ipairs(infos) do
          local bid = 0
          pcall(function() bid = info:getID() end)
          local endT = nil
          pcall(function() endT = info:getDoubleEndTime() end)
          local remain = 0
          if endT and endT > now then remain = endT - now end
          cnt = cnt + 1
          local tid, lvl, st, nm = 0, 0, -1, ""
          pcall(function() tid = info:getTableID() end)
          pcall(function() lvl = info:getLevel() end)
          pcall(function() st = info:getStatus() end)
          pcall(function()
            nm = xyd.tables.buildings:getName(tid)
            local okT, tr = pcall(function() return __(nm) end)
            if okT and tr and tr ~= "" then nm = tr end
          end)
          nm = tostring(nm or ""):gsub('"', "'")
          tid = tonumber(tid) or 0
          lvl = tonumber(lvl) or 0
          st = tonumber(st) or -1
          table.insert(items, string.format(
            '{"id":%d,"remain":%d,"tid":%d,"lvl":%d,"status":%d,"name":"%s"}',
            bid, remain, tid, lvl, st, nm))
        end
      end)
      local okCat, errCat = pcall(function()
        table.insert(parts, string.format(
          '{"item":%d,"cat":%d,"name":"%s","count":%d,"buildings":[%s]}',
          d.item, d.cat, d.name, cnt, table.concat(items, ",")))
      end)
      if not okCat then log('dumpDoubles cat=' .. tostring(d.name) .. ' err=' .. tostring(errCat)) end
    end
  end)
  f:write('{"doubles":[' .. table.concat(parts, ",") .. ']}')
  f:close()
  log('dumpDoubles: cats=' .. tostring(#parts))
end

-- ===== УСИЛЕНИЯ ПРОИЗВОДСТВА (двойное производство) =====
local BUFF_ITEMS = nil
local function getBuffItems()
  if BUFF_ITEMS then return BUFF_ITEMS end
  BUFF_ITEMS = {
    { key = "boost_cargo", item = 21000001, cat = xyd.CityBuildingType.LOGGING_FIELD, name = "Центр Карго" },
    { key = "boost_cash",  item = 21000002, cat = xyd.CityBuildingType.FARM_LAND, name = "Денежный центр" },
    { key = "boost_ammo",  item = 21000003, cat = xyd.CityBuildingType.IRON_ORE_FIELD, name = "Склад амуниции" },
    { key = "boost_metal", item = 21000004, cat = xyd.CityBuildingType.MITHRIL_FIELD, name = "Металлургический завод" },
    { key = "boost_chips", item = 21057228, cat = xyd.CityBuildingType.CHIP_FACTORY, name = "Отель Киллеров" },
    { key = "boost_civi",  item = 21060448, cat = xyd.CityBuildingType.CIVI_BANK, name = "Бизнес район" },
  }
  return BUFF_ITEMS
end

local buffPending = nil
local buffsDone = false

local function collectBuffPlan(st)
  local plan, missing, haveMap = {}, {}, {}
  local bm = nil
  pcall(function() bm = xyd.ModelManager.get():loadModel(xyd.ModelType.BUILDING) end)
  if not bm then return plan, missing, haveMap end
  local now = xyd.getServerTime()
  local bp = nil
  pcall(function() bp = playerModel():getBackpack() end)
  local need = {}
  for _, t in ipairs(getBuffItems()) do
    if st[t.key] == true then
      local free = {}
      pcall(function()
        for _, info in ipairs(bm:getBuildingInfosByCategory(t.cat) or {}) do
          local stt = -1
          pcall(function() stt = info:getStatus() end)
          local endT = nil
          pcall(function() endT = info:getDoubleEndTime() end)
          if stt == xyd.CityBuildingStatus.FREE and (not endT or endT <= now) then
            table.insert(free, info)
          end
        end
      end)
      if #free > 0 then
        table.sort(free, function(a, b)
          local la, lb = 0, 0
          pcall(function() la = a:getLevel() end)
          pcall(function() lb = b:getLevel() end)
          return la > lb
        end)
        for _, info in ipairs(free) do
          local bid = 0
          pcall(function() bid = info:getID() end)
          if bid > 0 then
            table.insert(plan, { item = t.item, bid = bid, name = t.name })
            need[t.item] = (need[t.item] or 0) + 1
          end
        end
      end
    end
  end
  for item, cnt in pairs(need) do
    local have = 0
    pcall(function() if bp then have = bp:getItemNum(item) end end)
    haveMap[item] = have
    if have < cnt then
      local nm = tostring(item)
      pcall(function()
        nm = xyd.tables.item:getName(item)
        local okT, tr = pcall(function() return __(nm) end)
        if okT and tr and tr ~= "" then nm = tr end
      end)
      table.insert(missing, { item = item, name = nm, need = cnt, have = have })
    end
  end
  return plan, missing, haveMap
end

-- множество зданий (все категории), у которых усиления нет
local function collectFreeSet()
  local set = {}
  local bm = nil
  pcall(function() bm = xyd.ModelManager.get():loadModel(xyd.ModelType.BUILDING) end)
  if not bm then return set end
  local now = xyd.getServerTime()
  for _, t in ipairs(getBuffItems()) do
    pcall(function()
      for _, info in ipairs(bm:getBuildingInfosByCategory(t.cat) or {}) do
        local stt = -1
        pcall(function() stt = info:getStatus() end)
        local endT = nil
        pcall(function() endT = info:getDoubleEndTime() end)
        if stt == xyd.CityBuildingStatus.FREE and (not endT or endT <= now) then
          local bid = 0
          pcall(function() bid = info:getID() end)
          if bid > 0 then set[bid] = true end
        end
      end
    end)
  end
  return set
end

local function missingText(missing)
  local parts = {}
  for _, m in ipairs(missing) do
    table.insert(parts, string.format('%s: нужно %d, есть %d',
      tostring(m.name), m.need, m.have))
  end
  return table.concat(parts, '; ')
end

local function doBuffsTick(st)
  if not botFlagExists() then buffsDone = false; buffPending = nil; return end
  if not st or st.buffs ~= true then buffsDone = false; buffPending = nil; return end
  if buffsDone then return end
  if not gameReady() then return end

  -- ждём подтверждения по отправленным зданиям
  if buffPending then
    local freeSet = collectFreeSet()
    local left = 0
    for _, bid in ipairs(buffPending.bids) do
      if freeSet[bid] then left = left + 1 end
    end
    if left == 0 then
      if buffPending.missing ~= "" then
        saveStatus('buffs', false,
          'частично: усилено ' .. tostring(buffPending.sent)
          .. ' · не хватило: ' .. buffPending.missing, 'error')
      else
        saveStatus('buffs', true,
          'выполнено: усилено зданий ' .. tostring(buffPending.sent), 'success')
      end
      log('BUFFS: done sent=' .. tostring(buffPending.sent) .. ' left=0')
      buffsDone = true
      buffPending = nil
    elseif Time.time - buffPending.at > 15 then
      local txt = 'не подтверждено: без усиления ' .. tostring(left) .. ' зданий'
      if buffPending.missing ~= "" then
        txt = txt .. ' · не хватило: ' .. buffPending.missing
      end
      saveStatus('buffs', false, txt, 'error')
      log('BUFFS: not confirmed left=' .. tostring(left))
      buffsDone = true
      buffPending = nil
    else
      saveStatus('buffs', true,
        'отправлено ' .. tostring(buffPending.sent) .. ', ждём подтверждения', 'running')
    end
    return
  end

  local plan, missing, haveMap = collectBuffPlan(st)
  local missTxt = missingText(missing)

  -- берём в работу столько зданий, сколько хватает предметов
  local left = {}
  for item, have in pairs(haveMap or {}) do left[item] = have end
  local doPlan = {}
  for _, p in ipairs(plan) do
    local h = left[p.item] or 0
    if h > 0 then
      table.insert(doPlan, p)
      left[p.item] = h - 1
    end
  end

  if #doPlan == 0 then
    if missTxt ~= "" then
      saveStatus('buffs', false, 'не хватает предметов: ' .. missTxt, 'error')
      log('BUFFS: no items: ' .. missTxt)
    else
      saveStatus('buffs', true, 'все выбранные здания уже усилены', 'success')
      log('BUFFS: nothing to do (all boosted)')
    end
    buffsDone = true
    return
  end

  local sent, bids = 0, {}
  for _, p in ipairs(doPlan) do
    local ok = pcall(function()
      local msg = messages_pb.double_resource_production_req()
      msg.building_id = p.bid
      msg.is_gold = 0
      msg.cost_item_id = p.item
      xyd.Backend.get():request(xyd.mid.DOUBLE_RESOURCE_PRODUCTION, msg)
    end)
    if ok then
      sent = sent + 1
      table.insert(bids, p.bid)
    end
  end
  buffPending = { at = Time.time, sent = sent, bids = bids, missing = missTxt }
  saveStatus('buffs', true,
    'отправлено ' .. tostring(sent) .. ' усилений, ждём подтверждения', 'running')
  log('BUFFS: sent ' .. tostring(sent) .. ' of ' .. tostring(#plan)
      .. ' missing=' .. missTxt)
end

-- ===== VIP: ежедневный сбор очков + продление статуса =====
local VIP_ITEMS = {
  { id = 21040001, sec = 86400, name = "1 день VIP" },
  { id = 21040005, sec = 3600,  name = "1 час VIP" },
  { id = 21040004, sec = 1800,  name = "30 минут VIP" },
}

local function fmtDur(sec)
  sec = math.max(0, math.floor(tonumber(sec) or 0))
  local d = math.floor(sec / 86400)
  local h = math.floor((sec % 86400) / 3600)
  local m = math.floor((sec % 3600) / 60)
  if d > 0 then return d .. "д " .. h .. "ч" end
  if h > 0 then return h .. "ч " .. m .. "м" end
  return m .. "м"
end

local vipDone = false
local vipSignAt = nil
local vipRenewAt = nil
local vipSignDone = false
local vipRenewDone = false
local vipSignText = ""
local vipRenewText = ""
local vipSignReqAt = nil
local vipTarget = 0

local function doVipTick(st)
  if not botFlagExists() then
    vipDone = false; vipSignAt = nil; vipRenewAt = nil
    vipSignDone = false; vipRenewDone = false; vipSignReqAt = nil
    return
  end
  if not st or st.vip ~= true then
    vipDone = false; vipSignAt = nil; vipRenewAt = nil
    vipSignDone = false; vipRenewDone = false; vipSignReqAt = nil
    return
  end
  if vipDone then return end
  if not gameReady() then return end

  local p = playerModel()
  local now = xyd.getServerTime()

  -- ---------- ежедневный сбор VIP очков ----------
  if st.vip_daily_sign == true and not vipSignDone then
    local signed = false
    pcall(function() signed = p:isTodayVipSigned() and true or false end)
    if signed then
      local days = 0
      pcall(function() days = p:getCurVipSignDays() or 0 end)
      vipSignText = "VIP очки собраны ранее (серия " .. tostring(days) .. " дн.)"
      vipSignDone = true
      log('VIP: already signed today')
    elseif not vipSignReqAt then
      local ok = pcall(function()
        local msg = messages_pb.get_vip_sign_reward_req()
        xyd.Backend.get():request(xyd.mid.GET_VIP_SIGN_REWARD, msg)
      end)
      vipSignReqAt = Time.time
      log('VIP: sign request sent ok=' .. tostring(ok))
      saveStatus('vip', true, 'собираю VIP очки…', 'running')
      return
    elseif Time.time - vipSignReqAt > 8 then
      vipSignText = "VIP очки собраны"
      vipSignDone = true
      log('VIP: sign sent (not confirmed by data)')
    else
      saveStatus('vip', true, 'собираю VIP очки…', 'running')
      return
    end
  elseif st.vip_daily_sign ~= true then
    vipSignDone = true
    vipSignText = ""
  end

  -- ---------- продление VIP ----------
  if st.vip_auto_renew == true and not vipRenewDone then
    local endT = 0
    pcall(function() endT = p:getVipEndTime() or 0 end)

    -- ждём подтверждения продления
    if vipRenewAt then
      if endT >= vipTarget then
        vipRenewText = "VIP продлён: активен " .. fmtDur(endT - now)
        vipRenewDone = true
        vipRenewAt = nil
        log('VIP: renew confirmed, end=' .. tostring(endT))
      elseif Time.time - vipRenewAt > 12 then
        vipRenewText = "VIP активен " .. fmtDur(endT - now) .. " (продление не подтверждено)"
        vipRenewDone = true
        vipRenewAt = nil
        log('VIP: renew not confirmed')
      else
        saveStatus('vip', true, 'продление VIP: ждём подтверждения', 'running')
        return
      end
    else
      local rest = endT - now
      if rest > 86400 then
        vipRenewText = "VIP активен на " .. fmtDur(rest)
        vipRenewDone = true
        log('VIP: active ' .. fmtDur(rest))
      else
        local need = math.max(0, 86400 - rest)
        local bp = nil
        pcall(function() bp = playerModel():getBackpack() end)
        local plan, sum = {}, 0
        for _, it in ipairs(VIP_ITEMS) do
          if sum >= need then break end
          local have = 0
          pcall(function() if bp then have = bp:getItemNum(it.id) or 0 end end)
          if have > 0 then
            local take = math.ceil((need - sum) / it.sec)
            if take > have then take = have end
            if take > 0 then
              table.insert(plan, { id = it.id, count = take, sec = it.sec })
              sum = sum + take * it.sec
            end
          end
        end
        if sum < need then
          local lack = need - sum
          saveStatus('vip', false,
            'VIP осталось ' .. fmtDur(rest) .. ' · не хватает предметов для продления (нужно ещё '
            .. fmtDur(lack) .. ')', 'error')
          log('VIP: no items, rest=' .. tostring(rest) .. ' lack=' .. tostring(lack))
          vipDone = true
          return
        end
        vipTarget = endT + sum
        for _, it in ipairs(plan) do
          pcall(function()
            local msg = messages_pb.use_resource_item_req()
            msg.item_id = it.id
            msg.item_num = it.count
            xyd.Backend.get():request(xyd.mid.USE_RESOURCE_ITEM, msg)
          end)
          log('VIP: use item ' .. tostring(it.id) .. ' x' .. tostring(it.count))
        end
        vipRenewAt = Time.time
        saveStatus('vip', true, 'продлеваю VIP на ' .. fmtDur(sum) .. '…', 'running')
        return
      end
    end
  elseif st.vip_auto_renew ~= true then
    vipRenewDone = true
    vipRenewText = ""
  end

  -- ---------- итог ----------
  if vipSignDone and vipRenewDone then
    local parts = {}
    if vipSignText ~= "" then table.insert(parts, vipSignText) end
    if vipRenewText ~= "" then table.insert(parts, vipRenewText) end
    local txt = #parts > 0 and table.concat(parts, " · ") or "VIP: нет действий"
    saveStatus('vip', true, txt, 'success')
    log('VIP: done: ' .. txt)
    vipDone = true
  end
end

-- ===== КЛАН: инвестиции в рекомендованные технологии =====
CLAN = { done = false, sent = 0, at = nil, max = 30, reqAt = 0, reqCount = 0, noRes = false, firstReqAt = nil }

function clanResHave(resID)
  local have = 0
  pcall(function()
    if resID == 5 then
      have = playerModel():getGold() or 0
    else
      local key = nil
      if resID == 0 then key = xyd.ResourceType.WOOD
      elseif resID == 1 then key = xyd.ResourceType.MITHRIL
      elseif resID == 2 then key = xyd.ResourceType.IRON
      elseif resID == 3 then key = xyd.ResourceType.FOOD end
      if key then have = playerModel():getResourceByKey(key) or 0 end
    end
  end)
  return have
end

function clanPick(am, ai, st)
  local cats = {}
  pcall(function() cats = ai:getSortedRecommendCategory() end)
  for _, key in ipairs(cats or {}) do
    local isActive = key:find("_1") ~= nil
    local base = key:gsub("_[01]$", "")
    base = tonumber(base) or base
    local techID = nil
    if isActive then
      -- активный навык: skillID из activeSkills_
      pcall(function()
        local s = ai.activeSkills_ and ai.activeSkills_[base]
        if s then techID = s.skillID end
      end)
    else
      -- обычная технология: из canDonateTechs_
      pcall(function()
        local t = ai:getTechInfoByCategory(base)
        if t then techID = t.techID end
      end)
      if not techID then
        pcall(function() techID = am:getTechIDByCategory(base) end)
      end
    end
    if techID then
      local gear = nil
      pcall(function() gear = ai:getDonateGear(techID, isActive) end)
      if gear and #gear >= 3 then
        local desc = {}
        for i = 1, 3 do
          local g = gear[i]
          desc[i] = (g and g.resID) and (tostring(g.resID) .. "x" .. tostring(g.resNum)) or "nil"
        end
        log("CLAN pick base=" .. tostring(base) .. " tech=" .. tostring(techID)
            .. " active=" .. tostring(isActive) .. " gear=[" .. table.concat(desc, ",") .. "]")
        local anyType = false
        for kind = 3, 1, -1 do
          local g = gear[kind]
          local ok = false
          if g and g.resID then
            anyType = true
            ok = true
            if g.resID == 5 and st.clan_gold ~= true then ok = false end
            if ok and clanResHave(g.resID) < (g.resNum or 0) then ok = false end
          end
          if ok then return techID, isActive, kind end
        end
        if not anyType or true then
          CLAN.noRes = true
        end
      else
        log("CLAN pick base=" .. tostring(base) .. " tech=" .. tostring(techID) .. " gear=nil")
        return techID, isActive, "need"
      end
    else
      log("CLAN pick base=" .. tostring(base) .. " techID=nil")
    end
  end
  return nil
end

-- ожидание свободных линий криминала (не больше 3 минут)
CRIM_LINES_WAIT = { at = nil }

function doClanTick(st)
  if not botFlagExists() then CLAN.done = false; CLAN.sent = 0; CLAN.at = nil; CLAN.reqCount = 0; CLAN.reqAt = 0; CLAN.firstReqAt = nil; CLAN.noRes = false; CLAN.limitReached = false; CLAN.newAlliance = false; return end
  if not st or st.clan ~= true or st.clan_invest ~= true then
    CLAN.done = false; CLAN.sent = 0; CLAN.at = nil; CLAN.limitReached = false; CLAN.newAlliance = false; return
  end
  if CLAN.done then return end
  if not gameReady() then return end

  -- новый аккаунт (uid сменился) -> сброс состояния клана, включая лимит
  local uidNow = nil
  pcall(function() uidNow = tostring(playerModel():getPlayerID() or "") end)
  if CLAN.uid ~= uidNow then
    CLAN.uid = uidNow
    CLAN.done = false
    CLAN.sent = 0
    CLAN.limitReached = false
    CLAN.newAlliance = false
    CLAN.noRes = false
    CLAN.reqCount = 0
    CLAN.reqAt = 0
    CLAN.firstReqAt = nil
    log('CLAN: new account, state reset')
  end

  if CLAN.newAlliance then
    saveStatus('clan', false,
      'новый клан: пожертвования недоступны первые 4 часа после вступления', 'error')
    log('CLAN: stop, new alliance')
    CLAN.done = true
    return
  end

  if CLAN.limitReached then
    saveStatus('clan', true,
      'лимит инвестиций исчерпан (4 часа) · сделано ' .. tostring(CLAN.sent), 'success')
    log('CLAN: stop, limit reached')
    CLAN.done = true
    return
  end

  if CLAN.at and Time.time - CLAN.at < 1.5 then
    saveStatus('clan', true, 'инвестиции: отправлено ' .. tostring(CLAN.sent) .. ', ждём', 'running')
    return
  end
  CLAN.at = nil

  local am, ai = nil, nil
  pcall(function()
    am = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_ALLIANCE)
    ai = am.aiTechInfo_
  end)
  if not am or not ai then
    saveStatus('clan', false, 'нет данных альянса', 'error')
    CLAN.done = true
    return
  end

  -- не в клане? клановые функции не выполняем
  local aiID = 0
  pcall(function() aiID = tonumber(am:getAiID()) or 0 end)
  if aiID == 0 then
    saveStatus('clan', false, 'не в клане', 'error')
    log('CLAN: not in alliance (aiID=0)')
    CLAN.done = true
    return
  end

  -- нет рекомендаций? запрашиваем данные альянса
  local cats = {}
  pcall(function() cats = ai:getSortedRecommendCategory() end)
  if #cats == 0 then
    if Time.time - (CLAN.reqAt or 0) > 5 then
      CLAN.reqAt = Time.time
      if not CLAN.firstReqAt then CLAN.firstReqAt = Time.time end
      CLAN.reqCount = (CLAN.reqCount or 0) + 1
      pcall(function()
        local msg = messages_pb.get_alliance_tech_info_req()
        xyd.Backend.get():request(xyd.mid.GET_ALLIANCE_TECH_INFO, msg)
      end)
      log('CLAN: request tech info #' .. tostring(CLAN.reqCount))
    end
    if (CLAN.reqCount or 0) >= 3 and Time.time - (CLAN.firstReqAt or 0) > 10 then
      saveStatus('clan', false, 'нет рекомендованных инвестиций', 'error')
      log('CLAN: no recommendations after 3 requests')
      CLAN.done = true
      CLAN.firstReqAt = nil
      CLAN.reqCount = 0
      CLAN.reqAt = 0
    else
      saveStatus('clan', true, 'получаю данные клана…', 'running')
    end
    return
  end

  local techID, isActive, kind = clanPick(am, ai, st)
  if techID == nil then
    if not CLAN.dumped then
      CLAN.dumped = true
      pcall(dumpClan)
      log('CLAN: no target, dump saved')
    end
    if CLAN.sent > 0 then
      saveStatus('clan', true, 'выполнено: инвестиций ' .. tostring(CLAN.sent), 'success')
    elseif CLAN.noRes then
      saveStatus('clan', false, 'нет ресурсов для инвестирования', 'error')
      log('CLAN: no resources for donate')
    else
      saveStatus('clan', false, 'нет рекомендованных инвестиций', 'error')
      log('CLAN: no recommended donations')
    end
    CLAN.done = true
    return
  end

  if kind == "need" then
    pcall(function()
      local msg = messages_pb.get_donate_gear_need_req()
      msg.tech_id = techID
      xyd.Backend.get():request(xyd.mid.GET_DONATE_GEAR_NEED, msg)
    end)
    CLAN.at = Time.time
    saveStatus('clan', true, 'инвестиции: запрашиваю данные…', 'running')
    return
  end

  local rest = -1
  pcall(function() rest = ai:getRestDonateTimes() end)
  if rest == 0 then
    saveStatus('clan', true,
      'лимит инвестиций исчерпан (4 часа) · сделано ' .. tostring(CLAN.sent), 'success')
    log('CLAN: stop, rest donate times = 0')
    CLAN.done = true
    return
  end

  local ok = pcall(function()
    local msg = messages_pb.donate_alli_tech_req()
    msg.tech_id = techID
    msg.donate_type = kind
    if isActive then msg.is_active = true end
    xyd.Backend.get():request(xyd.mid.DONATE_ALLI_TECH, msg)
  end)
  if ok then
    CLAN.sent = CLAN.sent + 1
    CLAN.at = Time.time
    log('CLAN: donate tech=' .. tostring(techID) .. ' type=' .. tostring(kind)
        .. ' active=' .. tostring(isActive))
    if CLAN.sent >= CLAN.max then
      saveStatus('clan', true, 'выполнено: инвестиций ' .. tostring(CLAN.sent), 'success')
      CLAN.done = true
    else
      saveStatus('clan', true, 'инвестирую (тип ' .. tostring(kind) .. '), всего ' .. tostring(CLAN.sent), 'running')
    end
  else
    saveStatus('clan', false, 'ошибка отправки инвестиции', 'error')
    CLAN.done = true
  end
end

-- ДАМП КЛАНА: рекомендации, донат-данные
function dumpClan()
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/clan_dump.json", "w")
  if not f then return end
  local parts = {}
  pcall(function()
    local am = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_ALLIANCE)
    local ai = am.aiTechInfo_
    local cats = {}
    pcall(function() cats = ai:getSortedRecommendCategory() end)
    local rec = {}
    pcall(function()
      for k, v in pairs(ai.aiTechRecommendCate_ or {}) do
        table.insert(rec, '{"key":"' .. tostring(k) .. '"}')
      end
    end)
    table.insert(parts, '{"recommend":[' .. table.concat(rec, ",") .. ']}')
    -- что лежит в canDonateTechs_ и activeSkills_
    local cd = {}
    pcall(function()
      for tid, t in pairs(ai.canDonateTechs_ or {}) do
        table.insert(cd, string.format('{"tech":%d,"stage":%s,"progress":%s}',
          tid, tostring(t.stage or 0), tostring(t.progress or 0)))
      end
    end)
    table.insert(parts, '{"canDonate":[' .. table.concat(cd, ",") .. ']}')
    local sk = {}
    pcall(function()
      for c, v in pairs(ai.activeSkills_ or {}) do
        table.insert(sk, string.format('{"cat":%s,"skill":%s}', tostring(c), tostring(v.skillID)))
      end
    end)
    table.insert(parts, '{"activeSkills":[' .. table.concat(sk, ",") .. ']}')
    local ft = 0
    pcall(function() for _ in pairs(ai.finishedTechs_ or {}) do ft = ft + 1 end end)
    table.insert(parts, string.format('{"finished":%d,"techPoints":%s}', ft, tostring(ai.aiTechPoints_)))
    for _, key in ipairs(cats or {}) do
      local isActive = key:find("_1") ~= nil
      local base = key:gsub("_[01]$", "")
      base = tonumber(base) or base
      local techID, can, gear = nil, false, nil
      pcall(function() techID = am:getTechIDByCategory(base) end)
      pcall(function() can = ai:canDonateCategory(base) ~= nil end)
      pcall(function() gear = ai:getDonateGear(techID, isActive) end)
      local gs = {}
      if gear then
        for i = 1, 3 do
          local g = gear[i]
          if g and g.resID then
            table.insert(gs, string.format('{"kind":%d,"resID":%d,"resNum":%d}', i, g.resID, g.resNum or 0))
          else
            table.insert(gs, string.format('{"kind":%d}', i))
          end
        end
      end
      table.insert(parts, string.format(
        '{"cate":"%s","base":"%s","techID":%s,"can":%s,"gear":[%s]}',
        tostring(key), tostring(base), techID and tostring(techID) or "null",
        tostring(can), table.concat(gs, ",")))
    end
  end)
  f:write('{"clan":[' .. table.concat(parts, ",") .. ']}')
  f:close()
  log('dumpClan done')
end

-- ===== СОВМЕСТНЫЕ ЗАДАНИЯ (Сокровища альянса) =====
CLAN_ASSIST = { done = false, sent = 0, at = nil, infoAt = nil,
                reqCount = 0, firstReqAt = nil, max = 20, skip = {} }

function clanAssistDone(action, extra)
  CLAN_ASSIST.sent = CLAN_ASSIST.sent + 1
  CLAN_ASSIST.at = Time.time
  log('CLAN_ASSIST: ' .. tostring(action) .. ' ' .. tostring(extra))
  saveStatus('clan', true, 'совместные: ' .. tostring(action) .. ' ('
    .. tostring(CLAN_ASSIST.sent) .. ')', 'running')
end

function clanAssistHelpReward(rewards, others)
  -- сначала награды из списка помощи (завершённые чужие сокровища)
  for key, info in pairs(others or {}) do
    if info then
      local fin = false
      pcall(function() fin = info:isFinished() end)
      if fin and not CLAN_ASSIST.skip[key] then
        CLAN_ASSIST.skip[key] = true
        local ok = pcall(function()
          local msg = messages_pb.get_help_treasure_reward_req()
          msg.key = key
          msg.is_gold = 0
          xyd.Backend.get():request(xyd.mid.GET_HELP_TREASURE_REWARD, msg)
        end)
        if ok then
          clanAssistDone("забираю награду (список помощи)", tostring(key))
          return true
        end
      end
    end
  end
  -- затем helpRewardList_
  for key, info in pairs(rewards or {}) do
    if info then
      local fin = false
      pcall(function() fin = info:isFinished() end)
      if fin and not CLAN_ASSIST.skip[key] then
        CLAN_ASSIST.skip[key] = true
        local ok = pcall(function()
          local msg = messages_pb.get_help_treasure_reward_req()
          msg.key = key
          msg.is_gold = 0
          xyd.Backend.get():request(xyd.mid.GET_HELP_TREASURE_REWARD, msg)
        end)
        if ok then
          clanAssistDone("забираю награду за помощь", tostring(key))
          return true
        end
      end
    end
  end
  return false
end

function clanAssistSelfReward(myList)
  local now = xyd.getServerTime()
  for _, info in ipairs(myList or {}) do
    local key, endT, helper = nil, 0, nil
    pcall(function()
      key = info:getKey()
      endT = tonumber(info:getOpenEndTime()) or 0
      helper = info:getHelperName()
    end)
    if key then
      -- 1) награда: время открытия истекло
      if endT > 0 and endT <= now and not CLAN_ASSIST.skip[key] then
        CLAN_ASSIST.skip[key] = true
        local ok = pcall(function()
          local msg = messages_pb.get_self_treasure_reward_req()
          msg.key = key
          xyd.Backend.get():request(xyd.mid.GET_SELF_TREASURE_REWARD, msg)
        end)
        if ok then
          clanAssistDone("забираю свою награду", tostring(key))
          return true
        end
      end
      -- 2) поделиться заданием (если ещё не просили помощь)
      local shareKey = "share:" .. tostring(key)
      local asked = false
      pcall(function() asked = info:hasAskedForHelp() and true or false end)
      if not helper and not asked and endT > now and not CLAN_ASSIST.skip[shareKey] then
        CLAN_ASSIST.skip[shareKey] = true
        local tid = nil
        pcall(function() tid = info:getID() end)
        if tid then
          -- локальная пометка "попросил помощь" (как в игре)
          pcall(function() info:askForHelp() end)
          local ok = pcall(function()
            local msg = messages_pb.send_alliance_chat()
            msg.content = '{"tid":' .. tostring(tid) .. ',"key":"' .. tostring(key) .. '"}'
            msg.type = 201
            xyd.Backend.get():request(xyd.mid.SEND_ALLIANCE_CHAT, msg)
          end)
          if ok then
            clanAssistDone("делюсь заданием", tostring(key))
            return true
          end
        end
      end
    end
  end
  return false
end

function clanAssistHelpOthers(at, others)
  local helpTimes = 0
  pcall(function() helpTimes = at:getHelpTimes() or 0 end)
  if helpTimes <= 0 then return false end
  for key, info in pairs(others or {}) do
    if info then
      local fin = false
      pcall(function() fin = info:isFinished() end)
      if not fin and not CLAN_ASSIST.skip[key] then
        CLAN_ASSIST.skip[key] = true
        local ok = pcall(function()
          local msg = messages_pb.help_open_alliance_treasure_req()
          msg.key = key
          xyd.Backend.get():request(xyd.mid.HELP_OPEN_ALLIANCE_TREASURE, msg)
        end)
        if ok then
          clanAssistDone("помогаю", tostring(key))
          return true
        end
      end
    end
  end
  return false
end

function clanAssistOpenTask(at, list, st)
  local openTimes = 0
  pcall(function() openTimes = at:getOpenTimes() or 0 end)
  if openTimes <= 0 then return false end
  if not list or #list == 0 then return false end
  local freeOpen = nil
  pcall(function() freeOpen = at:getFreeOpenTime() end)
  local isFree = freeOpen ~= nil and xyd.isTimeUp(xyd.getServerTime(), freeOpen)
  if not isFree and st.clan_assist_gold ~= true then return false end
  local tid = nil
  pcall(function() tid = list[1]:getID() end)
  if not tid then return false end
  local okey = "open:" .. tostring(tid)
  if CLAN_ASSIST.skip[okey] then return false end
  CLAN_ASSIST.skip[okey] = true
  local ok = pcall(function()
    local msg = messages_pb.open_alliance_treasure_req()
    msg.treasure_id = tid
    msg.is_gold = isFree and 0 or 1
    xyd.Backend.get():request(xyd.mid.OPEN_ALLIANCE_TREASURE, msg)
  end)
  if ok then
    clanAssistDone(isFree and "открываю задание (бесплатно)" or "открываю за золото", tostring(tid))
    return true
  end
  return false
end

function doClanAssistTick(st)
  if not botFlagExists() then
    CLAN_ASSIST.done = false; CLAN_ASSIST.sent = 0; CLAN_ASSIST.at = nil
    CLAN_ASSIST.infoAt = nil; CLAN_ASSIST.reqCount = 0; CLAN_ASSIST.firstReqAt = nil
    CLAN_ASSIST.skip = {}
    return
  end
  if not st or st.clan ~= true or st.clan_assist ~= true then
    CLAN_ASSIST.done = false; CLAN_ASSIST.sent = 0; CLAN_ASSIST.at = nil
    CLAN_ASSIST.infoAt = nil; CLAN_ASSIST.reqCount = 0; CLAN_ASSIST.firstReqAt = nil
    CLAN_ASSIST.skip = {}
    return
  end
  if CLAN_ASSIST.done then return end
  if not gameReady() then return end

  local am, aiID = nil, 0
  pcall(function()
    am = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_ALLIANCE)
    aiID = tonumber(am:getAiID()) or 0
  end)
  if not am or aiID == 0 then
    saveStatus('clan', false, 'не в клане', 'error')
    CLAN_ASSIST.done = true
    return
  end

  local at = nil
  pcall(function()
    at = xyd.ModelManager.get():loadModel(xyd.ModelType.ALLIANCE_TREASURE)
  end)
  if not at then
    saveStatus('clan', false, 'нет данных сокровищ альянса', 'error')
    CLAN_ASSIST.done = true
    return
  end

  local myList, others, rewards, list = {}, {}, {}, {}
  pcall(function()
    myList = at:getMyTreasureList() or {}
    others = at:getOthersTreasureList() or {}
    rewards = at:getMyHelpRewardList() or {}
    list = at:getTreasureList() or {}
  end)

  if #myList == 0 and next(others) == nil and #list == 0 then
    if not CLAN_ASSIST.infoAt or Time.time - CLAN_ASSIST.infoAt > 5 then
      CLAN_ASSIST.infoAt = Time.time
      if not CLAN_ASSIST.firstReqAt then CLAN_ASSIST.firstReqAt = Time.time end
      CLAN_ASSIST.reqCount = (CLAN_ASSIST.reqCount or 0) + 1
      pcall(function()
        local m1 = messages_pb.get_self_treasures_info_req()
        xyd.Backend.get():request(xyd.mid.GET_SELF_TREASURES_INFO, m1)
        local m2 = messages_pb.get_help_treasures_info_req()
        xyd.Backend.get():request(xyd.mid.GET_HELP_TREASURES_INFO, m2)
      end)
      log('CLAN_ASSIST: request treasure info #' .. tostring(CLAN_ASSIST.reqCount))
    end
    if (CLAN_ASSIST.reqCount or 0) >= 3
       and Time.time - (CLAN_ASSIST.firstReqAt or 0) > 10 then
      saveStatus('clan', false, 'нет совместных заданий', 'error')
      CLAN_ASSIST.done = true
    else
      saveStatus('clan', true, 'получаю совместные задания…', 'running')
    end
    return
  end

  if CLAN_ASSIST.sent >= CLAN_ASSIST.max then
    saveStatus('clan', true, 'совместные задания: выполнено действий '
      .. tostring(CLAN_ASSIST.sent), 'success')
    CLAN_ASSIST.done = true
    return
  end

  if CLAN_ASSIST.at and Time.time - CLAN_ASSIST.at < 1.2 then return end
  CLAN_ASSIST.at = nil

  if clanAssistHelpReward(rewards, others) then return end
  if clanAssistSelfReward(myList) then return end
  if clanAssistHelpOthers(at, others) then return end
  if clanAssistOpenTask(at, list, st) then return end

  local cntMy, cntOthers, cntRew, cntList = #myList, 0, 0, #list
  for _ in pairs(others or {}) do cntOthers = cntOthers + 1 end
  for _ in pairs(rewards or {}) do cntRew = cntRew + 1 end
  saveStatus('clan', true, string.format(
    'совместные задания: нечего выполнять (мои %d, помощь %d, награды %d, список %d)',
    cntMy, cntOthers, cntRew, cntList), 'success')
  log('CLAN_ASSIST: nothing to do my=' .. cntMy .. ' others=' .. cntOthers
      .. ' rewards=' .. cntRew .. ' list=' .. cntList)
  CLAN_ASSIST.done = true
end

function dumpTreasure()
  local f = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/treasure_dump.json", "w")
  if not f then return end
  local out = {}
  pcall(function()
    local at = xyd.ModelManager.get():loadModel(xyd.ModelType.ALLIANCE_TREASURE)
    local now = xyd.getServerTime()
    local function arr(t, fn)
      local p = {}
      for k, v in pairs(t or {}) do
        pcall(function() table.insert(p, fn(k, v)) end)
      end
      return "[" .. table.concat(p, ",") .. "]"
    end
    local my = arr(at:getMyTreasureList(), function(k, v)
      local key, fin, endT = "", false, 0
      pcall(function() key = tostring(v:getKey()) end)
      pcall(function() fin = v:isFinished() and true or false end)
      pcall(function() endT = tonumber(v:getOpenEndTime()) or 0 end)
      return string.format('{"key":"%s","fin":%s,"end":%d,"remain":%d}',
        key, tostring(fin), endT, endT - now)
    end)
    local others = arr(at:getOthersTreasureList(), function(k, v)
      local key, fin = "", false
      pcall(function() key = tostring(v:getKey()) end)
      pcall(function() fin = v:isFinished() and true or false end)
      return string.format('{"key":"%s","fin":%s}', key, tostring(fin))
    end)
    local rewards = arr(at:getMyHelpRewardList(), function(k, v)
      local key, fin = "", false
      pcall(function() key = tostring(v:getKey()) end)
      pcall(function() fin = v:isFinished() and true or false end)
      return string.format('{"key":"%s","fin":%s}', key, tostring(fin))
    end)
    local list = arr(at:getTreasureList(), function(k, v)
      local id = 0
      pcall(function() id = v:getID() or 0 end)
      return string.format('{"id":%d}', id)
    end)
    local ht, ot, fo = 0, 0, 0
    pcall(function() ht = at:getHelpTimes() or 0 end)
    pcall(function() ot = at:getOpenTimes() or 0 end)
    pcall(function() fo = tonumber(at:getFreeOpenTime()) or 0 end)
    table.insert(out, '"my":' .. my)
    table.insert(out, '"others":' .. others)
    table.insert(out, '"rewards":' .. rewards)
    table.insert(out, '"list":' .. list)
    table.insert(out, string.format('"helpTimes":%d,"openTimes":%d,"freeOpen":%d,"now":%d', ht, ot, fo, now))
  end)
  f:write("{" .. table.concat(out, ",") .. "}")
  f:close()
  log('dumpTreasure done')
end

-- ===== ПОМОЩЬ КЛАНУ (AllianceHelp) =====
CLAN_HELP = { done = false, sent = 0, at = nil, infoAt = nil,
              reqCount = 0, firstReqAt = nil, max = 10 }

function doClanHelpTick(st)
  if not botFlagExists() then
    CLAN_HELP.done = false; CLAN_HELP.sent = 0; CLAN_HELP.at = nil
    CLAN_HELP.infoAt = nil; CLAN_HELP.reqCount = 0; CLAN_HELP.firstReqAt = nil
    return
  end
  if not st or st.clan ~= true or st.clan_help ~= true then
    CLAN_HELP.done = false; CLAN_HELP.sent = 0; CLAN_HELP.at = nil
    CLAN_HELP.infoAt = nil; CLAN_HELP.reqCount = 0; CLAN_HELP.firstReqAt = nil
    return
  end
  if CLAN_HELP.done then return end
  if not gameReady() then return end

  local am, aiID = nil, 0
  pcall(function()
    am = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_ALLIANCE)
    aiID = tonumber(am:getAiID()) or 0
  end)
  if not am or aiID == 0 then
    saveStatus('clan', false, 'не в клане', 'error')
    CLAN_HELP.done = true
    return
  end

  local arr, num = {}, 0
  pcall(function()
    local a = am:getHelpArray()
    if a then for _ in pairs(a) do num = num + 1 end end
    arr = a or {}
  end)
  pcall(function() if (am.helpNum_ or 0) > num then num = am.helpNum_ end end)

  if num == 0 then
    if not CLAN_HELP.infoAt or Time.time - CLAN_HELP.infoAt > 5 then
      CLAN_HELP.infoAt = Time.time
      if not CLAN_HELP.firstReqAt then CLAN_HELP.firstReqAt = Time.time end
      CLAN_HELP.reqCount = (CLAN_HELP.reqCount or 0) + 1
      pcall(function()
        local msg = messages_pb.get_alliance_help_list()
        xyd.Backend.get():request(xyd.mid.ALLIANCE_HELP_LIST, msg)
      end)
      log('CLAN_HELP: request help list #' .. tostring(CLAN_HELP.reqCount))
    end
    if (CLAN_HELP.reqCount or 0) >= 3
       and Time.time - (CLAN_HELP.firstReqAt or 0) > 10 then
      saveStatus('clan', true, 'помощь клану: нечего помогать', 'success')
      CLAN_HELP.done = true
    else
      saveStatus('clan', true, 'помощь клану: получаю список…', 'running')
    end
    return
  end

  if CLAN_HELP.sent >= CLAN_HELP.max then
    saveStatus('clan', true, 'помощь клану: выполнено (' .. tostring(CLAN_HELP.sent) .. ')', 'success')
    CLAN_HELP.done = true
    return
  end

  if CLAN_HELP.at and Time.time - CLAN_HELP.at < 1.5 then return end
  CLAN_HELP.at = nil

  pcall(function()
    local msg = messages_pb.help_all_alliance_members()
    xyd.Backend.get():request(xyd.mid.HELP_ALL_ALLIANCE_MEMBERS, msg)
  end)
  CLAN_HELP.sent = CLAN_HELP.sent + 1
  CLAN_HELP.at = Time.time
  log('CLAN_HELP: help all (pending=' .. tostring(num) .. ')')
  saveStatus('clan', true, 'помощь клану: помогаю (' .. tostring(CLAN_HELP.sent) .. ')', 'running')
end

-- ===== ПОДАРКИ КЛАНА (склад альянса) =====
CLAN_GIFTS = { done = false, got = 0, at = nil, reqAt = nil, reqDone = false, tries = 0 }

function doClanGiftsTick(st)
  if not botFlagExists() then
    CLAN_GIFTS.done = false; CLAN_GIFTS.got = 0; CLAN_GIFTS.at = nil
    CLAN_GIFTS.reqAt = nil; CLAN_GIFTS.reqDone = false; CLAN_GIFTS.tries = 0
    return
  end
  if not st or st.clan ~= true or st.clan_gifts ~= true then
    CLAN_GIFTS.done = false; CLAN_GIFTS.got = 0; CLAN_GIFTS.at = nil
    CLAN_GIFTS.reqAt = nil; CLAN_GIFTS.reqDone = false; CLAN_GIFTS.tries = 0
    return
  end
  if CLAN_GIFTS.done then return end
  if not gameReady() then return end

  local am, aiID = nil, 0
  pcall(function()
    am = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_ALLIANCE)
    aiID = tonumber(am:getAiID()) or 0
  end)
  if not am or aiID == 0 then
    saveStatus('clan', false, 'не в клане', 'error')
    CLAN_GIFTS.done = true
    return
  end

  local gf = nil
  pcall(function() gf = xyd.ModelManager.get():loadModel(xyd.ModelType.ALLIANCE_GIFT) end)
  if not gf then
    saveStatus('clan', false, 'нет данных склада альянса', 'error')
    CLAN_GIFTS.done = true
    return
  end

  local cnt = 0
  pcall(function()
    cnt = #(gf.itemInfos_ or {}) + #(gf.singleItemInfos_ or {})
        + #(gf.giftInfos_ or {}) + #(gf.singleGiftInfos_ or {})
  end)

  if cnt == 0 then
    -- один раз обновляем данные
    if not CLAN_GIFTS.reqDone then
      if not CLAN_GIFTS.reqAt or Time.time - CLAN_GIFTS.reqAt > 5 then
        CLAN_GIFTS.reqAt = Time.time
        CLAN_GIFTS.tries = (CLAN_GIFTS.tries or 0) + 1
        pcall(function() gf:requestGiftInfo() end)
        log('CLAN_GIFTS: request backpack info #' .. tostring(CLAN_GIFTS.tries))
      end
      if (CLAN_GIFTS.tries or 0) >= 3 then
        CLAN_GIFTS.reqDone = true
      end
      if CLAN_GIFTS.reqDone then
        saveStatus('clan', true, 'подарки клана: нечего забирать', 'success')
        log('CLAN_GIFTS: done, no items (tries=' .. tostring(CLAN_GIFTS.tries) .. ')')
        CLAN_GIFTS.done = true
        return
      end
      saveStatus('clan', true, 'подарки клана: проверяю склад…', 'running')
      if not CLAN_GIFTS.dbgAt or Time.time - CLAN_GIFTS.dbgAt > 10 then
        CLAN_GIFTS.dbgAt = Time.time
        log('CLAN_GIFTS: tick cnt=0 tries=' .. tostring(CLAN_GIFTS.tries or 0)
            .. ' reqAt=' .. tostring(CLAN_GIFTS.reqAt)
            .. ' now=' .. tostring(math.floor(Time.time)))
      end
      return
    end
    if CLAN_GIFTS.got > 0 then
      saveStatus('clan', true, 'подарки клана: забрано ' .. tostring(CLAN_GIFTS.got), 'success')
    else
      saveStatus('clan', true, 'подарки клана: нечего забирать', 'success')
    end
    CLAN_GIFTS.done = true
    return
  end

  if CLAN_GIFTS.at and Time.time - CLAN_GIFTS.at < 1.5 then return end
  CLAN_GIFTS.at = nil

  local ok = pcall(function()
    local msg = messages_pb.receive_all_reward_from_alliance_backpack_req()
    xyd.Backend.get():request(xyd.mid.RECEIVE_ALL_REWARD_FROM_ALLIANCE_BACKPACK, msg)
  end)
  if ok then
    CLAN_GIFTS.got = CLAN_GIFTS.got + 1
    CLAN_GIFTS.at = Time.time
    log('CLAN_GIFTS: receive all (pending=' .. tostring(cnt) .. ')')
    saveStatus('clan', true, 'подарки клана: забираю (' .. tostring(CLAN_GIFTS.got) .. ')', 'running')
  else
    saveStatus('clan', false, 'подарки клана: ошибка запроса', 'error')
    CLAN_GIFTS.done = true
  end
end

local function wrapDispatcher()
  pcall(function()
    local d = xyd.EventDispatcher.inner()
    if not d.__modwrapped then
      d.__modwrapped = true
      local orig = d.dispatchEvent
      d.dispatchEvent = function(self, event)
        local ok, err = pcall(function()
          local rawName = event and event.name
          local n = ''
          if type(rawName) == 'number' then
            n = midName(rawName)
          elseif rawName then
            n = tostring(rawName)
          end
          if not n:find('MARCH_MAP_CHANGE') and not n:find('TICK') and not n:find('UPDATE') then
          if n == '6' or n == 'CHECK_LOGIN' then
            pcall(function()
              local pr = event and event.params
              local pid, ct, tok = nil, nil, nil
              pcall(function() pid = pr.player_id end)
              pcall(function() ct = pr.check_token end)
              pcall(function() tok = pr.token end)
              log('CHECKLOGIN_RES pid=' .. tostring(pid) .. ' check_token=' .. tostring(ct)
                  .. ' token_len=' .. tostring(tok and #tok or 0))
              if ct == false then
                saveStatus('login', false, 'ошибка входа (check_token=false)', 'error')
                log('LOGIN ERROR: check_token=false -> status')
              elseif ct == true then
                saveStatus('login', true, 'вход выполнен', 'success')
              end
            end)
          end

            if not QUIET_START then
              log('EV ' .. n .. ' ' .. dumpMsg(event and event.params))
            end
            if n:find('ERROR') or n == '61440' then
              pcall(function()
                local p = event and event.params
                local ec = nil
                if p then
                  ec = p.error_code or p.code or (p.error and p.error.code)
                end
                log('ERR ' .. tostring(n) .. ' code=' .. tostring(ec))
                if ec == xyd.ErrorCode.CAN_NOT_DONATE
                   or tostring(ec) == '7032' or tostring(ec) == '7031' then
                  CLAN.limitReached = true
                  log('CLAN: limit reached (CAN_NOT_DONATE)')
                end
                if tostring(ec) == '7030' then
                  CLAN.newAlliance = true
                  log('CLAN: new alliance, donate blocked 4h (7030)')
                end
                if tostring(ec) == '8036' then
                  CLAN_ASSIST.unavailable = true
                  log('CLAN_ASSIST: activity unavailable (8036)')
                end
              end)
            end
            if n:find('ERROR') or n:find('KICK') or n:find('RELOGIN')
               or n:find('CHECK_LOGIN') or n:find('BAN') then
              pcall(function()
                local p = event and event.params
                local txt = dumpProto(p)
                uilog("EV", n, nil, txt)
              end)
            end
            if n:find('SEARCH') or n:find('SURFACE') or n:find('POINT')
               or n:find('MONSTER') or n:find('MARCH') or n:find('GANG') or n:find('RESOURCE') or n:find('GATHER') or n:find('OCCUPY')
               or n:find('COLLECT') or n:find('DONATE') or n:find('VIP') or n:find('SIGN')
               or n:find('USE_RESOURCE') or n:find('DOUBLE') then
              netLog('EV', n, event and event.params)
            end
          end
        end)
        return orig(self, event)
      end
      log('dispatcher wrapped')
    end

    local B = xyd.Backend
    if not B.__modwrapped then
      B.__modwrapped = true
      local origReq = B.request
      B.request = function(self, mid, msg)
        pcall(function()
          if mid == xyd.mid.MARCH_TO_MONSTER then
            local hl, hcl = 0, 0
            pcall(function() hl = #msg.hero_list end)
            pcall(function() hcl = #msg.helicopter_list end)
            local act, sk = nil, nil
            pcall(function() act = msg.activity_id end)
            pcall(function() sk = msg.streetking_id end)
            local p1, p2, p3, p4 = nil, nil, nil, nil
            pcall(function() p1 = msg.para1 end)
            pcall(function() p2 = msg.para2 end)
            pcall(function() p3 = msg.para3 end)
            pcall(function() p4 = msg.para4 end)
            local spN = 0
            pcall(function()
              for _ in pairs(msg.special_params) do spN = spN + 1 end
            end)
            local dump = nil
            pcall(function() dump = tostring(msg) end)
            if dump then
              if #dump > 600 then dump = string.sub(dump, 1, 600) .. '...' end
              log('MONDUMP ' .. dump:gsub('%s+', ' '))
            end
            log('MON hero=' .. hl .. ' heli=' .. hcl .. ' act=' .. tostring(act)
                .. ' sk=' .. tostring(sk) .. ' p1=' .. tostring(p1) .. ' p2=' .. tostring(p2)
                .. ' p3=' .. tostring(p3) .. ' p4=' .. tostring(p4) .. ' sp=' .. spN)
          end
          if attackState == 'cleanup' and lastAttackAt and Time.time - lastAttackAt < 12
             and lastAttackPoint and not lastRetryDone then
            lastRetryDone = true
            if attackRetryLeft and attackRetryLeft > 0 then
              attackRetryLeft = attackRetryLeft - 1
              attackFraction = attackFraction * 0.6
              local p2 = lastAttackPoint
            end
          end
          if mid == xyd.mid.CHECK_LOGIN then
            pcall(function()
              local pid = tostring(msg.player_id or '')
              local tok = tostring(msg.token or '')
              if pid ~= '' and tok ~= '' then
                local f = io.open('/sdcard/Android/data/com.yottagames.hdfy/files/accounts.log', 'a')
                if f then
                  f:write(os.date('%Y-%m-%d %H:%M:%S') .. '|' .. pid .. '|' .. tok .. '\n')
                  f:close()
                end
                log('ACCOUNT pid=' .. pid .. ' token_len=' .. #tok)
              end
            end)
          end

          local n = midName(mid)
          if not n:find('HEARTBEAT') and not n:find('PING') and not n:find('TICK') then
            log('REQ ' .. n .. ' ' .. dumpMsg(msg))
            if n:find('FIND_MONSTER') then
              local okD, dumpFull = pcall(function() return dumpProto(msg) end)
              if okD then log('FIND full: ' .. tostring(dumpFull)) end
            end
            if n:find('USE_RESOURCE_ITEM') or n:find('USE_ITEM') then
              local okU, dumpU = pcall(function() return dumpProto(msg) end)
              if okU then log('USE full: ' .. tostring(dumpU)) end
            end
            if n:find('SEARCH') or n:find('SURFACE') or n:find('POINT')
               or n:find('MONSTER') or n:find('MARCH') or n:find('GANG') or n:find('RESOURCE') or n:find('GATHER') or n:find('OCCUPY')
               or n:find('COLLECT') or n:find('DONATE') or n:find('VIP') or n:find('SIGN')
               or n:find('USE_RESOURCE') or n:find('DOUBLE') then
              netLog('REQ', n, msg)
            end
          end
          if n:find('MARCH') then
            logMarch(n, msg)
          end
        end)
        return origReq(self, mid, msg)
      end
      log('backend wrapped')
    end

    if not xyd.__modwinwrapped then
      xyd.__modwinwrapped = true
      local W = xyd.WindowManager
      local origOpen = W.openWindow
      W.openWindow = function(self, name, params, ...)
        pcall(function() log('WIN open ' .. tostring(name)) end)
        local nm = tostring(name)
        if nm == "common_tip_window" or nm == "common_msg_window" then
          pcall(function() tipReadAt = Time.time end)
        end
        local res = origOpen(self, name, params, ...)
        if isNotifyWindow(nm) then
          pcall(function()
            local texts = dumpWindowTexts(nm)
            uilog("OPEN", nm, texts)
          end)
        end
        -- во время нашей атаки не показываем служебные окна
        if false then
          pcall(function()
            local w = xyd.WindowManager.get():getWindow(nm)
            if w then xyd.WindowManager.get():closeWindow(w) end
          end)
        end
        return res
      end
      local origClose = W.closeWindow
      W.closeWindow = function(self, w, ...)
        pcall(function()
          local nm = type(w) == 'string' and w or (w and w.name) or '?'
          log('WIN close ' .. tostring(nm))
          if isNotifyWindow(nm) then
            uilog("CLOSE", nm, nil)
          end
        end)
        return origClose(self, w, ...)
      end
      log('windowmanager wrapped')
    end

    if not xyd.__modmapwrapped then
      xyd.__modmapwrapped = true
      pcall(function()
        local S = xyd.MainScene.get()
        local orig = S.changeMap
        S.changeMap = function(self, params, ...)
          pcall(function() log('MAP change ' .. tostring(params and params.forceMapType)) end)
          return orig(self, params, ...)
        end
        log('mainscene wrapped')
      end)
    end
  end)
end

-- точная копия подбора игры: WEIGHT (груз) + sortByLoad
pickGatherArmyGame = function(needLoad)
  local am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY)
  local list = {}
  pcall(function()
    for id, info in pairs(am:getAllArmyInfos()) do
      local n = 0
      pcall(function() n = tonumber(info:getNumber()) or 0 end)
      if n > 0 and isCombatArmy(id) then
        table.insert(list, { armyID = id, totalNum = n })
      end
    end
  end)
  local armyConf = xyd.tables.army
  table.sort(list, function(a, b)
    local r = 0
    pcall(function() r = armyConf:compareLoad(a.armyID, b.armyID) end)
    if r and r ~= 0 then return r > 0 end
    r = 0
    pcall(function() r = armyConf:compareLevel(a.armyID, b.armyID) end)
    if r and r ~= 0 then return r > 0 end
    local aa, bb = 0, 0
    pcall(function() aa = armyConf:getArm(a.armyID) or 0 end)
    pcall(function() bb = armyConf:getArm(b.armyID) or 0 end)
    return aa < bb
  end)
  local restLoad = needLoad or 0
  local out = {}
  for _, d in ipairs(list) do
    if restLoad <= 0 then break end
    local load = 1
    pcall(function() load = tonumber(armyConf:getLoad(d.armyID)) or 1 end)
    if load <= 0 then load = 1 end
    local totalLoad = load * d.totalNum
    local take
    if restLoad >= totalLoad then
      take = d.totalNum
    else
      take = math.ceil(restLoad / load)
    end
    if take > 0 then
      table.insert(out, { id = d.armyID, num = take })
    end
    restLoad = restLoad - take * load
  end
  return out
end

local function onSinglePoint(event)
  pcall(function()
    local pr = event and event.params
    local pt = pr and pr.points and pr.points[1] or pr
    if pt then logResPoints({ pt }, "point") end
  end)
  -- сбор: подбор состава как в игре (без окна)
  if gatherAwaitPoint then
    pcall(function()
      local pr = event and event.params
      local pt = pr and pr.points and pr.points[1] or pr
      if not pt then return end
      local num = tonumber(pt.resource_num) or 0
      local rid = pt.resource_id
      local weight = 1
      pcall(function() weight = tonumber(xyd.tables.misc:getResourceWeight(rid)) or 1 end)
      if weight <= 0 then weight = 1 end
      local totalLoad = math.ceil(num * weight)
      gatherAwaitPoint = nil
      log('GATHER: point res=' .. tostring(rid) .. ' num=' .. tostring(num)
          .. ' weight=' .. tostring(weight) .. ' totalLoad=' .. tostring(totalLoad))
      if totalLoad <= 0 then
        saveStatus('gather', false, 'в точке нет ресурсов', 'error')
        return
      end
      local x, y = pt.x, pt.y
      local army = pickGatherArmyGame(totalLoad)
      if #army == 0 then
        stopMining('войска закончились', true)
        log('GATHER: no troops (needLoad=' .. tostring(totalLoad) .. ')')
        return
      end
      local msg = messages_pb.march_to_resource_req()
      msg.to_x = x
      msg.to_y = y
      local total, ids = 0, {}
      for _, it in ipairs(army) do
        local a = messages_pb.army_info()
        a.table_id = it.id
        a.army_num = it.num
        table.insert(msg.army_list, a)
        total = total + it.num
        if #ids < 8 then table.insert(ids, tostring(it.id) .. 'x' .. tostring(it.num)) end
      end
      xyd.Backend.get():request(xyd.mid.MARCH_TO_RESOURCE, msg)
      miningSentCount = miningSentCount + 1
      saveStatus('mining', true,
        string.format('отправлено x=%s y=%s · солдат %s (груз %s)',
          tostring(x), tostring(y), tostring(total), tostring(totalLoad)), 'running')
      log('GATHER: sent x=' .. tostring(x) .. ' y=' .. tostring(y) .. ' total=' .. tostring(total)
          .. ' needLoad=' .. tostring(totalLoad) .. ' [' .. table.concat(ids, ',') .. ']')
    end)
  end
  local ok, err = pcall(function()
    local params = event and event.params
    local p = params
    if params and params.points and params.points[1] then p = params.points[1] end
    if not (p and p.x) and params and params.points then
      pcall(function() p = params.points[1] end)
    end
    log('single point: ' .. tostring(p and p.x) .. ',' .. tostring(p and p.y) .. ' type=' .. tostring(p and p.point_type) .. ' extra_id=' .. tostring(p and p.extra_id))
    local pend = attackPendingPoint
    if pend and p and p.x == pend.x and p.y == pend.y then
      attackPendingPoint = nil
      log('atk: point confirmed, sending march')
      if attackUseFormation then
        sendFormationAttack(pend.x, pend.y, pend.monsterID, 1)
      elseif attackUseDefault then
        sendDefaultAttack(pend.x, pend.y, pend.monsterID)
      elseif criminalCycle then
        if criminalFormation > 0 then
          sendFormationAttack(pend.x, pend.y, pend.monsterID, criminalFormation)
        else
          sendDefaultAttack(pend.x, pend.y, pend.monsterID)
        end
      else
        sendAttackDirect(pend.x, pend.y, pend.monsterID)
      end
    end
  end)
  if not ok then log('single err ' .. tostring(err)) end
end

local function registerEvents()
  wrapDispatcher()
  pcall(function()
    xyd.EventDispatcher.inner():addEventListener(xyd.event.GET_SURFACE_INFO_AROUND_POINT, onSurfaceInfo)
    xyd.EventDispatcher.inner():addEventListener(xyd.event.GET_SINGLE_POINT_INFO, onSinglePoint)
    xyd.EventDispatcher.inner():addEventListener(xyd.event.FIND_MONSTER_OR_RESOURCE, onFindMonster)
  xyd.EventDispatcher.inner():addEventListener(xyd.event.GET_BUILDINGS_RESOURCE, function(e)
    saveStatus('resources', true, 'собрано', 'success')
    log('STATUS: resources collected')
  end)
    log('events registered')
  end)
end

local cam, atlas, srcLbl, go

-- ===== UI =====
local function rectOf(b)
  local p = cam:WorldToScreenPoint(b.go.transform.position)
  local sc = b.go.transform.lossyScale
  local hw = b.w * sc.x * 326 / 2
  local hh = b.h * sc.y * 326 / 2
  local m = 8
  return p.x - hw - m, p.x + hw + m, p.y - hh - m, p.y + hh + m
end

local ACCOUNTS_LOG = '/sdcard/Android/data/com.yottagames.hdfy/files/accounts.log'
local lastSavedAccount = nil
local function saveAccountInfo()
  pcall(function()
    local pid = tostring(xyd.Global and xyd.Global.playerID or '')
    local tok = tostring(xyd.Global and xyd.Global.token or '')
    if pid == '' or tok == '' or pid == '-1' then return end
    local key = pid .. ':' .. tok
    if lastSavedAccount == key then return end
    lastSavedAccount = key
    local f = io.open(ACCOUNTS_LOG, 'a')
    if f then
      f:write(os.date('%Y-%m-%d %H:%M:%S') .. '|' .. pid .. '|' .. tok
        .. '|sid=' .. tostring(xyd.Global.sid or '')
        .. '|lt=' .. tostring(xyd.Global.login_token or '') .. '\n')
      f:close()
    end
    log('ACCOUNT saved pid=' .. pid .. ' token_len=' .. #tok)
  end)
end


local function build()
  statusTable = {}
  statusUid = nil
  registerEvents()
  pcall(function() uilog("READY", "mod", nil, "логирование уведомлений активно") end)
  log('mod: silent mode, no UI')
  return true
end

local function pumpAttack()
  if marchReportAt and Time.time > marchReportAt then
    marchReportAt = nil
    pcall(function()
      local mm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
      local all = nil
      pcall(function() all = mm:getMarchAllInfos() end)
      local n = 0
      if all then
        for id, info in pairs(all) do
          n = n + 1
          local mt, tx, ty = nil, nil, nil
          pcall(function() mt = info:getMarchType() end)
          pcall(function() tx = info:getToX() end)
          pcall(function() ty = info:getToY() end)
          log('MARCH id=' .. tostring(id) .. ' type=' .. tostring(mt) .. ' to=' .. tostring(tx) .. ',' .. tostring(ty))
        end
      end
      log('MARCH total=' .. n .. ' mine_at=' .. tostring(x) .. ',' .. tostring(y))
    end)
  end
  if tipReadAt and Time.time - tipReadAt > 0.3 and Time.time - tipReadAt < 3 then
    tipReadAt = nil
    pcall(function()
      local w = nil
      pcall(function() w = xyd.WindowManager.get():getWindow("common_tip_window") end)
      if not w then
        pcall(function() w = xyd.WindowManager.get():getWindow("common_msg_window") end)
      end
      if w then
        local labels = {}
        pcall(function()
          for _, t in ipairs(collect(w.gameObject.transform, typeof(UILabel), 20)) do
            local l = t:GetComponent(typeof(UILabel))
            if l and l.text and #l.text > 0 then table.insert(labels, l.text) end
          end
        end)
        if #labels > 0 then
          log('TIP: ' .. table.concat(labels, ' | '))
        end
      end
    end)
  end
  if attackState == 'cleanup' then
    if Time.time - attackStartedAt > 0.25 then
      pcall(function()
        for _, nm in ipairs({ "monster_window", "march_window", "search_mon_res_window", "hero_confirm_window", "wait_window" }) do
          local w = xyd.WindowManager.get():getWindow(nm)
          if w then xyd.WindowManager.get():closeWindow(w) end
        end
      end)
      pcall(function() xyd.close24LayerWindows() end)
      attackState = 'idle'
      log('attack: cleanup done')
    end
    return
  end
  if attackScanState == 'switching' then
    local mt = nil
    pcall(function() mt = xyd.MainScene.get():getMapType() end)
    if mt == xyd.MapType.KINGDOM then
      attackScanState = 'idle'
      log('atk: world map ready')
      doAttackDirect()
    elseif Time.time - attackScanAt > 8 then
      attackScanState = 'idle'
      status('ATK: map timeout')
    end
    return
  end
  if attackState == 'switching' then
    local mt = nil
    pcall(function() mt = xyd.MainScene.get():getMapType() end)
    if mt == xyd.MapType.KINGDOM then
      log('attack: world map ready')
      xyd.WindowManager.get():openWindow("search_mon_res_window")
      attackState = 'opening'
      attackStartedAt = Time.time
    elseif Time.time - attackStartedAt > 8 then
      attackState = 'idle'
      status('ATTACK: map timeout')
    end
  elseif attackState == 'opening' then
    local w = nil
    pcall(function() w = xyd.WindowManager.get():getWindow("search_mon_res_window") end)
    if w then
      attackState = 'filling'
      attackStartedAt = Time.time
    elseif Time.time - attackStartedAt > 5 then
      attackState = 'idle'
      status('ATTACK: no window')
    end
  elseif attackState == 'filling' then
    if Time.time - attackStartedAt < 0.6 then return end
    attackState = 'idle'
    local w = nil
    pcall(function() w = xyd.WindowManager.get():getWindow("search_mon_res_window") end)
    if not w then return end
    pcall(function() w.selectedType_ = xyd.SearchType.MONSTER end)
    pcall(function() w.selectedID_ = attackIDs end)
    pcall(function() w.selectedIDs_ = nil end)
    local ok, err = pcall(function() w:onBtnSearch() end)
    attackState = 'searching'
    attackStartedAt = Time.time
    log('attack: search ok=' .. tostring(ok) .. ' err=' .. tostring(err))
  elseif attackState == 'waitMonster' then
    local mw = nil
    pcall(function() mw = xyd.WindowManager.get():getWindow("monster_window") end)
    if mw then
      attackState = 'march'
      attackStartedAt = Time.time
      local ok, err = pcall(function() mw:onClickBtnAttack() end)
      log('attack: monster attack ok=' .. tostring(ok) .. ' err=' .. tostring(err))
    elseif Time.time - attackStartedAt > 6 then
      attackState = 'idle'
      status('ATTACK: no monster window')
    end
  elseif attackState == 'march' then
    local w = nil
    pcall(function() w = xyd.WindowManager.get():getWindow("march_window") end)
    if w then
      if Time.time - attackStartedAt < 0.6 then return end
      attackState = 'idle'
      local ok, err = pcall(function() w:onClickBtnMarchConfirm() end)
      log('attack: confirm ok=' .. tostring(ok) .. ' err=' .. tostring(err))
      pcall(function()
        local mw = xyd.WindowManager.get():getWindow("monster_window")
        if mw then xyd.WindowManager.get():closeWindow(mw) end
      end)
      pcall(function()
        local mw2 = xyd.WindowManager.get():getWindow("search_mon_res_window")
        if mw2 then xyd.WindowManager.get():closeWindow(mw2) end
      end)
      pcall(function() xyd.close24LayerWindows() end)
      status('ATTACK: sent')
      attackState = 'cleanup'
      attackStartedAt = Time.time
    elseif Time.time - attackStartedAt > 6 then
      attackState = 'idle'
      status('ATTACK: no march window')
    end
  end
end

local lastDown = false
local tipReadAt = nil
local marchReportAt = nil
local touchActive = false
  -- ???????: ??????? ???? ?????? Google-???????? (???? google_login)

-- ===== КРИМИНАЛ: атака уличных группировок =====
local lastCriminalAt = 0
local criminalDone = false
local criminalLevelPrev = nil
local criminalModePrev = nil

-- формат времени: 125 -> "2:05"
local function fmtTime(sec)
  sec = math.max(0, math.floor(tonumber(sec) or 0))
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

local function maxMarchRemain()
  local mx = 0
  pcall(function()
    local mm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
    local all = nil
    pcall(function() all = mm:getMarchAllInfos() end)
    local now = xyd.getServerTime()
    if all then
      for _, info in pairs(all) do
        local e = nil
        pcall(function() e = info:getEndTime() end)
        if e then
          local r = tonumber(e) - now
          if r and r > mx then mx = r end
        end
      end
    end
  end)
  return mx
end

-- отправка марша по найденной цели (выбор состава как в цикле)
sendCriminalMarch = function(x, y, monsterID)
  if attackUseFormation then
    sendFormationAttack(x, y, monsterID, 1)
  elseif attackUseDefault then
    sendDefaultAttack(x, y, monsterID)
  elseif criminalFormation > 0 then
    sendFormationAttack(x, y, monsterID, criminalFormation)
  else
    sendDefaultAttack(x, y, monsterID)
  end
end

-- игровой поиск цели (как FIND_MONSTER_OR_RESOURCE)
local function doFindTarget()
  local mid = attackTargetID
  local hasRandom = RANDOM_MERC_IDS and #RANDOM_MERC_IDS > 0
  if not mid and not hasRandom then
    saveStatus('criminal', false, 'нет id цели', 'error')
    criminalCycle = false
    criminalDone = true
    return
  end
  findPending = { mid = mid, at = Time.time }
  local ok, err = pcall(function()
    local msg = messages_pb.find_monster_or_resource_req()
    msg.point_type = 2          -- монстр
    if RANDOM_MERC_IDS and #RANDOM_MERC_IDS > 0 then
      msg.extra_id = 0
      for _, id in ipairs(RANDOM_MERC_IDS) do
        table.insert(msg.extra_ids, id)
      end
      log('FIND: random merc x' .. tostring(#RANDOM_MERC_IDS))
    else
      msg.extra_id = mid
    end
    msg.ignore_num = 0
    xyd.Backend.get():request(xyd.mid.FIND_MONSTER_OR_RESOURCE, msg)
  end)
  if not ok then
    log('FIND error: ' .. tostring(err))
    findPending = nil
    saveStatus('criminal', false, 'ошибка поиска', 'error')
    criminalCycle = false
    criminalDone = true
    return
  end
  status('CRIM: searching...')
  log('FIND: mid=' .. tostring(mid))
end

-- ===== СБОР РЕСУРСОВ (тест) =====
local function pickGatherArmy(needLoad)
  local am = xyd.ModelManager.get():loadModel(xyd.ModelType.ARMY)
  local list = {}
  pcall(function()
    for id, info in pairs(am:getAllArmyInfos()) do
      local n = 0
      pcall(function() n = tonumber(info:getNumber()) or 0 end)
      if n > 0 and isCombatArmy(id) then
        local load = 1
        pcall(function() load = tonumber(xyd.tables.army:getLoad(id)) or 1 end)
        if load <= 0 then load = 1 end
        table.insert(list, { id = id, num = n, load = load })
      end
    end
  end)
  table.sort(list, function(a, b) return a.load > b.load end)
  local out, remaining = {}, needLoad or 0
  for _, it in ipairs(list) do
    if remaining <= 0 then break end
    local need = math.ceil(remaining / it.load)
    local take = math.min(it.num, need)
    if take > 0 then
      table.insert(out, { id = it.id, num = take })
      remaining = remaining - take * it.load
    end
  end
  return out, remaining
end

sendGatherMarch = function(x, y, needLoad)
  local ok, err = pcall(function()
    if needLoad and needLoad > 0 then
      local army, remaining = pickGatherArmy(needLoad)
      if #army == 0 then
        saveStatus('gather', false, 'нет свободных войск', 'error')
        log('GATHER: no troops (need load=' .. tostring(needLoad) .. ')')
        return
      end
      local m = messages_pb.march_to_resource_req()
      m.to_x = x
      m.to_y = y
      local total = 0
      for _, it in ipairs(army) do
        local a = messages_pb.army_info()
        a.table_id = it.id
        a.army_num = it.num
        table.insert(m.army_list, a)
        total = total + it.num
      end
      xyd.Backend.get():request(xyd.mid.MARCH_TO_RESOURCE, m)
      saveStatus('gather', true,
        string.format('отправлено x=%s y=%s · солдат %s (груз %s)', tostring(x), tostring(y),
          tostring(total), tostring(needLoad)), 'running')
      log('GATHER: sent x=' .. tostring(x) .. ' y=' .. tostring(y) .. ' total=' .. tostring(total)
          .. ' needLoad=' .. tostring(needLoad))
      return
    end
    local army, total = buildGatherArmy()
    if #army == 0 then
      saveStatus('gather', false, 'нет свободных войск', 'error')
      log('GATHER: no troops')
      return
    end
    local msg = messages_pb.march_to_resource_req()
    msg.to_x = x
    msg.to_y = y
    local ids = {}
    for _, it in ipairs(army) do
      local a = messages_pb.army_info()
      a.table_id = it.id
      a.army_num = it.num
      table.insert(msg.army_list, a)
      table.insert(ids, tostring(it.id) .. 'x' .. tostring(it.num))
    end
    xyd.Backend.get():request(xyd.mid.MARCH_TO_RESOURCE, msg)
    saveStatus('gather', true,
      string.format('отправлено x=%s y=%s · солдат %s', tostring(x), tostring(y), tostring(total)),
      'running')
    log('GATHER: sent x=' .. tostring(x) .. ' y=' .. tostring(y) .. ' total=' .. tostring(total)
        .. ' [' .. table.concat(ids, ',') .. ']')
  end)
  if not ok then log('GATHER error: ' .. tostring(err)) end
end

local function doGather(rtype, level)
  if not gameReady() then return end
  local id = nil
  pcall(function()
    id = xyd.tables.gather:getIDByTypeAndLevel(rtype, level)
  end)
  if not id then
    saveStatus('mining', false, 'нет точки: ' .. resName(rtype) .. ' ур.' .. tostring(level), 'error')
    log('GATHER: no point type=' .. tostring(rtype) .. ' lv=' .. tostring(level))
    return
  end
  findPending = { mid = id, kind = 'gather', at = Time.time }
  local ok, err = pcall(function()
    local msg = messages_pb.find_monster_or_resource_req()
    msg.point_type = 13
    msg.extra_id = id
    msg.ignore_num = 0
    xyd.Backend.get():request(xyd.mid.FIND_MONSTER_OR_RESOURCE, msg)
  end)
  if not ok then
    log('GATHER find error: ' .. tostring(err))
    findPending = nil
    saveStatus('gather', false, 'ошибка поиска', 'error')
    return
  end
  if not miningBlocked then
    saveStatus('mining', true, 'поиск: ' .. resName(rtype) .. ' ур.' .. tostring(level) .. '…', 'running')
  end
  log('GATHER: find type=' .. tostring(rtype) .. ' lv=' .. tostring(level) .. ' id=' .. tostring(id))
end

local function doGatherFarm6()
  pcall(function() doGather(xyd.WorldResourceType.FOOD, 6) end)
end

-- остаток до возврата самого долгого марша (любой тип: атака/грабёж/добыча)
function allMarchRemain()
  local mx = 0
  pcall(function()
    local mm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
    local all = nil
    pcall(function() all = mm:getMarchAllInfos() end)
    local now = xyd.getServerTime()
    if all then
      for _, info in pairs(all) do
        local e = nil
        pcall(function() e = info:getEndTime() end)
        if e then
          local r = tonumber(e) - now
          if r and r > mx then mx = r end
        end
      end
    end
  end)
  return mx
end

criminalRemain = function()
  local mx = 0
  pcall(function()
    local mm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
    local all = nil
    pcall(function() all = mm:getMarchAllInfos() end)
    local now = xyd.getServerTime()
    if all then
      for _, info in pairs(all) do
        local mt, e = nil, nil
        pcall(function() mt = info:getMarchType() end)
        pcall(function() e = info:getEndTime() end)
        if mt == xyd.MarchType.TO_MONSTER and e then
          local r = tonumber(e) - now
          if r and r > mx then mx = r end
        end
      end
    end
  end)
  return mx
end

function tryUseEnergyItem()   -- глобальная (лимит локальных переменных)
  local want = { 21000067, 21000068, 21000069 }   -- 10 / 50 / 100 энергии
  local bp = nil
  pcall(function() bp = playerModel():getBackpack() end)
  if not bp then return false end
  for _, id in ipairs(want) do
    local has = false
    pcall(function()
      for _, v in ipairs(bp.items_ or {}) do
        if tonumber(v.itemID) == id and (tonumber(v.itemNum) or 0) > 0 then
          has = true
          break
        end
      end
    end)
    if has then
      local ok = pcall(function()
        local msg = messages_pb.use_resource_item_req()
        msg.item_id = id
        msg.item_num = 1
        xyd.Backend.get():request(xyd.mid.USE_RESOURCE_ITEM, msg)
      end)
      if ok then
        log('ENERGY: use item ' .. tostring(id))
        return true
      end
    end
  end
  return false
end

local function doCriminalTick(st)
  -- все функции работают только при включённом боте (файл bot_on)
  if not botFlagExists() then
    criminalDone = false
    return
  end
  if not st or st.criminal ~= true then
    criminalDone = false    -- ????? ??? ?????????? ???????
    return
  end
  if criminalDone then return end
  if not gameReady() then return end

  -- нет свободных линий: атаки <=3 мин ждём, ресурсные марши пропускаем
  local freeLinesNow, usedLines, limitLines = freeMarchLines()
  if freeLinesNow <= 0 then
    local atkMax, atkCnt = 0, 0
    pcall(function()
      local mm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
      local all = mm:getMarchAllInfos()
      local now = xyd.getServerTime()
      for _, m in pairs(all or {}) do
        local mt, e = nil, nil
        pcall(function() mt = m:getMarchType() end)
        pcall(function() e = m:getEndTime() end)
        if mt == xyd.MarchType.TO_MONSTER then
          atkCnt = atkCnt + 1
          local r = 0
          if e then r = math.max(0, (tonumber(e) or 0) - now) end
          if r > atkMax then atkMax = r end
        end
      end
    end)
    local linesTxt = '(' .. tostring(usedLines) .. '/' .. tostring(limitLines) .. ')'
    if atkCnt > 0 then
      if atkMax <= 180 then
        saveStatus('criminal', true,
          'линии заняты ' .. linesTxt .. ' · атаки вернутся через ' .. fmtTime(atkMax)
          .. ' · ждём', 'running')
        log('CRIMINAL: wait attack return ' .. tostring(math.floor(atkMax)) .. 's')
        return
      end
      saveStatus('criminal', false,
        'линии заняты ' .. linesTxt .. ' · атаки вернутся через ' .. fmtTime(atkMax)
        .. ' (> 3 мин) · пропуск', 'error')
      log('CRIMINAL: stop, attack return ' .. tostring(math.floor(atkMax)) .. 's (>3m)')
    else
      saveStatus('criminal', false,
        'все линии на ресурсах ' .. linesTxt .. ' · ждать долго · пропуск', 'error')
      log('CRIMINAL: stop, all lines busy with resource marches')
    end
    criminalSentCount = 0
    criminalCycle = false
    criminalDone = true
    return
  end

  -- ждём возврата линий после атаки, но проверяем, не освободилась ли линия
  if criminalWaiting then
    local w = criminalRemain()
    local freeL = freeMarchLines()
    if w > 5 and freeL <= 0 then
      saveStatus('criminal', true,
        'ждём возврата маршей ' .. fmtTime(w)
        .. ' · свободных линий ' .. tostring(freeL), 'running')
      return
    end
    criminalWaiting = false
    log('CRIMINAL: line free=' .. tostring(freeL) .. ' remain=' .. tostring(math.floor(w))
        .. ' -> retry attack')
  end

  local mode = st.criminal_mode or "street"
  local level = tonumber(st.criminal_level) or 1
  local attackLimit = tonumber(st.criminal_attack_limit) or 0
  if attackLimit > 0 and criminalSentCount >= attackLimit then
    saveStatus('criminal', true,
      string.format('выполнено: %d атак (лимит %d)', criminalSentCount, attackLimit), 'success')
    log('CRIMINAL: done by limit ' .. tostring(criminalSentCount) .. '/' .. tostring(attackLimit))
    criminalSentCount = 0
    criminalDone = true
    criminalCycle = false
    return
  end
  local mtype = tonumber(st.criminal_merc_type) or 0
  local form = tonumber(st.criminal_formation) or 0
  criminalFormation = form

  local mid = nil
  RANDOM_MERC_IDS = nil
  if mode == "merc" then
    if mtype <= 0 then
      local rids = {}
      pcall(function()
        for _, conf in pairs(xyd.OutstandMonsterConf or {}) do
          local list = conf and conf.monsterIDs
          if list and type(list) == "table" and #list > 0 then
            local lv = math.max(1, math.min(#list, math.floor(level)))
            local id = list[lv]
            if id then table.insert(rids, id) end
          end
        end
      end)
      if #rids == 0 then
        saveStatus('criminal', false, 'нет типов наёмников', 'error')
        criminalDone = true
        criminalCycle = false
        return
      end
      RANDOM_MERC_IDS = rids
      mid = 0
      log('CRIMINAL: random merc level=' .. tostring(level) .. ' ids=' .. tostring(#rids))
    else
      pcall(function()
        local conf = xyd.OutstandMonsterConf and xyd.OutstandMonsterConf[mtype]
        local list = conf and conf.monsterIDs
        if list and type(list) == "table" then
          local lv = math.max(1, math.min(#list, math.floor(level)))
          mid = list[lv]
        end
      end)
    end
  else
    pcall(function() mid = xyd.tables.monster:getNormalMonsterIDByLevel(level) end)
  end
  if not mid then
    saveStatus('criminal', false, 'не найден монстр', 'error')
    criminalDone = true
    criminalCycle = false
    return
  end

  local tili, need = 0, 0
  local energyReq = mid
  if RANDOM_MERC_IDS and #RANDOM_MERC_IDS > 0 then
    energyReq = RANDOM_MERC_IDS[1]
  end
  pcall(function() tili = playerModel():getTili() end)
  pcall(function() need = xyd.tables.monster:getUsedPower(energyReq) end)
  if not need or need <= 0 then need = 0 end
  if tili < need then
    if st.criminal_use_energy_items and tryUseEnergyItem() then
      saveStatus('criminal', true,
        string.format('энергии нет (%s/%s) — пополняю предметом', tostring(tili), tostring(need)),
        'running')
      return
    end
    if criminalSentCount > 0 then
      saveStatus('criminal', true,
        string.format('выполнено: отправлено %d · причина остановки: не хватает энергии (%s из %s)',
          criminalSentCount, tostring(tili), tostring(need)), 'success')
      log('CRIMINAL: done, sent=' .. tostring(criminalSentCount)
          .. ' energy ' .. tostring(tili) .. '/' .. tostring(need))
    else
      saveStatus('criminal', false,
        'нет энергии ' .. tostring(tili) .. '/' .. tostring(need), 'error')
      log('CRIMINAL: stop, no energy ' .. tostring(tili) .. '/' .. tostring(need))
    end
    criminalSentCount = 0
    criminalDone = true
    criminalCycle = false
    return
  end

  local remain = criminalRemain()   -- только марши на криминал (TO_MONSTER)
  if remain > 180 then
    saveStatus('criminal', false,
      'возврат ' .. fmtTime(remain) .. ' (> 3 мин)', 'error')
    log('CRIMINAL: stop, march return ' .. tostring(math.floor(remain)) .. 's')
    criminalSentCount = 0
    criminalDone = true
    criminalCycle = false
    return
  end

  if attackScanState == 'scanning' and Time.time - attackScanAt < 15 then
    return
  end
  -- формирование: если состав пуст, ждём до 10 c, затем шлём как игра
  if form > 0 then
    local _, ftotal = buildFormationArmy(form)
    if not ftotal or ftotal <= 0 then
      if not formationWaitAt then formationWaitAt = Time.time end
      if Time.time - formationWaitAt < 10 then
        saveStatus('criminal', true,
          'ждём формирования ' .. tostring(form) .. '…', 'running')
        return
      end
      log('CRIMINAL: formation ' .. tostring(form) .. ' empty after 10s -> default army')
      criminalFormation = 0
      formationWaitAt = nil
    else
      criminalFormation = form
      formationWaitAt = nil
    end
  else
    local army0 = buildDefaultArmy()
    if not army0 or #army0 == 0 then
      saveStatus('criminal', false, 'нет свободных войск', 'error')
      log('CRIMINAL: no free troops')
      criminalSentCount = 0
      criminalCycle = false
      criminalDone = true
      return
    end
    criminalFormation = 0
    formationWaitAt = nil
  end

  ATK_MONSTER_LEVEL = level
  attackTargetID = mid
  if not criminalCycle then
    criminalSentCount = 0
  end
  -- сброс флагов ручных кнопок: цикл работает по настройкам морды
  attackUseFormation = false
  attackUseDefault = false
  criminalCycle = true
  log('CRIMINAL: attack mode=' .. tostring(mode) .. ' level=' .. tostring(level)
      .. ' mid=' .. tostring(mid) .. ' form=' .. tostring(form) .. ' tili=' .. tostring(tili))
  doFindTarget()
end

local updateSeenAt = nil
local lastInputDbg = nil

local function update()
  if not updateSeenAt or Time.time - updateSeenAt > 10 then
    updateSeenAt = Time.time
    log('tick alive ' .. tostring(math.floor(Time.time)))
  end
  -- РАЗОВАЯ КОМАНДА: дамп видов монстров
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_monsters"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_monsters")
      pcall(dumpMonsters)
    end
  end

  -- РАЗОВАЯ КОМАНДА: атака ближайшей уличной банды составом из формирования 1
  -- команда: дамп всех таблиц
  -- команда: дамп строки 1006 по всем таблицам
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_row1006"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_row1006")
      local okD, errD = pcall(dumpRow1006)
      if not okD then log("dumpRow1006 error: " .. tostring(errD)) end
    end
  end

  -- команда: переоткрыть trace.log (очистка)
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/clear_trace"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      if traceF then pcall(function() traceF:close() end) end
      traceF = nil
      traceRaw('TRACE reopened')
    end
  end

  -- команда: дамп сокровищ
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_treasure"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_treasure")
      pcall(dumpTreasure)
    end
  end

  -- команда: дамп клана
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_clan"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_clan")
      pcall(dumpClan)
    end
  end

  -- команда: дамп усилений
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_double"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_double")
      pcall(dumpDoubles)
    end
  end

  -- команда: дамп предметов энергии
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_energy_items"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_energy_items")
      pcall(dumpEnergyItems)
    end
  end

  -- команда: дамп инвентаря
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_inventory"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_inventory")
      pcall(dumpInventory)
    end
  end

  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_tables"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log("CMD dump_tables")
      local okD, errD = pcall(dumpTables)
      if not okD then log("dumpTables error: " .. tostring(errD)) end
    end
  end

  -- команда: сбор на ферму 6 уровня
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/farm6"
    local cf = io.open(cmdPath, "rb")
    if cf then
      local content = cf:read("*a") or ""
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      local tp, lv = content:match("(%d+)%s+(%d+)")
      tp = tonumber(tp) or xyd.WorldResourceType.FOOD
      lv = tonumber(lv) or 6
      log('CMD farm6 type=' .. tostring(tp) .. ' lv=' .. tostring(lv))
      pcall(function() doGather(tp, lv) end)
      log('CMD farm6')
    end
  end

  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/attack_f1"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      pcall(function() os.remove(cmdPath) end)
      log('CMD attack_f1: атака ближайшей уличной (формирование 1)')
      attackUseFormation = true
      ATK_MONSTER_LEVEL = nil
      pcall(doAttackDirect)
    end
  end

  -- РАЗОВАЯ КОМАНДА: выгрузить состав формирования 1
  do
    local cmdPath = "/sdcard/Android/data/com.yottagames.hdfy/files/dump_formation"
    local cf = io.open(cmdPath, "rb")
    if cf then
      cf:close()
      local okDump, errDump = pcall(function()
        local fm = xyd.ModelManager.get():loadModel(xyd.ModelType.FORMATION)
        local info = fm:getInfoByID(1)
        local parts = {}
        if info then
          local armies = info:getArmyList()
          for aid, a in pairs(armies) do
            local num, nm, cat = 0, "", 0
            pcall(function() num = a:getNumber() end)
            pcall(function() nm = xyd.tables.army:getName(aid) end)
            pcall(function() cat = xyd.tables.army:getCategory(aid) end)
            -- перевод ключа локализации в текст
            local nm2 = tostring(nm or "")
            local tr = (type(_G.__) == "function") and _G.__
                    or ((type(_G._) == "function") and _G._ or nil)
            if tr then
              local okTr, res = pcall(tr, nm2)
              if okTr and res and tostring(res) ~= "" then nm2 = tostring(res) end
            end
            nm2 = nm2:gsub('\\', '\\\\'):gsub('"', '\\"')
            nm2 = nm2:gsub('\n', ' ')
            table.insert(parts, string.format(
              '{"id":%s,"num":%s,"name":"%s","cat":%s}',
              tostring(aid), tostring(num or 0), nm2, tostring(cat or 0)))
          end
        end
        local out = '{"formation":1,"armies":[' .. table.concat(parts, ",") .. ']}'
        local fo = io.open("/sdcard/Android/data/com.yottagames.hdfy/files/formation_dump.json", "wb")
        if fo then fo:write(out); fo:close() end
        log("FORMATION DUMP: " .. out)
      end)
      if not okDump then log("formation dump err: " .. tostring(errDump)) end
      pcall(function() os.remove(cmdPath) end)
    end
  end

  -- сбор: отправить марш из открытого окна (состав выберет игра)
  if gatherWinAt then
    if Time.time - gatherWinAt > 1.2 then
      local w = nil
      pcall(function() w = xyd.WindowManager.get():getWindow('march_window') end)
      if w then
        gatherWinAt = nil
        local n = 0
        pcall(function() n = #(w:getSoldierList() or {}) end)
        log('GATHER WIN: soldiers=' .. tostring(n) .. ' pos=' .. tostring(gatherWinPos and gatherWinPos.x) .. ',' .. tostring(gatherWinPos and gatherWinPos.y))
        pcall(function() w:doMarch() end)
        saveStatus('gather', true, 'марш отправлен из окна игры', 'running')
      elseif Time.time - gatherWinAt > 8 then
        gatherWinAt = nil
        saveStatus('gather', false, 'окно марша не открылось', 'error')
        log('GATHER WIN: no window')
      end
    end
  end
  pcall(saveAccountInfo)
    pcall(function()
      local tf = '/sdcard/Android/data/com.yottagames.hdfy/files/google_login'
      local f = io.open(tf, 'rb')
      if f then
        f:close()
        os.remove(tf)
        log('GOOGLE_LOGIN: requesting')
        pcall(function()
          xyd.SdkManager.get():login(xyd.LoginType.Google)
        end)
        pcall(function()
          xyd.SdkManager.get():gpgLogin()
        end)
        log('GOOGLE_LOGIN: sent')
      end
    end)
  pumpSkipGuides()
  pumpAttack()
  if dump then
    if dump.waiting and Time.time - dump.sentAt > 6 then
      log('dump: timeout at ' .. dump.cx .. ',' .. dump.cy)
      dumpNext()
    end
    if dump and not dump.waiting and Time.time >= dump.nextAt then
      dumpRequest()
    end
  end
  pcall(function()
    if pendingMarchCheck and Time.time - pendingMarchCheck.t > 5 then
      local pc = pendingMarchCheck
      pendingMarchCheck = nil
      local ok, err = pcall(function()
        local mm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
        local all = nil
        pcall(function() all = mm:getMarchAllInfos() end)
        local cnt = 0
        if all then for _ in pairs(all) do cnt = cnt + 1 end end
        log('march check: self marches=' .. cnt)
        if cnt > 0 then
          status('GATHER: march created')
        else
          status('GATHER: no march')
        end
      end)
      if not ok then log('march check err: ' .. tostring(err)) end
    end
    -- бот вкл/выкл по файлу bot_on (управляется с ПК)
    -- уточнение статуса отправки (время в пути / нет линий)
  if criminalPending then
    local pp = criminalPending
    local found, endT, startT = false, nil, nil
    pcall(function()
      local mm = xyd.ModelManager.get():loadModel(xyd.ModelType.SELF_MARCH)
      local all = nil
      pcall(function() all = mm:getMarchAllInfos() end)
      if all then
        for _, info in pairs(all) do
          local tx, ty = nil, nil
          pcall(function() tx = info:getToX() end)
          pcall(function() ty = info:getToY() end)
          if tx == pp.x and ty == pp.y then
            local st = nil
            pcall(function() st = info:getStartTime() end)
            if not st or tonumber(st) >= pp.at - 10 then
              found = true
              pcall(function() end)
              pcall(function() endT = info:getEndTime() end)
              pcall(function() startT = info:getStartTime() end)
              break
            end
          end
        end
      end
    end)
    if found then
      local travel = nil
      if endT and startT and tonumber(endT) > tonumber(startT) then
        travel = (tonumber(endT) - tonumber(startT)) / 2
      end
      local txt = string.format('x=%s y=%s · энергия %s',
        tostring(pp.x), tostring(pp.y), tostring(pp.energy))
      if travel then txt = txt .. ' · в пути ~' .. fmtTime(travel) end
      saveStatus('criminal', true, txt, 'running')
      criminalSentCount = criminalSentCount + 1
      criminalPending = nil
      log('CRIMINAL: sent ' .. txt)
    elseif Time.time - pp.at > 8 then
      local remain2 = 0
      pcall(function() remain2 = criminalRemain() end)
      criminalPending = nil
      if remain2 > 5 and remain2 < 180 then
        criminalWaiting = true
        saveStatus('criminal', true,
          'нет свободных линий · ждём возврата ' .. fmtTime(remain2), 'running')
        log('CRIMINAL: no lines, wait return ' .. tostring(math.floor(remain2)) .. 's')
      elseif remain2 >= 180 then
        saveStatus('criminal', false,
          'возврат ' .. fmtTime(remain2) .. ' (> 3 мин)', 'error')
        log('CRIMINAL: stop, march return ' .. tostring(math.floor(remain2)) .. 's')
        criminalSentCount = 0
        criminalCycle = false
        criminalDone = true
      else
        saveStatus('criminal', false, 'нет доступных линий (марш не создан)', 'error')
        log('CRIMINAL: stop, march not created (no free lines)')
        criminalCycle = false
        criminalDone = true
      end
    end
  end

    -- settings from PC (mod_settings.json) + bot flag bot_on
    -- перехват таймаута входа: игра не показывает окно «Таймаут входа»
    pcall(function()
      local B = xyd.Backend and xyd.Backend.get()
      if B and B.loginConnectTimeOutCallback
         and B.loginConnectTimeOutCallback ~= B.__modReconnect then
        local rc = function()
          log('LOGIN: gate timeout -> auto reconnect')
          pcall(function() B:connect() end)
        end
        B.__modReconnect = rc
        B.loginConnectTimeOutCallback = rc
      end
    end)

    if Time.time - lastBotCheck > 2 then
      lastBotCheck = Time.time
      local botOn = botFlagExists()
      if not botOn then
        statusTable = {}
        statusUid = nil
        -- очищаем и файл статусов, чтобы морда не показывала старые
        if not BOT_STATUS_CLEARED then
          BOT_STATUS_CLEARED = true
          pcall(function()
            local f = io.open(STATUS_FLAG, "w")
            if f then f:write("{}"); f:close() end
          end)
        end
      else
        BOT_STATUS_CLEARED = false
      end
      local st = readSettings()
      local resOn = (st and st.resources == true) and true or false
      local newAuto = (botOn and resOn) and true or false
      -- ????? ???????? ????????? -> ????? ??????
      if st and (st.criminal_level ~= criminalLevelPrev or st.criminal_mode ~= criminalModePrev) then
        criminalLevelPrev = st and st.criminal_level
        criminalModePrev = st and st.criminal_mode
        criminalDone = false
        log('CRIMINAL: settings changed, reset')
      end
      if botOn then
        -- проверка срока каждый тик (серверное время игры)
        pcall(function()
          local srv = tonumber(xyd.getServerTime())
          if srv and srv > 1801429199 then TRIAL.expired = true end
        end)
        if TRIAL.expired then
          saveStatus('trial', false, 'срок работы истёк (31.01.2027)', 'error')
          return
        end
        -- тултип «игра под управлением»
        pcall(function()
          local tipNow = Time.time
          if tipNow - (BOT_TIP_AT or 0) >= 1 then
            BOT_TIP_AT = tipNow
            xyd.MsgManager.get():addMsgToList({
              type = xyd.CommonTipType.NO_ICON_MID,
              commondesc = "Игра под управлением Митяй Бот",
            })
            log('BOT TIP shown')
          end
        end)

        -- криминал: новая попытка только после завершения предыдущей
        if not findPending and not criminalPending then
          doCriminalTick(st)
        end
        -- усиления производства
        pcall(doBuffsTick, st)
        -- VIP
        pcall(doVipTick, st)
        -- клан: инвестиции
        pcall(doClanTick, st)
        -- клан: совместные задания
        pcall(doClanAssistTick, st)
        -- клан: помощь клану
        pcall(doClanHelpTick, st)
        -- клан: подарки клана (склад альянса)
        pcall(doClanGiftsTick, st)
        -- добыча ресурсов из настроек морды (карточка «Добыча ресурсов»)
        if st and (st.mining ~= miningPrevOn or st.mining_type ~= miningPrevType
                   or st.mining_level ~= miningPrevLevel) then
          miningPrevOn = st and st.mining
          miningPrevType = st and st.mining_type
          miningPrevLevel = st and st.mining_level
          miningSentCount = 0
          miningBlocked = false
          log('MINING: settings changed, reset')
        end
        if st and st.mining == true and not findPending and not miningBlocked
           and gameReady() then
          local remain = 0
          pcall(function() remain = criminalRemain() end)
          local freeLines = freeMarchLines()
          if remain > 0 and remain < 180 then
            -- ждём возврата маршей с криминала
            saveStatus('mining', true,
              'ждём возврата маршей ' .. fmtTime(remain) .. ' (свободных линий ' .. tostring(freeLines) .. ')',
              'running')
            log('GATHER: wait criminal marches ' .. tostring(math.floor(remain)) .. 's')
          elseif freeLines <= 0 then
            stopMining('нет свободных линий марша', true)
          else
            local tp = tonumber(st.mining_type) or 3
            local lv = tonumber(st.mining_level) or 6
            log('GATHER: cycle type=' .. tostring(tp) .. ' lv=' .. tostring(lv)
                .. ' freeLines=' .. tostring(freeLines) .. ' remain=' .. tostring(math.floor(remain)))
            pcall(function() doGather(tp, lv) end)
          end
        end
      else
        criminalDone = false
      end
      if settingsState ~= newAuto then
        settingsState = newAuto
        autoOn = newAuto
        if autoOn then
          lastCollect = 0
          log('BOT: on (resources enabled)')
          status('bot: on')
        else
          log('BOT: off (resources disabled)')
          status('bot: off')
        end
      end
    end

    if Time.time - (lastAutoDbg or 0) > 10 then
      lastAutoDbg = Time.time
      log('AUTO: on=' .. tostring(autoOn) .. ' dt=' .. tostring(math.floor(Time.time - lastCollect)) .. ' interval=' .. tostring(AUTO_INTERVAL))
    end
    if autoOn and Time.time - lastCollect >= AUTO_INTERVAL then
      lastCollect = Time.time
      doCollect('auto')
    end
    local mx, my, started = nil, nil, false
    local tc = 0
    pcall(function() tc = UnityEngine.Input.touchCount end)
    if tc and tc > 0 then
      local t = UnityEngine.Input.GetTouch(0)
      if t and (t.phase == 3 or t.phase == 4) then touchActive = false end
      if t and t.phase == 0 and not touchActive then
        touchActive = true
        started = true
        mx, my = t.position.x, t.position.y
      end
    else
      touchActive = false
    end
    if not started then
      local dn, up = false, false
      pcall(function() dn = UnityEngine.Input.GetMouseButtonDown(0) end)
      pcall(function() up = UnityEngine.Input.GetMouseButtonUp(0) end)
      if dn then
        local m = UnityEngine.Input.mousePosition
        started = true
        mx, my = m.x, m.y
      end
    end
    if started then
      log('TAP ' .. math.floor(mx or -1) .. ',' .. math.floor(my or -1))
      for _, b in ipairs(buttons) do
        if b.go and not tolua.isnull(b.go) then
          local x1, x2, y1, y2 = rectOf(b)
          if mx >= x1 and mx <= x2 and my >= y1 and my <= y2 then
            log('hit ' .. b.name)
            pcall(b.act)
            break
          end
        end
      end
    end
  end)
end

local startT = Time.time
local built = false
local function tick()
  if built then return end
  local ngui = nil
  pcall(function() ngui = xyd and xyd.XYDUtils and xyd.XYDUtils.FindGameObject('Ngui') end)
  if not ngui then return end
  if Time.time - startT < 8 then return end
  local ok, res = pcall(build)
  if ok and res then
    built = true
    UpdateBeat:Remove(tick, nil)
    log('build ok')
  else
    log('build retry: ' .. tostring(res))
  end
end
UpdateBeat:Add(tick, nil)
UpdateBeat:Add(update, nil)
log('registered')
